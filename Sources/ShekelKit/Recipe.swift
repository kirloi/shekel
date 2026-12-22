import Foundation
import UniformTypeIdentifiers

public enum MediaKind: String, Codable, Sendable {
    case image, gif, svg, pdf, video

    public init?(url: URL) {
        let ext = url.pathExtension.lowercased()
        // macOS has no type of its own for these.
        if Containers.extensions.contains(ext) { self = .video; return }
        guard let type = UTType(filenameExtension: ext) else { return nil }
        if type.conforms(to: .pdf) { self = .pdf }
        else if type.conforms(to: .gif) { self = .gif }
        else if type.conforms(to: .svg), ext == "svg" { self = .svg }
        else if ImageFormat(type: type) != nil || type.conforms(to: .tiff) || type.conforms(to: .bmp) { self = .image }
        else if type.conforms(to: .mpeg4Movie) || type.conforms(to: .quickTimeMovie)
            || ext == "m4v" { self = .video }
        else { return nil }
    }
}

public enum ImageFormat: String, Codable, CaseIterable, Sendable {
    case jpeg, png, webp, avif, heic

    public init?(type: UTType) {
        guard let match = Self.allCases.first(where: { type.conforms(to: $0.type) }) else { return nil }
        self = match
    }

    public var type: UTType {
        switch self {
        case .jpeg: .jpeg
        case .png: .png
        case .webp: .webP
        case .avif: UTType("public.avif")!
        case .heic: .heic
        }
    }

    public var fileExtension: String { self == .jpeg ? "jpg" : rawValue }
    public var label: String { self == .webp ? "WebP" : rawValue.uppercased() }
}

public enum VideoCodec: String, Codable, CaseIterable, Sendable {
    case hevc, h264
    public var label: String { self == .hevc ? "HEVC" : "H.264" }
}

public enum Engine: String, Codable, CaseIterable, Sendable {
    case local, tinyPNG
}

public enum QualityMode: String, Codable, CaseIterable, Sendable {
    case automatic, manual, lossless
}

/// Everything that decides how a file is compressed. One recipe applies to the whole batch.
public struct Recipe: Codable, Equatable, Sendable {
    public var mode: QualityMode = .automatic
    /// 1 to 100, used in manual mode.
    public var quality: Int = 75

    public var imageEngine: Engine = .local
    /// `nil` keeps each file's own format.
    public var imageFormat: ImageFormat?
    /// Longest side in pixels. `nil` keeps the size.
    public var imageMaxSide: Int?
    public var keepMetadata = false

    public var pdfDPI: Int = 200

    public var videoCodec: VideoCodec = .hevc
    /// Shortest side in pixels, so 1080 means 1080p in portrait too.
    public var videoMaxShortSide: Int?
    public var removeAudio = false

    public init() {}

    /// Changes only when a setting that affects this kind of file changes, so
    /// moving the PDF resolution never re-encodes the videos.
    public func signature(for kind: MediaKind) -> String {
        let base = "\(mode.rawValue)/\(mode == .manual ? quality : 0)"
        switch kind {
        case .image where imageEngine == .tinyPNG:
            // TinyPNG picks its own quality, so ours is irrelevant to the result.
            return "tiny/\(imageFormat?.rawValue ?? "same")/\(imageMaxSide ?? 0)"
        case .image:
            return "\(base)/\(imageFormat?.rawValue ?? "same")/\(imageMaxSide ?? 0)/\(keepMetadata)"
        case .gif:
            return "\(base)/\(imageMaxSide ?? 0)/\(keepMetadata)"
        case .svg:
            // Drawings have no quality scale: either cleaned or cleaned without rounding.
            return "\(mode == .lossless)/\(keepMetadata)"
        case .pdf:
            return "\(base)/\(pdfDPI)"
        case .video:
            return "\(base)/\(videoCodec.rawValue)/\(videoMaxShortSide ?? 0)/\(removeAudio)/\(keepMetadata)"
        }
    }
}

public struct Outcome: Sendable, Equatable {
    public let url: URL
    public let bytes: Int64
    /// False when nothing smaller could be made; `url` is then the original.
    public let changed: Bool
    /// What the user should know about this result, if anything.
    public let note: String?
}

public enum ShekelError: LocalizedError, Equatable {
    case missingTool(String)
    case toolFailed(String, String)
    case unreadable
    case animated
    case pdfSigned
    case pdfEncrypted
    case videoLossless
    case videoFailed(String)
    case videoCodec(String)

    public var errorDescription: String? {
        switch self {
        case .missingTool(let name): "The encoder “\(name)” is missing. Reinstall Shekel."
        case .toolFailed(let name, let detail): "\(name) stopped: \(detail)"
        case .unreadable: "This file can’t be read. Check that it opens in Preview."
        case .animated: "Animated WebP and PNG files can’t be converted yet. GIF works."
        case .pdfSigned: "This PDF is signed, and compressing it would break the signature."
        case .pdfEncrypted: "This PDF is protected. Remove the password in Preview, then add it again."
        case .videoLossless: "Video has no lossless mode. Choose Automatic or Manual."
        case .videoCodec("AV1"): "This Mac can’t read AV1 video. It needs an M3 chip or newer."
        case .videoCodec(let name): "\(name) video isn’t supported. Convert it to H.264 or HEVC first."
        case .videoFailed(let detail): "The video couldn’t be encoded: \(detail)"
        }
    }
}
