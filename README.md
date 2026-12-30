# MacFrames

Mac app windows as separate panels in a [Steam Frame](https://store.steampowered.com/sale/steamframe). Pick windows from a grid of live previews in the headset, put each where you like, and click, scroll and type in them.

There are two parts: a menu bar app on the Mac, and a small app in the headset that opens from SteamVR's "Launch a program" menu. They talk directly over your own network. Windows can also be shown in [Frametop](https://github.com/Frametop/frametop), but it isn't needed.

Not affiliated with Apple, Valve or Frametop.

## What you need

- A Mac with Apple silicon and macOS 15 or later
- A Steam Frame on the same network

It was made on macOS 15.3 with one headset. Other setups are untested.

## Install

**On the Mac**

1. Download `MacFrames.dmg` from [Releases](https://github.com/J5892/MacFrames/releases/latest), open it, and drag MacFrames to Applications.
2. Open it. macOS stops it the first time, because the app isn't notarized by Apple. Go to System Settings > Privacy & Security, scroll down and click **Open Anyway**.
3. Its window has the rest: allow Screen Recording and Accessibility, and pair your headset. Later it's in the menu bar, as a small headset.

**In the headset**, either way:

- Download `MacFrames.flatpak` from [Releases](https://github.com/J5892/MacFrames/releases/latest) in a browser there and open it. Discover, SteamOS's app store, installs it.
- Or run this in Konsole there:

  ```bash
  curl -fsSL https://github.com/J5892/MacFrames/releases/latest/download/headset.sh | sh
  ```

Neither needs a password or SSH. The first install also brings the Flatpak runtime it uses from Flathub (770 MB on disk), unless another app already did.

**Pair them, once:** click **Pair…** in the Mac app's window, open **MacFrames** from SteamVR's "Launch a program" menu, and type the code it shows into the Mac.

**Update** by doing the same again. After a Mac update, macOS wants both permissions again. The app's window asks for them.

**Remove** it from the headset with `flatpak uninstall --user --delete-data io.github.j5892.MacFrames`, and its pairing with `rm -r ~/.config/macframes`. On the Mac, delete MacFrames from Applications and `~/Library/Application Support/MacFrames`.

## Build it yourself

The Mac app needs Xcode or its Command Line Tools: `./build.sh && ./install.sh` builds it and puts it in `~/Applications`.

The headset app is built on a headset, over SSH from the Mac, with what SteamOS has already:

- `headset/flatpak.sh steamos@ADDRESS` makes the Flatpak, `build/MacFrames.flatpak`.
- `headset/install.sh steamos@ADDRESS` puts it there without Flatpak, for quick changes. `--remove` takes that off again.

`./dmg.sh` packs the Mac app in its disk image. With a Developer ID certificate in the keychain it's signed with that and notarized. `art/draw.sh` draws the icons again.

`./package.sh steamos@ADDRESS` makes everything a release has, in `build/release`, and `./release.sh` publishes it with the notes in `NOTES.md`.

## With Frametop

If Sunshine is set up with Frametop's Mac kit, the Mac's windows are also in Frametop: Settings > Remote displays > this Mac > Add windows. The Mac must have been added there with the Sunshine login (not a PIN), with at least one display. This uses the protocol Frametop has for a KDE PC's windows, so nothing changes in it.

A headset that was paired this way needs no code for MacFrames: it gets a pairing of its own the first time the grid is opened. Both can be used side by side.

## How it works

- **Who may connect.** Both sides show certificates over TLS. The headset app uses port 14502, with keys the two apps made themselves. While pairing, each side proves to the other that it has the same code without sending it, so someone else on the network gets one guess in a million. Frametop uses port 14501, with Sunshine's certificate and paired clients; those files are only read, and without them the port is closed. A paired headset can see and control any app window it picks.
- **Finding the Mac.** The headset asks each address of its own network for port 14502, when it isn't paired yet or the Mac isn't where it was. It knows the Mac by its key.
- **Picture.** ScreenCaptureKit for the one window, HEVC from the hardware encoder, decoded by the headset's hardware. A frame waits before it's encoded when the network is behind, so the picture is late by little rather than by seconds, and the bitrate follows what the link was seen to take.
- **The grid's previews.** One small JPEG for each window, sent again when the window looks different: about every 2 seconds while someone points at the grid, every 10 otherwise. A window in the Dock or on another desktop can come out empty; then it's the last preview that wasn't, or the app's icon. Previews are kept in memory only.
- **Panels.** Each window is a process and an X11 window of its own, which SteamVR gives a panel. Those panels are always 16:9, with black around a window of another shape. While MacFrames is open it has gamescope leave that clear (`vr_transparent_backing`). The setting is for all of gamescope's panels, and it's turned off again when the last MacFrames window closes.
- **Covered windows.** macOS updates a covered window's capture only when something in sight changes. While a window in the headset is covered on the Mac, two faint pixels in a corner of that display change all the time to keep it going.
- **Menus.** macOS makes a menu a window of its own. While one is open over the window, the picture is that part of the display with only the app's windows in it. What sticks out past the window's edge is cut off.
- **Input.** The Mac has one cursor and one keyboard focus, so a click in a panel brings its window to the front on the Mac.

## Limits

- No sound.
- The menu bar at the top of the Mac's display isn't part of any window.
- SteamVR probably doesn't remember where a panel was: each is a new window to it.
- Installed without Flatpak, the headset app can lose the libraries it was built with to a SteamOS update. It notices, and builds itself again when it's opened.
- The Mac app isn't signed with an Apple developer account, so macOS asks for both permissions again after each update.
- The Flatpak may use all of the headset's devices, because no narrower permission has the video decoder.

## Settings and logs

- `defaults write io.github.j5892.macframes scale 1.5` sends more pixels for each point (0.5 to 3).
- On the headset, `~/.config/macframes/mac.conf` has the Mac's `host=`, `port=` and `pin=`.
- Hold Option while opening the Mac app's menu for **Offer a test picture**: a made-up window in the headset's grid, which needs no permission. If it works and a real window doesn't, look at the Mac's permissions.
- Logs: `~/Library/Logs/MacFrames/macframes.log` on the Mac, `~/.var/app/io.github.j5892.MacFrames/cache/macframes.log` on the headset (`~/.cache/macframes.log` without Flatpak).

## Tests

None of these need a permission or touch your own pairing, except `real.js`.

- `node tests/run.js`: the protocol, Sunshine's pairing, the picture and a slow link, with a made-up window.
- `node tests/pair.js`: this app's own pairing, from the headset's side.
- `tests/headset.sh` and `tests/pairing.sh`: the headset app, out of sight on the headset, with made-up keys, windows and pictures. They need `./build.sh`, and `headset/install.sh --files` or, with `--flatpak`, the Flatpak installed there.
- `node tests/real.js picture` and `node tests/real.js input`: a real window and the installed app. `input` takes the pointer and keyboard for half a minute.

## Credits

The protocol and its rules for resizing and hidden panels are from utrack's [KWin Window Stream](https://github.com/utrack/kwin-window-stream) (MIT). The headset app's decoder is cut down from Frametop's (MIT, `headset/LICENSE-frametop`). Raising one window by its number follows [Frame Control](https://github.com/saphid/frame-control)'s Mac view (MIT).

## License

MIT, see `LICENSE`. The Flatpak also contains [Jansson](https://github.com/akheron/jansson) (MIT). `headset/decoder.h` is based on code from Frametop, also MIT, with its own notice in `headset/LICENSE-frametop`.
