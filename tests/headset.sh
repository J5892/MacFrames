#!/bin/bash
# tests/headset.sh [--flatpak] [steamos@ADDRESS]: the headset app on the headset, out of sight (gamescope draws to
# nothing), against this build's test picture and made-up videos, with made-up keys. Pictures of what it
# drew end up in build/headset/. Needs ./build.sh and headset/install.sh --files first,
# or with --flatpak, the Flatpak installed there.
set -euo pipefail
cd "$(dirname "$0")/.."
. tests/which.sh
out=build/headset; rm -rf "$out"; mkdir -p "$out"
work=$(mktemp -d); there=.cache/macframes-test
trap 'kill $(jobs -p) 2>/dev/null; ssh "$headset" "rm -rf $there"; rm -rf "$work"' EXIT
node tests/relay-mac.js "$work" > "$work/log" 2>&1 &
until grep -q ready "$work/log"; do sleep .2; done
ssh "$headset" "mkdir -p $there"
scp -q tests/press.py tests/close.py "$work"/client/* "$headset:$there/"
sizes="1728x1078 570x370 1440x2560"
ssh "$headset" "cd $there; for s in $sizes; do ffmpeg -v error -y -f lavfi -i testsrc2=s=\$s:r=60:d=2 -vf drawbox=x=iw-6:y=ih-6:w=6:h=6:color=red:t=fill,scale=out_color_matrix=bt709:out_range=tv,format=yuv420p -c:v libx265 -x265-params aud=1:bframes=0:keyint=600:log-level=error:repeat-headers=1 -f hevc \$s.hevc; done"
scp -q "$headset:$there/*.hevc" "$work/"
node tests/replay.js "$work" $sizes > "$work/replay" 2>&1 &
PORT=24532 node tests/replay.js "$work" 1728x1078 1728x1078 1728x1078 1728x1078 > "$work/beside" 2>&1 &
node tests/grid.js "$work" > "$work/grid" 2>&1 &
ssh -N -o ExitOnForwardFailure=yes -R 127.0.0.1:24521:127.0.0.1:24521 -R 127.0.0.1:24531:127.0.0.1:24531 -R 127.0.0.1:24532:127.0.0.1:24532 -R 127.0.0.1:24541:127.0.0.1:24541 "$headset" &
until grep -q ready "$work/grid"; do sleep .2; done; sleep 1.5
ssh "$headset" "export M='$app'; bash -s" <<'END'
cd ~/.cache/macframes-test
mkdir -p config
export A="--host 127.0.0.1 --keys $PWD --pin $(cat pin) --config $PWD/config"   # (not your own settings)
unseen() { gamescope --backend headless -W 1920 -H 1080 -w 1920 -h 1080 -- "$@"; }
unseen bash -c '$M $A --port 24521 --window "{00000000-4d57-8000-0000-746573747061}" --seconds 11 --shot $PWD/picture.bmp & sleep 3; python3 -I press.py; wait' > picture.txt 2>&1 &
unseen $M $A --port 24521 --seconds 3 --shot $PWD/list.bmp > list.txt 2>&1 &
unseen $M $A --port 24531 --window x --seconds 1.6 --shot $PWD/wide.bmp > wide.txt 2>&1 &
unseen $M $A --port 24531 --window x --seconds 3.8 --shot $PWD/small.bmp > small.txt 2>&1 &
unseen $M $A --port 24531 --window x --seconds 6 --shot $PWD/tall.bmp > tall.txt 2>&1 &
unseen bash -c '$M $A --port 24532 --window x --seconds 6 --shot $PWD/beside.bmp & sleep 3; python3 -I press.py beside; wait' > beside.txt 2>&1 &
# The grid, with a click on its second window and the pointer left there. (That window's process is the grid's, not ours to wait for.)
unseen bash -c '$M $A --port 24541 --seconds 7 --shot $PWD/grid.bmp & sleep 3; python3 -I press.py click 680 250; wait' > grid.txt 2>&1 &
# The button for an app's menus: on for Notes, off for the others. The pointer stays on it.
unseen bash -c '$M $A --port 24541 --seconds 6 --shot $PWD/menus.bmp & sleep 3; python3 -I press.py click 120 178; wait' > menus.txt 2>&1 &
# A window, and a grid that's another start of the app: it knows of the window, and leaves the panels' edges as they are when it closes first.
unseen bash -c '$M $A --port 24531 --window "{00000003-4d57-8000-0000-000000000000}" --seconds 14 --shot $PWD/other.bmp & sleep 2
    $M $A --port 24541 --seconds 8 --shot $PWD/second.bmp; echo "edges: one closed"; wait' > second.txt 2>&1 &
# Three windows, and a grid that's another start of the app: its "Close all" closes them, and only them.
unseen bash -c 'for i in 3 4 5; do $M $A --port 24531 --window "{0000000$i-4d57-8000-0000-000000000000}" --title closing & done; panels=$(jobs -p); sleep 3
    $M $A --port 24541 --seconds 11 --shot $PWD/closing.bmp & grid=$!; sleep 8; python3 -I press.py click 455 50; sleep 1
    for p in $panels; do kill -0 $p 2>/dev/null && echo "still open"; done; kill -0 $grid && echo "the grid stays"; wait $grid; kill $panels 2>/dev/null; echo done' > closing.txt 2>&1 &
# A window that's closed from the Mac's menu: at once, without a word about it.
unseen bash -c 'timeout 8 $M $A --port 24541 --window "{0000000c-4d57-8000-0000-000000000000}"; echo "ended: $?"' > menu.txt 2>&1 &
# A window that's closed while the Mac doesn't answer, and one while it does.
unseen python3 -I close.py $M > close.txt 2>&1 &
wait
# An app is hidden, then the Hidden tab is opened. A later start still leaves the app out, and brings it back from that tab.
unseen bash -c 'H="$A --config $PWD/hiding"; $M $H --port 24541 --seconds 7 --shot $PWD/hidden.bmp & sleep 3; python3 -I press.py click 90 133; python3 -I press.py click 1280 48; wait; cat hiding/hidden
    $M $H --port 24541 --seconds 3 --shot $PWD/without.bmp; $M $H --port 24541 --seconds 7 --shot $PWD/back.bmp & sleep 3; python3 -I press.py click 1280 48; python3 -I press.py click 200 250; python3 -I press.py click 1150 48; wait; echo "left: $(cat hiding/hidden)"' > hiding.txt 2>&1
ffmpeg -v error -y -i second.bmp -vf crop=2:2:250:470 -f rawvideo -pix_fmt rgb24 - | od -An -tu1 | head -1 > mark
grep -a "^edges" second.txt | tr '\n' ';' >> mark
pkill -f "macframes(-app)? --window [{]0000000[0-9a-f]-4d57-8000-0000-000000000000" || true
for f in *.bmp; do ffmpeg -v error -y -i $f ${f%.bmp}.png; done
grep -hE "^(stream|drawing|hardware|macframes)" picture.txt tall.txt || true
END
ssh "$headset" "cat $there/grid.txt" | grep -E '^(grid|macframes|shader)' | sort | uniq -c || true
cp "$work/grid" "$out/grid.log"
scp -q "$headset:$there/*.png" "$out/"
size() { [ "$(sips -g pixelWidth -g pixelHeight "$out/$1.png" | awk '/pixel/{printf "%s ", $2}')" = "$2 " ] && echo "ok    $1 is $2" || { echo "FAIL  $1 isn't $2"; bad=1; }; }
bad=0; size picture "1280 720"; size wide "1728 1078"; size small "570 370"; size tall "1440 2560"; size grid "1360 900"
got=$(sed -n 's/^1: move/move/p; s/^1: button/button/p; s/^1: scroll/scroll/p' "$work/beside")
got=$(uniq <<< "$got" | grep . | tr '\n' ';')
[ "$got" = "move 800.0 500.0;move 900.0 600.0;button 272 1;move 0.0 650.0;button 272 0;" ] && echo "ok    a laser beside the window leaves the pointer alone" || { echo "FAIL  a laser beside the window: $got"; bad=1; }
# The Mac counts the pointer's place from the last size it was told, so a window that changes says each new one.
told=$(for n in 1 2 3 4 5 6 7 8; do sed -n "s/^$n: size //p" "$work/replay" | tr '\n' ';'; echo; done)
all=$(for s in $sizes; do printf '%s;' "${s/x/ }"; done)
grep -qxF "$all" <<< "$told" && echo "ok    the Mac is told of each new size" || { echo "FAIL  the Mac isn't told of each new size:" $told; bad=1; }
grep -q "^grid: menus {00000000-4d57-8000-0000-000000000000} 1$" "$work/grid" && echo "ok    an app's menus can be asked for" || { echo "FAIL  the button for the menus"; bad=1; }
grep -q "^grid: again" "$work/grid" && echo "ok    the grid asks again" || { echo "FAIL  the grid didn't ask again"; bad=1; }
grep -q '"window":"{00000001-' "$work/grid" && echo "ok    a click opens its window" || { echo "FAIL  the click opened nothing"; bad=1; }
ssh "$headset" "cat $there/hiding.txt" > "$out/hiding.log"
[ "$(grep -E "^(grid: (hides|shows)|Calculator|left:)" "$out/hiding.log" | tr '\n' ';')" = "grid: hides Calculator;Calculator;grid: shows Calculator;left: ;" ] && echo "ok    an app can be hidden, and shown again later" || { echo "FAIL  hiding an app"; cat "$out/hiding.log"; bad=1; }
ssh "$headset" "cat $there/closing.txt" > "$out/closing.log"; ssh "$headset" "cat $there/menu.txt" > "$out/menu.log"
[ "$(grep -E "^(grid: closes|closed with|still open|the grid stays|done)" "$out/closing.log" | tr '\n' ';')" = "grid: closes all panels;closed with the others;closed with the others;closed with the others;the grid stays;done;" ] && echo "ok    Close all closes the windows, and not the grid" || { echo "FAIL  Close all"; cat "$out/closing.log"; bad=1; }
[ "$(grep -E "^(closed with|ended:)" "$out/menu.log" | tr '\n' ';')" = "closed with the others;ended: 0;" ] && echo "ok    the Mac's menu closes a window" || { echo "FAIL  the Mac's menu closes no window"; cat "$out/menu.log"; bad=1; }
ssh "$headset" "cat $there/close.txt" > "$out/close.log"; [ "$(grep -c "^ok " "$out/close.log")" = 2 ] && echo "ok    a window closes at once, also when the Mac doesn't answer" || { echo "FAIL  closing a window"; cat "$out/close.log"; bad=1; }
ssh "$headset" "cat $there/mark" > "$out/mark"
read -r r g b _ < "$out/mark" || true; [ "${g:-0}" -gt $((${r:-0} + 40)) ] && echo "ok    a later start knows which windows are open" || { echo "FAIL  a later start doesn't know which windows are open"; bad=1; }
grep -q "^edges: clear;edges: clear;edges: one closed;edges: black again;$" "$out/mark" && echo "ok    the panels' edges are clear until the last one closes" || { echo "FAIL  the panels' edges"; cat "$out/mark"; bad=1; }
# The clicks, wheel and keys of press.py, as they should reach the Mac. (X can lose a wheel's first notch.)
want="button 272 1;button 272 0;button 273 1;button 273 0;button 274 1;button 274 0;button 272 1;button 272 0;scroll 0 1;scroll -1 0;scroll 1 0;"
for k in 30 57 28 103 15 125; do want+="key $k 1;key $k 0;"; done
want+="key 42 1;key 30 1;key 30 0;key 42 0;key 29 1;key 46 1;key 46 0;key 29 0;"
want+="key 35 1;key 35 0;key 42 1;key 44 1;key 44 0;key 42 0;key 42 1;key 53 1;key 53 0;key 42 0;key 2 1;key 2 0;key 2 1;key 2 0;key 30 1;key 30 0;"
got=$(sed -n 's/^headset: \(button\|key\|scroll\)/\1/p; s/^headset: \(button .*\)/\1/p; s/^headset: \(key .*\)/\1/p; s/^headset: \(scroll .*\)/\1/p' "$work/log" | sed 's/\.0000//g; s/-0$/0/; s/ -0 / 0 /' | grep -v "^scroll 0 -1$" | tr '\n' ';')
if [ "$got" = "$want" ]; then echo "ok    input"; else echo "FAIL  input"; echo "got  $got"; echo "want $want"; bad=1; fi
exit $bad
