#!/bin/zsh
# Builds a release of this clone's commit into build/release: Bluezone-<version>.dmg, which holds the app built as
# it is downloaded (build.sh with RELEASE=1, ad hoc signed, with the hardened runtime) and a link to Applications;
# SHA256SUMS, its checksum; and SHA256SUMS.sig, SHA256SUMS signed with your SSH signing key
# (`git config user.signingkey`, `ssh-keygen -Y sign -n file`), which must verify against the keys the release
# ships (Support/allowed_signers). The same commit and toolchain build the same app; the disk image around it differs
# from one build to the next, and SHA256SUMS names it.
set -euo pipefail
cd "${0:A:h}/.."
source scripts/lib.sh

(( EUID )) || refuse "Run this as yourself, not with sudo."
git rev-parse --verify --quiet HEAD >/dev/null || refuse "This folder isn't a git clone of Bluezone."
[[ -z $(git status --porcelain --untracked-files=no) ]] || refuse "This clone has changes that aren't committed."
holds_keys $shipped_signers || refuse "$shipped_signers holds no signing key, so updates couldn't be checked."
key=$(git config user.signingkey) || refuse "No signing key is configured: set git config user.signingkey."
readonly version=$(plutil -extract CFBundleShortVersionString raw Support/Info.plist)
readonly out=build/release image=Bluezone-$version.dmg

RELEASE=1 zsh -f scripts/build.sh
rm -rf $out
mkdir -p $out/disk
ditto $built $out/disk/Bluezone.app
ln -s /Applications $out/disk/Applications
hdiutil create -quiet -volname Bluezone -srcfolder $out/disk -fs HFS+ -format UDZO -ov $out/$image
rm -rf $out/disk
(cd $out && shasum -a 256 $image > $sums)

scratch=$(mktemp -d)
trap 'rm -rf $scratch' EXIT
if [[ $key == key::* ]]; then                                     # the key itself, its private half in the agent
  print -r -- ${key#key::} > $scratch/key.pub
  key=$scratch/key.pub
fi
ssh-keygen -Y sign -q -n file -f ${~key} $out/$sums
principals=(${(f)"$(ssh-keygen -Y find-principals -s $out/$sums.sig -f $shipped_signers 2>/dev/null)"}) \
  && ssh-keygen -Y verify -q -f $shipped_signers -I $principals[1] -n file -s $out/$sums.sig < $out/$sums >/dev/null \
  || refuse "$sums is signed with a key $shipped_signers doesn't name: installs would refuse this release."
finished "Built $out/$image, $sums and $sums.sig."
