#!/bin/bash
# headset/flatpak.sh [steamos@ADDRESS]: from the Mac, builds the headset app as a Flatpak on a headset (a
# Linux computer with everything this needs) and fetches it: build/MacFrames.flatpak. Installs nothing.
set -euo pipefail
cd "$(dirname "$0")"
headset=${1:-steamos@frame.local}
version=$(plutil -extract CFBundleShortVersionString raw ../Info.plist)
there=.cache/macframes-flatpak
ssh "$headset" "rm -rf $there; mkdir -p $there/source"
trap 'ssh "$headset" "rm -rf $there"' EXIT
scp -q ./*.h main.cpp build.sh flatpak-build.sh flatpak-run.sh icon.png LICENSE-frametop ../LICENSE "$headset:$there/source/"
ssh "$headset" "cd $there && bash source/flatpak-build.sh $version $(date +%F)"
mkdir -p ../build
scp -q "$headset:$there/MacFrames.flatpak" ../build/
echo build/MacFrames.flatpak
