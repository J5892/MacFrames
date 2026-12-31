#!/bin/sh
# Installs MacFrames on a Steam Frame, or updates it. Run it in the headset, in Konsole:
#   curl -fsSL https://github.com/J5892/MacFrames/releases/latest/download/headset.sh | sh
# To take it off again: flatpak uninstall --user --delete-data io.github.j5892.MacFrames
# It's for this user only and needs no password. A file in place of the download: sh headset.sh FILE
set -eu
version= sum=   # (package.sh fills these in: the release this script belongs to, and what its Flatpak must be)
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
        [ -n "$version" ] && [ -n "$sum" ] || { echo "This script isn't from a release. Give it the file: sh get.sh MacFrames.flatpak"; exit 1; }
        curl -fL --progress-bar -o "$file" "https://github.com/J5892/MacFrames/releases/download/v$version/MacFrames.flatpak"
        echo "$sum  $file" | sha256sum -c - >/dev/null 2>&1 || { echo "The download isn't the file it should be, so nothing was installed. Try again."; exit 1; }
    fi
    # (what it runs on comes from Flathub: a few hundred MB, unless another app brought it already)
    flatpak remote-add --user --if-not-exists flathub https://flathub.org/repo/flathub.flatpakrepo
    # (its signature isn't looked at here: Flatpak 1.16.3 crashes on --gpg-file. The sum above is what counts.)
    flatpak install --user --noninteractive --reinstall "$file"
    flatpak info --user "$id" >/dev/null
    if flatpak info --system "$id" >/dev/null 2>&1; then
        echo
        echo "There's a second copy, for every user of this headset. To take that off (it asks for the password): flatpak uninstall --system $id"
    fi
    echo
    echo "MacFrames is installed. Open it from SteamVR's \"Launch a program\" menu."
    echo "On the Mac, click Pair in MacFrames' window and type the code the headset shows."
}
main "$@"
