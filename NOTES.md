Mac app windows as separate panels in a Steam Frame.

New, both off until you switch them on at the top of the grid. Update both the Mac app and the headset app.

- **3D pointer:** move your Mac's mouse past a window's edge and into the panel next to it, even if that window is on another display or desktop.
- **Follow my eyes:** look at another panel, move the mouse, and the pointer is there. Where you look goes to your Mac only and isn't kept.
- The pointer only shows in the panel it's in, not in the windows behind it too.
- The Flatpak is signed now.

**Known problem:** with a game running on the headset, its graphics chip can hang again and again, which freezes everything and can end in a restart. Close MacFrames' panels and its grid before you play. This is being looked into.

**On the Mac** (Apple silicon, macOS 15 or later): open `MacFrames.dmg`, drag MacFrames to Applications and open it. Its window walks you through the permissions and pairing.

**In the headset:** open `MacFrames.flatpak`, or run this in Konsole:

```bash
curl -fsSL https://github.com/J5892/MacFrames/releases/latest/download/headset.sh | sh
```

Then click **Pair…** in the Mac app's window, open MacFrames from SteamVR's "Launch a program" menu, and type the code it shows into the Mac.
