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
scp -q ./*.h main.cpp build.sh flatpak-build.sh flatpak-run.sh flatpak-key.asc icon.png LICENSE-frametop LICENSE-openvr ../LICENSE "$headset:$there/source/"
# Signed with the key from flatpak-key.sh, if this Mac has it. It goes over in the connection itself and is
# only ever in the headset's memory.
secret="$HOME/Library/Application Support/MacFrames Release/flatpak-key.secret.asc"
[ -e "$secret" ] || { echo "No key to sign it with, so it won't be signed (see headset/flatpak-key.sh)."; secret=/dev/null; }
ssh "$headset" "cd $there && bash source/flatpak-build.sh $version $(date +%F)" < "$secret"
mkdir -p ../build
scp -q "$headset:$there/MacFrames.flatpak" ../build/
echo build/MacFrames.flatpak
