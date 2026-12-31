Mac app windows as separate panels in a Steam Frame.

New in the headset: point at a window in the grid and choose **Hide app** to leave that app out. The new **Hidden** tab brings it back. Get this by installing the headset app again; the Mac app is unchanged since 0.4.8.

**On the Mac** (Apple silicon, macOS 15 or later): open `MacFrames.dmg`, drag MacFrames to Applications and open it. Its window walks you through the permissions and pairing.

**In the headset:** open `MacFrames.flatpak`, or run this in Konsole:

```bash
curl -fsSL https://github.com/J5892/MacFrames/releases/latest/download/headset.sh | sh
```

Then click **Pair…** in the Mac app's window, open MacFrames from SteamVR's "Launch a program" menu, and type the code it shows into the Mac.
