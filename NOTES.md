Mac app windows as separate panels in a Steam Frame.

Updating is now a click. Install this version the old way, on both sides, and it's the last time you have to.

- **On the Mac**, the menu says when there's a new version and installs it. It can also do that by itself while nothing is open in the headset. It asks GitHub once a day, which you can switch off.
- **In the headset**, an **Update** button shows up at the top of the grid. The first time, SteamOS asks if MacFrames may update itself.

**On the Mac** (Apple silicon, macOS 15 or later): open `MacFrames.dmg`, drag MacFrames to Applications and open it. Its window walks you through the permissions and pairing.

**In the headset:** open `MacFrames.flatpak`, or run this in Konsole:

```bash
curl -fsSL https://github.com/J5892/MacFrames/releases/latest/download/headset.sh | sh
```

Then click **Pair…** in the Mac app's window, open MacFrames from SteamVR's "Launch a program" menu, and type the code it shows into the Mac.
