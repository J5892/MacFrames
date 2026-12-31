<div align="center">

<img src="art/icon.png" width="128" alt="">

# MacFrames

**Your Mac's windows in a [Steam Frame](https://store.steampowered.com/sale/steamframe), each in a panel of its own.**<br>
Pick a window from a grid of live previews, put it where you like, and click, scroll and type in it.

[![Latest release](https://img.shields.io/github/v/release/J5892/MacFrames?label=release&color=3d7bf2)](https://github.com/J5892/MacFrames/releases/latest)
[![Checks](https://img.shields.io/github/actions/workflow/status/J5892/MacFrames/checks.yml?branch=main&label=checks)](https://github.com/J5892/MacFrames/actions/workflows/checks.yml)
[![Runs on macOS 15 or later and Steam Frame](https://img.shields.io/badge/runs_on-macOS_15%2B_%7C_Steam_Frame-2b3a55)](#what-you-need)
[![MIT license](https://img.shields.io/badge/license-MIT-8bb8f8)](LICENSE)

</div>

![The grid in the headset: the Mac's open windows with live previews, each with its app and title](docs/grid.jpg)

- **Separate windows**, as many as you like, not one big picture of your screen.
- **Straight from your Mac to the headset**, over your own network. No account and no server in between.
- **Quick.** Up to 60 pictures a second, encoded and decoded by hardware.
- **One pointer for all panels.** Move your Mac's mouse past a window's edge and into the panel next to it, even if that window is on another display or desktop.
- **Look to point.** Look at another panel, move the mouse, and the pointer is there.
- **Paired once**, with a six-digit code. After that they find each other.

![Four Mac windows around you in the headset: Discord, Visual Studio Code, Chrome and Calculator, each a panel of its own](docs/panels.jpg)

https://github.com/user-attachments/assets/a550294f-5259-4edf-98f7-df2ca6e6a977







Free and open source. Not affiliated with Apple, Valve or Frametop.

## What you need

- A Mac with Apple silicon and macOS 15 or later
- A Steam Frame on the same network

This is a young project, made with one Mac (macOS 15.3) and one headset. It hasn't been tried on macOS 26 or 27 yet, but nothing known stops it there. If it doesn't work on yours, please [open an issue](https://github.com/J5892/MacFrames/issues).

## Install

### 1. On the Mac

<img src="docs/setup.png" width="360" align="right" alt="The setup window: Screen Recording, Accessibility, and pairing your headset">

1. Download **MacFrames.dmg** from the [latest release](https://github.com/J5892/MacFrames/releases/latest), open it, and drag MacFrames to Applications.
2. Open MacFrames. It's signed and notarized by Apple, so macOS only asks whether you want to open something from the internet.
3. In its window, allow **Screen Recording** (to show your windows) and **Accessibility** (to click and type in them). macOS 27 calls the second one **Device Control and Data Access**, and from 27.3 **System & App Protection Override**.

After that it lives in the menu bar, as a small headset.

<br clear="right">

### 2. In the headset

Open Konsole, SteamOS's terminal, and run:

```bash
curl -fsSL https://github.com/J5892/MacFrames/releases/latest/download/headset.sh | sh
```

Or download **MacFrames.flatpak** from the [latest release](https://github.com/J5892/MacFrames/releases/latest) in a browser there, and install it with:

```bash
flatpak install --user ~/Downloads/MacFrames.flatpak
```

Neither way needs a password. (Opening the file instead makes SteamOS's store install it for every user, which asks for one, and then the **Update** button may not work.) The first install can also bring the Flatpak runtime the app uses, about 770 MB on disk.

### 3. Pair them

1. On the Mac, click **Pair…**
2. In the headset, open **MacFrames** from SteamVR's "Launch a program" menu.
3. Type the six digits it shows into the Mac.

## If something's wrong

| What you see | What to do |
| --- | --- |
| The headset can't find your Mac | Check that MacFrames is open on the Mac, that the Mac is awake, and that both are on the same network. Guest networks often keep devices apart. |
| Windows have no picture | Allow Screen Recording: **Finish setting up…** in the Mac app's menu. |
| Clicks and typing do nothing | Allow Accessibility (macOS 27 has other names for it, see above), in the same place. On macOS 27.3 or later, allow it for all apps: with **Choose Apps**, clicks only work in the apps you pick. |
| It worked until you updated the Mac app | Allow both permissions again, in the same place. macOS wants that once for the update to 0.4.8, the first one signed with an Apple developer account, and not for later ones. |
| Only some windows fail | Hold Option while you open the Mac app's menu and choose **Offer a test picture**. If that window works in the headset, the connection is fine. |

The logs say more: `~/Library/Logs/MacFrames/macframes.log` on the Mac, and `~/.var/app/io.github.j5892.MacFrames/cache/macframes.log` on the headset.

## Good to know

- There's no sound yet, and the Mac's menu bar isn't shown.
- The Mac has one pointer and one keyboard focus, so clicking in a panel brings that window to the front on the Mac too.
- A paired headset can see and control every window of your Mac and press any key, so only pair your own. To take that away, choose **Forget** next to its name in the Mac app's menu.
- **Close all**, at the top of the grid, closes every panel in the headset. **Close all panels** in the Mac app's menu does the same. The windows stay open on the Mac.
- The two pointer features are off at first. Switch them on at the top of the grid, in the Mac app's menu, or with Control-Option-Command-P (between panels) and Control-Option-Command-G (where you look). Where you look goes to your Mac only, only while that switch is on, and isn't kept.
- To keep an app out of the grid, point at one of its windows and choose **Hide app**. The **Hidden** tab brings it back. The Mac still sends its windows, so this is for a tidy grid, not for secrets.
- For a sharper picture, run `defaults write io.github.j5892.macframes scale 1.5` on the Mac (0.5 to 3), then open the app again.
- Windows can also be shown in [Frametop](https://github.com/Frametop/frametop), but [it isn't needed](docs/how-it-works.md#with-frametop).

## Planned

- **The Mac's menu bar**, perhaps as a panel of its own that grows when a menu opens from it.
- **Bluetooth keyboards** connected to the headset, for typing in the panels.
- **Sound** (low priority).

## Update or remove

**Update** the Mac app from its menu, and the headset app with the **Update** button at the top of the grid. Both show up when there's a newer version. With **Update when nothing is open in the headset** in the menu, the Mac app does it by itself. Installing again, the same way as the first time, works too, and has to be done once if you have 0.7.0 or older.

To know of new versions, the Mac app asks GitHub once a day. That tells GitHub your address, like opening its page would, and nothing else. You can switch it off in the menu.

**Remove** it from the headset with:

```bash
flatpak uninstall --user --delete-data io.github.j5892.MacFrames
```

```bash
rm -r ~/.config/macframes
```

On the Mac, quit MacFrames, then delete it from Applications, and `~/Library/Application Support/MacFrames`.

## More

- [How it works](docs/how-it-works.md): pairing, the picture, panels and input
- [Building and testing](docs/development.md)

## Credits

Lots of vibe coding, and a bit of regular coding.

The protocol and its rules for resizing and hidden panels are from utrack's [KWin Window Stream](https://github.com/utrack/kwin-window-stream) (MIT). The headset app's decoder is cut down from Frametop's (MIT, `headset/LICENSE-frametop`). The few lines that bring one exact window to the front on the Mac are from [Frame Control](https://github.com/saphid/frame-control) (MIT, `Sources/LICENSE-frame-control`), which can also show Mac windows in the headset.

## License

MIT, see `LICENSE`. The Flatpak also contains [Jansson](https://github.com/akheron/jansson) (MIT). `headset/decoder.h` is based on code from Frametop, also MIT, with its own notice in `headset/LICENSE-frametop`. `headset/openvr.h` is Valve's, from the [OpenVR SDK](https://github.com/ValveSoftware/openvr) (BSD, `headset/LICENSE-openvr`).
