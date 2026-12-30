#!/bin/bash
# Draws the app's pictures again, after a change in art/draw.swift or Sources/Icon.swift.
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p build
. ./flags.sh
swiftc "${flags[@]}" -parse-as-library Sources/Icon.swift art/draw.swift -o build/draw
build/draw "$@"
