import AVFoundation
import Foundation
import ImageIO
import PDFKit
import Testing
@testable import ShekelKit

@Suite struct ImageTests {
    @Test(arguments: ImageFormat.allCases)
    func automaticIsSmallerAndLooksTheSame(format: ImageFormat) async throws {
        let folder = try Samples.folder(), input = folder.appending(path: "in.\(format.fileExtension)")
        let picture = Samples.picture(700, 500)
        if format == .webp {
            // macOS reads WebP but doesn't write it.
            Samples.write(picture, .png, to: folder.appending(path: "in.png"))
            try await Toolbox.run("cwebp", ["-quiet", "-q", "100", folder.appending(path: "in.png").path, "-o", input.path])
        } else {
            Samples.write(picture, format, to: input)
        }
        let outcome = try await Compressor.run(input, kind: .image, recipe: Recipe(), tinyPNG: nil, work: folder)
        #expect(outcome.bytes <= input.fileBytes)
        let result = try ImageInput(outcome.url)
        #expect(result.format == format)
        #expect(result.width == 700 && result.height == 500)
        let before = try Raster(ImageInput(input).image(maxSide: nil))
        #expect(try Similarity.score(before, Raster(result.image(maxSide: nil))) > 0.9)
    }

    @Test func losslessKeepsEveryPixel() async throws {
        let folder = try Samples.folder()
        var recipe = Recipe()
        recipe.mode = .lossless
        for format in [ImageFormat.png, .jpeg] {
            let input = folder.appending(path: "in.\(format.fileExtension)")
            Samples.write(Samples.picture(400, 300), format, to: input)
            let outcome = try await Compressor.run(input, kind: .image, recipe: recipe, tinyPNG: nil, work: folder)
            #expect(outcome.changed)
            let a = try Raster(ImageInput(input).image(maxSide: nil)), b = try Raster(ImageInput(outcome.url).image(maxSide: nil))
            #expect(a.pixels == b.pixels)
        }
    }

    @Test func rotatedPhotoComesOutUpright() async throws {
        let folder = try Samples.folder(), input = folder.appending(path: "in.jpg")
        Samples.write(Samples.picture(600, 400), .jpeg, to: input, properties: [kCGImagePropertyOrientation: 6])
        for keep in [false, true] {
            var recipe = Recipe()
            recipe.keepMetadata = keep
            let outcome = try await Compressor.run(input, kind: .image, recipe: recipe, tinyPNG: nil, work: folder)
            let result = try ImageInput(outcome.url)
            #expect(result.width == 400 && result.height == 600 && result.orientation == 1)
        }
    }

    @Test func resizeAndConvertKeepTransparency() async throws {
        let folder = try Samples.folder(), input = folder.appending(path: "in.png")
        Samples.write(Samples.picture(800, 400, alpha: true), .png, to: input)
        for format in [ImageFormat.webp, .avif, .png] {
            var recipe = Recipe()
            recipe.imageMaxSide = 200
            recipe.imageFormat = format
            let outcome = try await Compressor.run(input, kind: .image, recipe: recipe, tinyPNG: nil, work: folder)
            let result = try ImageInput(outcome.url)
            #expect(result.format == format && result.width == 200 && result.height == 100)
            #expect(try Raster(result.image(maxSide: nil)).hasAlpha)
        }
    }

    @Test func similarityOrdersDamage() async throws {
        let picture = try Raster(Samples.picture(400, 400))
        #expect(Similarity.score(picture, picture) > 0.9999)
        var damaged = picture
        for i in stride(from: 0, to: damaged.pixels.count / 8, by: 4) { damaged.pixels[i + 1] = 128 }
        #expect(Similarity.score(picture, damaged) < 0.7)
    }

    @Test func brokenFileSaysSo() async throws {
        let folder = try Samples.folder(), input = folder.appending(path: "in.jpg")
        try Data("not a picture".utf8).write(to: input)
        await #expect(throws: ShekelError.unreadable) {
            _ = try await Compressor.run(input, kind: .image, recipe: Recipe(), tinyPNG: nil, work: folder)
        }
    }

    @Test func metadataIsKeptOnlyWhenAsked() async throws {
        let folder = try Samples.folder(), input = folder.appending(path: "in.jpg")
        Samples.write(Samples.picture(500, 400), .jpeg, to: input, properties: [
            kCGImagePropertyExifDictionary: [kCGImagePropertyExifLensModel: "Test lens"],
        ])
        for keep in [false, true] {
            var recipe = Recipe()
            recipe.keepMetadata = keep
            let outcome = try await Compressor.run(input, kind: .image, recipe: recipe, tinyPNG: nil, work: folder)
            let info = CGImageSourceCopyPropertiesAtIndex(try ImageInput(outcome.url).source, 0, nil) as? [CFString: Any]
            let exif = info?[kCGImagePropertyExifDictionary] as? [CFString: Any]
            #expect((exif?[kCGImagePropertyExifLensModel] as? String == "Test lens") == keep)
        }
    }
}

@Suite struct PDFTests {
    @Test func imagesShrinkAndTheRestStays() async throws {
        let folder = try Samples.folder(), input = folder.appending(path: "in.pdf")
        Samples.pdf(at: input)
        let outcome = try await Compressor.run(input, kind: .pdf, recipe: Recipe(), tinyPNG: nil, work: folder)
        #expect(outcome.changed && outcome.bytes < input.fileBytes / 2)
        let page = try #require(PDFDocument(url: outcome.url)?.page(at: 0))
        #expect(page.string?.contains("Shekel keeps text") == true)
        #expect(page.annotations.contains { $0.url?.host() == "example.com" })
    }

    @Test func protectedFileIsRefused() async throws {
        let folder = try Samples.folder(), plain = folder.appending(path: "in.pdf")
        Samples.pdf(at: plain)
        for options in [[PDFDocumentWriteOption.userPasswordOption: "a", .ownerPasswordOption: "b"], [.ownerPasswordOption: "b"]] {
            let locked = folder.appending(path: "\(UUID().uuidString).pdf")
            #expect(PDFDocument(url: plain)!.write(to: locked, withOptions: options))
            await #expect(throws: ShekelError.pdfEncrypted) {
                _ = try await Compressor.run(locked, kind: .pdf, recipe: Recipe(), tinyPNG: nil, work: folder)
            }
        }
    }
}

@Suite struct VideoTests {
    @Test func shrinksResizesAndKeepsSound() async throws {
        let folder = try Samples.folder(), input = folder.appending(path: "in.mov")
        try await Samples.video(at: input)
        for codec in VideoCodec.allCases {
            var recipe = Recipe()
            recipe.videoCodec = codec
            recipe.videoMaxShortSide = 180
            let outcome = try await Compressor.run(input, kind: .video, recipe: recipe, tinyPNG: nil, work: folder)
            #expect(outcome.changed)
            let asset = AVURLAsset(url: outcome.url)
            let video = try #require(try await asset.loadTracks(withMediaType: .video).first)
            #expect(try await video.load(.naturalSize) == CGSize(width: 320, height: 180))
            #expect(abs(try await asset.load(.duration).seconds - 2) < 0.1)
            #expect(try await asset.loadTracks(withMediaType: .audio).count == 1)
        }
    }

    @Test func removesSoundWhenAsked() async throws {
        let folder = try Samples.folder(), input = folder.appending(path: "in.mov")
        try await Samples.video(at: input)
        var recipe = Recipe()
        recipe.removeAudio = true
        let outcome = try await Compressor.run(input, kind: .video, recipe: recipe, tinyPNG: nil, work: folder)
        #expect(try await AVURLAsset(url: outcome.url).loadTracks(withMediaType: .audio).isEmpty)
    }
}

@Suite struct SaverTests {
    @Test func neverOverwrites() throws {
        let folder = try Samples.folder(), original = folder.appending(path: "photo.jpeg"), result = folder.appending(path: "r.jpg")
        Samples.write(Samples.picture(60, 60), .jpeg, to: original)
        Samples.write(Samples.picture(40, 40), .jpeg, to: result)
        let first = try Saver.save(result, original: original, mode: .beside, folder: nil)
        let second = try Saver.save(result, original: original, mode: .beside, folder: nil)
        #expect(first.lastPathComponent == "photo-compact.jpeg")
        #expect(second.lastPathComponent == "photo-compact 2.jpeg")
        #expect(FileManager.default.fileExists(atPath: original.path))
    }

    @Test func patternNamesNewFiles() throws {
        #expect(NamePattern("web-{name}").name(for: "photo") == "web-photo")
        #expect(NamePattern("Holiday").name(for: "photo") == "Holiday")
        #expect(NamePattern("../../{name}").name(for: "photo") == "photo")
        #expect(NamePattern("  ").name(for: "photo") == "photo")

        let folder = try Samples.folder(), original = folder.appending(path: "photo.jpg")
        Samples.write(Samples.picture(40, 40), .jpeg, to: original)
        let names = try (0..<2).map { _ in
            try Saver.save(original, original: original, mode: .folder, folder: folder, pattern: NamePattern("Holiday"))
                .lastPathComponent
        }
        #expect(names == ["Holiday.jpg", "Holiday 2.jpg"])
    }

    @Test func replaceTakesTheOriginalsName() throws {
        let folder = try Samples.folder(), original = folder.appending(path: "shekel-test-\(UUID().uuidString).jpg")
        let result = folder.appending(path: "r.jpg")
        Samples.write(Samples.picture(60, 60), .jpeg, to: original)
        Samples.write(Samples.picture(40, 40), .jpeg, to: result)
        let saved = try Saver.save(result, original: original, mode: .replace, folder: nil)
        #expect(saved.path == original.path)
        #expect(saved.fileBytes == result.fileBytes)
    }

    @Test func replaceLeavesNothingElse() throws {
        let folder = try Samples.folder(), home = folder.appending(path: "home"), files = FileManager.default
        try files.createDirectory(at: home, withIntermediateDirectories: true)
        let original = home.appending(path: "photo.png"), result = folder.appending(path: "r.jpg")
        Samples.write(Samples.picture(30, 20), .png, to: original)
        Samples.write(Samples.picture(30, 20), .jpeg, to: result)
        // Another file already has the new name: it isn't touched.
        try Data(count: 7).write(to: home.appending(path: "photo.jpg"))
        let saved = try Saver.save(result, original: original, mode: .replace, folder: nil)
        #expect(saved.lastPathComponent == "photo 2.jpg" && saved.fileBytes == result.fileBytes)
        #expect(home.appending(path: "photo.jpg").fileBytes == 7)
        #expect(try Set(files.contentsOfDirectory(atPath: home.path)) == ["photo.jpg", "photo 2.jpg"])
    }

    @Test func failedReplaceKeepsTheOriginal() throws {
        let folder = try Samples.folder(), home = folder.appending(path: "home"), files = FileManager.default
        try files.createDirectory(at: home, withIntermediateDirectories: true)
        let original = home.appending(path: "photo.png")
        try Data(count: 100).write(to: original)
        #expect(throws: (any Error).self) {
            try Saver.save(folder.appending(path: "missing.png"), original: original, mode: .replace, folder: nil)
        }
        #expect(original.fileBytes == 100)
        #expect(try files.contentsOfDirectory(atPath: home.path) == ["photo.png"])
    }

    @Test func replaceFollowsLinks() throws {
        let folder = try Samples.folder(), files = FileManager.default
        let real = folder.appending(path: "real.png"), link = folder.appending(path: "link.png"), result = folder.appending(path: "r.png")
        try Data(count: 100).write(to: real)
        try Data(count: 10).write(to: result)
        try files.createSymbolicLink(at: link, withDestinationURL: real)
        _ = try Saver.save(result, original: link, mode: .replace, folder: nil)
        #expect(real.fileBytes == 10)
        #expect(try files.destinationOfSymbolicLink(atPath: link.path) == real.path)
    }
}

@Suite struct ResizeTests {
    @Test func neverEnlarges() async throws {
        let folder = try Samples.folder(), image = folder.appending(path: "in.png"), video = folder.appending(path: "in.mov")
        Samples.write(Samples.picture(300, 200), .png, to: image)
        try await Samples.video(at: video)
        var recipe = Recipe()
        recipe.imageMaxSide = 3840
        recipe.videoMaxShortSide = 2160
        let small = try await Compressor.run(image, kind: .image, recipe: recipe, tinyPNG: nil, work: folder)
        #expect(try ImageInput(small.url).width == 300)
        let film = try await Compressor.run(video, kind: .video, recipe: recipe, tinyPNG: nil, work: folder)
        let track = try #require(try await AVURLAsset(url: film.url).loadTracks(withMediaType: .video).first)
        #expect(try await track.load(.naturalSize) == CGSize(width: 640, height: 360))
    }
}
