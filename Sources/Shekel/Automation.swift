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

/// Finds a new version and installs it, only if asked to.
@MainActor @Observable
final class Updates {
    static let shared = Updates()
    static let current = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0"

    /// Off until the user turns it on: it is the only request Shekel makes by itself.
    var isOn = UserDefaults.standard.bool(forKey: "checksUpdates") {
        didSet {
            UserDefaults.standard.set(isOn, forKey: "checksUpdates")
            if isOn { Task { await check() } }
        }
    }
    /// The newer version to offer.
    private(set) var available: String?
    /// Offers it over the main window. In the settings it is in view already.
    var isOffering = false
    private(set) var isChecking = false
    /// What the last check found, when it wasn't a newer version.
    private(set) var answer: String?

    /// Once a day at most.
    func checkIfDue() {
        guard isOn, -(UserDefaults.standard.object(forKey: "lastUpdateCheck") as? Date ?? .distantPast).timeIntervalSinceNow > 86_400
        else { return }
        Task {
            await check()
            // One that can install itself does it quietly, when Shekel quits.
            isOffering = available != nil && !canInstall
        }
    }

    /// Asked for from the menu: it also answers when there is nothing new.
    func checkFromMenu() {
        Task {
            await check()
            isOffering = available != nil
            if !isOffering { Store.shared.message = answer }
        }
    }

    func check() async {
        await ask()
        if isOn, canInstall { await bring() }
    }

    private func ask() async {
        guard !isChecking else { return }
        isChecking = true
        defer { isChecking = false }
        do {
            let latest = try await UpdateCheck.latest()
            UserDefaults.standard.set(Date(), forKey: "lastUpdateCheck")
            available = UpdateCheck.isNewer(latest.version, than: Self.current) ? latest.version : nil
            release = latest
            answer = "Shekel \(Self.current) is the latest version."
        } catch {
            answer = "GitHub didn’t answer. Check your connection and try again."
        }
    }

    func download() { NSWorkspace.shared.open(UpdateCheck.page) }

    /// The new version, checked and waiting for Shekel to quit.
    private var ready: URL?
    private var release: UpdateCheck.Release?
    private var opensAgain = false
    var isReady: Bool { ready != nil }
    /// Without it there is only the download page.
    var canInstall: Bool { available != nil && release?.image != nil && UpdateInstaller.canReplace(Bundle.main.bundleURL) }

    /// What there is to say about a newer version.
    var news: String? {
        guard let available else { return nil }
        if isChecking { return "Downloading Shekel \(available)…" }
        if let problem { return problem }
        if isReady { return "Shekel \(available) is ready\(isOn ? ", and is installed when you quit" : "")." }
        return "Shekel \(available) is available."
    }
    private var problem: String?
    var hasFailed: Bool { problem != nil }

    private func bring() async {
        guard !isChecking, ready == nil, let release else { return }
        isChecking = true
        defer { isChecking = false }
        do {
            let image = try await UpdateCheck.download(release)
            ready = try await UpdateInstaller.prepare(image, replacing: Bundle.main.bundleURL, version: release.version)
            problem = nil
        } catch {
            problem = "The new version couldn’t be installed. Try again, or download it."
        }
    }

    func install() {
        Task {
            await bring()
            guard isReady else { return }
            opensAgain = true
            NSApp.terminate(nil)
        }
    }

    /// The last thing Shekel does.
    func finish() {
        guard let ready, isOn || opensAgain else { return }
        // It opens again either way: if the swap fails, the old one is still there.
        try? UpdateInstaller.swap(ready, into: Bundle.main.bundleURL)
        if opensAgain { try? UpdateInstaller.reopen(Bundle.main.bundleURL) }
    }
}
