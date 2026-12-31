#!/bin/bash
# tests/pairing.sh [--flatpak] [steamos@ADDRESS]: pairing between the headset app, out of sight on the headset, and this
# build, over the real network with made-up keys: finding the Mac, a wrong code, the right one, the Mac at
# another address, and a headset that was paired by way of Frametop. Needs ./build.sh and headset/install.sh --files,
# or with --flatpak, the Flatpak installed there.
set -euo pipefail
cd "$(dirname "$0")/.."
. tests/which.sh
work=$(mktemp -d); there=.cache/macframes-pairing; out=build/pairing; rm -rf "$out"; mkdir -p "$out" "$work/instance-0" "$work/ft/hosts" "$work/ft/one"
# (two commands: a shell whose own words have the folder's name would stop itself)
gone() { ssh "$headset" "pkill -f '[m]acframes-pairing' || true"; ssh "$headset" "rm -rf $there"; }
gone
trap 'kill $(jobs -p) 2>/dev/null; gone; rm -rf "$work"' EXIT
mac=$(ssh "$headset" 'echo $SSH_CLIENT' | cut -d' ' -f1)
for n in host client; do openssl req -x509 -newkey rsa:2048 -nodes -days 30 -subj "/CN=$n" -keyout "$work/$n.key" -out "$work/$n.pem" 2>/dev/null; done
printf 'cert = %s\npkey = %s\nfile_state = %s\n' "$work/host.pem" "$work/host.key" "$work/state.json" > "$work/instance-0/sunshine.conf"
node -e 'const fs=require("fs"),[,d]=process.argv,{pinOf}=require("./tests/client");fs.writeFileSync(d+"/state.json",JSON.stringify({root:{named_devices:[{name:"a",uuid:"1",enabled:true,cert:fs.readFileSync(d+"/client.pem","utf8")}]}}));fs.writeFileSync(d+"/ft/hosts/127.0.0.1.pin",pinOf(fs.readFileSync(d+"/host.pem")))' "$work"
cp "$work/client.pem" "$work/ft/one/client.pem"; cp "$work/client.key" "$work/ft/one/key.pem"
mkfifo "$work/say"; exec 3<>"$work/say"
# (only the test picture is offered, so it can listen on the network)
"build/tests/MacFrames.app/Contents/MacOS/macframes" --headless --only-pattern --listen "$mac" --port 24561 --own-port 24562 --own "$work/own" --sunshine "$work" <&3 > "$work/log" 2>&1 &
until grep -q "for Frametop" "$work/log"; do sleep .1; done
ssh "$headset" "mkdir -p $there/home/.local/share"; scp -qr "$work/ft" "$headset:$there/home/.local/share/frametop-stream"
ssh -N -o ExitOnForwardFailure=yes -R 127.0.0.1:14501:"$mac":24561 -R 127.0.0.1:24562:"$mac":24562 "$headset" &
bad=0; ok() { if "${@:2}"; then echo "ok    $1"; else echo "FAIL  $1"; bad=1; fi; }
on() { ssh "$headset" "cd $there; export APP='$app' HOME=\$PWD/home; mkdir -p home2; $1"; }
grid='timeout 40 gamescope --backend headless -W 1920 -H 1080 -w 1920 -h 1080 -- $APP'
echo pair >&3
on "HOME=\$PWD/home2 $grid --config \$PWD/new --port 24562 --seconds 14 --shot \$PWD/code.bmp > new.txt 2>&1 & HOME=\$PWD/home $grid --seconds 7 --shot \$PWD/moved.bmp > moved.txt 2>&1; wait" &
run=$!
code() { on 'grep -a "^code" new.txt | tail -1' 2>/dev/null | tr -dc 0-9; }
first=""; for _ in $(seq 20); do first=$(code); [ -n "$first" ] && break; sleep .3; done
printf 'code %06d\n' $(( (10#$first + 1) % 1000000 )) >&3
second=$first; for _ in $(seq 20); do second=$(code); [ "$second" != "$first" ] && break; sleep .3; done
ok "a wrong code doesn't pair, and another is shown" [ -n "$first" -a "$second" != "$first" ]
echo "code $second" >&3; wait $run || true
ok "it finds the Mac and pairs with the right code" grep -q "paired: frame\|paired: ..*" <(grep -v nobody "$work/log")
# Three wrong codes in a row, then none until someone clicks.
echo pair >&3; scp -q tests/press.py "$headset:$there/"
on "HOME=\$PWD/home2 timeout 60 gamescope --backend headless -W 1920 -H 1080 -w 1920 -h 1080 -- bash -c '\$APP --config \$PWD/third --port 24562 --seconds 50 --shot \$PWD/third.bmp & while ! [ -e click ]; do sleep .2; done; python3 -I press.py click 680 500 && echo clicked; wait' > third.txt 2>&1" &
run=$!
codes() { on 'grep -a "^code" third.txt | wc -l' 2>/dev/null | tr -dc 0-9; }
for n in 1 2 3; do
    for _ in $(seq 25); do [ "$(codes)" = $n ] && break; sleep .3; done; sleep .5
    last=$(on 'grep -a "^code" third.txt | tail -1' | tr -dc 0-9); printf 'code %06d\n' $(( (10#$last + 7) % 1000000 )) >&3
done
sleep 7; stopped=$(codes); on 'touch click'; for _ in $(seq 20); do [ "$(codes)" = 4 ] && break; sleep .3; done
ok "three wrong codes stop it, until a click" [ "$stopped" = 3 -a "$(codes)" = 4 ]
on 'grep -ahE "^(grid|code|macframes|clicked)" third.txt' > "$out/third.log" || true
on 'pkill -f "[c]onfig $PWD/third" || true'; wait $run || true
list='$APP --list --config $PWD/new'
ok "the list comes with the new key" grep -q '"Test picture"' <(on "$list")
on "sed -i 's/^host=.*/host=127.0.0.9/' new/mac.conf; $list; grep host= new/mac.conf" > "$work/where" || true
ok "the Mac is found at another address" grep -q '"Test picture"' "$work/where"
ok "and that one is kept" grep -q "host=$mac" "$work/where"
on 'cat moved.txt; ls -l home/.config/macframes' > "$work/files" || true
ok "a headset paired by way of Frametop gets its own pairing" grep -q "pairing of its own" "$work/files"
ok "which works without Frametop's files" grep -q '"Test picture"' <(on 'mv home/.local/share/frametop-stream away; $APP --list')
ok "only the user can read the keys" [ "$(grep -c '^-rw------- .*\(key\|client\).pem' "$work/files")" = 2 ]
ok "gamescope takes the clear edges" [ -z "$(on 'grep -ah "didn.t take" new.txt moved.txt || true')" ]
on 'for f in code moved; do ffmpeg -v error -y -i $f.bmp $f.png; done'; scp -q "$headset:$there/*.png" "$out/"
[ $bad = 0 ] || { cat "$work/log"; on 'grep -ahE "^(grid|macframes|code|gamescope did)" new.txt moved.txt' || true; }
exit $bad
