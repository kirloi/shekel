import AVFoundation
import PDFKit
import ShekelKit
import SwiftUI

/// Loads one picture of a file: the image itself, a PDF page or a video frame.
enum Preview {
    static func image(_ url: URL, _ kind: MediaKind, position: Double) async -> CGImage? {
        switch kind {
        case .svg:
            return await Task.detached { svgPicture(url, side: 2400) }.value
        case .image, .gif:
            return await Task.detached {
                guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
                      let info = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
                      let width = info[kCGImagePropertyPixelWidth] as? Int,
                      let height = info[kCGImagePropertyPixelHeight] as? Int
                else { return nil }
                // The thumbnail call at full size is the one that also turns the photo upright.
                return CGImageSourceCreateThumbnailAtIndex(source, 0, [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceCreateThumbnailWithTransform: true,
                    kCGImageSourceShouldCacheImmediately: true,
                    kCGImageSourceThumbnailMaxPixelSize: max(width, height),
                ] as CFDictionary)
            }.value
        case .pdf:
            return await Task.detached {
                guard let page = PDFDocument(url: url)?.page(at: Int(position)) else { return nil }
                let bounds = page.bounds(for: .cropBox)
                let scale = 2400 / max(bounds.width, bounds.height, 1)
                let size = CGSize(width: bounds.width * scale, height: bounds.height * scale)
                return page.thumbnail(of: size, for: .cropBox).cgImage(forProposedRect: nil, context: nil, hints: nil)
            }.value
        case .video:
            guard let film = await Store.shared.playable(url) else { return nil }
            let generator = AVAssetImageGenerator(asset: AVURLAsset(url: film))
            generator.appliesPreferredTrackTransform = true
            // Exact, or the two sides would show different frames.
            generator.requestedTimeToleranceBefore = .zero
            generator.requestedTimeToleranceAfter = .zero
            return try? await generator.image(at: CMTime(seconds: position, preferredTimescale: 600)).image
        }
    }

    /// Last PDF page index, or the video length in seconds.
    static func length(_ url: URL, _ kind: MediaKind) async -> Double {
        switch kind {
        case .image, .gif, .svg: 0
        case .pdf: Double(max(0, (PDFDocument(url: url)?.pageCount ?? 1) - 1))
        case .video: max(0, ((try? await AVURLAsset(url: Store.shared.playable(url) ?? url).load(.duration).seconds) ?? 0) - 0.1)
        }
    }
}

struct CompareView: View {
    let item: Item
    @Environment(Store.self) private var store
    @State private var before: CGImage?
    @State private var after: CGImage?
    @State private var length = 0.0
    @State private var position = 0.0
    @State private var split = 0.5
    /// Screen points per image pixel; `nil` fits the window.
    @State private var zoom: Double?
    @State private var pan = CGSize.zero
    @State private var dragStart: CGSize?
    /// When the line started to sweep, and whether the result is still to be revealed.
    @State private var sweepStart: Date?
    @Environment(\.accessibilityReduceMotion) private var reducesMotion

    var body: some View {
        VStack(spacing: 0) {
            GeometryReader { geometry in stage(geometry.size) }
                .background(Brand.page)
                .clipped()
            Divider()
            controls
        }
        .task(id: "\(item.url.path) \(position)") {
            if length == 0 {
                length = await Preview.length(item.url, item.kind)
                // Films often open on black. Moving the position restarts this task.
                if item.kind == .video, length > 0 { position = length / 3; return }
            }
            let image = await Preview.image(item.url, item.kind, position: position)
            if !Task.isCancelled { before = image }
        }
        .task(id: "\(item.outcome?.url.path ?? "") \(position)") {
            guard let outcome = item.outcome, outcome.changed else { after = nil; return }
            let image = await Preview.image(outcome.url, item.kind, position: position)
            guard !Task.isCancelled else { return }
            guard sweepStart != nil, !reducesMotion else { after = image; sweepStart = nil; return }
            after = image
            if !isWorking { reveal() }
        }
        .onChange(of: isWorking, initial: true) { _, working in
            if working { sweepStart = sweepStart ?? .now }
            else if item.outcome?.changed != true { sweepStart = nil }
            else if after != nil, sweepStart != nil { reveal() }
        }
    }

    private var isWorking: Bool {
        // In a run the line moves even for a file that was ready, until the run ends.
        if store.run?.items.contains(where: { $0 === item }) == true { return true }
        if case .working = item.state { return true }
        return false
    }

    /// The line comes in from the right and uncovers the result.
    private func reveal() {
        split = 1
        sweepStart = nil
        withAnimation(reducesMotion ? nil : .smooth(duration: 0.7)) { split = 0.5 }
    }

    @ViewBuilder private func stage(_ size: CGSize) -> some View {
        if let before {
            let frame = displaySize(before, in: size)
            let offset = clamp(pan, frame, size)
            let line = size.width * split
            ZStack(alignment: .topLeading) {
                picture(before, frame, offset, size)
                if let after, !isWorking {
                    // Same frame as the original even if it was resized, so details line up.
                    picture(after, frame, offset, size)
                        .background(Brand.page)
                        .mask(alignment: .leading) {
                            Rectangle().frame(width: max(0, size.width - line)).offset(x: line)
                        }
                    handle(size).position(x: line, y: size.height / 2)
                }
                if let sweepStart, isWorking, !reducesMotion { sweep(size, since: sweepStart) }
                labels.frame(width: size.width, alignment: .top)
            }
            .coordinateSpace(.named("stage"))
            .contentShape(Rectangle())
            .gesture(drag(frame, size))
            .onTapGesture(count: 2) { setZoom(zoom == nil ? 1 : nil) }
        } else {
            ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func picture(_ image: CGImage, _ frame: CGSize, _ offset: CGSize, _ size: CGSize) -> some View {
        Image(decorative: image, scale: 1)
            .resizable()
            .interpolation((zoom ?? 0) > 1 ? .none : .high)
            .frame(width: frame.width, height: frame.height)
            .offset(offset)
            .frame(width: size.width, height: size.height)
    }

    /// The comparison line at work: at the real progress for video, back and forth for
    /// files that don't say how far they are. What it hasn't reached is dimmed.
    private func sweep(_ size: CGSize, since start: Date) -> some View {
        TimelineView(.animation) { timeline in
            let time = timeline.date.timeIntervalSince(start)
            let line = size.width * (videoProgress ?? (1 - cos(time * .pi / 0.9)) / 2)
            ZStack(alignment: .topLeading) {
                Rectangle().fill(Brand.page.opacity(0.55))
                    .frame(width: max(0, size.width - line)).offset(x: line)
                Rectangle().fill(.tint).frame(width: 3).offset(x: line - 1.5)
            }
            .animation(videoProgress == nil ? nil : .linear(duration: 0.3), value: videoProgress)
        }
        .frame(width: size.width, height: size.height)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private var videoProgress: Double? { if case .working(let value) = item.state { value } else { nil } }

    private func handle(_ size: CGSize) -> some View {
        ZStack {
            Rectangle().fill(.white).frame(width: 2)
            Circle().fill(.white).frame(width: 30, height: 30)
                .overlay {
                    Image(systemName: "arrow.left.and.right").font(.system(size: 12, weight: .semibold)).foregroundStyle(.black)
                }
        }
        .shadow(color: .black.opacity(0.35), radius: 3)
        .frame(width: 30, height: size.height)
        .contentShape(Rectangle())
        .gesture(DragGesture(coordinateSpace: .named("stage")).onChanged { value in
            split = min(1, max(0, value.location.x / max(size.width, 1)))
        })
        .accessibilityElement()
        .accessibilityLabel("Comparison divider")
        .accessibilityValue("\(Int(split * 100)) percent original")
        .accessibilityAdjustableAction { split = min(1, max(0, split + ($0 == .increment ? 0.1 : -0.1))) }
    }

    private var labels: some View {
        HStack(alignment: .top) {
            if !item.isReplaced { tag("Original", item.bytes.fileSize) }
            Spacer()
            switch item.state {
            case .done where isWorking: tag("Compressing…", nil)
            case .done(let outcome) where outcome.changed:
                tag("Compressed", "\(outcome.bytes.fileSize), \(change(from: item.bytes, to: outcome.bytes))", outcome.note)
            case .done(let outcome): tag(outcome.note ?? "No change", nil)
            case .failed(let reason):
                VStack(alignment: .trailing) {
                    tag("Not compressed", nil, reason)
                    Button("Try Again") { store.retry(item) }
                }
            case .awaitingSend: tag("Waiting to be sent to TinyPNG", nil)
            case .idle, .queued: tag("Waiting", nil)
            case .replaced(let outcome):
                tag("Replaced", "\(item.bytes.fileSize) → \(outcome.bytes.fileSize), \(change(from: item.bytes, to: outcome.bytes))")
            case .working(let value): tag("Compressing…", value.map { $0.formatted(.percent.precision(.fractionLength(0))) })
            }
        }
        .padding(12)
    }

    private func tag(_ title: String, _ value: String?, _ note: String? = nil) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            if let value { Text(value).fontWeight(.semibold).monospacedDigit() }
            if let note { Text(note).font(.callout).frame(maxWidth: 260, alignment: .leading) }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8))
    }

    private var controls: some View {
        HStack(spacing: 12) {
            if item.kind == .pdf, length > 0 {
                Stepper(value: $position, in: 0...length, step: 1) {
                    Text("Page \(Int(position) + 1) of \(Int(length) + 1)").monospacedDigit()
                }
            } else if item.kind == .video, length > 0 {
                Slider(value: $position, in: 0...length) { Text("Frame") }.labelsHidden().frame(maxWidth: 320)
                Text(Duration.seconds(position).formatted(.time(pattern: .minuteSecond))).monospacedDigit()
            }
            Spacer()
            if let before {
                Text(verbatim: pixels(before, after)).foregroundStyle(.secondary).monospacedDigit()
            }
            Picker("Zoom", selection: Binding(get: { zoom }, set: setZoom)) {
                Text("Fit").tag(Double?.none)
                Text("100%").tag(Double?.some(1))
                Text("200%").tag(Double?.some(2))
                Text("400%").tag(Double?.some(4))
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .controlSize(.large)
            .tint(.gray)
            .fixedSize()
        }
        .font(.callout)
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(Brand.card)
    }

    private func pixels(_ before: CGImage, _ after: CGImage?) -> String {
        guard item.kind != .pdf, item.kind != .svg else { return "" }
        let original = "\(before.width) × \(before.height)"
        guard let after, after.width != before.width else { return original }
        return "\(original) → \(after.width) × \(after.height)"
    }

    private func setZoom(_ value: Double?) {
        zoom = value
        pan = .zero
    }

    private func displaySize(_ image: CGImage, in size: CGSize) -> CGSize {
        let width = Double(image.width), height = Double(image.height)
        // 100% is one image pixel per screen pixel, not per point.
        let density = NSScreen.main?.backingScaleFactor ?? 2
        let scale = zoom.map { $0 / density }
            ?? min((size.width - 24) / width, (size.height - 24) / height, 1)
        return CGSize(width: max(1, width * scale), height: max(1, height * scale))
    }

    private func clamp(_ pan: CGSize, _ frame: CGSize, _ size: CGSize) -> CGSize {
        let x = max(0, (frame.width - size.width) / 2), y = max(0, (frame.height - size.height) / 2)
        return CGSize(width: min(x, max(-x, pan.width)), height: min(y, max(-y, pan.height)))
    }

    /// Zoomed in, dragging moves the picture. Fitted, it moves the divider.
    private func drag(_ frame: CGSize, _ size: CGSize) -> some Gesture {
        DragGesture(minimumDistance: 1)
            .onChanged { value in
                if zoom == nil {
                    split = min(1, max(0, value.location.x / max(size.width, 1)))
                } else {
                    let start = dragStart ?? clamp(pan, frame, size)
                    dragStart = start
                    pan = clamp(CGSize(
                        width: start.width + value.translation.width,
                        height: start.height + value.translation.height), frame, size)
                }
            }
            .onEnded { _ in dragStart = nil }
    }
}
