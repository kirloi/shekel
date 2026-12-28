# Changelog

## [1.6.0] - 2026-12-28

- Shekel can install its new versions. Turn on Keep Shekel up to date in Options: it looks
  once a day, and a new version goes in when you quit. Install and Restart does it at once.
  On Windows this is for the `.exe` setup, and on Linux for the `.AppImage`; the others open
  the download page.
- The switch that told you about new versions is this one now. If you had it on, new
  versions are installed too.
- This version still has to be installed by hand.

## [1.5.1] - 2026-12-27

- The Windows installers show Shekel's logo, and the setup file has its icon.
- On Linux, the .deb tells the software centre Shekel's name, description and publisher.
- Nothing changes on the Mac in this version.

## [1.5.0] - 2026-12-26

- Shekel for Windows and Linux, a first version: JPEG, PNG, WebP, AVIF, TIFF, BMP and SVG,
  with the same comparison, presets and TinyPNG as on the Mac.
- GIF, HEIC, PDF, video, the watched folder and the right-click menu are only on the Mac for now.
- Nothing changes on the Mac in this version.

## [1.4.0] - 2026-12-24

- Settings has the same cards and buttons as the rest of the app.
- Check for new versions from Settings, not only from the menu, with the answer beside the button.
- The download is a disk image, with what to do the first time written in it.

## [1.3.0] - 2026-12-22

- The main button now does the work. Adding files compresses only the selected one, to
  compare; Compress does them all, with a progress bar and Cancel. Files are written only
  after everything is compressed, so cancelling before that leaves the originals as they were.
- Replace overwrites the originals, and nothing goes to the Trash. Shekel still asks
  first, because it can't be undone. A file that changed after you added it is left alone.
- A line sweeps across the picture while it is compressed, then uncovers the result.
- The result shows in the window instead of an alert, and alerts use Shekel's red.

## [1.2.0] - 2026-12-22

- Right-click files in Finder and choose Compress with Shekel.
- Watched folder: new files in a folder you choose are compressed by themselves, into
  a folder called Compressed. Set it up in Options. It never uses TinyPNG.
- Shekel can tell you when there is a new version. It is off until you turn it on in
  Options, and Check for Updates is in the Shekel menu.
- The appearance, options and sidebar buttons moved above the sidebar.

## [1.1.0] - 2026-12-22

- GIF: smaller, still animated, and resizable.
- SVG: tidied without changing how it looks. Names, titles and icon sheets stay.
- MKV and WebM videos, saved as MP4. AV1 video needs a Mac with an M3 chip or newer.
- Runs on Intel Macs too. Video there uses a target bitrate, because constant quality
  is an Apple silicon feature.

## [1.0.2] - 2026-12-22

- The sidebar shows only the options of the selected file: an image no longer shows
  PDF and video options when the list has those too.
- The file name example follows the selected file too.
- A new README, with screenshots. The technical details moved to `docs/TECHNICAL.md`.

## [1.0.1] - 2026-12-22

- The logo with margins, on the start and welcome screens and in the README.

## [1.0.0] - 2026-12-22

- Where the files go is asked once, on the first launch, and changed in the sidebar.
- The sidebar is more compact and shows only the options of the files in the list.
- An Options button in the toolbar.
- The size options say that they only reduce, never enlarge.
- The Keychain is read only when TinyPNG is about to be used, not at launch.
- PDFs compress about three times faster.

Privacy and security:

- Images sent to TinyPNG no longer carry their metadata, such as the place a photo
  was taken.
- Videos, and rotated photos in Lossless, no longer keep the place unless Keep
  metadata is on.
- Requests are never cached on disk, and redirects are refused.
- Working copies are removed after each file, and after a crash at the next launch.
- The app no longer contains paths from the machine it was built on, and uses the
  hardened runtime.

Fixed:

- A resized WebP sent to TinyPNG came back as JPEG or PNG.

## [0.2.0] - 2026-12-22

First release.

- Compresses images, PDF and video on the Mac, with a before/after comparison.
- TinyPNG with your own key, never past the 500 free compressions a month.
- Asks first whether to replace the originals or make new files, their name and
  where they go.
- Presets, automatic, manual and lossless quality, resize and convert.
- Light and dark interface, or the same as the Mac.
