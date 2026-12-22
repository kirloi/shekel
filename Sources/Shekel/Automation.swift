import AppKit
import Observation
import ShekelKit

/// Compresses what arrives in a chosen folder, while Shekel is open.
@MainActor @Observable
final class FolderWatch {
    static let shared = FolderWatch()

    private(set) var folder: URL?
    private(set) var status: String?
    var isOn: Bool { folder != nil }

    @ObservationIgnored private var watched: WatchedFolder?
    @ObservationIgnored private var source: DispatchSourceFileSystemObject?
    @ObservationIgnored private var loop: Task<Void, Never>?
    @ObservationIgnored private var done = 0

    func resume() {
        guard let path = UserDefaults.standard.string(forKey: "watchFolder") else { return }
        let seen = UserDefaults.standard.stringArray(forKey: "watchSeen") ?? []
        start(WatchedFolder(URL(fileURLWithPath: path), seen: Set(seen)))
    }

    func choose() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.prompt = "Watch"
        panel.message = "New files here are compressed into a folder called “\(WatchedFolder.outputName)”."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        watch(url)
    }

    func watch(_ url: URL) {
        stop()
        var watched = WatchedFolder(url)
        watched.ignoreCurrentFiles()
        UserDefaults.standard.set(url.path, forKey: "watchFolder")
        start(watched)
    }

    func stop() {
        loop?.cancel()
        source?.cancel()
        (loop, source, watched, folder, status, done) = (nil, nil, nil, nil, nil, 0)
        UserDefaults.standard.removeObject(forKey: "watchFolder")
        UserDefaults.standard.removeObject(forKey: "watchSeen")
    }

    private func start(_ watched: WatchedFolder) {
        self.watched = watched
        folder = watched.url
        remember()
        let descriptor = open(watched.url.path, O_EVTONLY)
        guard descriptor >= 0 else {
            status = "This folder can’t be opened. Choose it again."
            return
        }
        status = "Waiting for new files."
        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: descriptor, eventMask: [.write, .delete, .rename], queue: .main)
        source.setEventHandler { [weak self] in
            MainActor.assumeIsolated {
                guard let self, let source = self.source else { return }
                if source.data.isDisjoint(with: [.delete, .rename]) { return self.look() }
                source.cancel()
                self.status = "The folder was moved or deleted. Choose it again."
            }
        }
        source.setCancelHandler { close(descriptor) }
        self.source = source
        source.resume()
        look()
    }

    /// Looks until every new file has arrived and been compressed.
    private func look() {
        guard loop == nil else { return }
        loop = Task {
            while !Task.isCancelled, let (ready, waiting) = watched?.look(), waiting || !ready.isEmpty {
                for file in ready {
                    await compress(file)
                    if Task.isCancelled { return }
                }
                remember()
                try? await Task.sleep(for: .seconds(1.5))
            }
            if !Task.isCancelled { loop = nil }
        }
    }

    private func compress(_ file: URL) async {
        guard let kind = MediaKind(url: file), let output = watched?.output else { return }
        status = "Compressing \(file.lastPathComponent)…"
        var recipe = Store.shared.recipe
        // An upload always waits for a click, so this never uses TinyPNG.
        recipe.imageEngine = .local
        // Video has no lossless mode, and nobody is here to choose another.
        if kind == .video, recipe.mode == .lossless { recipe.mode = .automatic }
        do {
            let outcome = try await Compressor.run(file, kind: kind, recipe: recipe, tinyPNG: nil, work: Store.shared.work)
            defer { if outcome.changed { try? FileManager.default.removeItem(at: outcome.url) } }
            guard !Task.isCancelled else { return }
            try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
            // A file that can't get smaller is copied as it is, so the folder is complete.
            _ = try Saver.save(outcome.url, original: file, mode: .folder, folder: output, pattern: NamePattern(NamePattern.token))
            done += 1
            status = "\(done) \(done == 1 ? "file" : "files") compressed. Last: \(file.lastPathComponent)."
        } catch {
            if !Task.isCancelled { status = "\(file.lastPathComponent): \(error.localizedDescription)" }
        }
        await Containers.shared.forget(file)
    }

    private func remember() {
        UserDefaults.standard.set(watched.map { Array($0.seen) }, forKey: "watchSeen")
    }
}

/// Tells when there is a new version, only if asked to look.
@MainActor @Observable
final class Updates {
    static let shared = Updates()

    /// Off until the user turns it on: it is the only request Shekel makes by itself.
    var isOn = UserDefaults.standard.bool(forKey: "checksUpdates") {
        didSet {
            UserDefaults.standard.set(isOn, forKey: "checksUpdates")
            if isOn { check() }
        }
    }
    /// The newer version to offer.
    var available: String?

    /// Once a day at most.
    func checkIfDue() {
        guard isOn, -(UserDefaults.standard.object(forKey: "lastUpdateCheck") as? Date ?? .distantPast).timeIntervalSinceNow > 86_400
        else { return }
        check()
    }

    /// Asked for from the menu, it also answers when there is nothing new.
    func check(answers: Bool = false) {
        Task {
            let current = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0"
            do {
                let latest = try await UpdateCheck.latest()
                UserDefaults.standard.set(Date(), forKey: "lastUpdateCheck")
                if UpdateCheck.isNewer(latest, than: current) { available = latest }
                else if answers { Store.shared.message = "Shekel \(current) is the latest version." }
            } catch {
                if answers { Store.shared.message = "GitHub didn’t answer. Check your connection and try again." }
            }
        }
    }
}
