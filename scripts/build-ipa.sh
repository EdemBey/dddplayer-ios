#!/bin/bash
# Builds unsigned IPAs for sideloading (AltStore, SideStore, Sideloadly sign them): build/ipa/*.ipa
# Run scripts/build-libtorrent.sh once before it. The prefix maps keep the folders of this machine out of the binaries.
set -euo pipefail
cd "$(dirname "$0")/.."
rm -rf build/ipa && mkdir -p build/ipa
version=$(sed -n 's/.*MARKETING_VERSION = \(.*\);/\1/p' DDDPlayer.xcodeproj/project.pbxproj | head -1)
build() {
  local platform=$1 sdk
  [ $platform = iOS ] && sdk=iphoneos || sdk=appletvos
  xcodebuild -project DDDPlayer.xcodeproj -scheme DDDPlayer -configuration Release -destination "generic/platform=$platform" \
    -derivedDataPath "build/release-$platform" CODE_SIGNING_ALLOWED=NO \
    OTHER_CFLAGS="\$(inherited) -ffile-prefix-map=$PWD=." OTHER_CPLUSPLUSFLAGS="\$(inherited) -ffile-prefix-map=$PWD=." build > "build/release-$platform.log" 2>&1 \
    || { grep 'error:' "build/release-$platform.log" || tail -40 "build/release-$platform.log"; exit 1; }
  mkdir -p "build/ipa/$platform/Payload"
  cp -R "build/release-$platform/Build/Products/Release-$sdk/DDDPlayer.app" "build/ipa/$platform/Payload/"
  strip -S "build/ipa/$platform/Payload/DDDPlayer.app/DDDPlayer" # the debug map has the folders of this machine too
  (cd "build/ipa/$platform" && zip -qry "../DDDPlayer-$version-$platform.ipa" Payload)
  rm -r "build/ipa/$platform"
}
build iOS & ios=$!
build tvOS & tvos=$!
wait $ios; wait $tvos
python3 scripts/altstore-source.py "build/ipa/DDDPlayer-$version-iOS.ipa" "$version" > build/ipa/apps.json
ls -lh build/ipa
