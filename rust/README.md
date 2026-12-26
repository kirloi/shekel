# Shekel for Windows and Linux

The Mac app stays in Swift, in `Sources`. This is its Rust counterpart, with the same
version number and the same releases.

| Where | What |
|---|---|
| `shekel-kit` | The engine, with no interface. The counterpart of `Sources/ShekelKit` |
| `app` | The window, in Tauri: `src` in Rust, `ui` in plain HTML, CSS and JavaScript. The counterpart of `Sources/Shekel` |

## Build it

You need [Rust](https://rustup.rs), [NASM](https://nasm.us) on the `PATH` and a C compiler:
Microsoft's C++ Build Tools on Windows, `build-essential` on Linux. Linux also needs
[Tauri's libraries](https://v2.tauri.app/start/prerequisites/#linux). There is no npm
project: [Node](https://nodejs.org) only runs the tests and the packager.

```sh
cd rust
cargo run                            # opens the app
cargo test                           # the engine and the worker
node --test "app/tests/*.test.js"    # what the window does
cd app && npx @tauri-apps/cli@2 build   # installers, in target/release/bundle
```

## What works

| Kind | State |
|---|---|
| JPEG, PNG, WebP, AVIF | Same encoders as on the Mac, except AVIF, which macOS has built in; here it is rav1e |
| SVG | Same SVGO 4.1.0, in QuickJS, drawn with resvg for the comparison |
| TinyPNG, saving, update check | Done |
| The window | List, comparison, presets, quality, format, size, saving, replacing, TinyPNG, light and dark, update check |
| Watched folder in the window, right-click menu in Explorer | Not yet. The engine's half of the watched folder is done |
| GIF, PDF, video | Not yet. The engine answers “isn’t supported on this system yet”, and the window skips them |
| HEIC | Not yet, neither reading nor writing |

## Different from the Mac on purpose

- The encoders are libraries inside the engine, not separate programs. So that a damaged
  file can't close the app, the app starts itself again as a worker for each job
  (`shekel --job`, in `app/src/worker.rs`). Cancelling ends the worker, except for a
  TinyPNG upload under way: that one is already paid for, so its result is kept.
- Compressed copies wait in a private temporary folder, `Shekel-work-<process>`, which is
  removed when the app closes. After a crash it stays; the Mac app clears it at the next
  launch.
- The window knows files by number and can't name a path to read or overwrite.
- The TinyPNG key is in Windows' Credential Manager, or in the Secret Service on Linux.
- File names lose the characters Windows refuses, on Linux too, so they work on shared disks.
- HDR AVIF files are refused: the picture would come out with the wrong brightness.
- WebP and AVIF go out as sRGB. JPEG and PNG keep their colour profile.

`shekel-kit/assets/svgo.js` is SVGO's `dist/svgo.browser.js` with its last line changed, as
`scripts/build-encoders.sh` does. Update both together. The symbols in `app/ui/icons.svg` are
Bootstrap Icons, under the MIT License.
