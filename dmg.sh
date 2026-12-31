#!/bin/bash
# Packs build/MacFrames.app into build/MacFrames.dmg: open it, and drag the app to Applications.
set -euo pipefail
cd "$(dirname "$0")"
. ./flags.sh
swiftc "${flags[@]}" -suppress-warnings -parse-as-library art/layout.swift -o build/layout
clang -Wno-deprecated-declarations -framework CoreServices art/alias.c -o build/alias
rm -rf build/disk build/MacFrames.dmg; mkdir -p build/disk/.background
# (Finder's note of the background has the image's own path in it: a short one, that names no one)
work=$(mktemp -d /tmp/macframes.XXXXXXXX) at=
trap '[ -z "$at" ] || hdiutil detach -quiet "$at" 2>/dev/null || true; rm -f "$work/disk.dmg"; rmdir "$work"/* "$work" 2>/dev/null || true' EXIT
ditto build/MacFrames.app build/disk/MacFrames.app
ln -s /Applications build/disk/Applications
tiffutil -cathidpicheck art/background.png art/background@2x.png -out build/disk/.background/background.tiff 2>/dev/null
hdiutil create -quiet -srcfolder build/disk -volname MacFrames -fs HFS+ -format UDRW "$work/disk.dmg"
at=$work/disk; mkdir "$at"
hdiutil attach -quiet -nobrowse -noautoopen -mountpoint "$at" "$work/disk.dmg"
build/alias "$at/.background/background.tiff" > build/background.alias
build/layout "$at" < build/background.alias
rm -rf "$at/.fseventsd"
hdiutil detach -quiet "$at" || { sleep 2; hdiutil detach -quiet "$at"; }
at=
hdiutil convert -quiet "$work/disk.dmg" -format UDZO -imagekey zlib-level=9 -o build/MacFrames.dmg
rm -rf build/disk
# Signed with a developer account: Apple checks it (once `xcrun notarytool store-credentials macframes`
# has been done on this Mac), and its answer goes into the image. Then macOS opens it without a warning.
identity=$(codesign -dvv build/MacFrames.app 2>&1 | sed -n 's/^Authority=\(Developer ID Application: .*\)/\1/p')
if [ -n "$identity" ]; then
    codesign --timestamp --sign "$identity" build/MacFrames.dmg
    xcrun notarytool submit build/MacFrames.dmg --keychain-profile macframes --wait
    xcrun stapler staple build/MacFrames.dmg
fi
echo build/MacFrames.dmg
