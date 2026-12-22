import AVFoundation
import Foundation
import ImageIO
import Testing
@testable import ShekelKit

/// Files must not carry where or with what they were made, unless asked.
@Suite struct PrivacyTests {
    static let private_: [CFString: Any] = [
        kCGImagePropertyGPSDictionary: [
            kCGImagePropertyGPSLatitude: 38.7, kCGImagePropertyGPSLatitudeRef: "N",
            kCGImagePropertyGPSLongitude: 9.1, kCGImagePropertyGPSLongitudeRef: "W",
        ],
        kCGImagePropertyExifDictionary: [kCGImagePropertyExifLensModel: "SecretLens"],
    ]

    /// Both ways of looking: what macOS reads, and the raw bytes.
    static func leaks(_ url: URL) throws -> Bool {
        let info = CGImageSourceCopyPropertiesAtIndex(try ImageInput(url).source, 0, nil) as? [CFString: Any]
        let bytes = try Data(contentsOf: url)
        return info?[kCGImagePropertyGPSDictionary] != nil || bytes.range(of: Data("SecretLens".utf8)) != nil
    }

    static func sample(_ format: ImageFormat, in folder: URL, orientation: Int = 1) async throws -> URL {
        let url = folder.appending(path: "private-\(orientation).\(format.fileExtension)")
        var properties = private_
        properties[kCGImagePropertyOrientation] = orientation
        if format == .webp {
            let jpeg = folder.appending(path: "source.jpg")
            Samples.write(Samples.picture(300, 200), .jpeg, to: jpeg, properties: properties)
            try await Toolbox.run("cwebp", ["-quiet", "-metadata", "all", jpeg.path, "-o", url.path])
        } else {
            Samples.write(Samples.picture(300, 200), format, to: url, properties: properties)
        }
        return url
    }

    @Test(arguments: [ImageFormat.jpeg, .png, .avif, .heic], [QualityMode.automatic, .lossless])
    func resultsCarryNoPlace(format: ImageFormat, mode: QualityMode) async throws {
        let folder = try Samples.folder()
        // macOS doesn't write a rotation into AVIF, so there is no such file to test with.
        for orientation in format == .avif ? [1] : [1, 6] {
            let input = try await Self.sample(format, in: folder, orientation: orientation)
            #expect(try Self.leaks(input))
            var recipe = Recipe()
            recipe.mode = mode
            let outcome = try await Compressor.run(input, kind: .image, recipe: recipe, tinyPNG: nil, work: folder)
            guard outcome.changed else { continue }
            #expect(try !Self.leaks(outcome.url))
            let result = try ImageInput(outcome.url), sideways = result.orientation >= 5
            #expect((sideways ? result.height : result.width) == (orientation == 6 ? 200 : 300))
        }
    }

    @Test(arguments: ImageFormat.allCases)
    func uploadsCarryNoPlace(format: ImageFormat) async throws {
        let folder = try Samples.folder()
        let sent = Sent()
        let client = TinyPNG(key: "test") { request in
            if let body = request.httpBody, !body.isEmpty, request.url!.path == "/shrink" { sent.data = body }
            return (Data("ok".utf8), HTTPURLResponse(
                url: request.url!, statusCode: 200, httpVersion: nil,
                headerFields: ["Compression-Count": "1", "Location": "https://api.tinify.com/output/a"])!)
        }
        var recipe = Recipe()
        recipe.imageEngine = .tinyPNG
        for orientation in format == .webp ? [1] : [1, 6] {
            let input = try await Self.sample(format, in: folder, orientation: orientation)
            if format != .webp { #expect(try Self.leaks(input)) }
            let outcome = try await Compressor.run(input, kind: .image, recipe: recipe, tinyPNG: client, work: folder)
            #expect(outcome.url.pathExtension == (format == .heic ? "jpg" : format.fileExtension))
            let upload = folder.appending(path: "upload")
            try #require(sent.data).write(to: upload)
            #expect(try !Self.leaks(upload))
            #expect(try ImageInput(upload).orientation == 1)
        }
    }

    final class Sent: @unchecked Sendable { var data: Data? }

    @Test func webPChunksAreRemoved() throws {
        func chunk(_ tag: String, _ body: [UInt8]) -> [UInt8] {
            Array(tag.utf8) + [UInt8(body.count), 0, 0, 0] + body + (body.count % 2 == 1 ? [0] : [])
        }
        func file(_ chunks: [UInt8]) -> Data { Data(Array("RIFF".utf8) + [UInt8(chunks.count + 4), 0, 0, 0] + Array("WEBP".utf8) + chunks) }
        let header: [UInt8] = [0b11100, 0, 0, 0, 1, 0, 0, 1, 0, 0]
        let clean: [UInt8] = [0b10000, 0, 0, 0, 1, 0, 0, 1, 0, 0]
        let dirty = file(chunk("VP8X", header) + chunk("VP8 ", [1, 2, 3]) + chunk("EXIF", [9, 9, 9]) + chunk("XMP ", [8, 8]))
        #expect(WebPMetadata.removed(from: dirty) == file(chunk("VP8X", clean) + chunk("VP8 ", [1, 2, 3])))
        #expect(WebPMetadata.removed(from: Data("RIFFxxxxWEBPVP8 \u{7f}\u{7f}\u{7f}\u{7f}".utf8)) == nil)
        #expect(WebPMetadata.removed(from: Data([1, 2])) == nil)
    }

    @Test func videoCarriesThePlaceOnlyWhenAsked() async throws {
        let folder = try Samples.folder(), plain = folder.appending(path: "plain.mov"), input = folder.appending(path: "in.mov")
        try await Samples.video(at: plain)
        let place = AVMutableMetadataItem()
        place.identifier = .quickTimeMetadataLocationISO6709
        place.value = "+38.7000-009.1000/" as NSString
        let export = try #require(AVAssetExportSession(asset: AVURLAsset(url: plain), presetName: AVAssetExportPresetPassthrough))
        export.metadata = [place]
        export.outputURL = input
        export.outputFileType = .mov
        await export.export()
        for keep in [false, true] {
            var recipe = Recipe()
            recipe.keepMetadata = keep
            let outcome = try await Compressor.run(input, kind: .video, recipe: recipe, tinyPNG: nil, work: folder)
            let bytes = try Data(contentsOf: outcome.url)
            let found = bytes.range(of: Data("+38.7000".utf8)) != nil
            #expect(found == keep)
        }
    }

    @Test func nothingIsLeftBehind() async throws {
        let folder = try Samples.folder(), work = folder.appending(path: "work")
        let good = folder.appending(path: "in.png"), bad = folder.appending(path: "bad.jpg")
        Samples.write(Samples.picture(300, 200), .png, to: good)
        try Data("nope".utf8).write(to: bad)
        let outcome = try await Compressor.run(good, kind: .image, recipe: Recipe(), tinyPNG: nil, work: work)
        _ = try? await Compressor.run(bad, kind: .image, recipe: Recipe(), tinyPNG: nil, work: work)
        #expect(try FileManager.default.contentsOfDirectory(atPath: work.path) == [outcome.url.lastPathComponent])
    }
}
