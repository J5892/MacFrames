Mac app windows as separate panels in a Steam Frame. The Mac app is now signed and notarized by Apple, so macOS opens it without a warning. If you're updating, quit MacFrames first, and allow Screen Recording and Accessibility once more after.

New since 0.4.5:
- Hovering a link in Chrome no longer shifts the picture or makes it blink.
- Dialogs, such as the one to choose a file, show over their window.

The headset app is unchanged since 0.4.5.

**On the Mac** (Apple silicon, macOS 15 or later): open `MacFrames.dmg`, drag MacFrames to Applications and open it. Its window walks you through the permissions and pairing.

**In the headset:** open `MacFrames.flatpak`, or run this in Konsole:

```bash
curl -fsSL https://github.com/J5892/MacFrames/releases/latest/download/headset.sh | sh
```

Then click **Pair…** in the Mac app's window, open MacFrames from SteamVR's "Launch a program" menu, and type the code it shows into the Mac.
