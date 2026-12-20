# Shared by the scripts (sourced): every path and label Bluezone installs, named once, and what installing and
# updating share. Sources/Core/Paths.swift names the same paths and labels for the app and the controller, and the
# files in Support/ name them for launchd and newsyslog.
#
#   BLUEZONE_DESTDIR=<folder>  every path below under <folder>, to try installing, updating and uninstalling as
#                              yourself: nothing outside <folder> changes, and launchctl, sudo, chown and the rest
#                              are whatever PATH finds.
#   BLUEZONE_RELEASES=<url>    with BLUEZONE_DESTDIR only: where a downloaded install's updates come from.

readonly destdir=${BLUEZONE_DESTDIR:-}
readonly identifier=io.github.tbgihu.bluezone                     # the app's bundle identifier
readonly controller=$identifier.controller                        # the controller's launchd label and Mach service
readonly updater=$identifier.updater                              # the updater's launchd label
readonly guard_job=$identifier.guard                              # the guard's launchd label
readonly app=$destdir/Applications/Bluezone.app
readonly bundled=$app/Contents/Library/LaunchDaemons              # only a downloaded app has it (build.sh)
readonly helper=$destdir/Library/PrivilegedHelperTools/$controller  # the installed bluezoned, root:wheel 0755
readonly guard_helper=$destdir/Library/PrivilegedHelperTools/$guard_job  # the installed bluezone-guard, the same
readonly daemons=$destdir/Library/LaunchDaemons                   # $controller.plist, $updater.plist, $guard_job.plist
readonly support="$destdir/Library/Application Support/Bluezone"  # root:wheel 0755, written only as root
readonly config=$support/config.json                              # written only by the controller
readonly requirement=$support/client.requirement                  # the app's code requirement (cdhash), from install
readonly pinned_version=$support/client.version                   # the installed app's version, recorded with it
readonly pinned_channel=$support/client.channel                   # where it came from: source or release, the same
readonly signers=$support/allowed_signers                         # the publisher's keys, pinned at install, root:wheel
readonly clone=$support/source                                    # root's: the clone updates are built from, or
                                                                  # a release's scripts/ and Support/ alone
readonly updates=$support/update                                  # request, status.json, lock and cache/
readonly stage=$updates/stage                                     # a new version, built or downloaded, until it runs
readonly download=$updates/download                               # a release on its way into the stage
readonly previous=$updates/previous                               # the version an install replaces, until it runs
readonly records=$support/history                                 # sniffler's history, written by the controller
readonly logs=$destdir/Library/Logs/Bluezone                      # update.log
readonly newsyslog=$destdir/etc/newsyslog.d/bluezone.conf
readonly starts=$destdir/private/var/run/bluezoned.starts         # the controller's recent starts, cleared at boot
readonly owners=$destdir/private/var/run/bluezone.owners          # the lock the guard reads, the same
readonly guard_fault=$destdir/private/var/run/bluezone.guard      # the guard's last fault, the same
readonly branch=main                                              # the branch updates follow
readonly shipped_signers=Support/allowed_signers                  # the publisher's keys, in the source
# Where a downloaded install's updates come from: the newest release's SHA256SUMS, its signature (SHA256SUMS.sig)
# and the disk image it names, Bluezone-<version>.dmg.
if [[ -n $destdir && -n ${BLUEZONE_RELEASES-} ]]; then
  readonly releases=$BLUEZONE_RELEASES protocols='=https,file'
else
  readonly releases=https://github.com/tbgihu/bluezone/releases/latest/download protocols='=https'
fi
readonly sums=SHA256SUMS

# Where the installed Bluezone came from: `source` (make install) or `release` (a disk image), as recorded beside its
# version, else told from what is installed. Nothing when Bluezone isn't installed.
installed_channel() {
  local recorded=
  if [[ -f $pinned_channel ]]; then recorded=$(<$pinned_channel); fi
  case $recorded in
    source|release) print $recorded ;;
    *) if [[ -d $clone/.git ]]; then print source
       elif [[ -d $bundled ]]; then print release
       elif [[ -e $helper || -e $daemons/$controller.plist ]]; then print source
       fi ;;
  esac
}

# Whether it updates from the releases.
downloaded() { [[ $(installed_channel) == release ]] }

# Whether the app in Applications is a downloaded one with no programs of root's beside it: never set up, or set up by
# the test releases, which registered their jobs with macOS (SMAppService) to run from inside the app.
registered() { [[ -d $bundled && ! -e $helper ]] }

# Records <channel> as where the installed Bluezone came from.
record_channel() {
  print -r -- $1 > $pinned_channel.new && chmod 644 $pinned_channel.new && mv $pinned_channel.new $pinned_channel
}

# The version of the app at <app>, as its Info.plist says.
version_of() { plutil -extract CFBundleShortVersionString raw $1/Contents/Info.plist 2>/dev/null }

# Whether version <a> is newer than version <b>, both <major>.<minor>.<patch>.
newer() {
  local a=(${(s:.:)1}) b=(${(s:.:)2}) at
  for at in 1 2 3; do
    (( ${a[at]:-0} > ${b[at]:-0} )) && return 0
    (( ${a[at]:-0} < ${b[at]:-0} )) && return 1
  done
  return 1
}

# What build.sh makes: the app, with the controller inside it (copied out to $helper at install).
readonly built=build/Bluezone.app
readonly daemon=$built/Contents/MacOS/bluezoned
readonly guardian=$built/Contents/MacOS/bluezone-guard

# What the scripts print: what they do, on a line that spins while they work, then how it went. A pipe and the log get
# only how it went.
spinner=

working() {
  [[ -t 1 ]] || return 0
  exec {screen}>&1
  {
    zmodload zsh/zselect
    while kill -0 $$ 2>/dev/null; do
      for frame in ⠋ ⠙ ⠹ ⠸ ⠼ ⠴ ⠦ ⠧ ⠇ ⠏; do print -rnu $screen -- $'\r'"$frame $1…"; zselect -t 8 || true; done
    done
  } &
  spinner=$!
}

# Clears the line that spins.
rest() {
  [[ -n $spinner ]] || return 0
  kill $spinner 2>/dev/null || true
  wait $spinner 2>/dev/null || true
  spinner=
  print -nu $screen $'\r\e[K'
}

# Prints a paragraph, wrapped to 80 columns, never breaking a path or an address.
note() {
  rest
  local line= word
  for word in ${=*}; do
    if [[ -n $line ]] && (( $#line + $#word + 1 > 80 )); then print -r -- $line; line=; fi
    line+="${line:+ }$word"
  done
  print -r -- $line
}

finished() { note "✓ $*" }
failed() { note "✗ $*" }
refuse() { failed "$*" >&2; exit 1 }

# Runs a command without showing what it prints (kept in $said), unless it fails.
quietly() {
  if said=$("$@" 2>&1); then return 0; fi
  rest
  print -r -- $said
  return 1
}

# A line in the log, for what the terminal doesn't need.
record() { print -r -- "$(date '+%F %T')  $*" >> $logs/update.log || true }

# For what runs as root: refuses anyone else, and uses the system's own tools and settings alone, never those of
# the user who ran sudo.
as_root() {
  [[ -n $destdir ]] && return 0
  (( EUID == 0 )) || refuse "This runs as root: install.sh, update.sh and uninstall.sh run it with sudo."
  export PATH=/usr/bin:/bin:/usr/sbin:/sbin HOME=/var/root
  unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_OBJECT_DIRECTORY GIT_CONFIG_GLOBAL GIT_SSH_COMMAND
}

# One install, update or uninstall at a time (shlock removes a lock whose process is gone). Waits up to 20 minutes,
# for a build under way.
lock() {
  mkdir -p $updates
  local tries=0
  until shlock -f $updates/lock -p $$; do
    (( ++tries > 12000 )) && refuse "Another install or update is running."
    sleep 0.1
  done
  locked=true
}

# The exit trap of the scripts that run as root, however they end (an error, Control-C, launchd stopping the updater):
# once a script has stopped the controller, and while none runs, it hands the fans to macOS again; an updater it
# stopped is loaded again, where it is still installed; then it lets go of the lock, and an install that placed nothing
# takes its own files with it. No run leaves a fan in manual mode without a controller.
finish() {
  rest
  if ${stopped:-false} && [[ -z $(job_pid $controller) ]]; then
    local handed=0
    release || handed=$?
    (( handed != 1 )) || stranded
  fi
  if ${paused:-false} && [[ -f $daemons/$updater.plist ]]; then start_job $updater || true; fi
  ${locked:-false} || return 0
  if ${switching:-false}; then                                    # the release stays, with no clone around its files
    if [[ -d $clone/scripts ]]; then rm -rf "${clone:?}/.git"; else rm -rf "${clone:?}"; fi
  fi
  if [[ -f $signers.kept ]]; then mv $signers.kept $signers; fi   # the install didn't go through: nor do its keys
  if ${fresh:-false} && [[ ! -e $helper ]] && { ${adopting:-false} || [[ ! -e $app ]] }; then
    rm -rf "${support:?}" "${logs:?}"                             # a first install that failed
  fi
  rm -f $updates/lock
}

# Hands every fan to macOS, with the first program that does it: the installed controller, else the staged one or the
# previous version's, else a guard (which shares only the SMC layer with them), should one of them be broken. Never
# the app's: an administrator's programs can replace what is in /Applications, and root would run it. `bluezoned
# release` and `bluezone-guard release` write mode 0 to every fan, whatever they read, and succeed only once every fan
# reads 0. Returns 0 only then; 1 when none could, 2 when there is none.
release() {
  local program tried=false
  for program in $helper $stage/Bluezone.app/Contents/MacOS/bluezoned $previous/bluezoned; do
    [[ -x $program ]] || continue
    tried=true
    if "$program" release >/dev/null; then return 0; fi
  done
  local code
  for program in $guard_helper $stage/Bluezone.app/Contents/MacOS/bluezone-guard $previous/bluezone-guard; do
    [[ -x $program ]] || continue
    tried=true
    code=0
    "$program" release || code=$?
    (( code == 0 )) && return 0
    # A guard from before `release` (a rollback's) refuses it as a usage error. Run as it was then, it hands the
    # fans back with no controller running, but it also exits 0 without a release when it takes a controller for
    # running or finds no mode key: so its 0 counts only once a guard that can read the fans says they're macOS's.
    if (( code == 64 )) && "$program" && handed_back; then return 0; fi
  done
  $tried && return 1 || return 2
}

# No release was confirmed: what to do about it, said once.
stranded() {
  ${told:-false} || note "Restart this Mac to give macOS the fans${1-}."
  told=true
}

# Whether every fan reads macOS's mode, read only, by the first guard that can say (`bluezone-guard check`; an older
# one refuses it as a usage error). No answer is a no. Only copies root alone can write, as in `release`.
handed_back() {
  local program code
  for program in $guard_helper $stage/Bluezone.app/Contents/MacOS/bluezone-guard $previous/bluezone-guard; do
    [[ -x $program ]] || continue
    code=0
    "$program" check 2>/dev/null || code=$?
    (( code == 64 )) || return $(( code != 0 ))
  done
  return 1
}

# How the installed commit stands against its source, from the commits only it has (<ahead>) and only the source has
# (<behind>): current, ahead (installed from commits the source lacks: nothing to update to), behind (a fast-forward
# updates it) or diverged (a rewritten history: only installing again can update it).
relation() {
  if (( $2 == 0 )); then
    (( $1 == 0 )) && print current || print ahead
  elif (( $1 == 0 )); then
    print behind
  else
    print diverged
  fi
}

# Whether <file>, in git's allowed signers format, names at least one SSH key, and every key it names reads as one. A
# line is `<principal> [options] <key type> <key>`, and lines that start with # are comments.
holds_keys() {
  local line words at found=0
  [[ -f $1 ]] || return 1
  for line in "${(@f)$(<$1)}"; do
    words=(${=line})
    [[ $#words == 0 || $words[1] == \#* ]] && continue
    at=${words[(i)(ssh-*|ecdsa-*|sk-*)]}
    (( at < $#words )) || return 1
    print -r -- "$words[at] $words[at+1]" | ssh-keygen -l -f - >/dev/null 2>&1 || return 1
    (( ++found ))
  done
  (( found ))
}

# The full hash of the one commit in the clone whose hash starts with <hash>, or nothing. What an update verifies,
# builds and checks out is always named in full: git takes a short hash for a tag or branch of that name first, which
# anyone who can push could make, and a full one only ever for the commit.
commit_of() {
  local found=(${(f)"$(git -C $clone rev-parse --disambiguate=$1 2>/dev/null \
    | git -C $clone cat-file --batch-check='%(objecttype) %(objectname)' | sed -n 's/^commit //p')"})
  (( $#found == 1 )) && print $found
}

# Builds <commit>, a full hash, of the clone into $stage/Bluezone.app, in a worktree of its own, with the compiler's
# module cache kept from one update to the next. Replaces what was staged.
stage_build() {
  rm -rf $stage
  mkdir -p $stage
  git -C $clone worktree prune
  git -C $clone worktree add --quiet --detach $stage/src $1 || return 1
  local made=false
  if quietly env -C $stage/src CLANG_MODULE_CACHE_PATH=$updates/cache /bin/zsh -f scripts/build.sh \
     && mv $stage/src/$built $stage/Bluezone.app; then
    print ${1:0:12} > $stage/commit
    made=true
  fi
  git -C $clone worktree remove --force $stage/src
  $made || { failed "Couldn't build ${1:0:12}."; return 1 }
}

loaded() { launchctl print system/$1 >/dev/null 2>&1 }

# The pid of job <label> while it runs, else nothing.
job_pid() { launchctl print system/$1 2>/dev/null | awk '$1 == "pid" && $2 == "=" { print $3; exit }' }

# Whether job <label> is switched off in System Settings › General › Login Items & Extensions.
disabled() { launchctl print-disabled system 2>/dev/null | grep -Eq "\"$1\" => (disabled|true)" }

# Unloads job <label>, and waits until launchd has let it go (past its ExitTimeOut): a job on its way out can't be
# loaded again.
stop_job() {
  loaded $1 || return 0
  launchctl bootout system/$1 2>/dev/null || true
  for _ in {1..100}; do loaded $1 || return 0; sleep 0.2; done
  record "launchd didn't stop $1"
  return 1
}

# Stops the controller, which hands the fans to macOS as it goes, and hands them over again once launchd has let it
# go: whatever comes next, no fan stays in manual mode without a controller. From here until a controller runs again
# (`started`), `finish` does the same at exit. Not before the bootout: a controller still running would take them
# back. A release that fails doesn't stop an install: the new controller hands the fans back as it starts.
stop_controller() {
  stopped=true
  local stopping=0
  stop_job $controller || stopping=$?
  released=false
  if release && ! loaded $controller; then released=true; fi      # what removing anything depends on: no job left
  return $stopping                                                # that could take the fans again
}

# Loads job <label>, unless it is loaded, or switched off: then it starts when switched on. launchd can refuse one it
# has only just let go, so it is asked again. Loading a job afresh, and never only starting it again, is also what lets
# a new program run: launchd ties a loaded job to the signature its program had (a launch constraint).
start_job() {
  for _ in 1 2 3; do
    if disabled $1 || loaded $1; then return 0; fi
    launchctl bootstrap system $daemons/$1.plist && return 0
    sleep 1
  done
  return 1
}

# Loads the updater again, for its job as placed now, but from inside the updater: launchd reads its plist next time.
restart_updater() {
  [[ ${XPC_SERVICE_NAME-} != $updater ]] || return 0
  stop_job $updater && start_job $updater || failed "Couldn't start the updater."
}

# Loads the guard again, for its job as placed now. It is never stopped otherwise, but to uninstall or to put back a
# version from before it: whatever an install or an update does, it goes on handing back fans no controller tends.
restart_guard() {
  [[ -f $daemons/$guard_job.plist ]] || return 0
  stop_job $guard_job && start_job $guard_job || failed "Couldn't start the guard."
}

# Whether the controller started and runs as the same process 6 s later, past launchd's ThrottleInterval: one that
# exits at start has been started again by then, under another pid.
started() {
  if disabled $controller; then
    note "Bluezone is switched off. Turn it on in System Settings › General › Login Items & Extensions."
    return 0
  fi
  local pid
  for _ in {1..75}; do pid=$(job_pid $controller); [[ -n $pid ]] && break; sleep 0.2; done
  [[ -n $pid ]] || return 1
  sleep 6
  [[ $(job_pid $controller) == $pid ]] || return 1
  stopped=false
}

# Copies <file> to <path> as root's, mode <mode>, through a .new file and a rename.
put() {
  mkdir -p $2:h
  cp $1 $2.new && chmod $3 $2.new && chown root:wheel $2.new && mv $2.new $2
}

# Whether every folder above <path> is root's, and writable by root alone: whoever can write one decides which file
# is at <path>.
rooted() {
  local at=$1:h owner mode
  while [[ $at != ${destdir:-/} && $at != / ]]; do
    if [[ -e $at ]]; then
      read -r owner mode <<< "$(stat -f '%u %Lp' $at)"
      if [[ -L $at ]] || (( (8#$mode & 8#022) || (owner != 0 && $#destdir == 0) )); then
        failed "$at can be changed by others than root, so Bluezone can't run from there."
        return 1
      fi
    fi
    at=$at:h
  done
}

# The launchd jobs and the log rotation, from $clone, as checked out or copied there. A plist must name the job it is
# installed as.
put_jobs() {
  local label
  for label in $controller $updater $guard_job; do
    if [[ $label == $guard_job && ! -f $clone/Support/$label.plist ]]; then   # a version from before the guard,
      if ${released:-false}; then                                   # whose controller it would take for dead: only
        stop_job $label || true                                     # once the fans were confirmed macOS's
        rm -f $daemons/$label.plist $guard_helper
      fi
      continue
    fi
    [[ $(plutil -extract Label raw $clone/Support/$label.plist 2>/dev/null) == $label ]] \
      || { failed "Support/$label.plist doesn't name $label."; return 1 }
    put $clone/Support/$label.plist $daemons/$label.plist 644 || return 1
  done
  put $clone/Support/newsyslog.conf $newsyslog 644
}

# Quits the app in every session, noting whose for `reopen_app`: the controller answers only the app it was
# installed with, so a window open from before would get no answer.
quit_app() {
  viewers=()
  local pids=(${(f)"$(pgrep -x Bluezone)"})
  (( $#pids )) || return 0
  viewers=(${(u)=$(ps -o uid= -p ${(j:,:)pids})})
  pkill -TERM -x Bluezone || true
  for _ in {1..50}; do pgrep -x Bluezone >/dev/null || break; sleep 0.1; done
}

reopen_app() {
  local uid
  for uid in ${viewers-}; do launchctl asuser $uid sudo -u "#$uid" open $app || true; done
}

# The designated requirement of ad-hoc-signed <app>, its cdhash, as client.requirement holds it: `codesign -d -r-`
# prints it commented out (`# designated => cdhash H"…"`), and the controller reads the requirement alone.
pin_of() {
  local said=$(codesign -d -r- $1 2>/dev/null) line
  for line in ${(f)said}; do
    line=${line#\# }
    if [[ $line == 'designated => cdhash H"'*'"' ]]; then print -r -- ${line#designated => }; return 0; fi
  done
  return 1
}

# Makes <app> root's, and writable by root alone, whatever access lists it came with.
own() { chown -R root:wheel $1 && chmod -R -N $1 && chmod -R go-w $1 }

# Pins the app whose designated requirement is <pin> as the only client the controller answers, with its <version>,
# below which no copy dragged over it is set up, and the <channel> it came from.
pin() {
  print -r -- $2 > $pinned_version.new && chmod 644 $pinned_version.new && mv $pinned_version.new $pinned_version \
    && record_channel $3 \
    && print -r -- $1 > $requirement.new && chmod 644 $requirement.new && mv $requirement.new $requirement
}

# Has the app in Applications remove the jobs the test releases registered with macOS, as the user who installs, and waits
# until launchd has let them go: the jobs that replace them have the same names, and no job may be there twice, now or
# at the next start of the Mac. Their controller hands the fans to macOS as it stops; stop_controller confirms it.
retire_app() {
  local uid=${user:-${SUDO_UID:-$UID}} label
  stopped=true
  launchctl asuser $uid sudo -u "#$uid" $app/Contents/MacOS/Bluezone --unregister >/dev/null 2>&1 || return 1
  for label in $updater $controller $guard_job; do
    for _ in {1..100}; do loaded $label || continue 2; sleep 0.2; done
    record "macOS didn't remove $label"
    return 1
  done
}

# Installs the version staged as <commit> (a full hash, or for a release its version), which came from <channel>, in
# place of the installed one, and starts its controller, its guard and the updater (unless this runs inside it).
# Nothing changes unless the new controller can drive this Mac's fans (`bluezoned probe`) and the new guard runs. The
# installed version waits in $previous until the new controller runs; if it doesn't start, the previous one is put
# back, and what was staged stays, to try again. Returns 0 when the new version runs, 1 when the previous one does
# (put back, or never stopped), 2 when neither does. Where `adopting`, the app staged is a copy of the one in
# Applications, which stays.
place() {
  local commit=$1 channel=$2 pin first=true new=$stage/Bluezone.app/Contents/MacOS
  [[ -x $new/Bluezone && -x $new/bluezoned && -x $new/bluezone-guard ]] \
    || { failed "There's no complete build of ${commit:0:12} to install."; return 2 }
  pin=$(pin_of $stage/Bluezone.app) || { failed "The new app's signature can't be read."; return 2 }
  if [[ -f $helper ]] || registered; then first=false; fi
  local said why=
  if ! said=$($new/bluezone-guard 2>&1); then
    why="Bluezone doesn't run on this Mac. $said"
  elif ! said=$($new/bluezoned probe --install 2>&1); then
    why="Bluezone can't control this Mac's fans. ${${(f)said}[-1]#Unsupported: }"
  elif ! said=$(rooted $helper && rooted $clone/scripts && rooted $daemons/$controller.plist); then
    why=${said#✗ }
  fi
  if [[ -n $why ]]; then
    $first && { failed "$why"; return 2 }
    failed "$why Nothing was changed."
    return 1
  fi

  rm -rf "${app:?}.new" "${previous:?}"
  mkdir -p $app:h $helper:h $previous
  if ! ${adopting:-false}; then
    ditto $stage/Bluezone.app $app.new \
      || { rm -rf "${app:?}.new"; failed "Couldn't copy the new app to $app:h."; return 2 }
    quit_app
  fi
  if registered && ! retire_app; then
    rm -rf "${app:?}.new" "${previous:?}"
    failed "Couldn't remove the background items of the Bluezone installed before. Nothing was changed. Restart this" \
      "Mac and try again."
    reopen_app
    return 1
  fi
  if ! stop_controller; then
    rm -rf "${app:?}.new" "${previous:?}"
    failed "macOS didn't stop the installed version. Nothing was changed. Restart this Mac and try again."
    reopen_app
    return 1
  fi
  if swap $commit $pin $channel && start_job $controller && started; then
    rm -rf "${previous:?}" "${stage:?}" "${signers:?}.kept"
    restart_guard
    restart_updater
    reopen_app
    return 0
  fi
  $first && failed "Bluezone didn't start." || failed "The new version didn't start."
  restore
}

# Keeps the installed version in $previous, and puts the one staged into place: the source or the release's scripts
# (<commit>), its controller and guard, the jobs, the app ($app.new), its code requirement (<pin>), version and
# <channel>. Root's programs are copied from the stage, which only root can write, never from /Applications.
swap() {
  local new=$stage/Bluezone.app name
  if [[ -f $guard_helper ]]; then cp $guard_helper $previous/bluezone-guard || return 1; fi
  for name in client.requirement client.version client.channel; do
    if [[ -f $support/$name ]]; then cp $support/$name $previous/$name || return 1; fi
  done
  if [[ $3 == release ]]; then
    rm -rf "${clone:?}.new"
    for name in scripts Support; do ditto $new/Contents/Resources/$name $clone.new/$name || return 1; done
  fi
  if [[ -f $helper ]]; then                                       # last: $previous can be put back from here on
    cp $helper $previous/bluezoned.new && mv $previous/bluezoned.new $previous/bluezoned || return 1
  fi
  if [[ $3 == release ]]; then
    if [[ -d $clone ]]; then mv $clone $previous/source || return 1; fi
    mv $clone.new $clone || return 1
  else
    if ! git -C $clone rev-parse --verify --quiet HEAD > $previous/commit; then
      rm -f $previous/commit                                      # the clone's first commit, over a release's files
      for name in scripts Support; do
        if [[ -d $clone/$name ]]; then ditto $clone/$name $previous/source/$name || return 1; fi
      done
    fi
    git -C $clone checkout --quiet --force --detach $1 || return 1
  fi
  put $new/Contents/MacOS/bluezoned $helper 755 && put $new/Contents/MacOS/bluezone-guard $guard_helper 755 \
    && put_jobs || return 1
  if ${adopting:-false}; then
    own $app || return 1
  else
    if [[ -d $app ]]; then mv $app $previous/Bluezone.app || return 1; fi
    mv $app.new $app || return 1
  fi
  pin $2 $(version_of $new) $3
}

# Puts back the version in $previous, and starts it. Where there is none (a first install, or one over jobs the test
# releases registered), what was placed is removed, and a downloaded app it replaced is put back, for you to open. Until a
# controller runs, macOS has the fans. Once a version is back, its controller stays loaded even if it doesn't start:
# launchd goes on trying, now and after a restart of the Mac, and each start hands the fans to macOS first. Returns 1
# when the previous version runs again, else 2.
restore() {
  local name handed=0
  stop_controller || true
  rm -rf "${app:?}.new" "${clone:?}.new"
  if [[ ! -f $previous/bluezoned ]]; then
    if ! $released; then                                          # nothing removed without a confirmed release
      stranded ", then uninstall Bluezone"
      return 2
    fi
    stop_job $updater || true
    stop_job $guard_job || true                                   # after the release: no controller holds a fan
    rm -rf "${clone:?}"
    rm -f $helper $guard_helper $requirement $pinned_version $pinned_channel $newsyslog
    for name in $controller $updater $guard_job; do rm -f "${daemons:?}/${name:?}.plist"; done
    if ! ${adopting:-false}; then
      rm -rf "${app:?}"
      if [[ -d $previous/Bluezone.app ]]; then
        mv $previous/Bluezone.app $app
        note "The downloaded Bluezone is back. Open it to turn it on again."
      fi
    fi
    for name in client.requirement client.version client.channel; do
      if [[ -f $previous/$name ]]; then mv $previous/$name $support/$name; fi
    done
    rm -rf "${previous:?}"
    return 2
  fi
  if [[ -d $previous/Bluezone.app ]]; then rm -rf "${app:?}" && mv $previous/Bluezone.app $app; fi
  rm -f $requirement $pinned_version $pinned_channel              # one from before they were recorded has none
  for name in client.requirement client.version client.channel; do
    if [[ -f $previous/$name ]]; then cp $previous/$name $support/$name; fi
  done
  if [[ -d $previous/source ]]; then
    rm -rf "${clone:?}" && ditto $previous/source $clone
  elif [[ -f $previous/commit ]]; then
    git -C $clone checkout --quiet --force --detach $(<$previous/commit) || true
  fi
  if [[ -f $previous/bluezone-guard ]]; then put $previous/bluezone-guard $guard_helper 755; fi
  put $previous/bluezoned $helper 755
  put_jobs || failed "Couldn't put back the previous version's jobs."
  if start_job $controller && started; then
    note "The previous version is running again."
    rm -rf "${previous:?}"
    restart_guard
    restart_updater
    reopen_app
    return 1
  fi
  rm -rf "${previous:?}"
  restart_guard
  restart_updater
  release || handed=$?
  failed "The previous version didn't start either. macOS goes on trying to start it."
  (( handed == 0 )) || stranded
  return 2
}

# Puts the previous version back where an update was cut off (the Mac lost power, or the updater was stopped). Else
# sees that the controller's job is loaded, whatever unloaded it.
recover() {
  if [[ -f $previous/bluezoned ]]; then
    record "the last update was cut off: putting the previous version back"
    restore || true
  elif [[ -f $daemons/$controller.plist && -x $helper ]] && ! loaded $controller; then
    start_job $controller && record "started the controller again" || true
  fi
}
