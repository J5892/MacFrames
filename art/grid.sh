#!/bin/bash
# art/grid.sh [steamos@ADDRESS]: the README's picture of the grid, docs/grid.png. The headset app draws it out
# of sight on the headset, with made-up windows and keys. Needs ./build.sh and the Flatpak installed there.
set -euo pipefail
cd "$(dirname "$0")/.."
set -- --flatpak "$@"; . tests/which.sh
work=$(mktemp -d); there=.cache/macframes-picture
trap 'kill $(jobs -p) 2>/dev/null; ssh "$headset" "rm -rf $there"; rm -rf "$work"' EXIT
node tests/relay-mac.js "$work" > "$work/log" 2>&1 &
until grep -q ready "$work/log"; do sleep .2; done
art/draw.sh mocks "$work"
node tests/grid.js "$work" demo > "$work/grid" 2>&1 &
until grep -q ready "$work/grid"; do sleep .2; done
ssh "$headset" "mkdir -p $there/config"; scp -q "$work"/client/* "$headset:$there/"
ssh -N -o ExitOnForwardFailure=yes -R 127.0.0.1:24541:127.0.0.1:24541 "$headset" &
sleep 1
ssh "$headset" "cd $there; gamescope --backend headless -W 1920 -H 1080 -w 1920 -h 1080 -- $app --host 127.0.0.1 --keys \$PWD --pin \$(cat pin) --config \$PWD/config --port 24541 --seconds 4 --shot \$PWD/grid.bmp > log 2>&1; ffmpeg -v error -y -i grid.bmp -vf crop=1360:790:0:0 grid.png"
scp -q "$headset:$there/grid.png" docs/grid.png
