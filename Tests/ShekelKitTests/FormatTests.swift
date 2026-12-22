import AVFoundation
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import ShekelKit

/// GIF, SVG, MKV and WebM.
@Suite struct FormatTests {
    static func gif(at url: URL, frames: Int = 6) {
        let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.gif.identifier as CFString, frames, nil)!
        CGImageDestinationSetProperties(destination, [
            kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: 0],
        ] as CFDictionary)
        for i in 0..<frames {
            CGImageDestinationAddImage(destination, Samples.picture(300 + i, 200).cropping(to: CGRect(x: i, y: 0, width: 300, height: 200))!, [
                kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: 0.1],
            ] as CFDictionary)
        }
        precondition(CGImageDestinationFinalize(destination))
    }

    @Test func kinds() {
        func kind(_ ext: String) -> MediaKind? { MediaKind(url: URL(fileURLWithPath: "/a.\(ext)")) }
        #expect(kind("GIF") == .gif)
        #expect(kind("svg") == .svg)
        #expect(kind("mkv") == .video)
        #expect(kind("WebM") == .video)
        #expect(kind("txt") == nil)
    }

    @Test(arguments: QualityMode.allCases)
    func gifKeepsMoving(mode: QualityMode) async throws {
        let folder = try Samples.folder(), input = folder.appending(path: "in.gif")
        Self.gif(at: input)
        var recipe = Recipe()
        recipe.mode = mode
        recipe.imageMaxSide = 150
        let outcome = try await Compressor.run(input, kind: .gif, recipe: recipe, tinyPNG: nil, work: folder)
        #expect(outcome.changed && outcome.bytes < input.fileBytes)
        let result = try ImageInput(outcome.url)
        #expect(result.frames == 6)
        #expect(result.width == 150 && result.height == 100)
        let info = CGImageSourceCopyProperties(result.source, nil) as? [CFString: Any]
        let gif = info?[kCGImagePropertyGIFDictionary] as? [CFString: Any]
        #expect(gif?[kCGImagePropertyGIFLoopCount] as? Int == 0)
    }

    static let drawing = """
        <?xml version="1.0" encoding="UTF-8"?>
        <!-- Made in SecretApp -->
        <svg xmlns="http://www.w3.org/2000/svg" xmlns:sketch="http://www.bohemiancoding.com/sketch/ns" width="100" height="100" viewBox="0 0 100 100">
          <title>A round logo</title>
          <metadata>SecretPlace</metadata>
          <symbol id="icon-unused"><path d="M 0.000000 0.000000 L 10.000000 10.000000"/></symbol>
          <g id="Page-1" sketch:type="MSPage"><g><circle cx="50.000000" cy="50.000000" r="40.123456789" fill="#ff0000"/></g></g>
        </svg>
        """

    @Test(arguments: [QualityMode.automatic, .lossless])
    func svgLooksTheSame(mode: QualityMode) async throws {
        let folder = try Samples.folder(), input = folder.appending(path: "in.svg")
        try Data(Self.drawing.utf8).write(to: input)
        var recipe = Recipe()
        recipe.mode = mode
        let outcome = try await Compressor.run(input, kind: .svg, recipe: recipe, tinyPNG: nil, work: folder)
        let text = try String(contentsOf: outcome.url, encoding: .utf8)
        #expect(outcome.changed)
        #expect(!text.contains("Secret") && !text.contains("sketch:"))
        // Used from outside the file: by name, by screen readers, and to scale.
        #expect(text.contains("icon-unused") && text.contains("A round logo") && text.contains("viewBox"))
        let before = try #require(VectorEngine.render(Data(Self.drawing.utf8), side: 256))
        let after = try #require(VectorEngine.render(Data(text.utf8), side: 256))
        #expect(Similarity.score(before, after) > 0.98)
    }

    @Test func brokenSVGFails() async throws {
        let folder = try Samples.folder(), input = folder.appending(path: "in.svg")
        try Data("<svg><g></svg".utf8).write(to: input)
        await #expect(throws: ShekelError.self) {
            try await Compressor.run(input, kind: .svg, recipe: Recipe(), tinyPNG: nil, work: folder)
        }
    }

    @Test func mkvBecomesMP4() async throws {
        let folder = try Samples.folder(), mov = folder.appending(path: "in.mov"), input = folder.appending(path: "in.mkv")
        try await Samples.video(at: mov)
        try await Samples.matroska(from: mov, to: input)
        let outcome = try await Compressor.run(input, kind: .video, recipe: Recipe(), tinyPNG: nil, work: folder)
        #expect(outcome.changed && outcome.url.pathExtension == "mp4")
        let asset = AVURLAsset(url: outcome.url)
        let track = try #require(try await asset.loadTracks(withMediaType: .video).first)
        #expect(try await track.load(.naturalSize) == CGSize(width: 640, height: 360))
        #expect(abs(try await asset.load(.duration).seconds - 2) < 0.2)
        #expect(outcome.bytes < input.fileBytes)
    }

    @Test func brokenMKVFails() async throws {
        let folder = try Samples.folder(), input = folder.appending(path: "in.webm")
        try Data("nope".utf8).write(to: input)
        await #expect(throws: ShekelError.unreadable) {
            try await Compressor.run(input, kind: .video, recipe: Recipe(), tinyPNG: nil, work: folder)
        }
    }
}
