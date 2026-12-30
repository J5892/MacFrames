#!/bin/bash
# Builds "build/MacFrames.app". Needs Xcode or its Command Line Tools, nothing else.
set -euo pipefail
cd "$(dirname "$0")"
app="build/MacFrames.app"
mkdir -p "$app/Contents/MacOS"
. ./flags.sh
swiftc "${flags[@]}" Sources/*.swift -o "$app/Contents/MacOS/macframes"
swiftc "${flags[@]}" tests/decode.swift -o build/decode &
swiftc "${flags[@]}" tests/target.swift -o build/target &
cp Info.plist "$app/Contents/Info.plist"
# The icon, in the sizes macOS wants.
icons=build/icon.iconset; mkdir -p "$icons" "$app/Contents/Resources"
for size in 16 32 128 256 512; do
  sips -z $size $size art/icon.png --out "$icons/icon_${size}x$size.png" >/dev/null
  sips -z $((size * 2)) $((size * 2)) art/icon.png --out "$icons/icon_${size}x$size@2x.png" >/dev/null
done
iconutil -c icns "$icons" -o "$app/Contents/Resources/icon.icns"
cp LICENSE "$app/Contents/Resources/"
# With an Apple developer account's certificate in the keychain it's signed for everyone, else for this Mac.
identity=$(security find-identity -v -p codesigning | sed -n 's/.*"\(Developer ID Application: .*\)"/\1/p' | head -1)
if [ -n "$identity" ]; then codesign --force --options runtime --timestamp --sign "$identity" "$app"
else codesign --force --options runtime --sign - "$app"; fi
wait
echo "$app"
