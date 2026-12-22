import AppKit
import Foundation
import JavaScriptCore

/// Shrinks SVG with SVGO, which is JavaScript. It runs in macOS's own engine with
/// nothing connected to it: no files, no network, only text in and text out.
enum VectorEngine {
    static func compress(_ input: URL, to output: URL, recipe: Recipe) async throws {
        let source = try String(contentsOf: input, encoding: .utf8)
        var result = try await optimize(source, lossless: recipe.mode == .lossless, keepMetadata: recipe.keepMetadata)
        // Rounding is invisible in nearly every drawing. In the odd one where it isn't,
        // the numbers stay as they were.
        if recipe.mode != .lossless, let before = render(Data(source.utf8), side: 512),
           render(Data(result.utf8), side: 512).map({ Similarity.score(before, $0) >= 0.98 }) != true {
            result = try await optimize(source, lossless: true, keepMetadata: recipe.keepMetadata)
        }
        try Data(result.utf8).write(to: output)
    }

    private static func optimize(_ source: String, lossless: Bool, keepMetadata: Bool) async throws -> String {
        let script = try String(contentsOf: Toolbox.svgo, encoding: .utf8)
        let config: [String: Any]
        if lossless {
            config = ["plugins": ["removeDoctype", "removeXMLProcInst", "removeEditorsNSData", "cleanupAttrs"]
                + (keepMetadata ? [] : ["removeComments", "removeMetadata"])]
        } else {
            // Icon sheets are used by name from other files, so names and parts that
            // look unused from inside have to stay.
            var overrides: [String: Any] = ["cleanupIds": false, "removeHiddenElems": false, "removeUselessDefs": false]
            if keepMetadata { overrides["removeMetadata"] = false; overrides["removeComments"] = false }
            config = ["multipass": true, "plugins": [["name": "preset-default", "params": ["overrides": overrides]]]]
        }
        nonisolated(unsafe) let options = config
        return try await withCheckedThrowingContinuation { continuation in
            let thread = Thread {
                let context = JSContext()!
                context.evaluateScript("var console = { log() {}, warn() {}, error() {} };")
                context.evaluateScript(script)
                let answer = context.objectForKeyedSubscript("svgo")?.invokeMethod("optimize", withArguments: [source, options])
                if let text = answer?.objectForKeyedSubscript("data"), text.isString, let text = text.toString() {
                    continuation.resume(returning: text)
                } else {
                    let reason = context.exception?.toString()?.split(separator: "\n").first.map(String.init)
                    continuation.resume(throwing: ShekelError.toolFailed("SVGO", reason ?? "no result"))
                }
            }
            // Deeply nested drawings need more than the half megabyte threads get.
            thread.stackSize = 16 << 20
            thread.start()
        }
    }

    /// The drawing on white, or `nil` if macOS can't draw it.
    static func render(_ data: Data, side: Int) -> Raster? {
        picture(data, side: side, background: .white).flatMap { try? Raster($0, colorSpace: Raster.sRGB) }
    }

    static func picture(_ data: Data, side: Int, background: NSColor?) -> CGImage? {
        guard let image = NSImage(data: data), image.size.width > 0, image.size.height > 0 else { return nil }
        let scale = Double(side) / max(image.size.width, image.size.height)
        let width = max(1, Int(image.size.width * scale)), height = max(1, Int(image.size.height * scale))
        guard let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: Raster.sRGB,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        let frame = CGRect(x: 0, y: 0, width: width, height: height)
        if let background { context.setFillColor(background.cgColor); context.fill(frame) }
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        image.draw(in: frame)
        return context.makeImage()
    }
}

/// An SVG as a picture, for the comparison.
public func svgPicture(_ url: URL, side: Int) -> CGImage? {
    (try? Data(contentsOf: url)).flatMap { VectorEngine.picture($0, side: side, background: nil) }
}
