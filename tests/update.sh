#!/bin/bash
# tests/update.sh: the Mac app replaces itself with a newer version, and with nothing else. Both are copies
# of this build with made-up versions, in a folder of their own; nothing is opened. Needs ./build.sh first,
# and a certificate (an app that's signed for this build only never takes another).
set -euo pipefail
cd "$(dirname "$0")/.."
work=$(mktemp -d); trap 'kill $(jobs -p) 2>/dev/null; rm -rf "$work"' EXIT
who=$(codesign -dvv build/MacFrames.app 2>&1 | sed -n 's/^Authority=//p' | head -1)
[ -n "$who" ] || { echo "Not signed with a certificate, so there's nothing to test."; exit 1; }
make() {   # APP FROM VERSION SIGNER
    mkdir -p "$(dirname "$1")"; ditto "$2" "$1"; plutil -replace CFBundleShortVersionString -string "$3" "$1/Contents/Info.plist"
    codesign --force --options runtime --timestamp=none --sign "$4" "$1" 2>/dev/null
}
image() { hdiutil create -quiet -srcfolder "$1" -volname MacFrames -fs HFS+ -format UDZO "$2"; }
make "$work/new/MacFrames.app" build/MacFrames.app 9.9.9 "$who" & make "$work/odd/MacFrames.app" build/MacFrames.app 9.9.9 - & make "$work/old/MacFrames.app" build/tests/MacFrames.app 0.0.1 "$who" & wait
mkdir "$work/web"; image "$work/new" "$work/web/new.dmg" & image "$work/odd" "$work/web/odd.dmg" & wait
/usr/bin/python3 -I -m http.server 24561 --bind 127.0.0.1 --directory "$work/web" >/dev/null 2>&1 &
feed() {   # NAME VERSION IMAGE [DIGEST]
    local sum=${4:-$(shasum -a 256 "$work/web/$3" | cut -d' ' -f1)}
    echo "{\"tag_name\":\"v$2\",\"html_url\":\"http://127.0.0.1:24561/\",\"assets\":[{\"name\":\"MacFrames.dmg\",\"digest\":\"sha256:$sum\",\"browser_download_url\":\"http://127.0.0.1:24561/$3\"}]}" > "$work/web/$1"
}
feed good 9.9.9 new.dmg; feed odd 9.9.9 odd.dmg; feed broken 9.9.9 new.dmg 00; feed another 9.9.8 new.dmg; feed older 0.0.0 new.dmg; sleep .5
bad=0
try() {   # NAME VERSION-AFTER WHAT SAYS
    "$work/old/MacFrames.app/Contents/MacOS/macframes" --headless --update "http://127.0.0.1:24561/$1" > "$work/log" 2>&1 || true
    for _ in $(seq 30); do pgrep -f "^$work" >/dev/null || break; sleep .1; done; pgrep -f -- "--take-over $work" >/dev/null && sleep 2
    local now; now=$(plutil -extract CFBundleShortVersionString raw "$work/old/MacFrames.app/Contents/Info.plist")
    if [ "$now" = "$2" ] && codesign --verify --strict "$work/old/MacFrames.app" && grep -q "$4" "$work/log"; then echo "ok    $3"; else echo "FAIL  $3: it's $now"; cat "$work/log"; bad=1; fi
}
try odd 0.0.1 "one signed by someone else isn't taken" "isn't signed like this one"
try broken 0.0.1 "nor a download that isn't the file it should be" "isn't the file it should be"
try another 0.0.1 "nor another version than was said" "another version"
try older 0.0.1 "nor an older one" "not updated"
try good 9.9.9 "a newer one takes its place" "makes way for 9.9.9"
[ "$(ls -A "$work/old")" = MacFrames.app ] && [ -z "$(hdiutil info | grep -F "$work" || true)" ] && echo "ok    and nothing is left behind" || { echo "FAIL  something is left behind"; ls -A "$work/old"; bad=1; }
exit $bad
