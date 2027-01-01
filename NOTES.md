Mac app windows as separate panels in a Steam Frame.

An app's menus can now be on top of its windows in the headset.

- **Show menu bar.** Point at a window in the grid and choose it: that app's panels get a strip with its menus and the menu bar's icons. It works with the laser and with the Mac's own pointer, which goes up past the top of the window into the strip, and back out of an open menu.
- **Large windows fit.** One that's larger than the headset's screen is made a little smaller, so the laser reaches all of it.

**From 0.8.0**, update with a click: in the Mac app's menu, and with **Update** at the top of the grid in the headset. Update both, for the menus need the new version on each side.

**On the Mac** (Apple silicon, macOS 15 or later): open `MacFrames.dmg`, drag MacFrames to Applications and open it. Its window walks you through the permissions and pairing.

**In the headset:** run this in Konsole:

```bash
curl -fsSL https://github.com/J5892/MacFrames/releases/latest/download/headset.sh | sh
```

Then click **Pair…** in the Mac app's window, open MacFrames from SteamVR's "Launch a program" menu, and type the code it shows into the Mac.
