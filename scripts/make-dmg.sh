#!/bin/bash
# Packs dist/Shekel.app into dist/Shekel-<version>.dmg, to be dragged to Applications.
# Its look comes from Assets/dmg, drawn by make-dmg-art.sh.
set -euo pipefail
cd "$(dirname "$0")/.."
NAME="Shekel"
VERSION="$(defaults read "$PWD/dist/$NAME.app/Contents/Info.plist" CFBundleShortVersionString)"
[ "$VERSION" = "$(cat VERSION)" ] || { echo "dist/$NAME.app is $VERSION: run build-app.sh first" >&2; exit 1; }
WORK=".build/dmg/$(date +%Y%m%d.%H%M%S)"
mkdir -p "$WORK/stage/.background" "$WORK/mounted"

ditto "dist/$NAME.app" "$WORK/stage/$NAME.app"
ln -s /Applications "$WORK/stage/Applications"
cp Assets/dmg/kirloi-apps.tiff "$WORK/stage/.background/"
cp Assets/dmg/layout "$WORK/stage/.DS_Store"
cp Assets/dmg/disk.icns "$WORK/stage/.VolumeIcon.icns"
hdiutil create -quiet -srcfolder "$WORK/stage" -volname "$NAME" -fs HFS+ -format UDRW "$WORK/open.dmg"
# Without this mark macOS ignores the disk's icon. It can only be made on the disk itself.
hdiutil attach -quiet -nobrowse -mountpoint "$WORK/mounted" "$WORK/open.dmg"
xcrun SetFile -a C "$WORK/mounted"
hdiutil detach -quiet "$WORK/mounted"
hdiutil convert -quiet "$WORK/open.dmg" -format ULFO -ov -o "dist/$NAME-$VERSION.dmg"
hdiutil verify -quiet "dist/$NAME-$VERSION.dmg"
echo "Made dist/$NAME-$VERSION.dmg"
