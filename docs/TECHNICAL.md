# Technical notes

How Shekel works, for anyone who wants the details or the source. The short version is
in the [README](../README.md). This is the Mac app; the one for Windows and Linux has
[its own notes](../rust/README.md).

## Formats and encoders

| Kind | Reads | How it shrinks it |
|---|---|---|
| Images | JPEG, PNG, WebP, AVIF, HEIC, TIFF, BMP | MozJPEG, pngquant and oxipng, libwebp, and macOS's own AVIF and HEIC encoders. Or TinyPNG |
| Animation | GIF | gifsicle, slightly lossy unless you choose Lossless |
| Drawing | SVG | SVGO, in macOS's own JavaScript engine with no access to files or network. The result is drawn and compared with the original; if it differs, only comments and editor leftovers are removed |
| PDF | PDF | Re-encodes the images inside. Text, links, bookmarks and forms are copied untouched |
| Video | MP4, M4V, MOV, MKV, WebM | HEVC or H.264 on the Mac's hardware encoder, at constant quality on Apple silicon and at a target bitrate on Intel. FFmpeg first moves MKV and WebM into MP4; subtitles and extra audio tracks are left behind |

- **Automatic quality** tries several qualities on each image and keeps the lowest
  one that still looks the same, by comparing the worst 5% of the picture (SSIM).
  PDF and video use a fixed, balanced quality.
- **Lossless** keeps every pixel of JPEG, PNG and PDF images.

Signed and password-protected PDFs are refused, because rewriting would break them.

## TinyPNG

Add your key in Settings; it is stored in the macOS Keychain. Shekel stays inside
the 500 free compressions a month:

- it asks TinyPNG for the current count before every upload (this is free);
- it doesn't upload if the image would go past 500, or if the count is unknown;
- images are sent only when you press Send, one at a time;
- resizing happens on your Mac, because TinyPNG charges for it.

An image costs 1 compression, or 2 if the format changes. AVIF files, and resized or
rotated WebP files, also cost 2, because they are sent as PNG or JPEG.

TinyPNG reports the count per key. If your account has several keys, Shekel can't
see what the others have used.

## Finder and the watched folder

Compress with Shekel is a macOS service. If it isn't in the right-click menu, look under
Services or Quick Actions, or turn it on in System Settings, Keyboard, Keyboard Shortcuts,
Services.

The watched folder works while Shekel is open, even with its window closed. Files that
were there before are left alone, and so are folders inside it. Files that arrive while
Shekel is closed are compressed the next time it opens. Originals never move, nothing is
sent to TinyPNG, and a file that can't get smaller is copied as it is.

## Privacy

- Shekel talks to two servers, and to neither unless you ask. `api.github.com` is asked
  for the latest version once a day if you turn on updates, or when you choose Check for
  Updates, and the new version is downloaded from GitHub too. `api.tinify.com` is used only if you add a TinyPNG key. Images go there when you press Send, without their metadata (place, date,
  camera). TinyPNG says it keeps the result for 8 hours.
- The key is in the macOS Keychain, on this Mac only. It isn't synced to iCloud.
- Working copies live in a private temporary folder, emptied when you quit, or at
  the next launch after a crash. Requests are never cached on disk.
- Compressed images and videos leave out the place, date and camera unless you turn
  on Keep metadata. PDFs keep their title and author. A file that couldn't be made
  smaller isn't saved, so it keeps what it had.
- The bundled encoders can't open network connections; the build fails if one could.

## Build it

The app runs on Apple silicon and Intel. To build it you need an Apple silicon Mac with
macOS 14 or later, Xcode, and CMake
(`brew install cmake`).

```sh
./scripts/build-encoders.sh   # once: builds the encoders from pinned sources
./scripts/build-app.sh        # makes dist/Shekel.app
swift test
```

`Package.swift` opens in Xcode.

## The disk image

`./scripts/make-dmg.sh` packs `dist/Shekel.app` into `dist/Shekel-<version>.dmg`, with
nothing but macOS's tools. Its look is in `Assets/dmg`: background, disk icon, and `layout`,
which is the `.DS_Store` where Finder keeps the window's size and the places of the icons.
`./scripts/make-dmg-art.sh` makes all three again when the design changes, and takes this
Mac's disk identifier out of the last one. It is the same design as Taboret's.

## A new version

1. Change `VERSION`, the version in `rust/Cargo.toml`, and `CHANGELOG.md`. Run
   `cargo check` in `rust`, which updates `Cargo.lock`.
2. Push the commit to `main` with the tag `v<version>`. GitHub builds the
   installers for Windows and Linux and the `.dmg`, and leaves them in a draft release.
3. Look at the draft and publish it. Shekel tells people about the newest published release,
   so don't publish without a file for every system.

## How it updates itself

With Keep Shekel up to date on, a new version is downloaded at once and put in as Shekel quits.
Install and Restart does it without the switch. Only files of this repository's releases are
taken, by the names the installers have now, so those names can't change.

- Mac (`UpdateInstaller.swift`): the app is taken out of the disk image, checked (its
  identifier, version and signature), and swapped with the one that is open.
- Windows and Linux (`update_install.rs`): the setup is run without windows, and an AppImage is
  replaced by the new one. The `.msi` and the `.deb` belong to the system, so there Shekel only
  shows the download page.

## How it is put together

- `Sources/ShekelKit` is the engine, with no interface. `Compressor.run` takes a
  file and a `Recipe` and returns a smaller file in a temporary folder.
- `Sources/Shekel` is the SwiftUI app.
- `Tools/shekel-pdf.cpp` is the PDF helper, on top of qpdf.
- The encoders run as separate processes, so a broken file can stop an encoder
  but not the app.
