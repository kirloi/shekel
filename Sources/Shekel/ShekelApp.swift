import SwiftUI

@main
struct ShekelApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    var body: some Scene {
        Window("Shekel", id: "main") {
            MainView()
                .environment(Store.shared)
                .tint(.shekel)
                .frame(minWidth: 860, minHeight: 520)
        }
        .defaultSize(width: 1180, height: 740)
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
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        MainActor.assumeIsolated { Store.shared.add(urls) }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    func applicationWillTerminate(_ notification: Notification) {
        MainActor.assumeIsolated { Store.shared.removeWorkFolder() }
    }
}

struct AppCommands: Commands {
    let store: Store

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("Add Files…") { store.chooseFiles() }.keyboardShortcut("o")
        }
        CommandGroup(replacing: .saveItem) {
            Button("Save All") { store.requestSave() }
                .keyboardShortcut("s")
                .disabled(store.unsaved.isEmpty)
        }
        CommandGroup(after: .pasteboard) {
            Button("Clear List") { store.clear() }
                .keyboardShortcut(.delete, modifiers: [.command, .shift])
                .disabled(store.items.isEmpty)
        }
    }
}

extension Color {
    /// Old bronze, darker on light backgrounds so it keeps its contrast.
    static let shekel = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            ? NSColor(srgbRed: 0.86, green: 0.65, blue: 0.36, alpha: 1)
            : NSColor(srgbRed: 0.55, green: 0.36, blue: 0.11, alpha: 1)
    })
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
