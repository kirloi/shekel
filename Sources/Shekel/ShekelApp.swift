import SwiftUI

@main
struct ShekelApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    var body: some Scene {
        Window("Shekel", id: "main") {
            MainView()
                .environment(Store.shared)
                .tint(.shekel)
                .frame(minWidth: 1000, minHeight: 520)
        }
        .defaultSize(width: 1240, height: 820)
        .commands { AppCommands(store: .shared) }

        Settings {
            SettingsView().environment(Store.shared).tint(.shekel)
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        // `swift run` has no bundle, and without this it would have no Dock icon or menu.
        if Bundle.main.bundleIdentifier == nil { NSApp.setActivationPolicy(.regular) }
        MainActor.assumeIsolated {
            Store.shared.applyAppearance()
            FolderWatch.shared.resume()
            Updates.shared.checkIfDue()
        }
        NSApp.servicesProvider = self
    }

    /// “Compress with Shekel” in Finder's right-click menu; declared in Info.plist.
    @objc func compressFiles(_ pasteboard: NSPasteboard, userData: String, error: AutoreleasingUnsafeMutablePointer<NSString>) {
        let urls = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        MainActor.assumeIsolated {
            Store.shared.add(urls)
            NSApp.activate()
            NSApp.windows.first { $0.identifier?.rawValue == "main" }?.makeKeyAndOrderFront(nil)
        }
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        MainActor.assumeIsolated { Updates.shared.checkIfDue() }
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        MainActor.assumeIsolated { Store.shared.add(urls) }
    }

    /// Watching a folder goes on with the window closed.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        MainActor.assumeIsolated { !FolderWatch.shared.isOn }
    }

    func applicationWillTerminate(_ notification: Notification) {
        MainActor.assumeIsolated {
            Store.shared.removeWorkFolder()
            Updates.shared.finish()
        }
    }
}

struct AppCommands: Commands {
    let store: Store

    var body: some Commands {
        CommandGroup(after: .appInfo) {
            Button("Check for Updates…") { Updates.shared.checkFromMenu() }
        }
        CommandGroup(replacing: .newItem) {
            Button("Add Files…") { store.chooseFiles() }.keyboardShortcut("o")
        }
        CommandGroup(replacing: .saveItem) {
            Button("Compress All") { store.requestRun() }
                .keyboardShortcut("s")
                .disabled(store.pending.isEmpty || store.run != nil)
        }
        CommandGroup(before: .toolbar) {
            AppearancePicker(store: store).pickerStyle(.inline)
            Divider()
        }
        CommandGroup(after: .pasteboard) {
            Button("Clear List") { store.clear() }
                .keyboardShortcut(.delete, modifiers: [.command, .shift])
                .disabled(store.items.isEmpty || store.run != nil)
        }
    }
}

struct AppearancePicker: View {
    @Bindable var store: Store

    var body: some View {
        Picker("Appearance", selection: $store.appearance) {
            ForEach(Appearance.allCases) { Label($0.title, systemImage: $0.symbol).tag($0) }
        }
    }
}

extension Color {
    /// The red for text and symbols, lighter on dark backgrounds for contrast.
    static let shekel = Brand.adaptive(light: 0xE0281E, dark: 0xFF5147)
}

extension Int64 {
    var fileSize: String { formatted(.byteCount(style: .file)) }
}

/// “−74%”, or “+3%” when a requested conversion came out larger.
func change(from before: Int64, to after: Int64) -> String {
    guard before > 0 else { return "" }
    let percent = Int((Double(after - before) / Double(before) * 100).rounded())
    return percent == 0 ? "0%" : percent < 0 ? "−\(-percent)%" : "+\(percent)%"
}
