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
readonly bundled=$app/Contents/Library/LaunchDaemons              # a downloaded app's launchd jobs (SMAppService)
readonly helper=$destdir/Library/PrivilegedHelperTools/$controller  # the installed bluezoned, root:wheel 0755
readonly guard_helper=$destdir/Library/PrivilegedHelperTools/$guard_job  # the installed bluezone-guard, the same
readonly daemons=$destdir/Library/LaunchDaemons                   # $controller.plist, $updater.plist, $guard_job.plist
readonly support="$destdir/Library/Application Support/Bluezone"  # root:wheel 0755, written only as root
readonly config=$support/config.json                              # written only by the controller
readonly requirement=$support/client.requirement                  # the app's code requirement (cdhash), from install
readonly pinned_version=$support/client.version                   # the installed app's version, recorded with it
readonly pinned_channel=$support/client.channel                   # where it came from: source or release, the same
readonly signers=$support/allowed_signers                         # the publisher's keys, pinned at install, root:wheel
readonly clone=$support/source                                    # the root-owned clone updates are built from
readonly updates=$support/update                                  # request, status.json, lock and cache/
readonly source_stage=$updates/stage                              # a commit built from source, not installed yet
readonly release_stage=$updates/release                           # a release's app, downloaded, not installed yet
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

# Whether Bluezone was installed from a downloaded disk image: its jobs run from inside the app, and it updates from
# the releases, not from a copy of the source.
downloaded() { [[ -d $bundled && ! -d $clone/.git ]] }

# Where a version waits to be installed: each kind of install has its own stage, so neither ever installs the
# other's. Installing from source over a downloaded install sets it to $source_stage.
if downloaded; then stage=$release_stage; else stage=$source_stage; fi

# Where the installed Bluezone came from: `source` (make install) or `release` (a disk image), as recorded beside its
# version, else told from what is installed. Nothing when Bluezone isn't installed.
installed_channel() {
  local recorded=
  if [[ -f $pinned_channel ]]; then recorded=$(<$pinned_channel); fi
  case $recorded in
    source|release) print $recorded ;;
    *) if downloaded; then print release; elif from_source; then print source; fi ;;
  esac
}

# Records <channel> as where the installed Bluezone came from.
record_channel() {
  print -r -- $1 > $pinned_channel.new && chmod 644 $pinned_channel.new && mv $pinned_channel.new $pinned_channel
}

# Whether anything of an install from source is there: its programs, its jobs or its copy of the source.
from_source() {
  [[ -e $helper || -e $guard_helper || -d $clone/.git || -e $daemons/$controller.plist || -e $daemons/$updater.plist
     || -e $daemons/$guard_job.plist ]]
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
# once a script has stopped the controller, and while none runs, it hands the fans to macOS again; then it lets go of
# the lock, and a first install that placed nothing takes its own files with it. No run leaves a fan in manual mode
# without a controller.
finish() {
  rest
  if ${stopped:-false} && [[ -z $(job_pid $controller) ]]; then
    local handed=0
    release || handed=$?
    (( handed != 1 )) || stranded
  fi
  ${locked:-false} || return 0
  if ${fresh:-false} && [[ ! -e $helper && ! -e $app ]]; then rm -rf $support $logs; fi  # a first install that failed
  if ${replacing:-false} && [[ -d $bundled ]]; then              # the downloaded install stays: its keys too, and
    rm -rf $clone                                                 # no copy of the source makes it look built
    if [[ -f $signers.kept ]]; then mv $signers.kept $signers; fi
  fi
  rm -f $signers.kept $updates/lock
}

# Hands every fan to macOS, with the first program that does it: the installed controller, else the app's, the
# staged one or the previous version's, else a guard (which shares only the SMC layer with them), should one of them
# be broken. `bluezoned release` and `bluezone-guard release` write mode 0 to every fan, whatever they read, and
# succeed only once every fan reads 0. Returns 0 only then; 1 when none could, 2 when there is none.
release() {
  local program tried=false
  for program in $helper $app/Contents/MacOS/bluezoned $stage/Bluezone.app/Contents/MacOS/bluezoned $previous/bluezoned; do
    [[ -x $program ]] || continue
    tried=true
    if "$program" release >/dev/null; then return 0; fi
  done
  local code
  for program in $guard_helper $app/Contents/MacOS/bluezone-guard $previous/bluezone-guard; do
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
# one refuses it as a usage error). No answer is a no. Only Bluezone's own copies, which root wrote: never the clone's
# build, which its owner could change and root would run.
handed_back() {
  local program code
  for program in $guard_helper $stage/Bluezone.app/Contents/MacOS/bluezone-guard $app/Contents/MacOS/bluezone-guard \
      $previous/bluezone-guard; do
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

# Builds <commit> of the clone into $stage/Bluezone.app, in a worktree of its own, with the compiler's module cache
# kept from one update to the next. Replaces what was staged.
stage_build() {
  rm -rf $stage
  mkdir -p $stage
  git -C $clone worktree prune
  git -C $clone worktree add --quiet --detach $stage/src $1 || return 1
  local made=false
  if quietly env -C $stage/src CLANG_MODULE_CACHE_PATH=$updates/cache /bin/zsh -f scripts/build.sh \
     && mv $stage/src/$built $stage/Bluezone.app; then
    print $1 > $stage/commit
    made=true
  fi
  git -C $clone worktree remove --force $stage/src
  $made || { failed "Couldn't build $1."; return 1 }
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

# Loads job <label>, unless it is switched off: then it starts when switched on.
start_job() { disabled $1 || launchctl bootstrap system $daemons/$1.plist }

# Loads the guard again, for its job as placed now. It is never stopped otherwise, but to uninstall or to put back a
# version from before it: whatever an install or an update does, it goes on handing back fans no controller tends.
restart_guard() {
  [[ -f $daemons/$guard_job.plist ]] || return 0
  stop_job $guard_job && start_job $guard_job || failed "Couldn't start the guard."
}

# Puts the installed app's guard and its job in place where they are missing: an updater from before the guard
# installs a version with it in the app alone.
ensure_guard() {
  [[ -f $guard_helper || ! -x $app/Contents/MacOS/bluezone-guard || ! -f $clone/Support/$guard_job.plist ]] && return 0
  put $app/Contents/MacOS/bluezone-guard $guard_helper 755 \
    && put $clone/Support/$guard_job.plist $daemons/$guard_job.plist 644 \
    && restart_guard && record "installed the guard"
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

# The launchd jobs and the log rotation, from the clone as checked out. A plist must name the job it is installed as.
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

# Installs the build staged for <commit> (a version, for a downloaded install) in place of the installed version, and
# starts its controller (and the updater, unless this runs inside it). Nothing changes unless the new controller can
# drive this Mac's fans (`bluezoned probe`) and the new guard runs. The installed version waits in $previous until the
# new controller runs; if it doesn't start, the previous one is put back. Returns 0 when the new version runs, 1 when
# the previous one runs (put back, or never stopped), 2 when neither runs.
place() {
  local commit=$1 pin first=true new=$stage/Bluezone.app/Contents/MacOS
  [[ -x $new/Bluezone && -x $new/bluezoned && -x $new/bluezone-guard ]] \
    || { failed "There's no complete build of $commit to install."; return 2 }
  pin=$(pin_of $stage/Bluezone.app) || { failed "The new app's signature can't be read."; return 2 }
  if [[ -f $helper ]] || downloaded || ${replacing:-false}; then first=false; fi
  local said why=
  if ! said=$($new/bluezone-guard 2>&1); then
    why="Bluezone doesn't run on this Mac. $said"
  elif ! said=$($new/bluezoned probe 2>&1); then
    why="Bluezone can't control this Mac's fans. ${${(f)said}[-1]#Unsupported: }"
  fi
  if [[ -n $why ]]; then
    $first && { failed "$why"; return 2 }
    failed "$why Nothing was changed."
    return 1
  fi

  if downloaded; then place_app $commit; return; fi
  rm -rf $app.new $previous
  mkdir -p $app:h $helper:h $previous
  mv $stage/Bluezone.app $app.new || { rm -rf $app.new; failed "Couldn't copy the new app to $app:h."; return 2 }
  rm -rf $stage
  quit_app
  if ${replacing:-false} && ! retire_app; then
    rm -rf $app.new
    failed "Couldn't remove the downloaded Bluezone's background items. Nothing was changed."
    reopen_app
    return 1
  fi
  if stop_controller && swap $commit $pin && start_job $controller && started; then
    rm -rf $previous
    restart_guard
    if [[ ${XPC_SERVICE_NAME-} != $updater ]]; then           # launchd reads a running updater's plist next time
      stop_job $updater && start_job $updater || failed "Couldn't start the updater."
    fi
    reopen_app
    return 0
  fi
  $first && failed "Bluezone didn't start." || failed "The new version didn't start."
  restore $first $commit
}

# Makes <app> root's, and writable by root alone: launchd runs a downloaded install's controller from inside it.
own() { chown -R root:wheel $1 && chmod -R go-w $1 }

# Pins <app> as the only client the controller answers: its designated requirement, in $requirement, and its
# version, below which no copy dragged over it is pinned. It is a release's, and recorded so.
pin() {
  local pin version
  pin=$(pin_of $1) && version=$(version_of $1) \
    && print -r -- $version > $pinned_version.new && chmod 644 $pinned_version.new \
    && print -r -- $pin > $requirement.new && chmod 644 $requirement.new \
    && mv $pinned_version.new $pinned_version && mv $requirement.new $requirement && record_channel release
}

# A downloaded install that one from source replaces: the app removes its jobs (SMAppService), run as the user who
# installs, and launchd stops them. The controller hands the fans to macOS as it stops; stop_controller confirms it.
retire_app() {
  local uid=${SUDO_UID:-$UID}
  launchctl asuser $uid sudo -u "#$uid" $app/Contents/MacOS/Bluezone --unregister >/dev/null 2>&1 || return 1
  stop_job $updater
}

# A downloaded install's update: the new app replaces the installed one at its place, made root's and pinned, and
# launchd starts its controller again (`kickstart -k`: the old one hands the fans to macOS as it stops, the new one
# as it starts). The guard and the updater run from the app as well, the new ones from their next run. If the new
# controller doesn't start, the previous app is put back and started the same way.
place_app() {
  rm -rf $previous
  mkdir -p $previous
  if [[ -f $requirement ]]; then cp $requirement $previous/client.requirement; fi
  if [[ -f $pinned_version ]]; then cp $pinned_version $previous/client.version; fi
  if [[ -f $pinned_channel ]]; then cp $pinned_channel $previous/client.channel; fi
  quit_app
  stopped=true                                                    # from here, the exit trap hands the fans back
  if mv $app $previous/Bluezone.app && mv $stage/Bluezone.app $app && own $app && pin $app \
     && launchctl kickstart -k system/$controller && started; then
    rm -rf $previous $stage
    reopen_app
    return 0
  fi
  failed "The new version didn't start."
  rm -rf $stage
  if [[ -d $previous/Bluezone.app ]]; then
    mkdir -p $stage
    if [[ -d $app ]]; then mv $app $stage/Bluezone.app && print $1 > $stage/commit; fi
    mv $previous/Bluezone.app $app
    if [[ -f $previous/client.requirement ]]; then mv $previous/client.requirement $requirement; fi
    if [[ -f $previous/client.version ]]; then mv $previous/client.version $pinned_version; fi
    if [[ -f $previous/client.channel ]]; then mv $previous/client.channel $pinned_channel; fi
  fi
  if launchctl kickstart -k system/$controller && started; then
    note "The previous version is running again."
    rm -rf $previous
    reopen_app
    return 1
  fi
  stop_controller || true                                         # a controller that doesn't run holds no fan
  failed "The previous version didn't start either. Bluezone is stopped."
  $released || stranded
  return 2
}

# Moves the installed version to $previous, and the new app ($app.new) and its controller, guard, code requirement,
# version, channel (source), jobs and source (<commit>, <pin>) into place. A downloaded app it replaces waits in $previous with its pin.
swap() {
  if [[ -f $helper ]]; then
    git -C $clone rev-parse HEAD > $previous/commit && mv $helper $previous/bluezoned || return 1
    if [[ -f $guard_helper ]]; then cp $guard_helper $previous/bluezone-guard || return 1; fi
    if [[ -d $app ]]; then mv $app $previous/Bluezone.app || return 1; fi
    if [[ -f $requirement ]]; then mv $requirement $previous/client.requirement || return 1; fi
    if [[ -f $pinned_version ]]; then mv $pinned_version $previous/client.version || return 1; fi
  elif ${replacing:-false}; then
    mv $app $previous/Bluezone.app || return 1
    if [[ -f $requirement ]]; then mv $requirement $previous/client.requirement || return 1; fi
    if [[ -f $pinned_version ]]; then mv $pinned_version $previous/client.version || return 1; fi
  fi
  if [[ -f $pinned_channel ]]; then mv $pinned_channel $previous/client.channel || return 1; fi
  rm -rf $app && mv $app.new $app \
    && git -C $clone checkout --quiet --detach $1 \
    && print -r -- $2 > $requirement.new && chmod 644 $requirement.new && mv $requirement.new $requirement \
    && print -r -- $(version_of $app) > $pinned_version.new && chmod 644 $pinned_version.new \
    && mv $pinned_version.new $pinned_version && record_channel source \
    && put $app/Contents/MacOS/bluezoned $helper 755 \
    && put $app/Contents/MacOS/bluezone-guard $guard_helper 755 \
    && put_jobs
}

# Puts back the version `place` replaced, and starts it. The new version that failed, <commit>, stays staged: an
# update installs a commit by itself once, and again when asked (Install Update) without building it again. After a
# first install (<first> true) there is no version to put back, and what was placed is removed; after one that
# replaced a downloaded install, that app and its pin are put back, for you to open. Either way macOS has the fans
# until a controller runs. Returns 1 when the previous version runs again, else 2.
restore() {
  local new=$app.new name
  stop_controller || true
  if $1 || ${replacing:-false}; then
    stop_job $updater || true
    if ! $released; then                                          # nothing removed without a confirmed release
      stranded ", then run \`make uninstall\`"
      return 2
    fi
    stop_job $guard_job || true                                   # after the release: no controller holds a fan
    rm -rf $app $app.new $helper $guard_helper $requirement $pinned_version $pinned_channel \
      $daemons/$controller.plist $daemons/$updater.plist $daemons/$guard_job.plist
    if [[ -d $previous/Bluezone.app ]]; then
      mv $previous/Bluezone.app $app
      for name in client.requirement client.version client.channel; do
        if [[ -f $previous/$name ]]; then mv $previous/$name $support/$name; fi
      done
      rm -rf $previous
      note "The downloaded Bluezone is back. Open it to turn it on again."
    else
      rm -f $newsyslog
    fi
    return 2
  fi
  if [[ ! -d $new && -d $previous/Bluezone.app ]]; then new=$app; fi    # swap moved it into place
  rm -rf $stage
  if [[ -d $new ]]; then mkdir -p $stage && mv $new $stage/Bluezone.app && print $2 > $stage/commit; fi
  if [[ -f $previous/bluezoned ]]; then
    if [[ -d $previous/Bluezone.app ]]; then rm -rf $app && mv $previous/Bluezone.app $app; fi
    if [[ -f $previous/client.requirement ]]; then mv $previous/client.requirement $requirement; fi
    rm -f $pinned_version                                         # a version from before it was recorded has none
    if [[ -f $previous/client.version ]]; then mv $previous/client.version $pinned_version; fi
    if [[ -f $previous/client.channel ]]; then mv $previous/client.channel $pinned_channel; fi
    mv $previous/bluezoned $helper
    if [[ -f $previous/bluezone-guard ]]; then put $previous/bluezone-guard $guard_helper 755; fi
    git -C $clone checkout --quiet --detach $(<$previous/commit)
  fi
  if put_jobs && start_job $controller && started; then
    note "The previous version is running again."
    rm -rf $previous
    restart_guard
    reopen_app
    return 1
  fi
  stop_controller || true                                         # a controller that doesn't run holds no fan
  failed "The previous version didn't start either. Bluezone is stopped."
  $released || stranded
  return 2
}
