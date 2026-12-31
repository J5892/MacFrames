Mac app windows as separate panels in a Steam Frame.

Fixed in the Mac app: a menu, a link's address or a file dialog sometimes didn't show in the headset. And quitting MacFrames waits for macOS to finish with its captures, since macOS's capture service could crash otherwise. The headset app is unchanged since 0.5.0, whose safer pairing needs both apps updated.

**On the Mac** (Apple silicon, macOS 15 or later): open `MacFrames.dmg`, drag MacFrames to Applications and open it. Its window walks you through the permissions and pairing.

**In the headset:** open `MacFrames.flatpak`, or run this in Konsole:

```bash
curl -fsSL https://github.com/J5892/MacFrames/releases/latest/download/headset.sh | sh
```

Then click **Pair…** in the Mac app's window, open MacFrames from SteamVR's "Launch a program" menu, and type the code it shows into the Mac.
