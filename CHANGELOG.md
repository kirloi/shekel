# Changelog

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
