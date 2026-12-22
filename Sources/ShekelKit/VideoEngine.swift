@preconcurrency import AVFoundation
import Foundation
import VideoToolbox

/// Re-encodes video with the Mac's hardware encoder at constant quality, so easy
/// scenes get few bits and hard ones get what they need.
struct VideoEngine {
    /// Balanced fixed values. There is no per-file search for video.
    static func automaticQuality(_ codec: VideoCodec) -> Double { codec == .hevc ? 0.5 : 0.55 }

    static func compress(
        _ input: URL, to output: URL, recipe: Recipe, progress: @escaping @Sendable (Double) -> Void
    ) async throws {
        guard recipe.mode != .lossless else { throw ShekelError.videoLossless }
        let asset = AVURLAsset(url: input)
        guard let video = try await asset.loadTracks(withMediaType: .video).first else { throw ShekelError.unreadable }
        let (size, transform, formats, characteristics) = try await video.load(
            .naturalSize, .preferredTransform, .formatDescriptions, .mediaCharacteristics)
        let duration = try await asset.load(.duration).seconds
        let hdr = characteristics.contains(.containsHDRVideo)
        // H.264 has no usable HDR, so an HDR film stays HEVC.
        let codec: VideoCodec = hdr ? .hevc : recipe.videoCodec

        let shortSide = min(size.width, size.height)
        let scale = recipe.videoMaxShortSide.map { min(1, Double($0) / shortSide) } ?? 1
        let even = { (n: Double) in max(2, Int((n * scale / 2).rounded()) * 2) }

        var compression: [String: Any] = [
            kVTCompressionPropertyKey_Quality as String:
                recipe.mode == .manual ? Double(recipe.quality) / 100 : automaticQuality(codec),
        ]
        #if arch(x86_64)
        // Constant quality is an Apple silicon feature, so Intel gets a bitrate for the
        // picture's size, below the original's.
        let (rate, original) = try await video.load(.nominalFrameRate, .estimatedDataRate)
        let quality = recipe.mode == .manual ? Double(recipe.quality) / 100 : automaticQuality(codec)
        let pixels = Double(even(size.width) * even(size.height)) * Double(rate > 0 ? rate : 30)
        let wanted = pixels * (0.02 + 0.13 * quality * quality) * (codec == .hevc ? 1 : 1.6)
        compression = [AVVideoAverageBitRateKey: Int(original > 0 ? min(wanted, Double(original) * 0.8) : wanted)]
        #endif
        if hdr { compression[AVVideoProfileLevelKey] = kVTProfileLevel_HEVC_Main10_AutoLevel as String }
        var settings: [String: Any] = [
            AVVideoCodecKey: codec == .hevc ? AVVideoCodecType.hevc : .h264,
            AVVideoWidthKey: even(size.width),
            AVVideoHeightKey: even(size.height),
            AVVideoCompressionPropertiesKey: compression,
        ]
        if let format = formats.first, let color = colorProperties(format) { settings[AVVideoColorPropertiesKey] = color }

        let reader = try AVAssetReader(asset: asset)
        let isMOV = output.pathExtension.lowercased() == "mov"
        let writer = try AVAssetWriter(outputURL: output, fileType: isMOV ? .mov : .mp4)
        writer.shouldOptimizeForNetworkUse = true
        // Phones write the place a video was filmed here.
        if recipe.keepMetadata { writer.metadata = try await asset.load(.metadata) }

        let pixelFormat = hdr
            ? kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange : kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        let videoOutput = AVAssetReaderTrackOutput(
            track: video, outputSettings: [kCVPixelBufferPixelFormatTypeKey as String: pixelFormat])
        videoOutput.alwaysCopiesSampleData = false
        let videoInput = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
        videoInput.transform = transform
        videoInput.expectsMediaDataInRealTime = false
        var pairs = [(videoOutput as AVAssetReaderOutput, videoInput)]

        if !recipe.removeAudio {
            for track in try await asset.loadTracks(withMediaType: .audio) {
                guard let format = try await track.load(.formatDescriptions).first else { continue }
                // AAC is copied as is; anything else (PCM from a camera) becomes AAC.
                let copy = CMFormatDescriptionGetMediaSubType(format) == kAudioFormatMPEG4AAC
                let stream = CMAudioFormatDescriptionGetStreamBasicDescription(format)?.pointee
                let channels = min(2, Int(stream?.mChannelsPerFrame ?? 2))
                let decoded: [String: Any] = [
                    AVFormatIDKey: kAudioFormatLinearPCM, AVNumberOfChannelsKey: channels,
                ]
                let encoded: [String: Any] = [
                    AVFormatIDKey: kAudioFormatMPEG4AAC, AVNumberOfChannelsKey: channels,
                    AVSampleRateKey: min(48000, stream?.mSampleRate ?? 48000), AVEncoderBitRateKey: 96000 * channels,
                ]
                let trackOutput = AVAssetReaderTrackOutput(track: track, outputSettings: copy ? nil : decoded)
                let trackInput = AVAssetWriterInput(
                    mediaType: .audio, outputSettings: copy ? nil : encoded, sourceFormatHint: copy ? format : nil)
                pairs.append((trackOutput, trackInput))
            }
        }
        for (source, sink) in pairs {
            guard reader.canAdd(source), writer.canAdd(sink) else {
                throw ShekelError.videoFailed("a track has a format macOS can’t write")
            }
            reader.add(source)
            writer.add(sink)
        }

        guard reader.startReading() else { throw ShekelError.videoFailed(describe(reader.error)) }
        guard writer.startWriting() else { throw ShekelError.videoFailed(describe(writer.error)) }
        writer.startSession(atSourceTime: .zero)

        await withTaskCancellationHandler {
            await withTaskGroup(of: Void.self) { group in
                for (index, pair) in pairs.enumerated() {
                    group.addTask {
                        await pump(pair.0, into: pair.1, of: writer) { time in
                            if index == 0, duration > 0 { progress(min(1, time / duration)) }
                        }
                    }
                }
            }
        } onCancel: {
            // The pumps then run out of samples and finish by themselves.
            reader.cancelReading()
        }
        if Task.isCancelled {
            writer.cancelWriting()
            throw CancellationError()
        }
        guard reader.status == .completed, writer.status == .writing else {
            let reason = describe(writer.error ?? reader.error)
            reader.cancelReading()
            writer.cancelWriting()
            throw ShekelError.videoFailed(reason)
        }
        await writer.finishWriting()
        guard writer.status == .completed else { throw ShekelError.videoFailed(describe(writer.error)) }
    }

    /// Moves one track from reader to writer. Checks the writer while waiting: a
    /// failed one never becomes ready again, and the job would hang.
    private static func pump(
        _ output: AVAssetReaderOutput, into input: AVAssetWriterInput, of writer: AVAssetWriter,
        onTime: @escaping @Sendable (Double) -> Void
    ) async {
        // Used only on this queue from here on.
        nonisolated(unsafe) let output = output, input = input, writer = writer
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            DispatchQueue(label: "shekel.video.track").async {
                defer { continuation.resume() }
                while writer.status == .writing {
                    guard input.isReadyForMoreMediaData else { usleep(1000); continue }
                    guard let sample = output.copyNextSampleBuffer(), input.append(sample) else { break }
                    onTime(CMSampleBufferGetPresentationTimeStamp(sample).seconds)
                }
                input.markAsFinished()
            }
        }
    }

    private static func colorProperties(_ format: CMFormatDescription) -> [String: Any]? {
        let value = { (key: CFString) in CMFormatDescriptionGetExtension(format, extensionKey: key) as? String }
        guard let primaries = value(kCMFormatDescriptionExtension_ColorPrimaries),
              let transfer = value(kCMFormatDescriptionExtension_TransferFunction),
              let matrix = value(kCMFormatDescriptionExtension_YCbCrMatrix)
        else { return nil }
        return [
            AVVideoColorPrimariesKey: primaries, AVVideoTransferFunctionKey: transfer, AVVideoYCbCrMatrixKey: matrix,
        ]
    }

    private static func describe(_ error: Error?) -> String { error?.localizedDescription ?? "unknown error" }
}
