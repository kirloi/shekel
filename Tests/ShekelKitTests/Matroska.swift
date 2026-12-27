import AVFoundation
import Foundation
@testable import ShekelKit

extension Samples {
    /// Writes the H.264 track of a film as MKV: a header, one track and one cluster per frame.
    static func matroska(from film: URL, to output: URL) async throws {
        func element(_ id: [UInt8], _ body: Data) -> Data {
            // In steps: slower machines give up on working out the types of it all at once.
            let size = UInt64(body.count) | (UInt64(1) << 56)
            let length: [UInt8] = (0..<8).map { (byte: Int) -> UInt8 in UInt8(truncatingIfNeeded: size >> (56 - 8 * byte)) }
            return Data(id) + Data(length) + body
        }
        func number(_ id: [UInt8], _ value: Int) -> Data {
            element(id, Data((0..<4).map { UInt8(value >> (24 - 8 * $0) & 255) }))
        }
        let asset = AVURLAsset(url: film)
        let track = try await asset.loadTracks(withMediaType: .video)[0]
        let format = try await track.load(.formatDescriptions)[0]
        let atoms = CMFormatDescriptionGetExtension(
            format, extensionKey: kCMFormatDescriptionExtension_SampleDescriptionExtensionAtoms) as! [String: Any]
        let size = CMVideoFormatDescriptionGetDimensions(format)

        let reader = try AVAssetReader(asset: asset)
        let samples = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
        reader.add(samples)
        reader.startReading()
        var clusters = Data()
        while let sample = samples.copyNextSampleBuffer() {
            guard let block = CMSampleBufferGetDataBuffer(sample) else { continue }
            let data = try block.dataBytes()
            let time = Int((CMSampleBufferGetPresentationTimeStamp(sample).seconds * 1000).rounded())
            let notes = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false) as? [[CFString: Any]]
            let key = notes?.first?[kCMSampleAttachmentKey_NotSync] as? Bool != true
            clusters += element([0x1F, 0x43, 0xB6, 0x75], number([0xE7], time)
                + element([0xA3], Data([0x81, 0, 0, key ? 0x80 : 0]) + data))
        }
        let video = number([0xB0], Int(size.width)) + number([0xBA], Int(size.height))
        let entry = number([0xD7], 1) + number([0x73, 0xC5], 1) + number([0x83], 1)
            + element([0x86], Data("V_MPEG4/ISO/AVC".utf8)) + element([0x63, 0xA2], atoms["avcC"] as! Data)
            + element([0xE0], video)
        let header = element([0x1A, 0x45, 0xDF, 0xA3], element([0x42, 0x82], Data("matroska".utf8)))
        let info = element([0x15, 0x49, 0xA9, 0x66], number([0x2A, 0xD7, 0xB1], 1_000_000))
        let segment = element([0x18, 0x53, 0x80, 0x67],
            info + element([0x16, 0x54, 0xAE, 0x6B], element([0xAE], entry)) + clusters)
        try (header + segment).write(to: output)
    }
}
