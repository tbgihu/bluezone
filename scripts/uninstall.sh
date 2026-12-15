#!/bin/zsh
# Removes Bluezone from this Mac: the controller first, which hands the fans to macOS, then the app, the updater,
# the settings, sniffler's history, the copy of the source updates are built from, and the logs; then any other copy
# of the app in /Applications or ~/Applications, and this clone, to the Trash. Lists all of it and asks you to type `uninstall` first; --yes doesn't ask (for scripts). The removal
# runs as root (system.sh), so sudo asks for your password. A clone holding work that isn't on GitHub is kept, and
# it says why. Without a clone, Bluezone's own copy of this script does the same; a downloaded Bluezone keeps it in
# the app:
#
#   zsh "/Library/Application Support/Bluezone/source/scripts/uninstall.sh"
#   zsh /Applications/Bluezone.app/Contents/Resources/scripts/uninstall.sh
set -euo pipefail
source "${0:A:h}/lib.sh"

yes=false remove_clone=
while (( $# )); do
  case $1 in
    --yes) yes=true ;;
    --remove-clone) remove_clone=${2-}; shift ;;                   # the last step, run from a copy (see below)
    *) print -u2 "usage: uninstall.sh [--yes]"; exit 64 ;;
  esac
  shift
done
(( EUID )) || refuse "Run this as yourself, not with sudo."

# Whether <dir> is a clone of Bluezone at its top, and not a home folder, the root, a link or Bluezone's own copy.
is_our_clone() {
  local dir=$1
  [[ -d $dir && ! -L $dir && $dir != $HOME && $dir != / && $dir != $clone ]] || return 1
  [[ $(git -C $dir rev-parse --show-toplevel 2>/dev/null) == $dir ]] || return 1
  [[ -f $dir/scripts/uninstall.sh
     && $(plutil -extract CFBundleIdentifier raw $dir/Support/Info.plist 2>/dev/null) == $identifier ]]
}

# Prints why removing clone <dir> would lose work of yours, one reason a line, and succeeds when there is any:
# changes not committed, commits not pushed, branches never pushed, stashes, or worktrees of its own.
clone_unsafe() {
  local dir=$1 reasons=() name upstream track key tree changes
  # A clone whose state can't be read counts as holding work. (Not `path`: zsh ties it to PATH.)
  changes=$(git -C $dir status --porcelain 2>/dev/null) || reasons+=("  - a state git can't read")
  [[ -n $changes ]] && reasons+=("  - changes that aren't committed")
  git -C $dir for-each-ref --format='%(refname:short)|%(upstream)|%(upstream:track)' refs/heads |
    while IFS='|' read -r name upstream track; do
      if [[ -z $upstream ]]; then reasons+=("  - branch $name, never pushed")
      elif [[ $track == *ahead* ]]; then reasons+=("  - commits on $name that aren't pushed")
      fi
    done
  [[ -n $(git -C $dir stash list 2>/dev/null) ]] && reasons+=("  - stashed changes")
  git -C $dir worktree list --porcelain 2>/dev/null | while read -r key tree; do
    [[ $key == worktree && $tree != $dir ]] && reasons+=("  - a worktree at $tree")
  done
  (( $#reasons )) || return 1
  print -l -- $reasons
}

# The last step: this runs from a copy outside the clone, so removing the clone can't pull the script from under it.
if [[ -n $remove_clone ]]; then
  cd /
  is_our_clone $remove_clone || refuse "$remove_clone isn't a clone of Bluezone: left as it is."
  trash $remove_clone 2>/dev/null || rm -rf $remove_clone
  finished "Bluezone is uninstalled."
  exit 0
fi

readonly here=${0:A:h:h}
# Other copies of the app, found by its bundle identifier at the top of /Applications and ~/Applications.
copies=()
for other in $app:h/*.app(N) $destdir$HOME/Applications/*.app(N); do
  if [[ $other != $app && $(plutil -extract CFBundleIdentifier raw $other/Contents/Info.plist 2>/dev/null) == $identifier ]]
  then
    copies+=($other)
  fi
done
removes=()
[[ -e $app ]] && removes+=("the app")
[[ -e $helper || -e $daemons/$controller.plist || -d $bundled ]] \
  && removes+=("the controller, the guard and the updater")
[[ -e $records ]] && removes+=("sniffler's history")
[[ -e $support ]] && removes+=("the settings and the copy of the source")
[[ -e $logs || -e $newsyslog ]] && removes+=("the logs")
installed=$(( $#removes ))
for other in $copies; do removes+=("another copy of the app, to the Trash: $other"); done
removing_clone=false unsafe=
if is_our_clone $here; then
  if unsafe=$(clone_unsafe $here); then :; else removing_clone=true; removes+=("this clone, to the Trash: $here"); fi
fi
(( $#removes || $#unsafe )) || { note "Bluezone isn't installed."; exit 0 }

if (( $#removes )); then
  print "This removes:"
  for item in $removes; do note "- $item"; done
fi
if [[ -n $unsafe ]]; then
  print "This clone is kept, as it has work that isn't on GitHub:"
  print -l -- ${(f)unsafe}
fi

if ! $yes; then
  [[ -t 0 ]] || refuse "Run this in a terminal, or pass --yes."
  print -n "Type uninstall to go on: "
  read -r answer
  [[ $answer == uninstall ]] || refuse "Nothing was removed."
fi

# From a copy: the scripts are in a clone this removes, maybe Bluezone's own copy.
copy=$(mktemp -d)
cp ${0:A:h}/{uninstall,system,lib}.sh $copy/
cd /
(( ! installed )) || sudo /bin/zsh -f $copy/system.sh uninstall
for other in $copies; do trash $other 2>/dev/null || note "$other couldn't be moved to the Trash: it is left."; done
$removing_clone && exec /bin/zsh $copy/uninstall.sh --remove-clone $here
finished "Bluezone is uninstalled."
