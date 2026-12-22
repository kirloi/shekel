import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// An image file as found on disk.
struct ImageInput {
    let url: URL
    let source: CGImageSource
    let format: ImageFormat?
    let frames: Int
    let width: Int
    let height: Int
    let orientation: Int

    init(_ url: URL) throws {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let info = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = info[kCGImagePropertyPixelWidth] as? Int,
              let height = info[kCGImagePropertyPixelHeight] as? Int
        else { throw ShekelError.unreadable }
        self.url = url
        self.source = source
        self.width = width
        self.height = height
        // The type comes from the content: a PNG named .jpg must not reach jpegtran.
        format = (CGImageSourceGetType(source) as String?).flatMap { UTType($0) }.flatMap { ImageFormat(type: $0) }
        frames = CGImageSourceGetCount(source)
        orientation = info[kCGImagePropertyOrientation] as? Int ?? 1
    }

    func needsResize(_ maxSide: Int?) -> Bool { maxSide.map { max(width, height) > $0 } ?? false }

    /// Decoded, upright and no larger than `maxSide`.
    func image(maxSide: Int?) throws -> CGImage {
        let resize = needsResize(maxSide)
        if orientation == 1, !resize {
            guard let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { throw ShekelError.unreadable }
            return image
        }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: resize ? maxSide! : max(width, height),
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
        else { throw ShekelError.unreadable }
        return image
    }
}

/// Compresses images on this Mac.
struct ImageEngine {
    let work: URL

    /// Lowest similarity that still counts as “looks the same”. Chosen on real
    /// photos: detailed ones land near JPEG quality 88, ordinary ones near 80.
    static let target = 0.92

    func compress(_ input: ImageInput, recipe: Recipe) async throws -> URL {
        if input.frames > 1, input.format != .heic {
            guard input.format == .png, recipe.imageFormat ?? .png == .png, !input.needsResize(recipe.imageMaxSide)
            else { throw ShekelError.animated }
            return try await oxipng(input.url, keepMetadata: recipe.keepMetadata)
        }

        let format = recipe.imageFormat ?? input.format ?? .png
        let untouched = format == input.format && input.orientation == 1 && !input.needsResize(recipe.imageMaxSide)

        if format == .png {
            return try await png(input, recipe: recipe, untouched: untouched)
        }
        if format == .jpeg, input.format == .jpeg, recipe.mode == .lossless, !input.needsResize(recipe.imageMaxSide) {
            return try await losslessJPEG(input, keepMetadata: recipe.keepMetadata)
        }
        // These have no lossless rewrite here, and a second lossy pass isn't what was asked for.
        if untouched, recipe.mode == .lossless { return input.url }

        // cwebp can't take a profile with raw pixels, so WebP goes out as sRGB.
        let raster = try Raster(
            input.image(maxSide: recipe.imageMaxSide), colorSpace: format == .webp ? Raster.sRGB : nil)
        let result: URL
        switch recipe.mode {
        case .lossless:
            result = try await encode(raster, format, quality: format == .webp ? 100 : 95, lossless: true)
        case .manual:
            result = try await encode(raster, format, quality: recipe.quality)
        case .automatic:
            result = try await encode(raster, format, quality: searchQuality(raster, format))
        }
        return recipe.keepMetadata ? copyMetadata(from: input, to: result, format: format) : result
    }

    // MARK: Quality search

    /// Binary search for the lowest quality that still passes `target`.
    private func searchQuality(_ raster: Raster, _ format: ImageFormat) async throws -> Int {
        let sample = raster.sample()
        // The floor is for smooth skies: they score well even when they start to band.
        var low = format == .avif || format == .heic ? 44 : 59, high = 95
        while high - low > 3 {
            let middle = (low + high) / 2
            let file = try await encode(sample, format, quality: middle)
            defer { try? FileManager.default.removeItem(at: file) }
            if try similarity(sample, file) >= Self.target { high = middle } else { low = middle }
        }
        return high
    }

    private func similarity(_ raster: Raster, _ file: URL) throws -> Double {
        let decoded = try ImageInput(file).image(maxSide: nil)
        return Similarity.score(raster, try Raster(decoded, colorSpace: raster.colorSpace))
    }

    // MARK: Encoders

    private func file(_ ext: String) -> URL { work.appending(path: "\(UUID().uuidString).\(ext)") }

    private func encode(
        _ raster: Raster, _ format: ImageFormat, quality: Int, lossless: Bool = false
    ) async throws -> URL {
        let output = file(format.fileExtension)
        switch format {
        case .jpeg:
            let pixels = file("ppm")
            try raster.ppm().write(to: pixels)
            defer { try? FileManager.default.removeItem(at: pixels) }
            var arguments = ["-quality", "\(quality)"]
            let profile = file("icc")
            defer { try? FileManager.default.removeItem(at: profile) }
            if raster.colorSpace.name != CGColorSpace.sRGB, let icc = raster.colorSpace.copyICCData() as Data? {
                try icc.write(to: profile)
                arguments += ["-icc", profile.path]
            }
            try await Toolbox.run("cjpeg", arguments + ["-outfile", output.path, pixels.path])
        case .webp:
            let pixels = file("pam")
            try raster.pam().write(to: pixels)
            defer { try? FileManager.default.removeItem(at: pixels) }
            let mode = lossless ? ["-lossless", "-z", "7"] : ["-q", "\(quality)", "-m", "6", "-sharp_yuv"]
            try await Toolbox.run("cwebp", ["-quiet", "-mt"] + mode + [pixels.path, "-o", output.path])
        case .avif, .heic, .png:
            try write(raster.cgImage, to: output, format: format, quality: Double(quality) / 100)
        }
        return output
    }

    private func write(_ image: CGImage, to url: URL, format: ImageFormat, quality: Double) throws {
        let options = [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary
        guard let destination = CGImageDestinationCreateWithURL(
            url as CFURL, format.type.identifier as CFString, 1, nil)
        else { throw ShekelError.toolFailed("ImageIO", "macOS can’t write \(format.label) here") }
        CGImageDestinationAddImage(destination, image, options)
        guard CGImageDestinationFinalize(destination) else {
            throw ShekelError.toolFailed("ImageIO", "\(format.label) couldn’t be written")
        }
    }

    private func png(_ input: ImageInput, recipe: Recipe, untouched: Bool) async throws -> URL {
        var base = input.url
        if !untouched {
            base = file("png")
            try write(input.image(maxSide: recipe.imageMaxSide), to: base, format: .png, quality: 1)
        }
        if recipe.mode != .lossless {
            let reduced = file("png")
            // 98 and 99: the palette can't reach the quality asked for, or it came out larger.
            let range = recipe.mode == .manual ? "0-\(recipe.quality)" : "70-95"
            let code = try await Toolbox.run(
                "pngquant",
                ["--quality=\(range)", "--speed", "3", "--skip-if-larger", "--output", reduced.path, base.path],
                accepting: [0, 98, 99])
            if code == 0 {
                let raster = try Raster(ImageInput(base).image(maxSide: nil))
                let accepted = try recipe.mode == .manual || similarity(raster, reduced) >= Self.target
                if accepted { base = reduced }
            }
        }
        return try await oxipng(base, keepMetadata: recipe.keepMetadata)
    }

    private func oxipng(_ input: URL, keepMetadata: Bool) async throws -> URL {
        let output = file("png")
        // “safe” keeps the chunks that change how the image looks, the colour profile included.
        try await Toolbox.run(
            "oxipng", ["-o", "3", "--strip", keepMetadata ? "none" : "safe", "--out", output.path, input.path])
        return output
    }

    private func losslessJPEG(_ input: ImageInput, keepMetadata: Bool) async throws -> URL {
        let output = file("jpg")
        let copy = keepMetadata ? "all" : "icc"
        try await Toolbox.run(
            "jpegtran", ["-copy", copy, "-optimize", "-progressive", "-outfile", output.path, input.url.path])
        guard !keepMetadata, input.orientation != 1 else { return output }

        // Without it a rotated photo would show on its side, so the orientation goes
        // back in, alone: the rest of the EXIF can hold the place.
        let metadata = CGImageMetadataCreateMutable()
        CGImageMetadataSetValueMatchingImageProperty(
            metadata, kCGImagePropertyTIFFDictionary, kCGImagePropertyTIFFOrientation, input.orientation as CFNumber)
        let turned = file("jpg")
        guard let source = CGImageSourceCreateWithURL(output as CFURL, nil),
              let destination = CGImageDestinationCreateWithURL(
                turned as CFURL, ImageFormat.jpeg.type.identifier as CFString, 1, nil),
              CGImageDestinationCopyImageSource(
                destination, source, [kCGImageDestinationMetadata: metadata] as CFDictionary, nil)
        else { throw ShekelError.toolFailed("ImageIO", "the photo’s orientation couldn’t be written") }
        return turned
    }

    /// Adds the original's metadata without encoding the pixels again. macOS can't
    /// do this for WebP; there, and on any failure, the file goes out without it.
    private func copyMetadata(from input: ImageInput, to file: URL, format: ImageFormat) -> URL {
        guard format != .webp,
              let metadata = CGImageSourceCopyMetadataAtIndex(input.source, 0, nil),
              let mutable = CGImageMetadataCreateMutableCopy(metadata),
              let source = CGImageSourceCreateWithURL(file as CFURL, nil)
        else { return file }
        // The pixels are already upright.
        CGImageMetadataSetValueMatchingImageProperty(
            mutable, kCGImagePropertyTIFFDictionary, kCGImagePropertyTIFFOrientation, 1 as CFNumber)
        let output = self.file(format.fileExtension)
        guard let destination = CGImageDestinationCreateWithURL(
            output as CFURL, format.type.identifier as CFString, 1, nil)
        else { return file }
        let options = [kCGImageDestinationMetadata: mutable] as CFDictionary
        return CGImageDestinationCopyImageSource(destination, source, options, nil) ? output : file
    }

    /// What to send to TinyPNG: never the file itself, but a copy without its metadata,
    /// because a photo's EXIF can hold where it was taken and with which camera.
    /// Resizing here is free; asking TinyPNG costs a credit.
    func tinyPNGUpload(_ input: ImageInput, recipe: Recipe) async throws -> (file: URL, format: ImageFormat) {
        if input.frames > 1, input.format != .heic { throw ShekelError.animated }
        if input.orientation == 1, !input.needsResize(recipe.imageMaxSide) {
            switch input.format {
            case .jpeg: return (try await losslessJPEG(input, keepMetadata: false), .jpeg)
            case .png:
                let output = file("png")
                try await Toolbox.run("oxipng", ["-o", "0", "--strip", "safe", "--out", output.path, input.url.path])
                return (output, .png)
            case .webp:
                if let clean = WebPMetadata.removed(from: try Data(contentsOf: input.url)) {
                    let output = file("webp")
                    try clean.write(to: output)
                    return (output, .webp)
                }
            case .avif, .heic, nil: break
            }
        }
        // AVIF can't be cleaned in place, so it goes as new pixels, like any resized,
        // rotated or unsupported file. For AVIF that costs the conversion credit.
        let raster = try Raster(input.image(maxSide: recipe.imageMaxSide), colorSpace: Raster.sRGB)
        let format: ImageFormat = raster.hasAlpha || input.format == .png || input.format == .avif ? .png : .jpeg
        let output = file(format.fileExtension)
        try write(raster.cgImage, to: output, format: format, quality: 1)
        return (output, format)
    }
}

/// Removes the EXIF and XMP chunks of a WebP file, a plain list of tagged chunks.
enum WebPMetadata {
    /// `nil` if the data isn't a well-formed WebP file.
    static func removed(from data: Data) -> Data? {
        let bytes = [UInt8](data)
        func tag(_ at: Int) -> String { String(decoding: bytes[at..<at + 4], as: UTF8.self) }
        func size(_ at: Int) -> Int { (0..<4).reduce(0) { $0 | Int(bytes[at + $1]) << (8 * $1) } }
        guard bytes.count > 12, tag(0) == "RIFF", tag(8) == "WEBP" else { return nil }

        var chunks: [UInt8] = [], at = 12
        while at + 8 <= bytes.count {
            let end = at + 8 + size(at + 4), padded = min(end + (end - at) % 2, bytes.count)
            guard end <= bytes.count else { return nil }
            var chunk = Array(bytes[at..<padded])
            switch tag(at) {
            case "EXIF", "XMP ": chunk = []
            // The header announces them: bit 3 is EXIF, bit 2 is XMP.
            case "VP8X" where chunk.count > 8: chunk[8] &= ~0b1100
            default: break
            }
            chunks += chunk
            at = padded
        }
        let total = chunks.count + 4
        let length = (0..<4).map { UInt8(total >> (8 * $0) & 255) }
        return Data(bytes[0..<4] + length + bytes[8..<12] + chunks)
    }
}
