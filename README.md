<p align="center">
  <img src="Assets/icon.png" width="160" alt="Shekel logo">
</p>

<h1 align="center">Shekel</h1>

<p align="center">
  <strong>Your files, minus the weight.</strong><br>
  Shrink photos, PDFs and videos on your computer, and see the result before you save it.
</p>

<p align="center">
  <a href="https://github.com/kirloi/shekel/releases/latest"><strong>Download Shekel</strong></a><br>
  <sub>Free and open source. For Mac (macOS 14 or later), Windows and Linux.</sub>
</p>

<p align="center">
  <img src="Assets/screenshots/photo.png" width="900" alt="Shekel comparing an image before and after compression">
</p>

The site is slow because of one photo. The portfolio is too big to email. The video
won’t upload. Drop them all on Shekel and get on with your day.

> **On Windows and Linux** this is a first version, for images and SVG. PDFs, videos, GIF,
> HEIC, the watched folder and the right-click menu are only on the Mac for now.

## See it before you save it

Drag the line across the picture: the original on one side, the smaller one on the
other. Zoom in as close as you like. If you can’t tell them apart, neither will anyone
else.

Shekel picks the quality for each image by itself. Prefer to decide? There’s a slider
for that.

## PDFs you can finally email

The pictures inside get lighter. The text stays sharp, and the links still work.

<p align="center">
  <img src="Assets/screenshots/pdf.png" width="900" alt="A PDF portfolio made smaller in Shekel">
</p>

## Videos too

Phone clips, screen recordings, showreels. Drop in an MP4, MOV, MKV or WebM and your
Mac’s own video chip does the heavy lifting.

<p align="center">
  <img src="Assets/screenshots/video.png" width="900" alt="A video made smaller in Shekel, in dark mode">
</p>

<p align="center"><sub>These are demo files. How much you save depends on yours: files that are already
well compressed have less to give.</sub></p>

## Made to stay out of your way

- **Drop in everything at once.** Photos, GIFs, SVGs, PDFs, videos, whole folders.
- **Skip the window.** Right-click files in Finder and choose Compress with Shekel.
- **Let it work alone.** Pick a folder, and anything you drop there gets smaller by itself.
- **Start from a preset.** Balanced, Web, Email or Lossless, or save your own.
- **Change format or size on the way.** Turn a PNG into a WebP, or cap photos at 2000&nbsp;px.
- **Replace the originals or keep both.** Shekel asks before it overwrites anything, and
  you can cancel while it works.
- **Light or dark.** Or whatever your Mac is doing.

## Your files stay yours

Everything happens on your computer, with no account and no tracking. Nothing is uploaded
unless you turn on TinyPNG, below. Shekel also leaves out where and when a photo was taken, unless you ask it to keep that.

## Like TinyPNG? Bring your key

Add your own TinyPNG key and Shekel can use it for images. It checks your count before
every upload and stops at the 500 free compressions a month, so there’s no surprise
bill. Images go to TinyPNG only when you press Send.

## Get started

### On a Mac

1. [Download the latest version](https://github.com/kirloi/shekel/releases/latest),
   open it, and drag Shekel to the Applications folder.
2. Open it. macOS will block it the first time, because the app isn’t signed with an
   Apple developer certificate yet.
3. Go to System Settings, Privacy & Security, and press **Open Anyway**. You only do
   this once per version.

### On Windows

1. [Download the latest version](https://github.com/kirloi/shekel/releases/latest), the file
   that ends in `.exe`, and open it.
2. Windows may say it protected your PC, because the app isn’t signed yet. Press
   **More info**, then **Run anyway**.

### On Linux

[Download](https://github.com/kirloi/shekel/releases/latest) the `.deb` for Debian and
Ubuntu, or the `.AppImage` for other systems. The AppImage has to be allowed to run as a
program first, in the file’s properties.

## Coming later

PDF, video and the rest of the Mac’s features on Windows and Linux.

Found a bug, or missing something? [Open an issue](https://github.com/kirloi/shekel/issues).

---

<sub>Curious how it works, or want to build it yourself? Read the
[technical notes](docs/TECHNICAL.md), or [those for Windows and Linux](rust/README.md). Shekel is free software under the
[GPL-3.0](LICENSE), built on MozJPEG, libpng, libwebp, pngquant, libimagequant, oxipng,
gifsicle, SVGO, FFmpeg and qpdf. It isn’t affiliated with TinyPNG or Tinify.</sub>
