#!/bin/bash
# tests/update-headset.sh [steamos@ADDRESS]: the headset app updates itself from version 0.0.1 to 0.0.2, with a
# click on the grid's button. It's another app than the installed one, from a site on the headset itself, and
# drawn out of sight; only the reopened 0.0.2 shows for a second. Needs the key for signing (headset/flatpak-key.sh).
set -euo pipefail
cd "$(dirname "$0")/.."
headset=${1:-steamos@frame.local} id=io.github.j5892.MacFramesTest there=.cache/macframes-update out=build/headset; mkdir -p "$out"
work=$(mktemp -d)
trap 'kill $(jobs -p) 2>/dev/null; ssh "$headset" "flatpak kill $id 2>/dev/null; flatpak uninstall --user -y --noninteractive --delete-data $id >/dev/null 2>&1; flatpak permission-remove flatpak updates $id 2>/dev/null; rm -rf $there" || true; rm -rf "$work"' EXIT
for v in 0.0.1 0.0.2; do ID=$id UPDATES=http://127.0.0.1:24571/repo/ VERSION=$v OUT="$work/$v" headset/flatpak.sh "$headset" > "$work/log-$v" 2>&1 & done; wait
mkdir -p "$work/client"
for k in "$work/host.key $work/host.pem" "$work/client/key.pem $work/client/client.pem"; do set -- $k; /usr/bin/openssl req -x509 -newkey rsa:2048 -nodes -days 30 -subj /CN=test -keyout "$1" -out "$2" 2>/dev/null; done
node -e "require('fs').writeFileSync('$work/client/pin', require('./tests/client').pinOf(require('fs').readFileSync('$work/host.pem','utf8')))"
NEWEST=0.0.2 node tests/grid.js "$work" > "$work/grid" 2>&1 & until grep -q ready "$work/grid"; do sleep .2; done
ssh -N -o ExitOnForwardFailure=yes -R 127.0.0.1:24541:127.0.0.1:24541 "$headset" &
ssh "$headset" "mkdir -p $there"; scp -q "$work/0.0.1/MacFrames.flatpak" "$work/0.0.2/repo.tar" tests/press.py "$work"/client/* "$headset:$there/"
ssh "$headset" "ID=$id X=${X:-0} bash -s" <<'END' > "$out/update.log" 2>&1
cd ~/.cache/macframes-update; tar xf repo.tar; export FLATPAK_USER_DIR=$HOME/.local/share/flatpak
python3 -I -m http.server 24571 --bind 127.0.0.1 --directory . >/dev/null 2>&1 & web=$!
flatpak install --user -y --noninteractive ./MacFrames.flatpak; flatpak permission-set flatpak updates $ID yes
flatpak remotes --user -d | grep -i macframestest
says() { flatpak run --user --command=sh $ID -c 'cat /app/share/metainfo/*.xml' 2>/dev/null | grep -o 'release version="[^"]*"'; }
echo "before: $(says)"
run="flatpak run --user --env=MACFRAMES_NO_LOG=1 --filesystem=$PWD --filesystem=xdg-run/gamescope-1 --filesystem=xdg-run/gamescope-2 --filesystem=xdg-run/gamescope-3 $ID --host 127.0.0.1 --keys $PWD --pin $(cat pin) --config $PWD/config --port 24541"
mkdir -p config
gamescope --backend headless -W 1920 -H 1080 -w 1920 -h 1080 -- bash -c "$run --seconds 3 --shot $PWD/button.bmp" >/dev/null 2>&1
gamescope --backend headless -W 1920 -H 1080 -w 1920 -h 1080 -- bash -c "$run & sleep 3; python3 -I press.py click $((X ? X : 350)) 50; wait" 2>&1 | grep -E '^(grid|update|macframes)' &
for _ in $(seq 40); do sleep .5; [ "$(says)" = 'release version="0.0.2"' ] && break; done
sleep 3; echo "after: $(says)"; echo "running: $(flatpak ps --columns=application,commit | grep -c MacFramesTest)"; flatpak kill $ID; wait %2 2>/dev/null; kill $web
ffmpeg -v error -y -i button.bmp button.png
END
scp -q "$headset:$there/button.png" "$out/update.png"
cat "$out/update.log"
