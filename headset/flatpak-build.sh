#!/bin/bash
# Run by flatpak.sh on the headset, in a folder with the source in source/: makes MacFrames.flatpak there.
# The secret key to sign it with comes in on stdin (nothing: it isn't signed).
# It uses SteamOS's own compiler and libraries. SteamOS's are no newer than the Flatpak runtime's.
set -euo pipefail
id=${ID:-io.github.j5892.MacFrames}   # (another one, and another place for updates, only for tests/update-headset.sh)
version=$1 day=$2
umask 077
export GNUPGHOME=$(mktemp -d "$XDG_RUNTIME_DIR/macframes-key.XXXXXXXX")   # (in memory)
trap 'gpgconf --kill all; rm -rf "$GNUPGHOME"' EXIT
gpg --batch --quiet --import 2>/dev/null || true
key=$(gpg --batch --list-secret-keys --with-colons | awk -F: '/^fpr/{print $10; exit}')
sign=() public=()
if [ -n "$key" ]; then
    # (it must be the one everyone has the public half of)
    gpg --batch --show-keys --with-colons source/flatpak-key.asc | grep -q "^fpr:*$key:"
    sign=(--gpg-sign="$key" --gpg-homedir="$GNUPGHOME") public=(--gpg-keys=source/flatpak-key.gpg)
    gpg --batch --yes --dearmor -o source/flatpak-key.gpg source/flatpak-key.asc
fi
umask 022
bash source/build.sh "$version"
share=app/files/share
mkdir -p app/files/bin app/files/lib $share/applications $share/metainfo $share/licenses/$id $share/icons/hicolor/256x256/apps
install -m 755 -s source/macframes app/files/bin/macframes-app
install -m 755 source/flatpak-run.sh app/files/bin/macframes
# (the one library SteamOS has and the Flatpak runtime doesn't)
cp -L /usr/lib/libjansson.so.4 app/files/lib/
cp /usr/share/licenses/jansson/LICENSE $share/licenses/$id/LICENSE-jansson
cp source/LICENSE source/LICENSE-frametop source/LICENSE-openvr $share/licenses/$id/
cp source/icon.png $share/icons/hicolor/256x256/apps/$id.png
cat > $share/applications/$id.desktop <<END
[Desktop Entry]
Type=Application
Name=MacFrames
Comment=Windows of your Mac, each in a panel of its own
Exec=macframes
Icon=$id
Terminal=false
Categories=Utility;
END
cat > $share/metainfo/$id.metainfo.xml <<END
<?xml version="1.0" encoding="UTF-8"?>
<component type="desktop-application">
  <id>$id</id>
  <name>MacFrames</name>
  <summary>Mac app windows as separate panels in a Steam Frame</summary>
  <metadata_license>CC0-1.0</metadata_license>
  <project_license>MIT</project_license>
  <developer id="io.github.j5892"><name>J5892</name></developer>
  <description><p>Pick windows of your Mac from a grid of live previews, put each where you like, and click, scroll and type in them. It needs the MacFrames app on the Mac.</p></description>
  <launchable type="desktop-id">$id.desktop</launchable>
  <url type="homepage">https://github.com/J5892/MacFrames</url>
  <content_rating type="oars-1.1"/>
  <releases><release version="$version" date="$day"/></releases>
</component>
END
cat > app/metadata <<END
[Application]
name=$id
runtime=org.freedesktop.Platform/aarch64/26.08
sdk=org.freedesktop.Sdk/aarch64/26.08
END
# The network; SteamVR's windows; the video decoder (/dev/video-dec0: no narrower permission has it);
# gamescope's setting for the panels' edges; this app's pairing; the one Frametop saved, to read. SteamVR's
# library and the memory it shares with apps: where the panels are, and where the eyes look (vr.h).
# OpenGL goes through Vulkan (zink), as in SteamOS itself: the runtime would take its freedreno driver, which
# hangs the graphics chip again and again while a game draws, and with it the whole headset.
flatpak build-finish app --command=macframes --share=network --share=ipc --socket=x11 --device=all \
    --filesystem=xdg-run/gamescope-0 --filesystem='~/.config/macframes:create' --filesystem='~/.local/share/frametop-stream:ro' \
    --device=shm --filesystem=/opt/steamvr:ro --env=VR_OVERRIDE=/opt/steamvr --env=MESA_LOADER_DRIVER_OVERRIDE=zink
flatpak build-export "${sign[@]}" repo app stable
# (where it updates itself from: update.h, and site.sh, which puts repo/ there)
flatpak build-update-repo "${sign[@]}" --title=MacFrames --default-branch=stable repo
tar cf repo.tar repo
flatpak build-bundle repo MacFrames.flatpak $id stable "${public[@]}" --repo-url="${UPDATES:-https://j5892.github.io/MacFrames/repo/}" --runtime-repo=https://flathub.org/repo/flathub.flatpakrepo
ls -l MacFrames.flatpak
