#!/bin/bash
# package.sh [steamos@ADDRESS]: everything a release has, in build/release/. The headset app is built on
# that headset (see headset/flatpak.sh). With --mac, only the Mac's part is built anew.
set -euo pipefail
cd "$(dirname "$0")"
./build.sh
[ "${1:-}" = --mac ] || headset/flatpak.sh "$@"
rm -rf build/release; mkdir -p build/release
./dmg.sh
cp build/MacFrames.dmg build/release/
cp build/MacFrames.flatpak build/release/
# (the script takes only this very Flatpak)
version=$(plutil -extract CFBundleShortVersionString raw Info.plist) sum=$(shasum -a 256 build/MacFrames.flatpak | cut -d' ' -f1)
sed "s/^version= sum=.*/version=$version sum=$sum/" headset/get.sh > build/release/headset.sh
grep -q "^version=$version sum=$sum$" build/release/headset.sh
(cd build/release && shasum -a 256 * > SHA256SUMS && cat SHA256SUMS)
