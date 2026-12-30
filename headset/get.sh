#!/bin/sh
# Installs MacFrames on a Steam Frame, or updates it. Run it in the headset, in Konsole:
#   curl -fsSL https://github.com/J5892/MacFrames/releases/latest/download/headset.sh | sh
# To take it off again: flatpak uninstall --user --delete-data io.github.j5892.MacFrames
# It's for this user only and needs no password. A file in place of the download: sh headset.sh FILE
set -eu
main() {
    id=io.github.j5892.MacFrames
    [ "$(uname -m)" = aarch64 ] || { echo "This is for a Steam Frame: run it there, not on another computer."; exit 1; }
    command -v flatpak >/dev/null || { echo "Flatpak isn't here. SteamOS on a Steam Frame has it."; exit 1; }
    work=$(mktemp -d)
    trap 'rm -rf "$work"' EXIT
    file=${1:-}
    if [ -z "$file" ]; then
        file=$work/MacFrames.flatpak
        echo "Downloading MacFrames..."
        curl -fL --progress-bar -o "$file" https://github.com/J5892/MacFrames/releases/latest/download/MacFrames.flatpak
    fi
    # (what it runs on comes from Flathub: a few hundred MB, unless another app brought it already)
    flatpak remote-add --user --if-not-exists flathub https://flathub.org/repo/flathub.flatpakrepo
    flatpak install --user --noninteractive --reinstall "$file"
    flatpak info --user "$id" >/dev/null
    echo
    echo "MacFrames is installed. Open it from SteamVR's \"Launch a program\" menu."
    echo "On the Mac, choose \"Pair a headset...\" in MacFrames' menu and type the code the headset shows."
}
main "$@"
