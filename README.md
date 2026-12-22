<p align="center">
  <img src="Assets/icon.png" width="180" alt="Shekel logo">
</p>

<h1 align="center">Shekel</h1>

<p align="center">
  <strong>Compacting suite</strong><br>
  Smaller images, PDFs and videos, on your Mac.<br>
  <a href="https://github.com/kirloi/shekel/releases/latest">Download</a>
</p>

A native macOS app that makes images, PDFs and videos
smaller, with a before/after view so you can judge the result before saving it.

Drop files or folders in. Everything runs on your Mac. TinyPNG is there too, if
you add your own API key.

## What it does

| Kind | Reads | How it shrinks it |
|---|---|---|
| Images | JPEG, PNG, WebP, AVIF, HEIC, TIFF, BMP | MozJPEG, pngquant and oxipng, libwebp, and macOS's own AVIF and HEIC encoders. Or TinyPNG |
| PDF | PDF | Re-encodes the images inside. Text, links, bookmarks and forms are copied untouched |
| Video | MP4, M4V, MOV | HEVC or H.264 on the Mac's hardware encoder, at constant quality |

- **Automatic quality** tries several qualities on each image and keeps the lowest
  one that still looks the same, by comparing the worst 5% of the picture (SSIM).
  PDF and video use a fixed, balanced quality.
- **Manual** gives you the slider, and **Lossless** keeps every pixel of JPEG, PNG
  and PDF images.
- Convert, resize, keep or strip metadata, and save your settings as presets.
- Light and dark, or the same as your Mac.
- Replace the originals or make new files, under the name and in the place you
  choose: asked once at the first launch, then in the sidebar. Nothing is written until you press Save, and replaced
  originals go to the Trash.

## TinyPNG, without a bill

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

## Privacy

Your files, settings and key stay on your Mac. There are no accounts, analytics,
crash reports or update checks.

- The only server Shekel talks to is `api.tinify.com`, and only if you add a TinyPNG
  key. Images go there when you press Send, without their metadata (place, date,
  camera). TinyPNG says it keeps the result for 8 hours.
- The key is in the macOS Keychain, on this Mac only. It isn't synced to iCloud.
- Working copies live in a private temporary folder, emptied when you quit, or at
  the next launch after a crash. Requests are never cached on disk.
- Compressed images and videos leave out the place, date and camera unless you turn
  on Keep metadata. PDFs keep their title and author. A file that couldn't be made
  smaller isn't saved, so it keeps what it had.
- The bundled encoders can't open network connections; the build fails if one could.

## Build it

You need an Apple silicon Mac with macOS 14 or later, Xcode, and CMake
(`brew install cmake`).

```sh
./scripts/build-encoders.sh   # once: builds the encoders from pinned sources
./scripts/build-app.sh        # makes dist/Shekel.app
swift test
```

`Package.swift` opens in Xcode. 
## Download

The [releases](https://github.com/kirloi/shekel/releases) carry a ready-made app for
Apple silicon. It isn't signed with an Apple developer certificate, so macOS blocks
it the first time: open it once, then go to System Settings, Privacy & Security, and
press Open Anyway.

## How it is put together

- `Sources/ShekelKit` is the engine, with no interface. `Compressor.run` takes a
  file and a `Recipe` and returns a smaller file in a temporary folder.
- `Sources/Shekel` is the SwiftUI app.
- `Tools/shekel-pdf.cpp` is the PDF helper, on top of qpdf.
- The encoders run as separate processes, so a broken file can stop an encoder
  but not the app.

## Not yet

SVG, GIF and other animated images, MKV and WebM, Intel Macs, and Windows. Signed
and password-protected PDFs are refused, because rewriting would break them.

## Licence

GPL-3.0. The bundled tools keep their own licences, included in the app under
`Contents/Resources/licenses`: MozJPEG, libpng, libwebp, pngquant and
libimagequant, oxipng, and qpdf.

Shekel isn't affiliated with TinyPNG or Tinify.
