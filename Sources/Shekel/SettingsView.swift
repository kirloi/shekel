import ShekelKit
import SwiftUI

/// The options, in the same cards as the sidebar.
struct SettingsView: View {
    @Environment(Store.self) private var store

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            AppearanceSettings(store: store)
            UpdateSettings()
            FolderSettings()
            TinyPNGSettings()
        }
        .buttonStyle(TileButtonStyle())
        .padding(12)
        .frame(width: 520)
        .fixedSize(horizontal: false, vertical: true)
        .background(Brand.page.ignoresSafeArea())
    }
}

private struct AppearanceSettings: View {
    @Bindable var store: Store

    var body: some View {
        SettingsCard(title: "Appearance", symbol: "circle.lefthalf.filled") {
            ChoiceGrid(label: "Appearance", choices: Appearance.allCases.map { Choice(value: $0, title: $0.title, symbol: $0.symbol) },
                       selection: $store.appearance)
        }
    }
}

private struct UpdateSettings: View {
    @Bindable private var updates = Updates.shared

    var body: some View {
        SettingsCard(title: "Updates", symbol: "arrow.down.circle") {
            SwitchRow(title: "Keep Shekel up to date", isOn: $updates.isOn)
            Explanation("Asks GitHub once a day, and installs a new version when you quit. Nothing about you or your files is sent.")
            HStack {
                Text(status).font(.callout)
                Spacer()
                if updates.available != nil {
                    if updates.canInstall {
                        Button("Install and Restart") { updates.install() }.disabled(updates.isChecking)
                            .help("Shekel closes and opens again with an empty list")
                    }
                    if !updates.canInstall || updates.hasFailed {
                        Button("Download…") { updates.download() }.help("Opens the download page in your browser")
                    }
                } else {
                    Button("Check Now") { Task { await updates.check() } }.disabled(updates.isChecking)
                }
            }
        }
    }

    private var status: String {
        if let news = updates.news { return news }
        return updates.isChecking ? "Asking GitHub…" : updates.answer ?? "You have Shekel \(Updates.current)."
    }
}

private struct FolderSettings: View {
    private let watch = FolderWatch.shared

    var body: some View {
        SettingsCard(title: "Watched folder", symbol: "folder.badge.gearshape") {
            HStack {
                if let folder = watch.folder {
                    Label(folder.lastPathComponent, systemImage: "folder").lineLimit(1).truncationMode(.middle).help(folder.path)
                } else {
                    Text("No folder yet").foregroundStyle(.secondary)
                }
                Spacer()
                if watch.isOn { Button("Stop") { watch.stop() }.help("Stop watching this folder") }
                Button(watch.isOn ? "Change…" : "Choose Folder…") { watch.choose() }
            }
            .font(.callout)
            if let status = watch.status { Explanation(status) }
            Explanation("While Shekel is open, new files in this folder are compressed on this Mac with the settings in "
                + "the sidebar. The results go to “\(WatchedFolder.outputName)” inside it, and the originals stay.")
        }
    }
}

private struct TinyPNGSettings: View {
    @Environment(Store.self) private var store
    @State private var key = ""

    var body: some View {
        SettingsCard(title: "TinyPNG", symbol: "key") {
            HStack {
                SecureField("API key", text: $key, prompt: Text(store.hasKey ? "Saved in the Keychain" : "API key"))
                    .textFieldStyle(.plain)
                    .padding(.horizontal, 10)
                    .frame(height: 28)
                    .background(Brand.tile, in: RoundedRectangle(cornerRadius: 7))
                Button("Save Key") { store.saveKey(key); key = "" }.disabled(key.isEmpty)
                if store.hasKey { Button("Remove Key", role: .destructive) { store.saveKey("") } }
            }
            if store.hasKey { TinyPNGUsage() }
            Explanation("Images are uploaded only when you press Send. Each one uses 1 of the \(TinyPNG.monthlyCap) free "
                + "compressions a month, or 2 when the format changes. Shekel asks TinyPNG for the count before "
                + "every upload and never goes past the free ones.")
            if !store.hasKey {
                Button("Get a Free Key…") { NSWorkspace.shared.open(URL(string: "https://tinypng.com/developers")!) }
                    .help("Opens tinypng.com in your browser")
            }
        }
        .onAppear { store.loadKey() }
    }
}

/// Quiet text that says what a setting does.
private struct Explanation: View {
    let text: String
    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }
}
