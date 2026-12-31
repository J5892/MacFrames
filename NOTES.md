Mac app windows as separate panels in a Steam Frame.

This version makes pairing and connections safer. Update both the Mac app and the headset app; a headset that's paired stays paired.

- A pairing code is tried with one headset, once. Before, several that waited at the same moment shared a try, which made the code easier to guess.
- The headset stops if more than one Mac wants to pair, says which Mac it is, and waits for a click after three wrong codes.
- A paired headset can't add another one. A pairing that came by way of Frametop ends when the headset is taken out of Sunshine.
- Other programs on the Mac can't start MacFrames with keys of their own, or connect to it.
- `headset.sh` checks the file it downloads.

**On the Mac** (Apple silicon, macOS 15 or later): open `MacFrames.dmg`, drag MacFrames to Applications and open it. Its window walks you through the permissions and pairing.

**In the headset:** open `MacFrames.flatpak`, or run this in Konsole:

```bash
curl -fsSL https://github.com/J5892/MacFrames/releases/latest/download/headset.sh | sh
```

Then click **Pair…** in the Mac app's window, open MacFrames from SteamVR's "Launch a program" menu, and type the code it shows into the Mac.
