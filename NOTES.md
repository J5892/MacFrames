Mac app windows as separate panels in a Steam Frame.

Update both apps for this one.

- **Close all**, at the top of the grid, closes every panel in the headset. The windows stay open on the Mac.
- **Close all panels** in the Mac app's menu does the same from the Mac.
- The headset app also builds with OpenSSL 4 now, for anyone who builds it on a newer Linux.

**On the Mac** (Apple silicon, macOS 15 or later): open `MacFrames.dmg`, drag MacFrames to Applications and open it. Its window walks you through the permissions and pairing.

**In the headset:** open `MacFrames.flatpak`, or run this in Konsole:

```bash
curl -fsSL https://github.com/J5892/MacFrames/releases/latest/download/headset.sh | sh
```

Then click **Pair…** in the Mac app's window, open MacFrames from SteamVR's "Launch a program" menu, and type the code it shows into the Mac.
