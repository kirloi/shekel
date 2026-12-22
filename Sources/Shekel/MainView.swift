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
            Inspector().inspectorColumnWidth(min: 300, ideal: 320, max: 380)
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
            Button("Replace \(store.unsaved.count)", role: .destructive) { store.saveAll() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("The compressed files take their place, and the originals go to the Trash.")
        }
        .alert("Shekel \(updates.available ?? "") is available", isPresented: Binding(
            get: { updates.available != nil }, set: { if !$0 { updates.available = nil } })
        ) {
            Button("Download") { NSWorkspace.shared.open(UpdateCheck.page) }
            Button("Later", role: .cancel) {}
        } message: {
            Text("The download page opens in your browser.")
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
            Text("Nothing is written until you save. Files stay on this Mac unless you choose TinyPNG.")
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
                Button("Remove from List") { store.remove(item) }
            }
        }
        .onDeleteCommand { if let item = store.selected { store.remove(item) } }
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
        case .queued, .working: Text(item.bytes.fileSize)
        }
    }

    @ViewBuilder private var trailing: some View {
        switch item.state {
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
        let done = store.items.filter { $0.outcome != nil }
        let before = done.reduce(Int64(0)) { $0 + $1.bytes }
        let after = done.reduce(Int64(0)) { $0 + ($1.outcome?.bytes ?? 0) }
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 1) {
                if !done.isEmpty { Text("\(before.fileSize) → \(after.fileSize)").monospacedDigit() }
                Text("\(done.count) of \(store.items.count) files").font(.caption).foregroundStyle(.secondary)
                    .fixedSize()
            }
            if before > 0 {
                Text(change(from: before, to: after))
                    .font(.title.weight(.bold)).monospacedDigit().foregroundStyle(.tint)
            }
            Spacer()
            if store.isBusy { ProgressView().controlSize(.small) }
            if !store.awaitingSend.isEmpty {
                Button("Send \(store.awaitingSend.count) to TinyPNG", systemImage: "icloud.and.arrow.up") { store.sendToTinyPNG() }
                    .buttonStyle(QuietButtonStyle())
                    .fixedSize()
                    .help("Uploads these images to TinyPNG and uses this month’s free compressions")
            }
            Button(saveTitle, systemImage: "square.and.arrow.down") { store.requestSave() }
                .buttonStyle(ProminentButtonStyle())
                .disabled(store.unsaved.isEmpty)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(Brand.card)
    }

    private var saveTitle: String {
        let verb = store.saveMode == .replace ? "Replace" : "Save"
        return store.unsaved.isEmpty ? verb : "\(verb) \(store.unsaved.count)"
    }
}
