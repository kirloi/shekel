#!/bin/bash
# Draws what the disk image shows, in Assets/dmg: its icon, its background and the places of
# things in the window. Run it again only when one of them changes. Finder lays the window out,
# so a window opens for a moment and macOS may ask to let the terminal control Finder.
set -euo pipefail
cd "$(dirname "$0")/.."
NAME="Shekel"
WORK=".build/dmg-art/$(date +%Y%m%d.%H%M%S)"
# The picture has a name of its own: Finder looks for it by name, and would take the one of another disk that is open.
mkdir -p "$WORK/icon.iconset" "$WORK/stage/.background"

swift - "$NAME" "$WORK" <<'SWIFT'
import SwiftUI

let name = CommandLine.arguments[1], work = URL(filePath: CommandLine.arguments[2])
let mark = NSImage(contentsOfFile: "Assets/dmg/kirloi.svg")!
let header = NSImage(contentsOfFile: "Assets/dmg/header.svg")!
// kirloi's own. Over a picture Finder writes the names in black, which reads well on it.
let red = Color(.sRGB, red: 1, green: 0, blue: 0x2B / 255)
let ink = Color(.sRGB, red: 0x1D / 255, green: 0x1D / 255, blue: 0x1F / 255)

// The window's size without its title, and the places of things in it, from dmg-visuals.sketch.
struct Background: View {
    var body: some View {
        ZStack(alignment: .topLeading) {
            red
            Color.white.frame(height: 142)
            Image(nsImage: header).resizable().frame(width: 820, height: 142)
            Image(systemName: "arrow.right").font(.system(size: 40, weight: .light)).foregroundStyle(.white)
                .position(x: 399, y: 262)
            VStack(alignment: .leading, spacing: 6) {
                Text("The first time you open it").font(.system(size: 16, weight: .bold))
                Text("macOS will say it can’t check \(name). Close the message, then go to System Settings, Privacy & Security, and press **Open Anyway**. You do this once per version.")
                    .font(.system(size: 14.5)).lineSpacing(3).fixedSize(horizontal: false, vertical: true)
            }
            .foregroundStyle(ink)
            .padding(.horizontal, 18)
            .frame(width: 662, height: 100, alignment: .leading)
            .background(.white, in: .rect(cornerRadius: 16))
            .offset(x: 68, y: 379)
        }
        .frame(width: 820, height: 527)
        .environment(\.colorScheme, .light)
    }
}

struct DiskIcon: View {
    var body: some View {
        Image(nsImage: mark).resizable().scaledToFit().frame(height: 460)
            .frame(width: 824, height: 824)
            .background(red, in: .rect(cornerRadius: 185, style: .continuous))
            .frame(width: 1024, height: 1024)
    }
}

@MainActor func write(_ view: some View, scale: Double, to path: String) {
    let renderer = ImageRenderer(content: view)
    renderer.scale = scale
    let rep = NSBitmapImageRep(cgImage: renderer.cgImage!)
    rep.size = NSSize(width: Double(rep.pixelsWide) / max(scale, 1), height: Double(rep.pixelsHigh) / max(scale, 1))
    try! rep.representation(using: .png, properties: [:])!.write(to: work.appending(path: path))
}

MainActor.assumeIsolated {
    write(Background(), scale: 1, to: "background.png")
    write(Background(), scale: 2, to: "background@2x.png")
    for size in [16, 32, 128, 256, 512] {
        write(DiskIcon(), scale: Double(size) / 1024, to: "icon.iconset/icon_\(size)x\(size).png")
        write(DiskIcon(), scale: Double(size) / 512, to: "icon.iconset/icon_\(size)x\(size)@2x.png")
    }
}
SWIFT
iconutil -c icns "$WORK/icon.iconset" -o Assets/dmg/disk.icns
tiffutil -cathidpicheck "$WORK/background.png" "$WORK/background@2x.png" -out Assets/dmg/kirloi-apps.tiff

# An image with nothing but stand-ins, for Finder to arrange. Its own path ends up in the
# layout, so it is made where the path says nothing about this Mac.
[ ! -e "/Volumes/$NAME" ] || { echo "Eject $NAME first" >&2; exit 1; }
PLACE="$(mktemp -d /private/tmp/dmg.XXXXXX)"
cp Assets/dmg/kirloi-apps.tiff "$WORK/stage/.background/"
mkdir "$WORK/stage/$NAME.app"
ln -s /Applications "$WORK/stage/Applications"
hdiutil create -quiet -srcfolder "$WORK/stage" -volname "$NAME" -fs HFS+ -format UDRW "$PLACE/$NAME.dmg"
hdiutil attach -quiet -noautoopen "$PLACE/$NAME.dmg"
osascript <<APPLESCRIPT
tell application "Finder" to tell disk "$NAME"
    open
    tell container window
        set current view to icon view
        set toolbar visible to false
        set statusbar visible to false
        set bounds to {300, 200, 1120, 759}
    end tell
    tell icon view options of container window
        set arrangement to not arranged
        set icon size to 128
        set text size to 14
        set background picture to POSIX file "/Volumes/$NAME/.background/kirloi-apps.tiff"
    end tell
    set position of item "$NAME.app" to {229, 260}
    set position of item "Applications" to {568, 260}
    update without registering applications
    delay 2
    close
end tell
APPLESCRIPT
sync
for _ in 1 2 3 4 5 6 7 8 9 10; do [ -s "/Volumes/$NAME/.DS_Store" ] && break; sleep 1; done
# Finder also notes which disk of this Mac the image was on, and whether tabs were in view:
# nobody needs to know the first, and the second takes room from the window.
python3 - "/Volumes/$NAME/.DS_Store" Assets/dmg/layout <<'PYTHON'
import plistlib, re, sys
data = bytearray(open(sys.argv[1], "rb").read())
data = bytearray(re.sub(rb"[0-9A-F]{8}(-[0-9A-F]{4}){3}-[0-9A-F]{12}", b"00000000-0000-0000-0000-000000000000", data))
at = 0
while (at := data.find(b"bwspblob", at)) >= 0:
    start = at + 12
    plist = data[start:start + int.from_bytes(data[at + 8:start], "big")]
    if plistlib.loads(plist).get("ShowTabView"):
        # The only true in it: turned over in place, so that nothing else moves.
        for i in (i for i, byte in enumerate(plist) if byte == 9):
            tried = plist[:i] + b"\x08" + plist[i + 1:]
            try:
                read = plistlib.loads(tried)
            except Exception:
                continue
            if read == {**plistlib.loads(plist), "ShowTabView": False}:
                data[start:start + len(plist)] = tried
                break
        else:
            sys.exit("The tab bar can't be turned off in the layout")
    at = start
open(sys.argv[2], "wb").write(data)
PYTHON
hdiutil detach -quiet "/Volumes/$NAME"
echo "Drew Assets/dmg"
