import AVFoundation
import CoreGraphics
import Foundation
import ImageIO
import PDFKit
@testable import ShekelKit

/// Test files made on the spot, so the repository carries no pictures.
enum Samples {
    static func folder() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appending(path: "shekel-tests/\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// Smooth colour with fine texture, closer to a photo than flat shapes. The left half is darker.
    static func picture(_ width: Int, _ height: Int, alpha: Bool = false) -> CGImage {
        var pixels = [UInt8](repeating: 255, count: width * height * 4)
        var seed: UInt32 = 7
        for y in 0..<height {
            for x in 0..<width {
                seed = seed &* 1_664_525 &+ 1_013_904_223
                let noise = Double(seed >> 24) / 255 * 10
                let i = (y * width + x) * 4, base = x < width / 2 ? 40.0 : 170.0
                pixels[i] = UInt8(base + 30 * sin(Double(x) / 23) + noise + 30)
                pixels[i + 1] = UInt8(base + 30 * cos(Double(y) / 31) + noise + 30)
                pixels[i + 2] = UInt8(base + noise + 10)
                if alpha { pixels[i + 3] = UInt8(x * 255 / width) }
            }
        }
        return Raster(width: width, height: height, pixels: pixels, hasAlpha: alpha, colorSpace: Raster.sRGB).cgImage
    }

    static func write(_ image: CGImage, _ format: ImageFormat, to url: URL, properties: [CFString: Any] = [:]) {
        let destination = CGImageDestinationCreateWithURL(url as CFURL, format.type.identifier as CFString, 1, nil)!
        var options = properties
        options[kCGImageDestinationLossyCompressionQuality] = 0.98
        CGImageDestinationAddImage(destination, image, options as CFDictionary)
        precondition(CGImageDestinationFinalize(destination))
    }

    static func pdf(at url: URL) {
        var box = CGRect(x: 0, y: 0, width: 400, height: 400)
        let context = CGContext(url as CFURL, mediaBox: &box, nil)!
        context.beginPDFPage(nil)
        context.draw(picture(1600, 1600), in: CGRect(x: 50, y: 50, width: 300, height: 300))
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: "Shekel keeps text"))
        context.textPosition = CGPoint(x: 50, y: 370)
        CTLineDraw(line, context)
        context.setURL(URL(string: "https://example.com")! as CFURL, for: CGRect(x: 50, y: 360, width: 100, height: 20))
        context.endPDFPage()
        context.closePDF()
    }

    /// Two seconds at a wastefully high bitrate, with a PCM tone.
    static func video(at url: URL, width: Int = 640, height: Int = 360) async throws {
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let video = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: width, AVVideoHeightKey: height,
            AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: 20_000_000],
        ])
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: video, sourcePixelBufferAttributes: nil)
        let pcm: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 44100, AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false,
        ]
        let audio = AVAssetWriterInput(mediaType: .audio, outputSettings: pcm)
        writer.add(video)
        writer.add(audio)
        writer.startWriting()
        writer.startSession(atSourceTime: .zero)

        let format = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 44100, channels: 1, interleaved: true)!
        let tone = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 88200)!
        tone.frameLength = 88200
        for i in 0..<88200 { tone.int16ChannelData![0][i] = Int16(8000 * sin(Double(i) * 0.06)) }
        var sample: CMSampleBuffer?
        var timing = CMSampleTimingInfo(
            duration: CMTime(value: 1, timescale: 44100), presentationTimeStamp: .zero, decodeTimeStamp: .invalid)
        CMSampleBufferCreate(
            allocator: nil, dataBuffer: nil, dataReady: false, makeDataReadyCallback: nil, refcon: nil,
            formatDescription: format.formatDescription, sampleCount: 88200, sampleTimingEntryCount: 1,
            sampleTimingArray: &timing, sampleSizeEntryCount: 0, sampleSizeArray: nil, sampleBufferOut: &sample)
        CMSampleBufferSetDataBufferFromAudioBufferList(
            sample!, blockBufferAllocator: nil, blockBufferMemoryAllocator: nil, flags: 0,
            bufferList: tone.audioBufferList)
        try await wait(for: audio, of: writer)
        audio.append(sample!)
        audio.markAsFinished()

        let image = picture(width, height)
        for frame in 0..<48 {
            var buffer: CVPixelBuffer?
            CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_32BGRA, nil, &buffer)
            CVPixelBufferLockBaseAddress(buffer!, [])
            let context = CGContext(
                data: CVPixelBufferGetBaseAddress(buffer!), width: width, height: height, bitsPerComponent: 8,
                bytesPerRow: CVPixelBufferGetBytesPerRow(buffer!), space: Raster.sRGB,
                bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)!
            context.draw(image, in: CGRect(x: frame * 2, y: 0, width: width, height: height))
            CVPixelBufferUnlockBaseAddress(buffer!, [])
            try await wait(for: video, of: writer)
            adaptor.append(buffer!, withPresentationTime: CMTime(value: CMTimeValue(frame), timescale: 24))
        }
        video.markAsFinished()
        await writer.finishWriting()
        if writer.status != .completed { throw writer.error ?? CocoaError(.fileWriteUnknown) }
    }

    /// A writer that failed never becomes ready again: waiting for that alone would never end.
    private static func wait(for input: AVAssetWriterInput, of writer: AVAssetWriter) async throws {
        while !input.isReadyForMoreMediaData {
            guard writer.status == .writing else { throw writer.error ?? CocoaError(.fileWriteUnknown) }
            try await Task.sleep(for: .milliseconds(2))
        }
    }
}
