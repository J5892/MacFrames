#!/bin/bash
# Puts the build in ~/Applications and opens it. macOS ties Screen Recording and Accessibility to the
# exact build, so this also clears the old build's two entries: allow the new one from its menu.
set -euo pipefail
cd "$(dirname "$0")"
new="build/MacFrames.app" app="$HOME/Applications/MacFrames.app"
codesign --verify --strict "$new"
pkill -TERM -f "^$app/Contents/MacOS/macframes" || true
for _ in $(seq 30); do pgrep -f "^$app/Contents/MacOS/macframes" >/dev/null || break; sleep 0.1; done
mkdir -p "$HOME/Applications"
ditto "$new" "$app.new"
if [ -e "$app" ]; then mv "$app" "$app.old"; fi
mv "$app.new" "$app"
if [ -e "$app.old" ]; then rm -r "$app.old"; fi
tccutil reset ScreenCapture io.github.j5892.macframes >/dev/null || true
tccutil reset Accessibility io.github.j5892.macframes >/dev/null || true
open "$app"
echo "Opened. Now click its menu bar icon (two overlapping windows) and allow both permissions."
