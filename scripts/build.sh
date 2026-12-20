#!/bin/zsh
# Builds build/Bluezone.app from this checkout, with the controller (bluezoned) inside it. The same commit and
# toolchain build the same bytes, wherever the checkout is.
#   DEBUG=1     a debug build (unoptimised, with symbols and `DEBUG` defined); not for installing.
#   RELEASE=1   the app as it is downloaded (scripts/release.sh): with the scripts that install and update it, the
#               launchd jobs, the log rotation and the publisher's keys in its resources, as the source has them.
set -euo pipefail
cd "${0:A:h}/.."
source scripts/lib.sh

readonly plist=$built/Contents/Info.plist
readonly minimum=27.0

# Updates compare against the commit, with "+" for local changes. A folder that isn't a git clone (a downloaded
# ZIP) still builds, just without updates.
if git rev-parse --git-dir >/dev/null 2>&1 && git rev-parse HEAD >/dev/null 2>&1; then
  # The build number is the commit count, which a shallow clone gets wrong (1).
  [[ $(git rev-parse --is-shallow-repository) == false ]] \
    || refuse "This clone is shallow: run \`git fetch --unshallow\`."
  readonly commit=$(git rev-parse --short=12 HEAD)$(git diff --quiet HEAD 2>/dev/null || print +)
  readonly version=$(git rev-list --count HEAD)
else
  readonly commit=source version=1
fi

print "  Building Bluezone $(plutil -extract CFBundleShortVersionString raw Support/Info.plist)${DEBUG:+ (debug)}"

flags=(-Osize -wmo)
[[ ${DEBUG-} == 1 ]] && flags=(-Onone -g -D DEBUG)
flags+=(-file-prefix-map "$PWD=.")                                # no path of this checkout in the programs
export ZERO_AR_DATE=1                                             # nor the time of the build
target="$(uname -m)-apple-macos$minimum"

rm -rf build
mkdir -p $built/Contents/{MacOS,Resources}
cp Support/Info.plist $plist
plutil -replace CFBundleVersion -string "$version" $plist
plutil -replace LSMinimumSystemVersion -string "$minimum" $plist
plutil -insert BluezoneCommit -string "$commit" $plist

# The window: Sources/{Core,App}. It draws its own icon.
swiftc Sources/{Core,App}/*.swift -o $built/Contents/MacOS/Bluezone -module-name Bluezone \
  $flags -swift-version 6 -target $target
[[ ${DEBUG-} == 1 ]] || strip -x $built/Contents/MacOS/Bluezone   # local symbols aren't needed at run time
scratch=$(mktemp -d)
trap 'rm -rf $scratch' EXIT
$built/Contents/MacOS/Bluezone --icon $scratch/AppIcon.iconset
iconutil -c icns $scratch/AppIcon.iconset -o $built/Contents/Resources/AppIcon.icns

# The controller: an executable of its own (a top-level-code main.swift) that launchd runs as root from outside the
# bundle. So it carries the version and commit in an Info.plist linked into it (__TEXT,__info_plist), which
# Bundle.main reads and codesign seals.
embedded=$scratch/Info.plist
plutil -create xml1 $embedded
plutil -insert CFBundleIdentifier -string $controller $embedded
for key in CFBundleShortVersionString CFBundleVersion BluezoneCommit; do
  plutil -insert $key -string "$(plutil -extract $key raw $plist)" $embedded
done
swiftc Sources/{Core,Daemon}/*.swift -o $daemon -module-name Bluezoned \
  $flags -swift-version 6 -target $target -Xlinker -sectcreate -Xlinker __TEXT -Xlinker __info_plist -Xlinker $embedded

# The guard: an executable of its own, from the SMC layer and the guard's logic alone, so a controller that can't
# run doesn't take it down too.
swiftc Sources/Core/{SMC,Guard,Paths}.swift Sources/Guard/main.swift -o $guardian -module-name BluezoneGuard \
  $flags -swift-version 6 -target $target
[[ ${DEBUG-} == 1 ]] || strip -x $daemon $guardian                # local symbols aren't needed at run time
rm -rf $built/Contents/MacOS/*.dSYM(N)

# What a downloaded app is set up and updated with, laid out as in the source: system.sh copies it to root's folder.
# And the jobs the test releases registered with macOS from inside the app, under the names they had: macOS lets only an
# app that holds them remove them (`Bluezone --unregister`), and those versions' updaters look for them. This version
# registers none.
if [[ ${RELEASE-} == 1 ]]; then
  resources=$built/Contents/Resources jobs=$built/Contents/Library/LaunchDaemons
  mkdir -p $jobs $resources/{scripts,Support}
  cp scripts/{lib,update,system,uninstall}.sh $resources/scripts/
  cp Support/{$controller,$updater,$guard_job}.plist Support/newsyslog.conf $shipped_signers $resources/Support/
  for label program in $controller bluezoned $updater bluezoned $guard_job bluezone-guard; do
    cp Support/$label.plist $jobs/
    plutil -insert BundleProgram -string Contents/MacOS/$program $jobs/$label.plist
    plutil -replace ProgramArguments -json "[\"$program\"]" $jobs/$label.plist
  done
fi

# Ad-hoc, with the hardened runtime: the controller and the guard are trusted for being root-owned files, not for a
# signature; the app for its cdhash, which install pins as the controller's only client. The nested programs first,
# then the bundle around them (no --deep).
sign() { codesign --force --sign - --options runtime --timestamp=none $1 2>/dev/null || refuse "Signing $1 failed." }
sign $daemon
sign $guardian
sign $built
