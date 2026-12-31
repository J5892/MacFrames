# tests/vr.sh: whether the installed Flatpak may talk to SteamVR ("room: connected to SteamVR"), out of sight.
set -euo pipefail
cd "$(dirname "$0")/.."; set -- --flatpak "$@"; . tests/which.sh
work=$(mktemp -d); there=.cache/macframes-vr
trap 'kill $(jobs -p) 2>/dev/null; ssh "$headset" "rm -rf $there"; rm -rf "$work"' EXIT
node tests/relay-mac.js "$work" > "$work/log" 2>&1 & until grep -q ready "$work/log"; do sleep .2; done
ssh "$headset" "mkdir -p $there; cd $there; ffmpeg -v error -y -f lavfi -i testsrc2=s=1280x720:r=60:d=8 -vf format=yuv420p -c:v libx265 -x265-params aud=1:bframes=0:keyint=600:log-level=error:repeat-headers=1 -f hevc 1280x720.hevc"
scp -q "$work"/client/* "$headset:$there/"; scp -q "$headset:$there/1280x720.hevc" "$work/"
POINTER=1 PORT=24533 node tests/replay.js "$work" 1280x720 > "$work/said" 2>&1 &
ssh -N -o ExitOnForwardFailure=yes -R 127.0.0.1:24533:127.0.0.1:24533 "$headset" & sleep 1
ssh "$headset" "cd $there; gamescope --backend headless -W 1920 -H 1080 -w 1920 -h 1080 -- bash -c '$app --host 127.0.0.1 --keys \$PWD --pin \$(cat pin) --config \$PWD/config --port 24533 --window x --seconds 7 --shot \$PWD/a.bmp & sleep 5; DISPLAY=\$DISPLAY xprop -root _NET_CLIENT_LIST 2>/dev/null | head -2; wait' 2>&1 | grep -aE '^(room|stream|macframes)'"
echo "the Mac heard:"; grep -oE "[0-9]+: (place|gaze|attention)[^\"]*" "$work/said" | cut -c1-60 | sort | uniq -c | head -5
