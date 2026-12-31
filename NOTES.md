Mac app windows as separate panels in a Steam Frame.

Fixes the freezing with games. Only the headset app changed; update it if you have 0.6.0 or older.

- With a game running on the headset, MacFrames made the graphics chip hang again and again, which froze everything and could end in a restart. The Flatpak drew with a different OpenGL driver than the rest of the headset. Now it goes through the headset's Vulkan driver, like SteamOS itself.

**On the Mac** (Apple silicon, macOS 15 or later): open `MacFrames.dmg`, drag MacFrames to Applications and open it. Its window walks you through the permissions and pairing.

**In the headset:** open `MacFrames.flatpak`, or run this in Konsole:

```bash
curl -fsSL https://github.com/J5892/MacFrames/releases/latest/download/headset.sh | sh
```

Then click **Pair…** in the Mac app's window, open MacFrames from SteamVR's "Launch a program" menu, and type the code it shows into the Mac.
