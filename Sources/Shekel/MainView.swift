import ShekelKit
import SwiftUI

struct MainView: View {
    @Environment(Store.self) private var store
    @State private var isTargeted = false
    @Bindable private var updates = Updates.shared

    var body: some View {
        @Bindable var store = store
        Group {
            if store.items.isEmpty {
                EmptyState(isTargeted: isTargeted)
            } else {
                NavigationSplitView {
                    FileList().navigationSplitViewColumnWidth(min: 220, ideal: 260, max: 380)
                } detail: {
                    VStack(spacing: 0) {
                        if let item = store.selected {
                            CompareView(item: item).id(item.id)
                        } else {
                            ContentUnavailableView("Select a file", systemImage: "square.split.2x1")
                        }
                        Divider()
                        SummaryBar()
                    }
                }
            }
        }
        .inspector(isPresented: $store.showsInspector) {
            Inspector().disabled(store.run != nil).inspectorColumnWidth(min: 300, ideal: 320, max: 380)
                .toolbar { if store.showsInspector { sidebarButtons } }
        }
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button { store.chooseFiles() } label: {
                    Label("Add Files", systemImage: "plus").labelStyle(.titleAndIcon)
                }
                .help("Add files or folders")
            }
            if !store.showsInspector { sidebarButtons }
        }
        .dropDestination(for: URL.self) { urls, _ in
            store.add(urls)
            return true
        } isTargeted: { isTargeted = $0 }
        .sheet(isPresented: $store.showsWelcome) { WelcomeSheet(store: store) }
        .alert("Replace the originals?", isPresented: $store.confirmingReplace) {
            Button("Replace \(store.pending.count)", role: .destructive) { store.startRun() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("The compressed files overwrite them, and that can’t be undone. You can still cancel while they are being compressed.")
        }
        .alert("Shekel \(updates.available ?? "") is available", isPresented: $updates.isOffering) {
            if updates.canInstall { Button("Install and Restart") { updates.install() } } else { Button("Download") { updates.download() } }
            Button("Later", role: .cancel) {}
        } message: {
            Text(updates.canInstall ? "Shekel closes and opens again with an empty list. Save the results you want to keep first." : "The download page opens in your browser.")
        }
        .alert("Shekel", isPresented: Binding(get: { store.message != nil }, set: { if !$0 { store.message = nil } })) {
            Button("OK") {}
        } message: {
            Text(store.message ?? "")
        }
    }

    /// Above the sidebar while it is open, beside Add Files when it isn't.
    @ToolbarContentBuilder private var sidebarButtons: some ToolbarContent {
        ToolbarItem(placement: .primaryAction) {
            Menu {
                AppearancePicker(store: store).pickerStyle(.inline).labelsHidden()
            } label: {
                Label("Appearance", systemImage: store.appearance.symbol)
            }
            .help("Light, dark or the same as the Mac")
        }
        ToolbarItem(placement: .primaryAction) {
            SettingsLink { Label("Options", systemImage: "gearshape") }
                .help("Options: appearance, watched folder, updates and TinyPNG key")
        }
        // Keeps the button at the window's edge, where it is with the sidebar closed.
        if store.showsInspector { ToolbarItem(placement: .primaryAction) { Spacer() } }
        ToolbarItem(placement: .primaryAction) {
            Button("Sidebar", systemImage: "sidebar.trailing") { store.showsInspector.toggle() }
                .help("Show or hide the compression settings")
        }
    }
}

struct EmptyState: View {
    @Environment(Store.self) private var store
    let isTargeted: Bool

    var body: some View {
        VStack(spacing: 14) {
            // Missing only under `swift run`, which has no app bundle.
            if let logo = NSImage(named: "Logo") {
                Image(nsImage: logo).resizable().scaledToFit().frame(width: 144, height: 144)
                    .accessibilityHidden(true)
            }
            Text("Drop images, PDFs and videos here").font(.title.weight(.semibold))
            Text("Nothing is written until you press Compress. Files stay on this Mac unless you choose TinyPNG.")
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            Button("Choose Files…") { store.chooseFiles() }
                .buttonStyle(ProminentButtonStyle(large: true))
                .padding(.top, 6)
        }
        .padding(40)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background {
            RoundedRectangle(cornerRadius: 24)
                .fill(Brand.card)
                .strokeBorder(Color.shekel, lineWidth: isTargeted ? 3 : 0)
                .padding(20)
        }
        .background(Brand.page)
    }
}

struct FileList: View {
    @Environment(Store.self) private var store

    var body: some View {
        @Bindable var store = store
        List(store.items, selection: $store.selection) { item in
            FileRow(item: item).contextMenu {
                Button("Show Original in Finder") { NSWorkspace.shared.activateFileViewerSelecting([item.url]) }
                Button("Remove from List") { store.remove(item) }.disabled(store.run != nil)
            }
        }
        .onDeleteCommand { if store.run == nil, let item = store.selected { store.remove(item) } }
    }
}

struct FileRow: View {
    let item: Item

    var body: some View {
        HStack(spacing: 10) {
            Group {
                if let thumbnail = item.thumbnail {
                    Image(nsImage: thumbnail).resizable().scaledToFit()
                } else {
                    Image(systemName: icon).foregroundStyle(.secondary)
                }
            }
            .frame(width: 34, height: 34)
            VStack(alignment: .leading, spacing: 2) {
                Text(item.url.lastPathComponent).lineLimit(1).truncationMode(.middle)
                detail.font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 4)
            trailing
        }
        .padding(.vertical, 3)
        .help(help)
    }

    private var icon: String {
        switch item.kind {
        case .image: "photo"
        case .gif: "photo.stack"
        case .svg: "scribble.variable"
        case .pdf: "doc"
        case .video: "film"
        }
    }

    private var help: String { if case .failed(let reason) = item.state { reason } else { item.url.path } }

    @ViewBuilder private var detail: some View {
        switch item.state {
        case .done(let outcome) where outcome.changed: Text("\(item.bytes.fileSize) → \(outcome.bytes.fileSize)")
        case .done(let outcome): Text(outcome.note ?? item.bytes.fileSize)
        case .failed(let reason): Text(reason)
        case .awaitingSend: Text("\(item.bytes.fileSize), not sent")
        case .replaced(let outcome): Text("\(item.bytes.fileSize) → \(outcome.bytes.fileSize)")
        case .idle, .queued, .working: Text(item.bytes.fileSize)
        }
    }

    @ViewBuilder private var trailing: some View {
        switch item.state {
        case .idle: EmptyView()
        case .replaced(let outcome):
            VStack(alignment: .trailing, spacing: 2) {
                Text(change(from: item.bytes, to: outcome.bytes)).monospacedDigit().font(.body.weight(.semibold))
                Text("Replaced").font(.caption).foregroundStyle(.secondary)
            }
        case .queued: Image(systemName: "clock").foregroundStyle(.tertiary).accessibilityLabel("Waiting")
        case .awaitingSend: Image(systemName: "icloud.and.arrow.up").foregroundStyle(.secondary).accessibilityLabel("Not sent")
        case .working(let value?): ProgressView(value: value).progressViewStyle(.circular).controlSize(.small)
        case .working(nil): ProgressView().controlSize(.small)
        case .failed: Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange).accessibilityLabel("Failed")
        case .done(let outcome) where outcome.changed:
            VStack(alignment: .trailing, spacing: 2) {
                Text(change(from: item.bytes, to: outcome.bytes)).monospacedDigit().font(.body.weight(.semibold))
                if item.isSaved { Text("Saved").font(.caption).foregroundStyle(.secondary) }
            }
        case .done: Image(systemName: "equal").foregroundStyle(.tertiary).accessibilityLabel("No change")
        }
    }
}

/// The batch at a glance, and the one main action.
struct SummaryBar: View {
    @Environment(Store.self) private var store

    var body: some View {
        Group {
            if let run = store.run { RunProgress(run: run) } else { overview }
        }
        .frame(minHeight: 36)
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(Brand.card)
    }

    private var overview: some View {
        let sizes = store.items.compactMap(\.sizes), complete = sizes.count == store.items.count
        let before = store.items.reduce(Int64(0)) { $0 + $1.bytes }
        let after = sizes.reduce(Int64(0)) { $0 + $1.after }
        let count = "\(store.items.count) \(store.items.count == 1 ? "file" : "files")"
        return HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 1) {
                Text(complete ? "\(before.fileSize) → \(after.fileSize)" : before.fileSize).monospacedDigit()
                Text(store.summary ?? count).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            // Only for the whole list: one file's saving would pass for everyone's.
            if complete, before > 0 {
                Text(change(from: before, to: after))
                    .font(.title.weight(.bold)).monospacedDigit().foregroundStyle(.tint)
            }
            Spacer()
            if !store.awaitingSend.isEmpty {
                Button("Send \(store.awaitingSend.count) to TinyPNG", systemImage: "icloud.and.arrow.up") { store.sendToTinyPNG() }
                    .buttonStyle(QuietButtonStyle())
                    .fixedSize()
                    .help("Uploads these images to TinyPNG and uses this month’s free compressions")
            }
            if store.pending.isEmpty, store.awaitingSend.isEmpty {
                Button("Clear List", systemImage: "xmark") { store.clear() }.buttonStyle(QuietButtonStyle()).fixedSize()
            }
            Button(title, systemImage: "arrow.down.right.and.arrow.up.left") { store.requestRun() }
                .buttonStyle(ProminentButtonStyle())
                .fixedSize()
                .disabled(store.pending.isEmpty)
                .help(store.saveMode == .replace
                    ? "Compresses the files and overwrites the originals" : "Compresses the files and saves them as new ones")
        }
    }

    private var title: String {
        let verb = store.saveMode == .replace ? "Compress and Replace" : "Compress"
        return store.pending.isEmpty ? verb : "\(verb) \(store.pending.count)"
    }
}

/// Takes the bar's place while the main button's work runs.
struct RunProgress: View {
    @Environment(Store.self) private var store
    let run: Store.Run

    var body: some View {
        HStack(spacing: 16) {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text(run.isSaving
                        ? (store.saveMode == .replace ? "Replacing…" : "Saving…")
                        : run.items.count == 1 ? "Compressing…"
                        : "Compressing \(min(run.finished + 1, run.items.count)) of \(run.items.count)…")
                    Spacer()
                    Text(run.progress.formatted(.percent.precision(.fractionLength(0))))
                        .foregroundStyle(.secondary).monospacedDigit()
                }
                .font(.callout)
                GeometryReader { geometry in
                    Capsule().fill(Brand.tile)
                    Capsule().fill(Brand.redFill)
                        .frame(width: max(6, geometry.size.width * run.progress))
                        .animation(.linear(duration: 0.15), value: run.progress)
                }
                .frame(height: 6)
                .accessibilityElement()
                .accessibilityLabel("Progress")
                .accessibilityValue(run.progress.formatted(.percent.precision(.fractionLength(0))))
            }
            Button("Cancel") { store.cancelRun() }
                .buttonStyle(QuietButtonStyle())
                .keyboardShortcut(.cancelAction)
                .fixedSize()
        }
    }
}
