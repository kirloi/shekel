import Foundation

/// The one way in: takes a file and a recipe, and returns a smaller file in the
/// work folder. It never writes next to the original; see `Saver` for that.
public enum Compressor {
    public static func run(
        _ input: URL, kind: MediaKind, recipe: Recipe, tinyPNG: TinyPNG?, work: URL,
        progress: @escaping @Sendable (Double) -> Void = { _ in }
    ) async throws -> Outcome {
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        let result: URL
        var mustKeep = false
        switch kind {
        case .image:
            let image = try ImageInput(input)
            let engine = ImageEngine(work: work)
            if recipe.imageEngine == .tinyPNG {
                guard let tinyPNG else { throw TinyPNGError.noKey }
                let upload = try engine.tinyPNGUpload(image, recipe: recipe)
                let format = recipe.imageFormat ?? upload.format
                let data = try await tinyPNG.compress(Data(contentsOf: upload.file), from: upload.format, to: format)
                result = work.appending(path: "\(UUID().uuidString).\(format.fileExtension)")
                try data.write(to: result)
            } else {
                result = try await engine.compress(image, recipe: recipe)
            }
            // A new format or size was asked for, so it is delivered even when larger.
            mustKeep = image.needsResize(recipe.imageMaxSide)
                || (recipe.imageFormat != nil && recipe.imageFormat != image.format)
        case .pdf:
            result = work.appending(path: "\(UUID().uuidString).pdf")
            try await compressPDF(input, to: result, recipe: recipe)
        case .video:
            let ext = input.pathExtension.lowercased() == "mov" ? "mov" : "mp4"
            result = work.appending(path: "\(UUID().uuidString).\(ext)")
            try await VideoEngine.compress(input, to: result, recipe: recipe, progress: progress)
            mustKeep = recipe.removeAudio
        }

        let before = input.fileBytes, after = result.fileBytes
        guard after > 0 else { throw ShekelError.unreadable }
        if after < before { return Outcome(url: result, bytes: after, changed: true, note: nil) }
        if mustKeep { return Outcome(url: result, bytes: after, changed: true, note: "Larger than the original") }
        return Outcome(url: input, bytes: before, changed: false, note: "Already as small as it gets")
    }

    private static func compressPDF(_ input: URL, to output: URL, recipe: Recipe) async throws {
        let options = switch recipe.mode {
        case .lossless: ["--lossless"]
        case .automatic: ["--quality", "80", "--dpi", "\(recipe.pdfDPI)"]
        case .manual: ["--quality", "\(recipe.quality)", "--dpi", "\(recipe.pdfDPI)"]
        }
        do {
            try await Toolbox.run("shekel-pdf", options + [input.path, output.path])
        } catch ShekelError.toolFailed(_, "signed") {
            throw ShekelError.pdfSigned
        } catch ShekelError.toolFailed(_, "encrypted") {
            throw ShekelError.pdfEncrypted
        }
    }
}
