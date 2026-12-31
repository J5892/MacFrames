#!/bin/bash
# Builds macframes on the headset, with what SteamOS has already.
set -euo pipefail
cd "$(dirname "$0")"
version=${1:-}
g++ -std=c++20 -O2 ${version:+-DVERSION="\"$version\""} -Wall -Wextra -Wno-missing-field-initializers -o macframes.new main.cpp \
    $(pkg-config --cflags --libs sdl3 sdl3-ttf jansson libavcodec libavutil openssl egl glesv2 x11 libdrm libturbojpeg dbus-1) -ldl
mv macframes.new macframes
