#!/bin/bash
# Puts the build in Applications and opens it. If it's signed another way than the one there (each build is,
# without certificate.sh), macOS wants its two permissions anew, so this also clears the old entries.
set -euo pipefail
cd "$(dirname "$0")"
new="build/MacFrames.app" app="/Applications/MacFrames.app"
codesign --verify --strict "$new"
same=$(codesign -d -r- "$app" 2>/dev/null | sed -n 's/^.*designated => //p' || true)
[ -n "$same" ] && codesign --verify -R="$same" "$new" 2>/dev/null || same=""
pkill -TERM -f "^$app/Contents/MacOS/macframes" || true
for _ in $(seq 30); do pgrep -f "^$app/Contents/MacOS/macframes" >/dev/null || break; sleep 0.1; done
ditto "$new" "$app.new"
if [ -e "$app" ]; then mv "$app" "$app.old"; fi
mv "$app.new" "$app"
if [ -e "$app.old" ]; then rm -r "$app.old"; fi
[ -n "$same" ] || for what in ScreenCapture Accessibility; do tccutil reset $what io.github.j5892.macframes >/dev/null || true; done
open "$app"
echo "Opened. Its window has what is left: both permissions, and pairing."
