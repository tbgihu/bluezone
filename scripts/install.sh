#!/bin/zsh
# Installs Bluezone from this clone's commit. Run it as yourself: it asks for your password once, for system.sh to
# build Bluezone as root, check with `bluezoned probe` (read-only) that it can drive this Mac's fans, and install it.
# Bluezone keeps its own copy of the source and updates from where this clone came from; this clone isn't needed
# afterwards. macOS keeps the fans until you choose a preset in the window. One kind of install is there at a time: a
# Bluezone installed from a release is replaced only with SWITCH=1, as `make install SWITCH=1`. It asks first, or
# --yes doesn't, when it would install a version older than the one installed.
#
#   SOURCE=<url or folder>  where updates come from instead of this clone's origin, such as a folder of your own to
#                           try commits on before they are published. Its commits must be signed as published ones are.
set -euo pipefail
cd "${0:A:h}/.."
source scripts/lib.sh

yes=false
case ${1-} in
  --yes) yes=true ;;
  '') ;;
  *) print -u2 "usage: install.sh [--yes]"; exit 64 ;;
esac
(( EUID )) || refuse "Run this as yourself, not with sudo."
[[ $(uname -m) == arm64 ]] || refuse "Bluezone needs a Mac with Apple silicon."
(( ${$(sw_vers -productVersion)%%.*} >= 27 )) || refuse "Bluezone needs macOS 27 or later."
xcrun --find swiftc >/dev/null 2>&1 \
  || refuse "Bluezone needs the Xcode Command Line Tools: run \`xcode-select --install\`."
git rev-parse --verify --quiet HEAD >/dev/null || refuse "This folder isn't a git clone of Bluezone."
[[ $(git rev-parse --is-shallow-repository) == false ]] \
  || refuse "This clone is shallow: run \`git fetch --unshallow\`."
[[ -z $(git status --porcelain --untracked-files=no) ]] \
  || refuse "This clone has changes that aren't committed."
holds_keys $shipped_signers || refuse "$shipped_signers holds no signing key, so updates couldn't be checked."

if [[ $(installed_channel) == release && ${SWITCH-} != 1 ]]; then
  refuse "Bluezone is installed from a release on this Mac. To replace it with a build from this clone, keeping" \
    "your settings and history, run: make install SWITCH=1"
fi

# What this would replace that you might not mean to: a newer version.
asks=()
if [[ $(plutil -extract CFBundleIdentifier raw $app/Contents/Info.plist 2>/dev/null) == $identifier ]]; then
  installed=$(version_of $app) version=$(plutil -extract CFBundleShortVersionString raw Support/Info.plist)
  was=$(plutil -extract BluezoneCommit raw $app/Contents/Info.plist 2>/dev/null) || was=
  was=${was%+} here=$(git rev-parse --short=12 HEAD)
  if newer $installed $version; then
    asks+=("This installs Bluezone $version, older than the installed $installed.")
  elif [[ $installed == $version && -n $was && $was != $here ]] && git merge-base --is-ancestor HEAD $was 2>/dev/null
  then
    asks+=("This installs $here, older than the installed $was.")
  fi
fi
if (( $#asks )) && ! $yes; then
  note "$asks"
  [[ -t 0 ]] || refuse "Run make install in a terminal to go on, or scripts/install.sh --yes."
  print -n "Type install to go on: "
  read -r answer
  [[ $answer == install ]] || refuse "Nothing was changed."
fi

# Updates fetch over HTTPS with no credentials, so a GitHub address for SSH becomes its HTTPS one.
source=${SOURCE:-$(git remote get-url origin 2>/dev/null || true)}
[[ -n $source ]] || refuse "This clone has no origin to update from. Set SOURCE=<url or folder>."
if [[ -d $source ]]; then
  source=${source:A}
else
  source=$(print -r -- $source | sed -E 's#^(ssh://)?git@github\.com[:/]#https://github.com/#')
fi

scratch=$(mktemp -d)
trap 'rm -rf $scratch' EXIT
git bundle create --quiet $scratch/source.bundle HEAD
sudo /bin/zsh -f scripts/system.sh install $scratch/source.bundle $(git rev-parse HEAD) $source
open $app
