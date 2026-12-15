#!/bin/zsh
# What Bluezone changes on the system, as root. install.sh and uninstall.sh run it with sudo, after saying what it
# does.
#
#   system.sh install <bundle> <commit> <source>
#       installs <commit>, taken from <bundle> (a `git bundle` of your clone): it becomes the copy of the source that
#       updates fetch from <source>, is built there, and the app, the controller and the updater are installed and
#       started. Its Support/allowed_signers, the publisher's keys, is pinned: updates are installed only when
#       signed by one of them. A version installed before is kept, and put back if the new controller doesn't start.
#       The settings and sniffler's history stay; a first install leaves the fans with macOS (the preset Off), and one
#       that fails leaves nothing behind.
#       A downloaded install it replaces (`make install` only does with SWITCH=1) removes its jobs once the new build
#       can run, and is put back if the new controller doesn't start; its settings and history stay. It records the
#       install as from source, beside its version.
#   system.sh takeover
#       run from a downloaded app in /Applications, when an install from source is there: stops its controller,
#       which hands the fans to macOS, and removes its programs, jobs and copy of the source, keeping the settings
#       and history, and records the install as a release's. The app then registers its own jobs. A copy older than
#       the version installed is refused.
#   system.sh adopt
#       run from a downloaded app dragged over the installed one: makes it root's and pins it, unless it is older
#       than the version pinned, and restarts the controller from it.
#   system.sh uninstall
#       stops the controller, which hands the fans to macOS, and removes everything Bluezone installed and kept.
set -euo pipefail
source "${0:A:h}/lib.sh"
as_root
umask 022
trap finish EXIT
trap 'exit 130' INT TERM HUP

install() {
  local bundle=$1 commit=$2 source=$3
  [[ -d $support ]] || fresh=true
  downloaded && replacing=true
  stage=$source_stage
  working "Installing Bluezone"
  lock
  mkdir -p $updates $logs
  [[ -d $clone/.git ]] || git init --quiet --initial-branch=$branch $clone
  git -C $clone remote remove origin 2>/dev/null || true
  git -C $clone remote add origin $source
  git -C $clone fetch --quiet --no-tags $bundle HEAD
  [[ $(git -C $clone rev-parse FETCH_HEAD) == $commit ]] || refuse "The bundle doesn't hold $commit."
  commit=$(git -C $clone rev-parse --short=12 $commit)
  git -C $clone show $commit:$shipped_signers > $signers.new 2>/dev/null && holds_keys $signers.new \
    || { rm -f $signers.new; refuse "$shipped_signers holds no signing key, so updates couldn't be checked." }
  if ${replacing:-false} && [[ -f $signers ]]; then cp -p $signers $signers.kept; fi
  chmod 644 $signers.new && chown root:wheel $signers.new && mv $signers.new $signers
  rm -rf $updates/request $updates/status.json $release_stage      # about the version installed before
  record "install $commit, with updates from $source"
  stage_build $commit || exit 1
  local placed=0
  place $commit || placed=$?
  (( placed )) || finished "Bluezone is installed."
  exit $placed
}

# Stops the controller and confirms the fans are macOS's, or exits saying <what> and to restart: what comes next
# removes the jobs that could take them again.
hand_back() {
  stopped=true
  stop_job $controller || true
  if loaded $controller; then                                     # it could take the fans again: keep everything
    failed "$1 Restart this Mac and try again."
    exit 1
  fi
  local handed=0
  release || handed=$?                                            # before anything is removed, with what is there
  case $handed in
    0|2) ;;                                                       # 2: no controller program, so none ran
    *) failed "$1 Restart this Mac and try again. If that fails too, see Uninstall in the README."
       exit 1 ;;
  esac
  stop_job $guard_job || true                                     # only once the fans are macOS's
}

takeover() {
  [[ -d $bundled ]] || refuse "Bluezone in Applications isn't a downloaded copy."
  from_source || { finished "Bluezone isn't installed from source."; exit 0 }
  local version=$(version_of $app)
  if [[ -f $pinned_version ]] && newer "$(<$pinned_version)" "$version"; then
    refuse "This copy is Bluezone $version, older than the installed $(<$pinned_version). Nothing was changed."
  fi
  working "Switching to this copy of Bluezone"
  told=true                                                       # what it refuses with says to restart
  stop_job $updater || true                                       # its own exit hands back the fans
  lock
  hand_back "Nothing was changed."
  rm -rf $helper $guard_helper $daemons/$controller.plist $daemons/$updater.plist $daemons/$guard_job.plist \
    $clone $requirement $pinned_version $signers $source_stage $release_stage $previous \
    $updates/{request,status.json,cache}
  record_channel release
  record "switched to the downloaded app"
  finished "Bluezone now runs from this copy, once you allow it in Login Items."
}

adopt() {
  [[ -d $bundled ]] && ! from_source || refuse "Bluezone in Applications isn't a downloaded install."
  local version=$(version_of $app)
  if [[ -f $pinned_version ]] && newer "$(<$pinned_version)" "$version"; then
    refuse "This copy is Bluezone $version, older than the installed $(<$pinned_version). Nothing was changed."
  fi
  working "Switching to this copy of Bluezone"
  lock
  own $app && codesign --verify --strict $app 2>/dev/null \
    || refuse "This copy of Bluezone is damaged. Download it again."
  pin $app || refuse "This copy's signature can't be read. Download it again."
  stopped=true                                                    # from here, the exit trap hands the fans back
  if launchctl kickstart -k system/$controller && started; then
    record "pinned the app dragged over the installed one, $version"
    finished "Bluezone runs from this copy."
    return 0
  fi
  stop_controller || true                                         # a controller that doesn't run holds no fan
  failed "Bluezone didn't start from this copy, so it is stopped. Download it again."
  $released || stranded
  exit 2
}

uninstall() {
  working "Uninstalling Bluezone"
  told=true                                                       # what it refuses with says to restart
  stop_job $updater || true                                       # its own exit hands back the fans
  lock
  hand_back "Nothing was removed."
  if pgrep -x Bluezone >/dev/null; then pkill -TERM -x Bluezone || true; fi
  remove() {                                                      # <path>…: only what exists
    local paths=(${^@}(N))
    (( $#paths )) || return 0
    rm -rf $paths
  }
  remove $app $app.new
  remove $helper $guard_helper $starts $owners $guard_fault
  remove $daemons/$controller.plist $daemons/$updater.plist $daemons/$guard_job.plist
  remove $support $logs $newsyslog
}

case ${1-} in
  install) (( $# == 4 )) || { print -u2 "usage: system.sh install <bundle> <commit> <source>"; exit 64 }; install $2 $3 $4 ;;
  takeover|adopt|uninstall) (( $# == 1 )) || { print -u2 "usage: system.sh $1"; exit 64 }; $1 ;;
  *) print -u2 "usage: system.sh install <bundle> <commit> <source> | takeover | adopt | uninstall"; exit 64 ;;
esac
