#!/bin/bash
# Builds "build/MacFrames.app". Needs Xcode or its Command Line Tools, nothing else.
set -euo pipefail
cd "$(dirname "$0")"
app="build/MacFrames.app"
mkdir -p "$app/Contents/MacOS"
flags=(-O -swift-version 5 -target arm64-apple-macos15.0)
# Command Line Tools updated from an older version keep a second copy of a module map, and then
# nothing that imports AppKit compiles. This hides the old copy from the compiler.
tools=$(xcode-select -p)/usr/include/swift
if [ -f "$tools/module.modulemap" ] && [ -f "$tools/bridging.modulemap" ]; then
  : > build/empty.modulemap
  cat > build/overlay.yaml <<YAML
{"version":0,"case-sensitive":"false","roots":[{"name":"$tools","type":"directory","contents":[
{"name":"module.modulemap","type":"file","external-contents":"$PWD/build/empty.modulemap"}]}]}
YAML
  flags+=(-vfsoverlay build/overlay.yaml -Xcc -ivfsoverlay -Xcc build/overlay.yaml)
fi
swiftc "${flags[@]}" Sources/*.swift -o "$app/Contents/MacOS/macframes"
swiftc "${flags[@]}" tests/decode.swift -o build/decode &
swiftc "${flags[@]}" tests/target.swift -o build/target &
cp Info.plist "$app/Contents/Info.plist"
# The icon, in the sizes macOS wants.
icons=build/icon.iconset; mkdir -p "$icons" "$app/Contents/Resources"
for size in 16 32 128; do
  sips -z $size $size headset/icon.png --out "$icons/icon_${size}x$size.png" >/dev/null
  sips -z $((size * 2)) $((size * 2)) headset/icon.png --out "$icons/icon_${size}x$size@2x.png" >/dev/null
done
iconutil -c icns "$icons" -o "$app/Contents/Resources/icon.icns"
cp LICENSE "$app/Contents/Resources/"
codesign --force --sign - "$app"
wait
echo "$app"
