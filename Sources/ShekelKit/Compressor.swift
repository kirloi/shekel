import Foundation

/// The one way in: takes a file and a recipe, and returns a smaller file in the
/// work folder. It never writes next to the original; see `Saver` for that.
public enum Compressor {
    public static func run(
        _ input: URL, kind: MediaKind, recipe: Recipe, tinyPNG: TinyPNG?, work: URL,
        progress: @escaping @Sendable (Double) -> Void = { _ in }
    ) async throws -> Outcome {
        // Each job has its own folder, removed at the end with every in-between copy
        // of the file, whether the job worked or not. Only the result moves out.
        let results = work
        let work = results.appending(path: "job-\(UUID().uuidString)")
        try FileManager.default.createDirectory(
            at: work, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: work) }
        let result: URL
        var mustKeep = false
        switch kind {
        case .image:
            let image = try ImageInput(input)
            let engine = ImageEngine(work: work)
            if recipe.imageEngine == .tinyPNG {
                guard let tinyPNG else { throw TinyPNGError.noKey }
                let upload = try await engine.tinyPNGUpload(image, recipe: recipe)
                // The original's own format, even when the upload had to be another one.
                let own = image.format == .heic ? nil : image.format
                let format = recipe.imageFormat ?? own ?? upload.format
                let data = try await tinyPNG.compress(Data(contentsOf: upload.file), from: upload.format, to: format)
                result = work.appending(path: "\(UUID().uuidString).\(format.fileExtension)")
                try data.write(to: result)
            } else {
                result = try await engine.compress(image, recipe: recipe)
            }
            // A new format or size was asked for, so it is delivered even when larger.
            mustKeep = image.needsResize(recipe.imageMaxSide)
                || (recipe.imageFormat != nil && recipe.imageFormat != image.format)
        case .gif:
            result = work.appending(path: "\(UUID().uuidString).gif")
            mustKeep = try ImageInput(input).needsResize(recipe.imageMaxSide)
            try await compressGIF(input, to: result, recipe: recipe)
        case .svg:
            result = work.appending(path: "\(UUID().uuidString).svg")
            try await VectorEngine.compress(input, to: result, recipe: recipe)
        case .pdf:
            result = work.appending(path: "\(UUID().uuidString).pdf")
            try await compressPDF(input, to: result, recipe: recipe)
        case .video:
            let ext = input.pathExtension.lowercased() == "mov" ? "mov" : "mp4"
            result = work.appending(path: "\(UUID().uuidString).\(ext)")
            let source = try await Containers.shared.playable(input, in: results)
            try await VideoEngine.compress(source, to: result, recipe: recipe, progress: progress)
            mustKeep = recipe.removeAudio
        }

        let before = input.fileBytes, after = result.fileBytes
        guard after > 0 else { throw ShekelError.unreadable }
        if after < before || mustKeep, result != input {
            let kept = results.appending(path: result.lastPathComponent)
            try FileManager.default.moveItem(at: result, to: kept)
            return Outcome(url: kept, bytes: after, changed: true, note: after < before ? nil : "Larger than the original")
        }
        return Outcome(url: input, bytes: before, changed: false, note: "Already as small as it gets")
    }

    private static func compressGIF(_ input: URL, to output: URL, recipe: Recipe) async throws {
        var options = ["-O3", "--no-warnings"]
        switch recipe.mode {
        case .lossless: break
        // Past 80 the noise it adds starts to show in flat colour.
        case .automatic: options.append("--lossy=60")
        case .manual: options.append("--lossy=\((100 - recipe.quality) * 2)")
        }
        if !recipe.keepMetadata { options += ["--no-comments", "--no-names", "--no-extensions"] }
        if let side = recipe.imageMaxSide { options += ["--resize-fit", "\(side)x\(side)"] }
        try await Toolbox.run("gifsicle", options + [input.path, "-o", output.path])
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
