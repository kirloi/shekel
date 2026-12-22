import AppKit
import Observation
import QuickLookThumbnailing
import ShekelKit
import UniformTypeIdentifiers

@MainActor @Observable
final class Item: Identifiable {
    enum State: Equatable {
        /// Not compressed: that starts when it is selected or with the main button.
        case idle
        case queued
        /// TinyPNG spends credits and uploads the file, so it waits for a click.
        case awaitingSend
        case working(Double?)
        case done(Outcome)
        /// The original is overwritten: there is nothing left to compare or compress.
        case replaced(Outcome)
        case failed(String)
    }

    let id = UUID()
    /// The new file once the original is replaced.
    var url: URL
    let kind: MediaKind
    let bytes: Int64
    private let modified: Date?
    var state = State.idle
    var thumbnail: NSImage?
    /// The settings the current result was made with, and those of the last save.
    var signature: String?
    var savedSignature: String?
    /// Results by settings, so going back to earlier ones is instant and never
    /// pays TinyPNG twice for the same file.
    @ObservationIgnored var results: [String: Outcome] = [:]
    @ObservationIgnored var task: Task<Void, Never>?

    init(url: URL, kind: MediaKind) {
        self.url = url
        self.kind = kind
        (bytes, modified) = Self.stamp(url)
    }

    private static func stamp(_ url: URL) -> (Int64, Date?) {
        let values = try? FileManager.default.attributesOfItem(atPath: url.resolvingSymlinksInPath().path)
        return ((values?[.size] as? NSNumber)?.int64Value ?? 0, values?[.modificationDate] as? Date)
    }

    /// Edited since it was added, so the result was made from an older version.
    var changedOnDisk: Bool { Self.stamp(url) != (bytes, modified) }

    var outcome: Outcome? { if case .done(let outcome) = state { outcome } else { nil } }
    var isSaved: Bool { signature != nil && signature == savedSignature }
    var isRunning: Bool { if case .working = state { true } else { state == .queued } }
    var isReplaced: Bool { if case .replaced = state { true } else { false } }

    /// The original's size, and the size of what came out of it.
    var sizes: (before: Int64, after: Int64)? {
        switch state {
        case .done(let outcome), .replaced(let outcome): (bytes, outcome.bytes)
        default: nil
        }
    }
}

/// Lets a set number of jobs run at once.
actor Gate {
    private var free: Int
    private var waiting: [CheckedContinuation<Void, Never>] = []
    init(_ limit: Int) { free = limit }

    func enter() async {
        if free > 0 { free -= 1 } else { await withCheckedContinuation { waiting.append($0) } }
    }

    func leave() {
        if waiting.isEmpty { free += 1 } else { waiting.removeFirst().resume() }
    }
}

enum Appearance: String, CaseIterable, Identifiable {
    case system, light, dark
    var id: Self { self }
    var title: String { rawValue.capitalized }

    var symbol: String {
        switch self {
        case .system: "circle.lefthalf.filled"
        case .light: "sun.max"
        case .dark: "moon"
        }
    }

    /// `nil` follows the Mac.
    var nsAppearance: NSAppearance? {
        switch self {
        case .system: nil
        case .light: NSAppearance(named: .aqua)
        case .dark: NSAppearance(named: .darkAqua)
        }
    }
}

struct Preset: Codable, Identifiable, Equatable {
    var name: String
    var recipe: Recipe
    var id: String { name }

    static let builtIn: [Preset] = {
        var web = Recipe()
        web.imageFormat = .webp
        web.imageMaxSide = 2000
        web.pdfDPI = 150
        web.videoCodec = .h264
        web.videoMaxShortSide = 1080
        var email = Recipe()
        email.imageFormat = .jpeg
        email.imageMaxSide = 1600
        email.pdfDPI = 100
        email.videoCodec = .h264
        email.videoMaxShortSide = 720
        var lossless = Recipe()
        lossless.mode = .lossless
        return [
            Preset(name: "Balanced", recipe: Recipe()), Preset(name: "Web", recipe: web),
            Preset(name: "Email", recipe: email), Preset(name: "Lossless", recipe: lossless),
        ]
    }()
}

@MainActor @Observable
final class Store {
    static let shared = Store()

    var items: [Item] = []
    /// The selected file is compressed at once, so there is something to compare.
    var selection: Item.ID? { didSet { if let selected, selected.state == .idle { schedule(selected) } } }
    var recipe: Recipe { didSet { if recipe != oldValue { recipeChanged() } } }
    var presets: [Preset] { didSet { save(presets, "presets") } }

    var appearance: Appearance {
        didSet {
            UserDefaults.standard.set(appearance.rawValue, forKey: "appearance")
            applyAppearance()
        }
    }

    var saveMode: SaveMode {
        didSet {
            UserDefaults.standard.set(saveMode.rawValue, forKey: "saveMode")
            destinationChanged()
        }
    }
    var saveFolder: URL? {
        didSet {
            UserDefaults.standard.set(saveFolder?.path, forKey: "saveFolder")
            destinationChanged()
        }
    }
    var namePattern: NamePattern {
        didSet {
            UserDefaults.standard.set(namePattern.text, forKey: "namePattern")
            destinationChanged()
        }
    }
    /// The welcome screen shows once, on the first launch.
    var showsWelcome: Bool { didSet { UserDefaults.standard.set(!showsWelcome, forKey: "welcomed") } }
    var showsInspector = true
    var confirmingReplace = false
    /// The main button at work.
    @MainActor struct Run {
        var items: [Item]
        var progress = 0.0
        var isSaving = false
        var finished: Int { items.count { !$0.isRunning && $0.state != .idle } }
    }
    private(set) var run: Run?
    /// How the last run ended, until the list or the settings change.
    private(set) var summary: String?
    @ObservationIgnored private var runTask: Task<Void, Never>?
    var message: String?

    private(set) var hasKey = false
    private(set) var tinyPNGUsed: Int?
    private(set) var tinyPNGStatus: String?

    @ObservationIgnored private var tinyPNG: TinyPNG?
    @ObservationIgnored private var debounce: Task<Void, Never>?
    // Encoders use one core each, apart from oxipng; video has one hardware encoder.
    @ObservationIgnored private let fileGate = Gate(max(2, ProcessInfo.processInfo.activeProcessorCount / 2))
    @ObservationIgnored private let videoGate = Gate(1)
    @ObservationIgnored let work = FileManager.default.temporaryDirectory
        .appending(path: "\(workPrefix)\(ProcessInfo.processInfo.processIdentifier)")
    private static let workPrefix = "Shekel-work-"

    private init() {
        let defaults = UserDefaults.standard
        recipe = Self.load("recipe") ?? Recipe()
        presets = Self.load("presets") ?? []
        appearance = defaults.string(forKey: "appearance").flatMap(Appearance.init) ?? .system
        saveMode = defaults.string(forKey: "saveMode").flatMap(SaveMode.init) ?? .beside
        saveFolder = defaults.string(forKey: "saveFolder").map { URL(fileURLWithPath: $0) }
        namePattern = defaults.string(forKey: "namePattern").map { NamePattern($0) } ?? .standard
        Self.removeLeftovers()
        showsWelcome = !defaults.bool(forKey: "welcomed")
    }

    // MARK: List

    var selected: Item? { items.first { $0.id == selection } }
    /// What the main button would compress and save.
    var pending: [Item] {
        items.filter { item in
            switch item.state {
            case .idle, .queued, .working: true
            case .done(let outcome): outcome.changed && !item.isSaved
            case .awaitingSend, .failed, .replaced: false
            }
        }
    }
    var awaitingSend: [Item] { items.filter { $0.state == .awaitingSend } }
    var isBusy: Bool { items.contains(where: \.isRunning) }

    func add(_ urls: [URL]) {
        let urls = urls.flatMap(expand), added = Set(urls)
        // A replaced file can come back to be compressed again.
        items.removeAll { $0.isReplaced && added.contains($0.url) }
        summary = nil
        var known = Set(items.map(\.url)), skipped = 0
        for url in urls where known.insert(url).inserted {
            guard let kind = MediaKind(url: url) else { skipped += 1; continue }
            let item = Item(url: url, kind: kind)
            items.append(item)
            loadThumbnail(item)
            schedule(item)
        }
        if selected == nil { selection = items.first?.id }
        if skipped > 0 {
            message = "\(skipped) \(skipped == 1 ? "file was" : "files were") skipped. "
                + "Shekel takes JPEG, PNG, WebP, AVIF, HEIC, TIFF, GIF, SVG, PDF, MP4, MOV, MKV and WebM."
        }
    }

    /// The supported files inside a folder, or the file itself.
    private func expand(_ url: URL) -> [URL] {
        guard (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else {
            return [url.standardizedFileURL]
        }
        let files = FileManager.default.enumerator(
            at: url, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles, .skipsPackageDescendants])
        return (files?.allObjects as? [URL] ?? [])
            .filter { MediaKind(url: $0) != nil }
            .map(\.standardizedFileURL)
            .sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
    }

    func chooseFiles() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = true
        panel.allowedContentTypes = [.image, .pdf, .mpeg4Movie, .quickTimeMovie, .folder]
            + ["mkv", "webm"].compactMap { UTType(filenameExtension: $0) }
        if panel.runModal() == .OK { add(panel.urls) }
    }

    func remove(_ item: Item) {
        item.task?.cancel()
        guard let index = items.firstIndex(where: { $0.id == item.id }) else { return }
        items.remove(at: index)
        summary = nil
        if selection == item.id { selection = items.isEmpty ? nil : items[min(index, items.count - 1)].id }
    }

    func clear() {
        items.forEach { $0.task?.cancel() }
        items = []
        selection = nil
        summary = nil
    }

    private func loadThumbnail(_ item: Item) {
        let request = QLThumbnailGenerator.Request(
            fileAt: item.url, size: CGSize(width: 40, height: 40), scale: 2, representationTypes: .thumbnail)
        Task {
            item.thumbnail = try? await QLThumbnailGenerator.shared.generateBestRepresentation(for: request).nsImage
            // Finder has no pictures for MKV and WebM.
            if item.thumbnail == nil, item.kind == .video,
               let frame = await Preview.image(item.url, .video, position: 1) {
                item.thumbnail = NSImage(cgImage: frame, size: .zero)
            }
        }
    }

    // MARK: Compressing

    private func recipeChanged() {
        save(recipe, "recipe")
        summary = nil
        if recipe.imageEngine == .tinyPNG, tinyPNG == nil { loadKey() }
        debounce?.cancel()
        debounce = Task {
            // Long enough that dragging the slider doesn't start an encode per step.
            try? await Task.sleep(for: .milliseconds(350))
            guard !Task.isCancelled else { return }
            for item in items where item.signature != recipe.signature(for: item.kind) { schedule(item) }
        }
    }

    private func schedule(_ item: Item) {
        guard !item.isReplaced else { return }
        item.task?.cancel()
        let signature = recipe.signature(for: item.kind)
        item.signature = signature
        if let known = item.results[signature] {
            item.state = .done(known)
        } else if item.kind == .image, recipe.imageEngine == .tinyPNG {
            loadKey()
            item.state = .awaitingSend
        } else if item.id != selection {
            item.signature = nil
            item.state = .idle
        } else {
            start(item, signature)
        }
    }

    func sendToTinyPNG() {
        guard tinyPNG != nil else {
            message = TinyPNGError.noKey.localizedDescription
            return
        }
        for item in awaitingSend { start(item, recipe.signature(for: item.kind)) }
    }

    func retry(_ item: Item) {
        guard item.changedOnDisk, let index = items.firstIndex(where: { $0 === item }) else { return schedule(item) }
        // Everything known about it is from the older version.
        let fresh = Item(url: item.url, kind: item.kind)
        items[index] = fresh
        loadThumbnail(fresh)
        selection = fresh.id
    }

    /// Shorter than this, the animation is a flicker instead of a sign of work.
    private static let shownFor = Duration.milliseconds(700)

    private func start(_ item: Item, _ signature: String) {
        item.state = .queued
        let recipe = recipe, client = tinyPNG, work = work
        let gate = item.kind == .video ? videoGate : fileGate
        item.task = Task {
            await gate.enter()
            var state: Item.State?
            let began = ContinuousClock.now
            if !Task.isCancelled {
                item.state = .working(item.kind == .video ? 0 : nil)
                do {
                    let outcome = try await Compressor.run(
                        item.url, kind: item.kind, recipe: recipe, tinyPNG: client, work: work
                    ) { value in
                        Task { @MainActor in
                            if item.signature == signature, case .working = item.state { item.state = .working(value) }
                        }
                    }
                    // Kept even if the settings moved on: a TinyPNG result was paid for.
                    item.results[signature] = outcome
                    state = .done(outcome)
                } catch {
                    state = .failed(error.localizedDescription)
                }
            }
            await gate.leave()
            // The next file is already running, so this only delays the picture.
            try? await Task.sleep(until: began + Self.shownFor)
            // A newer run may own the item by now.
            if let state, !Task.isCancelled, item.signature == signature { item.state = state }
            if item.kind == .image, recipe.imageEngine == .tinyPNG { tinyPNGUsed = await client?.used ?? tinyPNGUsed }
        }
    }

    // MARK: Saving

    func requestRun() {
        guard run == nil, !pending.isEmpty else { return }
        if saveMode == .replace { confirmingReplace = true } else { startRun() }
    }

    /// Long enough to read what is happening and to change one's mind.
    private static let shortestRun = Duration.milliseconds(1500)

    /// Compresses everything first and writes after, so that cancelling in between
    /// leaves every original as it was.
    func startRun() {
        guard run == nil else { return }
        let items = pending, began = ContinuousClock.now
        guard !items.isEmpty else { return }
        summary = nil
        run = Run(items: items)
        for item in items where item.state == .idle {
            let signature = recipe.signature(for: item.kind)
            item.signature = signature
            start(item, signature)
        }
        runTask = Task {
            while !Task.isCancelled {
                let time = min(1, (ContinuousClock.now - began) / Self.shortestRun)
                let work = items.reduce(0.0) { $0 + Self.progress(of: $1) } / Double(items.count)
                run?.progress = min(time, work)
                if time >= 1, !items.contains(where: \.isRunning) { break }
                try? await Task.sleep(for: .milliseconds(50))
            }
            await finishRun(items)
        }
    }

    func cancelRun() { runTask?.cancel() }

    private static func progress(of item: Item) -> Double {
        switch item.state {
        case .idle, .queued: 0
        // Only video says how far it is.
        case .working(let value): value ?? 0.5
        case .done, .replaced, .failed, .awaitingSend: 1
        }
    }

    private func finishRun(_ items: [Item]) async {
        var saved = 0, failed = 0, unchanged = 0, freed: Int64 = 0
        if !Task.isCancelled { run?.isSaving = true }
        for item in items where !Task.isCancelled && self.items.contains(where: { $0 === item }) {
            guard let outcome = item.outcome else { failed += 1; continue }
            guard outcome.changed else { unchanged += 1; continue }
            if await save(item, outcome) { saved += 1; freed += item.bytes - outcome.bytes } else { failed += 1 }
        }
        let cancelled = Task.isCancelled
        for item in items where item.isRunning {
            item.task?.cancel()
            item.signature = nil
            item.state = .idle
        }
        run = nil
        if let selected, selected.state == .idle { schedule(selected) }

        let files = "\(saved) \(saved == 1 ? "file" : "files") \(saveMode == .replace ? "replaced" : "saved")"
        var parts = cancelled ? [saved == 0 ? "Cancelled, nothing was changed" : "Cancelled after \(files)"]
            : saved > 0 ? [files] : []
        if !cancelled, freed > 0 { parts.append("\(freed.fileSize) freed") }
        if unchanged > 0 { parts.append("\(unchanged) already small") }
        if failed > 0 { parts.append("\(failed) failed") }
        summary = parts.joined(separator: ", ")
    }

    private func save(_ item: Item, _ outcome: Outcome) async -> Bool {
        let mode = saveMode, folder = saveFolder, pattern = namePattern, original = item.url
        if mode == .replace, item.changedOnDisk {
            item.state = .failed("It changed after you added it. Try again to compress the new version.")
            return false
        }
        do {
            let target = try await Task.detached {
                try Saver.save(outcome.url, original: original, mode: mode, folder: folder, pattern: pattern)
            }.value
            item.savedSignature = item.signature
            if mode == .replace {
                item.url = target
                item.state = .replaced(outcome)
            }
            return true
        } catch {
            item.state = .failed(error.localizedDescription)
            return false
        }
    }

    /// Saved results can be saved again somewhere else.
    private func destinationChanged() {
        items.forEach { $0.savedSignature = nil }
        summary = nil
    }

    func chooseSaveFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.prompt = "Choose"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        saveFolder = url
        saveMode = .folder
    }

    /// Copies of the user's files left behind by a crash. A folder whose process is
    /// still running belongs to another open Shekel.
    private static func removeLeftovers() {
        let files = FileManager.default, own = ProcessInfo.processInfo.processIdentifier
        for folder in (try? files.contentsOfDirectory(at: files.temporaryDirectory, includingPropertiesForKeys: nil)) ?? [] {
            guard folder.lastPathComponent.hasPrefix(workPrefix),
                  let owner = Int32(folder.lastPathComponent.dropFirst(workPrefix.count)),
                  owner == own || kill(owner, 0) != 0
            else { continue }
            try? files.removeItem(at: folder)
        }
    }

    /// The film itself, or a copy macOS can play.
    func playable(_ url: URL) async -> URL? { try? await Containers.shared.playable(url, in: work) }

    func removeWorkFolder() { try? FileManager.default.removeItem(at: work) }

    // MARK: TinyPNG

    /// Reading the keychain can ask for permission, so it waits until it is needed.
    func loadKey() {
        guard tinyPNG == nil, let key = Keychain.read(), !key.isEmpty else { return }
        connect(key)
    }

    func saveKey(_ key: String) {
        let key = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard Keychain.write(key) else {
            tinyPNGStatus = "The key couldn’t be saved in the Keychain."
            return
        }
        if key.isEmpty {
            tinyPNG = nil
            hasKey = false
            tinyPNGUsed = nil
            tinyPNGStatus = nil
        } else {
            connect(key)
        }
    }

    private func connect(_ key: String) {
        let client = TinyPNG(key: key)
        tinyPNG = client
        hasKey = true
        tinyPNGStatus = nil
        Task {
            do { tinyPNGUsed = try await client.refreshUsage() } catch { tinyPNGStatus = error.localizedDescription }
        }
    }

    // MARK: Preferences

    /// On the app, so alerts, panels and the Settings window follow too.
    func applyAppearance() { NSApp.appearance = appearance.nsAppearance }

    private func save(_ value: some Encodable, _ key: String) {
        UserDefaults.standard.set(try? JSONEncoder().encode(value), forKey: key)
    }

    private static func load<T: Decodable>(_ key: String) -> T? {
        UserDefaults.standard.data(forKey: key).flatMap { try? JSONDecoder().decode(T.self, from: $0) }
    }
}
