#!/bin/bash
# headset/install.sh [--files|--remove] [steamos@ADDRESS]: from the Mac, puts MacFrames on the headset,
# builds it there and adds it to SteamVR's "Launch a program" menu. --files leaves the menu alone.
set -euo pipefail
cd "$(dirname "$0")"
what=all
case "${1:-}" in --files|--remove) what=$1; shift;; esac
headset=${1:-steamos@frame.local}
if [ "$what" = --remove ]; then
    ssh "$headset" 'rm -rf ~/.local/share/macframes ~/.local/share/applications/macframes.desktop ~/.cache/macframes.log* ~/.config/macframes'
    echo "MacFrames is off the headset, and its pairing with it."
    exit
fi
ssh "$headset" 'mkdir -p ~/.local/share/macframes'
scp -q ./*.h main.cpp build.sh open.sh icon.png LICENSE-frametop LICENSE-openvr "$headset:.local/share/macframes/"
ssh "$headset" 'chmod +x ~/.local/share/macframes/*.sh && ~/.local/share/macframes/build.sh'
[ "$what" = --files ] && exit
ssh "$headset" 'mkdir -p ~/.local/share/applications && cat > ~/.local/share/applications/macframes.desktop <<END
[Desktop Entry]
Type=Application
Name=MacFrames
Comment=Windows of your Mac, each in a panel of its own
Exec=$HOME/.local/share/macframes/open.sh
Icon=$HOME/.local/share/macframes/icon.png
Terminal=false
Categories=Utility;
END'
echo "MacFrames is in the headset's Launch a program menu."
