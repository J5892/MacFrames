# Building and testing

The Mac app needs Xcode or its Command Line Tools: `./build.sh && ./install.sh` builds it and puts it in Applications. `./build.sh` also makes `build/tests/MacFrames.app`, which takes the tests' options (`-D TESTS`). Don't hand that one out: with those options another program can use the permissions it has.

The headset app is built on a headset, over SSH from the Mac, with what SteamOS has already:

- `headset/flatpak.sh steamos@ADDRESS` makes the Flatpak, `build/MacFrames.flatpak`.
- `headset/install.sh steamos@ADDRESS` puts it there without Flatpak, for quick changes. `--remove` takes that off again.

The Flatpak is signed with a key that `headset/flatpak-key.sh steamos@ADDRESS` makes once. Its secret half stays on the Mac, in `~/Library/Application Support/MacFrames Release`: keep a copy. `headset/flatpak-key.asc` is the public half.

`./dmg.sh` packs the Mac app in its disk image.

**Signing.** macOS ties an app's permissions to who signed it. `./certificate.sh` makes a certificate for that in your keychain, once, and `./build.sh` uses it: then the permissions stay when you build again. Without it, each build needs them anew. With a Developer ID certificate in the keychain, the app and its disk image are signed with that and notarized.

`art/draw.sh` draws the icons again.

`./package.sh steamos@ADDRESS` makes everything a release has, in `build/release`, and `./release.sh` publishes it with the notes in `NOTES.md`. It also runs `./site.sh`, which puts the headset app where the installed ones update from (the `gh-pages` branch). An update that asks for more permissions than the version before can't be done from the grid: say in the notes that it needs the install line. That needs GitHub's `gh`, signed in.

## Tests

None of these need a permission or touch your own pairing, except `real.js`.

GitHub builds both apps and runs `build/room`, `pair.js` and `run.js` for every push and pull request (`.github/workflows/checks.yml`).

- `node tests/run.js`: the protocol, Sunshine's pairing, the picture and a slow link, with a made-up window.
- `node tests/pair.js`: this app's own pairing, from the headset's side.
- `build/room`: which panel is next to which, and which one is looked at, with made-up panels.
- `tests/update.sh` and `tests/update-headset.sh steamos@ADDRESS`: each app replaces an older made-up version of itself, and with nothing it shouldn't. They need the certificate, and the key for the Flatpak.
- `tests/vr.sh --flatpak steamos@ADDRESS`: whether the installed Flatpak can talk to SteamVR.
- `tests/close.py COMMAND...`: a window of the headset app closes at once, also when the Mac doesn't answer. On any Linux with an X display (`xvfb-run`); `tests/headset.sh` runs it too.
- `tests/headset.sh` and `tests/pairing.sh`: the headset app, out of sight on the headset, with made-up keys, windows and pictures. They need `./build.sh`, and `headset/install.sh --files` or, with `--flatpak`, the Flatpak installed there.
- `node tests/real.js` with `picture`, `bubble`, `menus`, `cursor` or `input`: a real window and the tests' build of the app, `build/tests/MacFrames.app`. It has the installed app's permissions if both are signed with the same certificate. `picture` brings the test window to the front for a moment, `bubble` doesn't, `menus` is the strip with an app's menus, `cursor` takes the pointer for a quarter of a minute, and `input` the pointer and keyboard for half a minute.

## Pictures

`art/draw.sh` draws the icons and the disk image's background, and `art/grid.sh steamos@ADDRESS` the README's picture of the grid.
