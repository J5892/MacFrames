# MacFrames

Mac app windows as separate panels in a [Steam Frame](https://store.steampowered.com/sale/steamframe). Pick windows from a grid of live previews in the headset, put each where you like, and click, scroll and type in them.

There are two parts: a menu bar app on the Mac, and a small app in the headset that opens from SteamVR's "Launch a program" menu. They talk directly over your own network. Windows can also be shown in [Frametop](https://github.com/Frametop/frametop), but it isn't needed.

Not affiliated with Apple, Valve or Frametop.

## What you need

- A Mac with Apple silicon, macOS 15 or later, and Xcode or its Command Line Tools
- A Steam Frame on the same network, with SSH turned on

It was made on macOS 15.3 with one headset. Other setups are untested.

## Set up

1. **On the Mac:** `./build.sh && ./install.sh`. Then click the menu bar icon (two overlapping windows) and allow Screen Recording and Accessibility.
2. **In the headset, from the Mac:** `headset/install.sh`, or `headset/install.sh steamos@ADDRESS` if `frame.local` isn't found. It copies the app over and builds it there, with what SteamOS has already.
3. **Pair them, once:** choose **Pair a headset…** in the Mac's menu, open **MacFrames** from "Launch a program" in the headset, and type the code it shows into the Mac.

`headset/install.sh --remove` takes it off the headset again, its pairing too. On the Mac, delete `~/Applications/MacFrames.app` and `~/Library/Application Support/MacFrames`.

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
- A SteamOS update can change the libraries the app was built with. It notices and builds itself again when it's opened.
- The Mac app is signed for the Mac it was built on only. macOS asks for both permissions again after each build.
- It doesn't open by itself at login.

## Settings and logs

- `defaults write io.github.j5892.macframes scale 1.5` sends more pixels for each point (0.5 to 3).
- On the headset, `~/.config/macframes/mac.conf` has the Mac's `host=`, `port=` and `pin=`.
- Logs: `~/Library/Logs/MacFrames/macframes.log` on the Mac, `~/.cache/macframes.log` on the headset.

## Tests

None of these need a permission or touch your own pairing, except `real.js`.

- `node tests/run.js`: the protocol, Sunshine's pairing, the picture and a slow link, with a made-up window.
- `node tests/pair.js`: this app's own pairing, from the headset's side.
- `tests/headset.sh` and `tests/pairing.sh`: the headset app, out of sight on the headset, with made-up keys, windows and pictures. They need `./build.sh` and `headset/install.sh --files`.
- `node tests/real.js picture` and `node tests/real.js input`: a real window and the installed app. `input` takes the pointer and keyboard for half a minute.

## Credits

The protocol and its rules for resizing and hidden panels are from utrack's [KWin Window Stream](https://github.com/utrack/kwin-window-stream) (MIT). The headset app's decoder is cut down from Frametop's (MIT, `headset/LICENSE-frametop`). Raising one window by its number follows [Frame Control](https://github.com/saphid/frame-control)'s Mac view (MIT).

## License

MIT, see `LICENSE`. `headset/decoder.h` is based on code from Frametop, also MIT, with its own notice in `headset/LICENSE-frametop`.
