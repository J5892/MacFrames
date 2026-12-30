# For the tests on the headset: which headset, and which of the app's two builds there.
app=/home/steamos/.local/share/macframes/macframes
if [ "${1:-}" = --flatpak ]; then
    shift
    # (it may see the tests' folders, and the gamescopes they draw to nothing with, which come after the headset's own)
    app="env FLATPAK_USER_DIR=/home/steamos/.local/share/flatpak flatpak run --env=MACFRAMES_NO_LOG=1 --filesystem=/home/steamos/.cache"
    for n in 1 2 3 4 5 6 7 8; do app+=" --filesystem=xdg-run/gamescope-$n"; done
    app+=" io.github.j5892.MacFrames"
fi
headset=${1:-steamos@frame.local}
