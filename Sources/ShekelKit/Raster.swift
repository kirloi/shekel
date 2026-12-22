import Accelerate
import CoreGraphics
import Foundation
import ImageIO

/// 8-bit RGBA pixels, alpha not premultiplied, upright.
struct Raster {
    let width: Int
    let height: Int
    var pixels: [UInt8]
    let hasAlpha: Bool
    let colorSpace: CGColorSpace

    static let sRGB = CGColorSpace(name: CGColorSpace.sRGB)!

    /// Draws `image` into 8-bit RGBA. Keeps its RGB colour space unless told otherwise.
    init(_ image: CGImage, colorSpace wanted: CGColorSpace? = nil) throws {
        let own = image.colorSpace.flatMap { $0.model == .rgb && $0.supportsOutput ? $0 : nil }
        let space = wanted ?? own ?? Self.sRGB
        let width = image.width, height = image.height
        var data = [UInt8](repeating: 0, count: width * height * 4)
        let opaque = [.none, .noneSkipFirst, .noneSkipLast].contains(image.alphaInfo)
        try data.withUnsafeMutableBytes { buffer in
            guard let context = CGContext(
                data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8,
                bytesPerRow: width * 4, space: space,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            else { throw ShekelError.unreadable }
            context.setBlendMode(.copy)
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            if !opaque {
                var view = vImage_Buffer(
                    data: buffer.baseAddress, height: vImagePixelCount(height),
                    width: vImagePixelCount(width), rowBytes: width * 4)
                vImageUnpremultiplyData_RGBA8888(&view, &view, vImage_Flags(kvImageNoFlags))
            }
        }
        // Many PNGs declare an alpha channel and never use it.
        let transparent = !opaque && stride(from: 3, to: data.count, by: 4).contains { data[$0] != 255 }
        self.init(width: width, height: height, pixels: data, hasAlpha: transparent, colorSpace: space)
    }

    init(width: Int, height: Int, pixels: [UInt8], hasAlpha: Bool, colorSpace: CGColorSpace) {
        self.width = width
        self.height = height
        self.pixels = pixels
        self.hasAlpha = hasAlpha
        self.colorSpace = colorSpace
    }

    var cgImage: CGImage {
        let alpha: CGImageAlphaInfo = hasAlpha ? .last : .noneSkipLast
        return CGImage(
            width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
            space: colorSpace, bitmapInfo: CGBitmapInfo(rawValue: alpha.rawValue),
            provider: CGDataProvider(data: Data(pixels) as CFData)!,
            decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
    }

    /// Binary PPM, which cjpeg reads. Transparency is flattened on white.
    func ppm() -> Data {
        var body = [UInt8](repeating: 0, count: width * height * 3)
        var out = 0
        for i in stride(from: 0, to: pixels.count, by: 4) {
            let a = Int(pixels[i + 3])
            for c in 0..<3 {
                body[out] = a == 255 ? pixels[i + c] : UInt8((Int(pixels[i + c]) * a + 255 * (255 - a) + 127) / 255)
                out += 1
            }
        }
        return Data("P6\n\(width) \(height)\n255\n".utf8) + body
    }

    /// Binary PAM with alpha, which cwebp reads.
    func pam() -> Data {
        Data("P7\nWIDTH \(width)\nHEIGHT \(height)\nDEPTH 4\nMAXVAL 255\nTUPLTYPE RGB_ALPHA\nENDHDR\n".utf8) + pixels
    }

    /// A 3 × 3 mosaic of full-resolution tiles from a large image. Quality is
    /// searched on this, because encoding 24 megapixels six times is slow. Tile
    /// sides are multiples of 16 so the seams fall on encoder block edges.
    func sample(tile: Int = 512) -> Raster {
        guard width > tile * 3, height > tile * 3 else { return self }
        let side = tile * 3
        var out = [UInt8](repeating: 0, count: side * side * 4)
        for row in 0..<3 {
            for column in 0..<3 {
                let x = (width - tile) * column / 2, y = (height - tile) * row / 2
                for line in 0..<tile {
                    let from = ((y + line) * width + x) * 4
                    let to = ((row * tile + line) * side + column * tile) * 4
                    out.replaceSubrange(to..<to + tile * 4, with: pixels[from..<from + tile * 4])
                }
            }
        }
        return Raster(width: side, height: side, pixels: out, hasAlpha: hasAlpha, colorSpace: colorSpace)
    }

    /// Luma on white, 0 to 255.
    var luma: [Float] {
        var out = [Float](repeating: 0, count: width * height)
        pixels.withUnsafeBufferPointer { p in
            for i in 0..<out.count {
                let a = Float(p[i * 4 + 3]) / 255
                let y = 0.2126 * Float(p[i * 4]) + 0.7152 * Float(p[i * 4 + 1]) + 0.0722 * Float(p[i * 4 + 2])
                out[i] = y * a + 255 * (1 - a)
            }
        }
        return out
    }
}

enum Similarity {
    /// Structural similarity (SSIM) of the worst twentieth of the picture, 0 to 1.
    /// The mean would hide a damaged face in front of a large clean sky.
    static func score(_ a: Raster, _ b: Raster) -> Double {
        guard a.width == b.width, a.height == b.height else { return 0 }
        let window = 8, step = 4
        guard a.width >= window, a.height >= window else { return a.pixels == b.pixels ? 1 : 0.9 }
        let la = a.luma, lb = b.luma, width = a.width
        let c1: Float = 6.5025, c2: Float = 58.5225, n = Float(window * window)
        var scores: [Float] = []
        scores.reserveCapacity((a.width / step) * (a.height / step))
        la.withUnsafeBufferPointer { p in
            lb.withUnsafeBufferPointer { q in
                for y in stride(from: 0, through: a.height - window, by: step) {
                    for x in stride(from: 0, through: width - window, by: step) {
                        var sa: Float = 0, sb: Float = 0, saa: Float = 0, sbb: Float = 0, sab: Float = 0
                        for j in 0..<window {
                            let row = (y + j) * width + x
                            for i in row..<row + window {
                                let u = p[i], v = q[i]
                                sa += u; sb += v; saa += u * u; sbb += v * v; sab += u * v
                            }
                        }
                        let ma = sa / n, mb = sb / n
                        let va = max(0, saa / n - ma * ma), vb = max(0, sbb / n - mb * mb), cov = sab / n - ma * mb
                        scores.append(((2 * ma * mb + c1) * (2 * cov + c2)) / ((ma * ma + mb * mb + c1) * (va + vb + c2)))
                    }
                }
            }
        }
        scores.sort()
        let worst = scores.prefix(max(1, scores.count / 20))
        return Double(worst.reduce(0, +)) / Double(worst.count)
    }
}
