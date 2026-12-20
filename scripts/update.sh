#!/bin/zsh
# Bluezone's updates. Installed from source, from the copy of the source Bluezone keeps (root's, in $clone): fetch the
# source, fast-forward only; build the new commit; install it, putting the installed version back if the new
# controller doesn't start. Installed from a downloaded disk image, from the releases ($releases): read the newest
# one's SHA256SUMS, verify its signature, download the disk image it names and check it against it; install the app in
# it the same way, as the same jobs. Every run writes update/status.json, which the window shows.
#
#   update.sh            `make update`, as yourself: asks for your password, then runs the installed
#                        `update.sh install` at once. Installed from a release, it says to update in Settings.
#   update.sh auto       launchd runs this every 2 hours, and when the window asks (Check Now, Install Update):
#                        does what `bluezoned update-plan` says, from the update mode chosen in the window
#                        (Automatically, Download Only, Manually), what the window asked and how often a version that
#                        didn't start was tried.
#   update.sh check      fetch and compare: exits 10 when a newer version exists, 3 offline, 11 diverged, 12 unsigned.
#   update.sh prepare    fetch, and build a newer version into the stage. Nothing installed changes. Exits 3 offline
#                        (what is staged stays), 11 diverged, 12 unsigned.
#   update.sh install    prepare, then install what is staged.
#
# Every run first puts the previous version back where the last update was cut off, and loads a controller nothing
# loaded. The source is fetched over HTTPS, with no credentials: a source that asks for any counts as offline. The copy never
# moves backwards and is never reset: a source whose history was rewritten is reported as diverged, and installing
# again from a clone of it (make install) brings Bluezone back onto it. Nothing new is built or installed unless every
# commit it adds is signed by a key in $signers, which only installing writes: a commit that isn't, or one that
# changes the keys the source ships, is reported as unsigned. A new key takes a new install. A release is installed
# only if its SHA256SUMS is signed by one of those keys, the disk image matches it, and it is a newer version: a
# downloaded install never goes back to an older one.
set -euo pipefail
source "${0:A:h}/lib.sh"

if [[ -z ${1-} ]]; then
  [[ $(installed_channel) != release ]] || refuse "Bluezone is installed from a release on this Mac: update it in" \
    "Settings. To switch it to a build from this clone, run: make install SWITCH=1"
  [[ -f $clone/scripts/update.sh ]] || refuse "Bluezone isn't installed."
  exec sudo /bin/zsh -f $clone/scripts/update.sh install
fi
as_root
umask 022
trap finish EXIT
trap 'exit 130' INT TERM HUP
zmodload zsh/datetime
export GIT_TERMINAL_PROMPT=0 GIT_SSH_COMMAND="ssh -o BatchMode=yes -o ConnectTimeout=15"
readonly status_file=$updates/status.json
readonly refused="Update not installed: not signed by a trusted key."
# What the last run wrote: the commit last tried, how many times in a row, when, and when the source was last read.
for name in tried tries triedAt checked; do
  typeset "$name=$(plutil -extract $name raw -o - $status_file 2>/dev/null || true)"
done

# Writes update/status.json (`UpdateStatus`): <state>, and the commit it is about.
report() {
  local json="{\"state\":\"$1\"" name
  if [[ -n ${2-} ]]; then json+=",\"commit\":\"$2\""; fi
  if [[ -n $tried ]]; then json+=",\"tried\":\"$tried\""; fi
  for name in tries triedAt checked; do
    if [[ -n ${(P)name} ]]; then json+=",\"$name\":${(P)name}"; fi
  done
  print -r -- "$json}" > $status_file.new && chmod 644 $status_file.new && mv $status_file.new $status_file
}

# Fetches the source's branch. A local folder as the source (SOURCE= at install) belongs to its user, which git
# accepts here by name.
fetch() {
  report checking
  if downloaded; then fetch_release; return; fi
  local source=$(git -C $clone remote get-url origin) fetched=true
  git -C $clone -c credential.helper= -c safe.directory=$source -c http.lowSpeedLimit=1000 -c http.lowSpeedTime=30 \
    fetch --quiet --no-tags origin +refs/heads/${branch}:refs/remotes/origin/$branch || fetched=false
  checked=$EPOCHSECONDS
  $fetched || failed "Couldn't reach $source."
  $fetched
}

# Sets `hash`, the source's newest commit, `target`, its short name, and `state`, how the installed commit stands
# against it (`relation`).
compare() {
  if downloaded; then compare_release; return; fi
  local counts
  hash=$(git -C $clone rev-parse --verify --quiet "refs/remotes/origin/$branch^{commit}") && full $hash \
    && counts=$(git -C $clone rev-list --left-right --count HEAD...$hash) || { report failed; return 1 }
  target=${hash:0:12}
  state=$(relation ${=counts})
  if [[ $state == diverged ]]; then
    failed "The source's history was rewritten. Run \`make install\` in a new clone of it."
  elif [[ $state == behind ]] && ! signed $hash; then
    state=unsigned
  fi
}

# Whether <hash> is a commit's full one.
full() { [[ ${1-} =~ '^[0-9a-f]{40}$' ]] }

# Whether every commit from the installed one to <commit>, a full hash, is signed by a key pinned at install
# ($signers), read by git's own SSH verification with none of the source's files and no settings but root's clone's.
# Says why not.
signed() {
  local commit
  full "${1-}" || { failed "$refused There is no such commit."; return 1 }
  pinned || return 1
  if [[ -n $(git -C $clone rev-list --full-history HEAD..$1 -- $shipped_signers) ]]; then
    failed "$refused ${1:0:12} changes the keys: run \`make install\` in a new clone to trust them."
    return 1
  fi
  for commit in $(git -C $clone rev-list HEAD..$1); do
    git -C $clone cat-file commit $commit | grep -qx 'gpgsig -----BEGIN SSH SIGNATURE-----' \
      && GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null git -C $clone -c gpg.format=ssh \
        -c gpg.ssh.allowedSignersFile=$signers -c gpg.ssh.program=/usr/bin/ssh-keygen \
        verify-commit $commit >/dev/null 2>&1 \
      || { failed "$refused ${commit:0:12} is not."; return 1 }
  done
}

# Whether the keys pinned at install ($signers) can be trusted: root's, writable by no one else, and naming a key.
pinned() {
  local owner mode
  if [[ -f $signers && ! -L $signers ]]; then
    read -r owner mode <<< "$(stat -f '%u %Lp' $signers)"
  fi
  if [[ -z ${mode-} ]] || (( (8#$mode & 8#022) || (owner != 0 && $#destdir == 0) )) || ! holds_keys $signers; then
    failed "$refused No key is pinned: install Bluezone again."
    return 1
  fi
}

# A downloaded install: fetches the newest release's SHA256SUMS into $download.
fetch_release() {
  local fetched=true
  rm -rf $download
  mkdir -p $download
  curl --proto $protocols -fsSL --max-time 60 -o $download/$sums $releases/$sums || fetched=false
  checked=$EPOCHSECONDS
  $fetched || failed "Couldn't reach $releases."
  $fetched
}

# Sets `target`, the version the release's SHA256SUMS names, once its signature verifies, and `state`, how the
# installed version stands against it: current, ahead (a release older than the one installed: never installed),
# behind, or unsigned.
compare_release() {
  local lines installed
  target= state=unsigned
  pinned || return 0
  if ! curl --proto $protocols -fsSL --max-time 60 -o $download/$sums.sig $releases/$sums.sig || ! sums_signed; then
    failed "$refused The release's $sums isn't."
    return 0
  fi
  lines=(${(f)"$(<$download/$sums)"})
  if (( $#lines != 1 )) || [[ ! $lines[1] =~ '^[0-9a-f]{64}  Bluezone-([0-9]+\.[0-9]+\.[0-9]+)\.dmg$' ]]; then
    failed "The release's $sums names no version of Bluezone."
    report failed
    return 1
  fi
  target=$match[1]
  installed=$(version_of $app)
  if [[ $target == $installed ]]; then state=current
  elif newer $target $installed; then state=behind
  else state=ahead
  fi
}

# Whether $download/SHA256SUMS.sig is a signature of SHA256SUMS (`ssh-keygen -Y sign -n file`) by a key in $signers.
sums_signed() {
  local principal
  for principal in ${(f)"$(/usr/bin/ssh-keygen -Y find-principals -s $download/$sums.sig -f $signers 2>/dev/null)"}; do
    /usr/bin/ssh-keygen -Y verify -f $signers -I $principal -n file -s $download/$sums.sig < $download/$sums \
      >/dev/null 2>&1 && return 0
  done
  return 1
}

# Downloads Bluezone-<version>.dmg, checks it against the signed SHA256SUMS, and copies the app in it to
# $stage/Bluezone.app, root's: it must be that version of Bluezone, with its scripts and jobs inside it and a valid
# signature. Returns 12 when the disk image doesn't match.
stage_release() {
  local image=Bluezone-$1.dmg mount=$download/mount want got copied=0 new=$stage/Bluezone.app
  rm -rf $stage
  curl --proto $protocols -fsSL --max-time 900 -o $download/$image $releases/$image \
    || { failed "Couldn't download $image."; return 1 }
  read -r want _ < $download/$sums
  read -r got _ <<< "$(shasum -a 256 $download/$image)"
  [[ $got == $want ]] || { failed "$refused $image doesn't match its checksum."; return 12 }
  mkdir -p $stage $mount
  hdiutil attach -quiet -nobrowse -readonly -noautoopen -mountpoint $mount $download/$image \
    || { failed "Couldn't open $image."; return 1 }
  ditto $mount/Bluezone.app $new || copied=$?
  hdiutil detach -quiet $mount || true
  own $new || copied=1
  if (( copied )) || [[ $(plutil -extract CFBundleIdentifier raw $new/Contents/Info.plist) != $identifier
      || $(plutil -extract CFBundleShortVersionString raw $new/Contents/Info.plist) != $1
      || ! -f $new/Contents/Resources/scripts/update.sh || ! -f $new/Contents/Resources/Support/$controller.plist ]] \
    || ! codesign --verify --deep --strict $new 2>/dev/null; then
    failed "$image doesn't hold Bluezone $1."
    rm -rf $stage
    return 1
  fi
  print $1 > $stage/commit
  rm -rf $download
}

up_to_date() { finished "Bluezone is up to date." }

# The commit staged, or for a release the version: never one the other kind of install left there.
staged() {
  [[ -f $stage/commit && -d $stage/Bluezone.app ]] || return 1
  local commit=$(<$stage/commit) release=false
  [[ $commit == <->.<->.<-> ]] && release=true
  if downloaded; then $release; else ! $release; fi && print $commit
}

# Reports what is staged: `ready`, or `restored` where it was tried and the previous version put back.
report_staged() { [[ $(staged) == $tried ]] && report restored $tried || report ready $(staged) }

check() {
  if ! fetch; then
    report offline
    return 3
  fi
  compare || return 1
  case $state in
    diverged) report diverged; return 11 ;;
    unsigned) report unsigned $target; return 12 ;;
    current|ahead) report current; up_to_date; return 0 ;;
  esac
  if [[ $(staged) == $target ]]; then report_staged; else report available $target; fi
  finished "A new version is available."
  return 10
}

prepare() {
  if ! fetch; then
    if [[ -n $(staged) ]]; then report_staged; else report offline; fi
    return 3
  fi
  compare || return 1
  case $state in
    diverged) report diverged; return 11 ;;
    unsigned) rm -rf $stage; report unsigned $target; return 12 ;;
    current|ahead) rm -rf $stage; report current; up_to_date; return 0 ;;
  esac
  if [[ $(staged) != $target ]]; then
    report preparing $target
    local made=0
    if downloaded; then stage_release $target || made=$?; else stage_build $hash || made=$?; fi
    case $made in
      0) ;;
      12) report unsigned $target; return 12 ;;
      *) report failed $target; return 1 ;;
    esac
  fi
  report_staged
}

install() {
  local prepared=0 placed=0 target hash
  prepare || prepared=$?
  (( prepared == 0 || prepared == 3 )) || return $prepared
  target=$(staged) || return $prepared
  if downloaded; then                                             # verified as it was staged: newer only
    newer $target $(version_of $app) \
      || { rm -rf $stage; report current; up_to_date; return 0 }
  else
    hash=$(commit_of $target) || hash=
    signed "$hash" || { report unsigned $target; return 12 }
    git -C $clone merge-base --is-ancestor HEAD $hash || { report diverged; return 11 }
  fi
  [[ $tried == $target ]] && tries=$(( ${tries:-1} + 1 )) || tries=1
  tried=$target triedAt=$EPOCHSECONDS
  report installing $target
  place ${hash:-$target} $(installed_channel) || placed=$?
  case $placed in
    0) report current; finished "Bluezone is updated." ;;
    1) report restored $target ;;
    *) report failed $target ;;
  esac
  return $placed
}

plan() { BLUEZONE_SUPPORT=$support $helper update-plan }

# Automatically installs as soon as a version is ready: once it is prepared, the plan is asked again.
auto() {
  [[ -x $helper ]] || return 0
  local plan=$(plan)
  rm -f $updates/request                                          # acted on now, whatever comes of it
  [[ $plan != none ]] || return 0
  print "$(strftime '%F %T' $EPOCHSECONDS)  $plan"
  case $plan in
    check) check ;;
    prepare) prepare || true; if [[ $(plan) == install ]]; then install; fi ;;
    install) install ;;
  esac
}

case $1 in
  auto) lock; recover; auto ;;
  check|prepare|install)
    record $1
    working "Updating Bluezone"
    if [[ -t 1 ]]; then exec > >(tee -a $logs/update.log) 2>&1; fi  # a run from a terminal is logged too
    lock
    recover
    $1
    ;;
  *) print -u2 "usage: update.sh [auto | check | prepare | install]"; exit 64 ;;
esac
