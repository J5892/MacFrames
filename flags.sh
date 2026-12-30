# What build.sh and art/draw.sh give the compiler.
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
