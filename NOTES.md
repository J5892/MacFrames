Mac app windows as separate panels in a Steam Frame. This is the first version that installs without SSH.

**On the Mac** (Apple silicon, macOS 15 or later): open `MacFrames-mac.zip`, move MacFrames to Applications and open it. macOS stops it the first time, because the app isn't notarized by Apple: go to System Settings > Privacy & Security and click **Open Anyway**. Then allow Screen Recording and Accessibility from its menu bar icon.

**In the headset:** open `MacFrames.flatpak`, or run this in Konsole:

```bash
curl -fsSL https://github.com/J5892/MacFrames/releases/latest/download/headset.sh | sh
```

Then choose **Pair a headset…** in the Mac's menu, open MacFrames from SteamVR's "Launch a program" menu, and type the code it shows into the Mac.
