// Draws the app icon: a silver weight pressed between two bronze plates.
// usage: swift scripts/make-icon.swift out.iconset
import AppKit

let folder = URL(fileURLWithPath: CommandLine.arguments[1])
try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
let space = CGColorSpace(name: CGColorSpace.sRGB)!
func color(_ hex: Int) -> CGColor {
    CGColor(srgbRed: Double(hex >> 16 & 255) / 255, green: Double(hex >> 8 & 255) / 255, blue: Double(hex & 255) / 255, alpha: 1)
}

func draw(_ pixels: Int) -> CGImage {
    let c = CGContext(
        data: nil, width: pixels, height: pixels, bitsPerComponent: 8, bytesPerRow: 0, space: space,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    c.scaleBy(x: Double(pixels) / 1024, y: Double(pixels) / 1024)
    func fill(_ path: CGPath, _ top: Int, _ bottom: Int) {
        let box = path.boundingBox
        c.saveGState()
        c.addPath(path)
        c.clip()
        let gradient = CGGradient(colorsSpace: space, colors: [color(top), color(bottom)] as CFArray, locations: nil)!
        c.drawLinearGradient(gradient, start: CGPoint(x: 0, y: box.maxY), end: CGPoint(x: 0, y: box.minY), options: [])
        c.restoreGState()
    }
    func rounded(_ rect: CGRect, _ radius: Double) -> CGPath {
        CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)
    }
    // Apple's grid: an 824 pt tile inside 1024.
    fill(rounded(CGRect(x: 100, y: 100, width: 824, height: 824), 185), 0x3A3F3B, 0x1E2220)
    fill(rounded(CGRect(x: 262, y: 690, width: 500, height: 64), 32), 0xE0AF6A, 0xB07A34)
    fill(rounded(CGRect(x: 262, y: 270, width: 500, height: 64), 32), 0xB07A34, 0x85571D)
    fill(CGPath(ellipseIn: CGRect(x: 292, y: 358, width: 440, height: 308), transform: nil), 0xF4F2EC, 0xB9B8B0)
    fill(CGPath(ellipseIn: CGRect(x: 340, y: 392, width: 344, height: 240), transform: nil), 0xCFCEC6, 0xE9E7E0)
    return c.makeImage()!
}

for size in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let name = "icon_\(size)x\(size)\(scale == 2 ? "@2x" : "").png"
        let png = NSBitmapImageRep(cgImage: draw(size * scale)).representation(using: .png, properties: [:])!
        try png.write(to: folder.appending(path: name))
    }
}
