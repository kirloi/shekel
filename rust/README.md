# Shekel for Windows and Linux

The Mac app stays in Swift, in `Sources`. This is its Rust counterpart, with the same
version number and the same releases.

| Where | What |
|---|---|
| `shekel-kit` | The engine, with no interface. The counterpart of `Sources/ShekelKit` |
| `app` (not started) | The window, in Tauri |

## Build it

You need [Rust](https://rustup.rs), [NASM](https://nasm.us) on the `PATH` and a C compiler:
Microsoft's C++ Build Tools on Windows, `build-essential` on Linux.

```sh
cd rust
cargo test
```

## What works

| Kind | State |
|---|---|
| JPEG, PNG, WebP, AVIF | Same encoders as on the Mac, except AVIF, which macOS has built in; here it is rav1e |
| SVG | Same SVGO 4.1.0, in QuickJS, drawn with resvg for the comparison |
| TinyPNG, saving, watched folder, update check | Done |
| GIF, PDF, video | Not yet. They answer “isn’t supported on this system yet” |
| HEIC | Not yet, neither reading nor writing |

## Different from the Mac on purpose

- The encoders are libraries inside the engine, not separate programs. A damaged file must
  still not be able to close the app, so the app has to run each job in a process of its own.
- File names lose the characters Windows refuses, on Linux too, so they work on shared disks.
- HDR AVIF files are refused: the picture would come out with the wrong brightness.
- WebP and AVIF go out as sRGB. JPEG and PNG keep their colour profile.

`shekel-kit/assets/svgo.js` is SVGO's `dist/svgo.browser.js` with its last line changed, as
`scripts/build-encoders.sh` does. Update both together.
