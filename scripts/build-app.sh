#!/bin/bash
# Builds dist/Shekel.app. Run scripts/build-encoders.sh once before.
# Set SIGN_IDENTITY to a “Developer ID Application” identity for a signed build;
# without it the app gets an ad-hoc signature, good for this Mac.
set -euo pipefail
cd "$(dirname "$0")/.."
VERSION="$(cat VERSION)"
# New on every build: Finder and the Dock keep the old icon for a build they know.
BUILD="$(date +%Y%m%d.%H%M%S)"
APP="dist/Shekel.app" CONTENTS="dist/Shekel.app/Contents"
[ -x Vendor/bin/shekel-pdf ] || { echo "Run scripts/build-encoders.sh first." >&2; exit 1; }

swift build -c release --product Shekel
mkdir -p "$CONTENTS/MacOS" "$CONTENTS/Resources/encoders" "$CONTENTS/Resources/licenses"
cp .build/release/Shekel "$CONTENTS/MacOS/Shekel"
cp Vendor/bin/* "$CONTENTS/Resources/encoders/"
cp Vendor/licenses/* LICENSE "$CONTENTS/Resources/licenses/"
cp Assets/mark.png "$CONTENTS/Resources/Mark.png"
swift scripts/make-icon.swift Assets/mark.png .build/Shekel.iconset
iconutil -c icns .build/Shekel.iconset -o "$CONTENTS/Resources/AppIcon.icns"

cat > "$CONTENTS/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleName</key><string>Shekel</string>
  <key>CFBundleIdentifier</key><string>io.github.kirloi.shekel</string>
  <key>CFBundleExecutable</key><string>Shekel</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>$VERSION</string>
  <key>CFBundleVersion</key><string>$BUILD</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSApplicationCategoryType</key><string>public.app-category.graphics-design</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSHumanReadableCopyright</key><string>GPL-3.0</string>
  <key>CFBundleDocumentTypes</key><array><dict>
    <key>CFBundleTypeName</key><string>Image, PDF or video</string>
    <key>CFBundleTypeRole</key><string>Viewer</string>
    <key>LSHandlerRank</key><string>Alternate</string>
    <key>LSItemContentTypes</key><array>
      <string>public.jpeg</string><string>public.png</string><string>org.webmproject.webp</string>
      <string>public.avif</string><string>public.heic</string><string>public.tiff</string>
      <string>com.adobe.pdf</string><string>public.mpeg-4</string><string>com.apple.quicktime-movie</string>
      <string>public.folder</string>
    </array>
  </dict></array>
</dict></plist>
PLIST

IDENTITY="${SIGN_IDENTITY:--}"
OPTIONS=(--force --sign "$IDENTITY")
[ "$IDENTITY" = "-" ] || OPTIONS+=(--options runtime --timestamp)
codesign "${OPTIONS[@]}" "$CONTENTS/Resources/encoders/"*
codesign "${OPTIONS[@]}" "$APP"
codesign --verify --deep --strict "$APP"
touch "$APP"
/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f "$APP"
echo "Built $APP $VERSION"
