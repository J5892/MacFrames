# For the tests on the headset: which headset, and which of the app's two builds there.
# (APP: another place it was built in)
app=${APP:-/home/steamos/.local/share/macframes/macframes}
flatpak=
[ "${1:-}" != --flatpak ] || { flatpak=1; shift; }
headset=${1:-steamos@frame.local}
if [ -n "$flatpak" ]; then
    # It may see the tests' folders, and the one gamescope it's started in. (With more of them, it doesn't start
    # if one ends at that moment.) FLATPAKS: another folder it was installed in.
    app=/home/steamos/.cache/macframes-run
    ssh "$headset" "cat > $app; chmod +x $app" <<END
#!/bin/sh
export FLATPAK_USER_DIR=${FLATPAKS:-/home/steamos/.local/share/flatpak}
exec flatpak run --env=MACFRAMES_NO_LOG=1 --filesystem=/home/steamos/.cache --filesystem="xdg-run/\${GAMESCOPE_WAYLAND_DISPLAY:-gamescope-0}" io.github.j5892.MacFrames "\$@"
END
fi
