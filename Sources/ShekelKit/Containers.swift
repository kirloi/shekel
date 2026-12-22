@preconcurrency import AVFoundation
import Foundation
import VideoToolbox

/// macOS reads the video inside MKV and WebM files, but not the files themselves.
/// This moves the video into an MP4 without encoding it again, once per file: the
/// comparison and every compression then use that copy.
public actor Containers {
    public static let shared = Containers()
    static let extensions: Set<String> = ["mkv", "webm"]
    private var copies: [URL: Task<URL, Error>] = [:]

    /// A file macOS can play: the input itself, or a copy in `folder`.
    public func playable(_ input: URL, in folder: URL) async throws -> URL {
        guard Self.extensions.contains(input.pathExtension.lowercased()) else { return input }
        if let copy = copies[input], let url = try? await copy.value, FileManager.default.fileExists(atPath: url.path) {
            return url
        }
        let copy = Task { try await Self.convert(input, in: folder) }
        copies[input] = copy
        return try await copy.value
    }

    /// Removes the copy, for a file that won't be shown.
    public func forget(_ input: URL) async {
        if let copy = copies.removeValue(forKey: input), let url = try? await copy.value {
            try? FileManager.default.removeItem(at: url)
        }
    }

    private static func convert(_ input: URL, in folder: URL) async throws -> URL {
        try FileManager.default.createDirectory(
            at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let output = folder.appending(path: "playable-\(UUID().uuidString).mp4")
        // Some files called .mkv are MP4 inside, and only need the right name.
        let start = try FileHandle(forReadingFrom: input).read(upToCount: 8) ?? Data()
        if start.suffix(4) == Data("ftyp".utf8) {
            try FileManager.default.copyItem(at: input, to: output)
            return output
        }

        // Without an output FFmpeg only describes the file, and calls that an error.
        guard let description = try? await Toolbox.output(
            "ffmpeg", ["-hide_banner", "-nostdin", "-i", input.path], accepting: [0, 1])
        else { throw ShekelError.unreadable }
        let streams = description
            .split(separator: "\n").filter { $0.contains("Stream #") }
        let codec = { (kind: String) in
            streams.first { $0.contains(" \(kind): ") }?.components(separatedBy: " \(kind): ").last?
                .prefix { $0.isLetter || $0.isNumber || $0 == "_" }.lowercased()
        }
        guard let video = codec("Video") else { throw ShekelError.unreadable }

        // The bitrate is high so that this step costs no quality.
        let encoded = ["-c:v", "h264_videotoolbox", "-b:v", "20M", "-pix_fmt", "yuv420p"]
        var picture: [String]
        switch video {
        case "h264", "vp9", "av1": picture = ["-c:v", "copy"]
        case "hevc": picture = ["-c:v", "copy", "-tag:v", "hvc1"]
        // MP4 has no VP8.
        case "vp8": picture = encoded
        default: throw ShekelError.videoCodec(video.uppercased())
        }
        let sound = codec("Audio") == "aac" ? ["-c:a", "copy"] : ["-c:a", "aac", "-b:a", "192k"]
        VTRegisterSupplementalVideoDecoderIfAvailable(kCMVideoCodecType_VP9)
        while true {
            try await Toolbox.run(
                "ffmpeg",
                ["-hide_banner", "-nostdin", "-y", "-loglevel", "error", "-i", input.path, "-map", "0:v:0", "-map", "0:a:0?"]
                    + picture + sound + [output.path])
            let track = try await AVURLAsset(url: output).loadTracks(withMediaType: .video).first
            if try await track?.load(.isDecodable) == true { break }
            try? FileManager.default.removeItem(at: output)
            // Older Macs have no VP9 in the chip, so FFmpeg decodes it.
            guard video == "vp9", picture != encoded else { throw ShekelError.videoCodec(video.uppercased()) }
            picture = encoded
        }
        return output
    }
}
