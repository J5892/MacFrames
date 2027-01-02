Mac app windows as separate panels in a Steam Frame.

A frozen panel can be closed. When the connection to the Mac is slow or broken, a panel now closes at once; before, it could stay for 10 seconds or longer, because the app waited for its network connection first.

**From 0.8.0 or later**, update with a click: in the Mac app's menu, and with **Update** at the top of the grid in the headset.

**On the Mac** (Apple silicon, macOS 15 or later): open `MacFrames.dmg`, drag MacFrames to Applications and open it. Its window walks you through the permissions and pairing.

**In the headset:** run this in Konsole:

```bash
curl -fsSL https://github.com/J5892/MacFrames/releases/latest/download/headset.sh | sh
```

Then click **Pair…** in the Mac app's window, open MacFrames from SteamVR's "Launch a program" menu, and type the code it shows into the Mac.
