#!/bin/zsh
# What Bluezone changes on the system, as root. install.sh and uninstall.sh run it with sudo, after saying what it
# does, and a downloaded app runs it once you enter an administrator's password.
#
#   system.sh install <bundle> <commit> <source>
#       installs <commit>, taken from <bundle> (a `git bundle` of your clone): it becomes the copy of the source that
#       updates fetch from <source>, is built there, and the app, the controller and the updater are installed and
#       started. Its Support/allowed_signers, the publisher's keys, is pinned: updates are installed only when
#       signed by one of them. A version installed before is kept, and put back if the new controller doesn't start.
#       The settings and sniffler's history stay; a first install leaves the fans with macOS (the preset Off), and one
#       that fails leaves nothing behind.
#       A downloaded install it replaces (`make install` only does with SWITCH=1) is put back if the new controller
#       doesn't start; its settings and history stay. It records the install as from source, beside its version.
#   system.sh adopt <uid>
#       run from a downloaded app in /Applications, for the user <uid>: sets it up, whatever was installed before (a
#       build from source, another release, the jobs the test releases registered, or nothing). It copies the app where
#       only root can write, without the mark of a download (you let macOS open it already), checks its signature
#       there, and installs from that copy the programs, the jobs, the updater's scripts and the publisher's keys, as
#       an install from source has them; then it makes the app root's and pins it. The version installed before is put back if the new controller doesn't start. The settings and
#       history stay. A copy older than the version installed is refused.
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
  downloaded && switching=true
  working "Installing Bluezone"
  lock
  mkdir -p $updates $logs
  [[ -d $clone/.git ]] || git init --quiet --initial-branch=$branch $clone
  git -C $clone remote remove origin 2>/dev/null || true
  git -C $clone remote add origin $source
  git -C $clone fetch --quiet --no-tags $bundle HEAD
  [[ $(git -C $clone rev-parse FETCH_HEAD) == $commit ]] || refuse "The bundle doesn't hold $commit."
  git -C $clone show $commit:$shipped_signers > $updates/signers 2>/dev/null && holds_keys $updates/signers \
    || refuse "$shipped_signers holds no signing key, so updates couldn't be checked."
  trust $updates/signers
  record "install ${commit:0:12}, with updates from $source"
  stage_build $commit || exit 1
  local placed=0
  place $commit source || placed=$?
  if (( ! placed )); then
    switching=false
    finished "Bluezone is installed."
  fi
  exit $placed
}

# Pins the keys in <file>, root's alone, and forgets what the updater said about the version installed before, with
# what the test releases had staged. The keys pinned until now come back if the install doesn't go through (`finish`).
trust() {
  if [[ -f $signers ]]; then cp -p $signers $signers.kept; fi
  put $1 $signers 644
  rm -rf "${updates:?}"/{request,status.json,release,signers}
}

adopt() {
  user=$1
  [[ -d $bundled && ! -L $app ]] || refuse "Bluezone in Applications isn't a downloaded copy."
  local version=$(version_of $app) copy=$stage/Bluezone.app placed=0
  newest $version
  [[ -d $support ]] || fresh=true
  adopting=true
  working "Setting up Bluezone"
  if ! registered; then                                           # what is registered is the app's to remove (`place`)
    paused=true
    stop_job $updater || true                                     # one at work hands back the fans as it ends
  fi
  lock
  mkdir -p $updates $logs
  stage_app && holds_keys $copy/Contents/Resources/$shipped_signers \
    || { rm -rf "${stage:?}"; refuse "This copy of Bluezone is damaged. Download it again." }
  version=$(version_of $copy)
  newest $version
  print $version > $stage/commit
  trust $copy/Contents/Resources/$shipped_signers
  record "set up the app in Applications, $version"
  place $version release || placed=$?
  if (( placed == 0 )); then
    rm -rf "${updates:?}/cache"                                   # of builds from source
    finished "Bluezone is running."
  fi
  exit $placed
}

# Copies the app in Applications into the stage, root's, where root can run its programs: whether the copy is Bluezone,
# with a valid signature.
stage_app() {
  local copy=$stage/Bluezone.app
  rm -rf "${stage:?}"
  mkdir -p $stage
  ditto --noqtn $app $copy && own $copy && codesign --verify --deep --strict $copy 2>/dev/null \
    && [[ $(plutil -extract CFBundleIdentifier raw $copy/Contents/Info.plist 2>/dev/null) == $identifier ]]
}

# Refuses <version> when it is older than the one installed.
newest() {
  if [[ -f $pinned_version ]] && newer "$(<$pinned_version)" "$1"; then
    refuse "This copy is Bluezone $1, older than the installed $(<$pinned_version). Nothing was changed."
  fi
}

uninstall() {
  working "Uninstalling Bluezone"
  told=true                                                       # what it refuses with says to restart
  stop_job $updater || true                                       # its own exit hands back the fans
  lock
  stopped=true
  if registered; then                                             # by the test releases, with no program of root's to
    stage_app || ! loaded $controller \
      || refuse "Nothing was removed: this copy of Bluezone is damaged. Put a new download in its place."
    retire_app || true                                            # confirm the release with but this copy's
  fi
  stop_job $controller || true
  local handed=0
  if loaded $controller; then                                     # it could take the fans again: keep everything
    refuse "Nothing was removed. Restart this Mac and try again."
  fi
  release || handed=$?                                            # before anything is removed, with what is there
  (( handed != 1 )) \
    || refuse "Nothing was removed. Restart this Mac and try again. If that fails too, see Uninstall in the README."
  stop_job $guard_job || true                                     # only once the fans are macOS's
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

case ${1-}/$# in
  install/4) install $2 $3 $4 ;;
  adopt/2) [[ $2 == <-> ]] || { print -u2 "usage: system.sh adopt <uid>"; exit 64 }; adopt $2 ;;
  uninstall/1) uninstall ;;
  *) print -u2 "usage: system.sh install <bundle> <commit> <source> | adopt <uid> | uninstall"; exit 64 ;;
esac
