# How MacFrames works

- **Who may connect.** Both sides show certificates over TLS. The headset app uses port 14502, with keys the two apps made themselves. Frametop uses port 14501, with Sunshine's certificate and paired clients; those files are only read, and without them the port is closed. Connections from the Mac itself are refused. A paired headset can see and control any app window it picks, and press any key, so it can do what you can.
- **Pairing.** Each side proves to the other that it has the same six digits without sending them, a bit at a time. A code is tried with one headset, once, and never again: a guess has a chance in a million. Someone who sits between the two while the code is typed learns some bits before a guess goes wrong, and has about 1 in 50,000, once. The headset asks every Mac on the network before it shows a code and stops if more than one wants to pair. After three wrong codes it waits for a click.
- **Finding the Mac.** The headset asks each address of its own network for port 14502, when it isn't paired yet or the Mac isn't where it was. It knows the Mac by its key.
- **Picture.** ScreenCaptureKit for the one window, HEVC from the hardware encoder, decoded by the headset's hardware. A frame waits before it's encoded when the network is behind, so the picture is late by little rather than by seconds, and the bitrate follows what the link was seen to take.
- **The grid's previews.** One small JPEG for each window, sent again when the window looks different: about every 2 seconds while someone points at the grid, every 10 otherwise. A window in the Dock or on another desktop can come out empty; then it's the last preview that wasn't, or the app's icon. Previews are kept in memory only.
- **Panels.** Each window is a process and an X11 window of its own, which SteamVR gives a panel. Those panels are always 16:9, with black around a window of another shape. While MacFrames is open it has gamescope leave that clear (`vr_transparent_backing`). The setting is for all of gamescope's panels, and it's turned off again when the last MacFrames window closes. “Close all” in the grid changes a file's time, which every panel looks at, so it needs no Mac. The Mac's menu sends each panel the error of a window that's gone, with `"close": true`.
- **Covered windows.** macOS updates a covered window's capture only when something in sight changes. While a window in the headset is covered on the Mac, two faint pixels in a corner of that display change all the time to keep it going.
- **Menus, bubbles and dialogs.** macOS makes each a window of its own. While one from the same app is over the window, it's captured by itself and drawn onto the window's picture, whose own capture goes on unchanged. (Whether a window with a title is a dialog, such as the one to choose a file, Accessibility tells.) What sticks out past the window's edge is cut off.
- **Input.** The Mac has one cursor and one keyboard focus, so a click in a panel brings its window to the front on the Mac.
- **The Mac's pointer among the panels.** While one of its two switches is on, the headset app asks SteamVR (OpenVR, in the background) where each panel is and tells the Mac when that changes. Past a window's edge the Mac moves its pointer to the nearest panel in that direction as your head sees it, at most 50 degrees away; not during a drag or with a menu open. For the gaze, one of the panels sends the line of sight 30 times a second. A look counts after 0.15 seconds, and only moves the pointer when the mouse is moved again after a rest. The window comes forward without the focus where macOS allows it; one on another desktop takes the focus. Nothing of this is written to disk.
- **OpenGL through Vulkan.** The headset app draws with OpenGL ES. The Flatpak sets `MESA_LOADER_DRIVER_OVERRIDE=zink`, so that goes through the Vulkan driver, as everything on SteamOS does. The runtime's own choice, Mesa's freedreno driver (26.2.8), hangs the headset's graphics chip while a game draws.
- **What the Flatpak may use.** The network, the headset's windows, its own pairing, SteamVR's library and shared memory, and all of the headset's devices: no narrower permission has the video decoder.
- **Its settings.** On the headset, `~/.config/macframes/mac.conf` has the Mac's `host=`, `port=` and `pin=`.

## Limits

- The menu bar at the top of the Mac's display isn't part of any window.
- SteamVR probably doesn't remember where a panel was: each is a new window to it.
- Installed without Flatpak, the headset app can lose the libraries it was built with to a SteamOS update. It notices, and builds itself again when it's opened.

## With Frametop

If Sunshine is set up with Frametop's Mac kit, the Mac's windows are also in Frametop: Settings > Remote displays > this Mac > Add windows. The Mac must have been added there with the Sunshine login (not a PIN), with at least one display. This uses the protocol Frametop has for a KDE PC's windows, so nothing changes in it.

A headset that was paired this way needs no code for MacFrames: it gets a pairing of its own the first time the grid is opened. That one ends when the headset is taken out of Sunshine, but stays if Sunshine itself is removed. Both can be used side by side.
