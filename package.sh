#!/bin/bash
# package.sh [steamos@ADDRESS]: everything a release has, in build/release/. The headset app is built on
# that headset (see headset/flatpak.sh). With --mac, only the Mac's part.
set -euo pipefail
cd "$(dirname "$0")"
./build.sh
[ "${1:-}" = --mac ] || headset/flatpak.sh "$@"
rm -rf build/release; mkdir -p build/release
ditto -c -k --keepParent build/MacFrames.app build/release/MacFrames-mac.zip
cp headset/get.sh build/release/headset.sh
[ ! -f build/MacFrames.flatpak ] || cp build/MacFrames.flatpak build/release/
(cd build/release && shasum -a 256 * > SHA256SUMS && cat SHA256SUMS)
