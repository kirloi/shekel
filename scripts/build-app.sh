#!/bin/bash
# Builds dist/Shekel.app. Run scripts/build-encoders.sh once before.
# Set SIGN_IDENTITY to a “Developer ID Application” identity for a signed build;
# without it the app gets an ad-hoc signature, good for this Mac.
set -euo pipefail
cd "$(dirname "$0")/.."
VERSION="$(cat VERSION)"
# New on every build: Finder and the Dock keep the old icon for a build they know.
BUILD="$(date +%Y%m%d.%H%M%S)"
# Built apart and swapped in at the end, so a running Shekel is never changed under its feet.
APP=".build/stage/$BUILD/Shekel.app" CONTENTS=".build/stage/$BUILD/Shekel.app/Contents"
[ -x Vendor/bin/ffmpeg ] && [ -f Vendor/js/svgo.js ] || { echo "Run scripts/build-encoders.sh first." >&2; exit 1; }

# One app for Apple silicon and Intel.
ARCHS=(--arch arm64 --arch x86_64)
swift build -c release --product Shekel "${ARCHS[@]}"
mkdir -p "$CONTENTS/MacOS" "$CONTENTS/Resources/encoders" "$CONTENTS/Resources/licenses"
cp "$(swift build -c release "${ARCHS[@]}" --show-bin-path)/Shekel" "$CONTENTS/MacOS/Shekel"
# Debug entries hold the paths of the machine it was built on, user name included.
strip -S -x "$CONTENTS/MacOS/Shekel"
cp Vendor/bin/* "$CONTENTS/Resources/encoders/"
cp Vendor/licenses/* LICENSE "$CONTENTS/Resources/licenses/"
cp Vendor/js/svgo.js "$CONTENTS/Resources/svgo.js"
cp Assets/icon.png "$CONTENTS/Resources/Logo.png"
swift scripts/make-icon.swift Assets/mark.png .build/Shekel.iconset
iconutil -c icns .build/Shekel.iconset -o "$CONTENTS/Resources/AppIcon.icns"

# macOS paints alerts, selections and focus rings in the app's accent colour only when
# it comes from a compiled asset catalogue.
COLOR=".build/Accent.xcassets/AccentColor.colorset"
mkdir -p "$COLOR"
cat > "$COLOR/Contents.json" <<JSON
{"colors":[{"idiom":"universal","color":{"color-space":"srgb","components":{"red":"0xE6","green":"0x2B","blue":"0x21","alpha":"1.000"}}}],"info":{"author":"xcode","version":1}}
JSON
xcrun actool .build/Accent.xcassets --compile "$CONTENTS/Resources" --platform macosx \
  --minimum-deployment-target 14.0 --accent-color AccentColor \
  --output-partial-info-plist .build/accent.plist >/dev/null

cat > "$CONTENTS/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleName</key><string>Shekel</string>
  <key>CFBundleIdentifier</key><string>io.github.kirloi.shekel</string>
  <key>CFBundleExecutable</key><string>Shekel</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>NSAccentColorName</key><string>AccentColor</string>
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
      <string>com.compuserve.gif</string><string>public.svg-image</string>
      <string>org.matroska.mkv</string><string>org.webmproject.webm</string>
      <string>public.folder</string>
    </array>
  </dict></array>
  <key>NSServices</key><array><dict>
    <key>NSMenuItem</key><dict><key>default</key><string>Compress with Shekel</string></dict>
    <key>NSMessage</key><string>compressFiles</string>
    <key>NSPortName</key><string>Shekel</string>
    <key>NSRequiredContext</key><dict/>
    <key>NSSendFileTypes</key><array>
      <string>public.image</string><string>com.adobe.pdf</string><string>public.movie</string>
      <string>org.matroska.mkv</string><string>org.webmproject.webm</string><string>public.folder</string>
    </array>
  </dict></array>
</dict></plist>
PLIST

IDENTITY="${SIGN_IDENTITY:--}"
# The hardened runtime stops other programs from loading code into Shekel to read its key.
OPTIONS=(--force --options runtime --sign "$IDENTITY")
[ "$IDENTITY" = "-" ] || OPTIONS+=(--timestamp)
codesign "${OPTIONS[@]}" "$CONTENTS/Resources/encoders/"*
codesign "${OPTIONS[@]}" "$APP"
codesign --verify --deep --strict "$APP"
if grep -rlaE "/Users/[A-Za-z0-9._-]+/" "$APP"; then
  echo "These files carry personal paths (above)" >&2; exit 1
fi

mkdir -p dist
[ ! -e dist/Shekel.app ] || mv dist/Shekel.app ".build/stage/$BUILD/previous.app"
mv "$APP" dist/Shekel.app
APP="dist/Shekel.app"
touch "$APP"
/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f "$APP"
echo "Built $APP $VERSION"
