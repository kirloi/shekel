import ShekelKit
import SwiftUI

struct MainView: View {
    @Environment(Store.self) private var store
    @State private var showsInspector = true
    @State private var isTargeted = false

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
        .inspector(isPresented: $showsInspector) {
            Inspector().inspectorColumnWidth(min: 250, ideal: 270, max: 320)
        }
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button("Add Files", systemImage: "plus") { store.chooseFiles() }.help("Add files or folders")
            }
            ToolbarItem(placement: .primaryAction) {
                Button("Settings Panel", systemImage: "sidebar.trailing") { showsInspector.toggle() }
                    .help("Show or hide the compression settings")
            }
        }
        .dropDestination(for: URL.self) { urls, _ in
            store.add(urls)
            return true
        } isTargeted: { isTargeted = $0 }
        .alert("Replace the originals?", isPresented: $store.confirmingReplace) {
            Button("Replace \(store.unsaved.count)", role: .destructive) { store.saveAll() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("The compressed files take their place, and the originals go to the Trash.")
        }
        .alert("Shekel", isPresented: Binding(get: { store.message != nil }, set: { if !$0 { store.message = nil } })) {
            Button("OK") {}
        } message: {
            Text(store.message ?? "")
        }
    }
}

struct EmptyState: View {
    @Environment(Store.self) private var store
    let isTargeted: Bool

    var body: some View {
        VStack(spacing: 14) {
            Image(systemName: "arrow.down.right.and.arrow.up.left")
                .font(.system(size: 40, weight: .light))
                .foregroundStyle(.tint)
                .accessibilityHidden(true)
            Text("Drop images, PDFs and videos here").font(.title2.weight(.semibold))
            Text("Originals stay as they are. Files stay on this Mac unless you choose TinyPNG.")
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            Button("Choose Files…") { store.chooseFiles() }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .padding(.top, 6)
        }
        .padding(40)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background {
            RoundedRectangle(cornerRadius: 14)
                .strokeBorder(style: StrokeStyle(lineWidth: isTargeted ? 2 : 1, dash: [6, 5]))
                .foregroundStyle(isTargeted ? AnyShapeStyle(.tint) : AnyShapeStyle(.separator))
                .padding(20)
        }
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
        case .pdf: "doc"
        case .video: "film"
        }
    }

    private var help: String { if case .failed(let reason) = item.state { reason } else { item.url.path } }

    @ViewBuilder private var detail: some View {
        switch item.state {
        case .done(let outcome) where outcome.changed: Text("\(item.bytes.fileSize) → \(outcome.bytes.fileSize)")
        case .done(let outcome): Text(outcome.note ?? item.bytes.fileSize)
        case .failed(let reason): Text(reason).foregroundStyle(.red)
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
        case .failed: Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.red).accessibilityLabel("Failed")
        case .done(let outcome) where outcome.changed:
            VStack(alignment: .trailing, spacing: 2) {
                Text(change(from: item.bytes, to: outcome.bytes)).monospacedDigit().fontWeight(.semibold)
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
                Text(done.isEmpty ? "Nothing compressed yet" : "\(before.fileSize) → \(after.fileSize)")
                    .monospacedDigit()
                Text("\(done.count) of \(store.items.count) files").font(.caption).foregroundStyle(.secondary)
            }
            if before > 0 {
                Text(change(from: before, to: after))
                    .font(.title2.weight(.semibold)).monospacedDigit().foregroundStyle(.tint)
            }
            Spacer()
            if store.isBusy { ProgressView().controlSize(.small) }
            if !store.awaitingSend.isEmpty {
                Button("Send \(store.awaitingSend.count) to TinyPNG") { store.sendToTinyPNG() }
                    .help("Uploads these images to TinyPNG and uses this month’s free compressions")
            }
            Button(store.unsaved.isEmpty ? "Save" : "Save \(store.unsaved.count)") { store.requestSave() }
                .buttonStyle(.borderedProminent)
                .disabled(store.unsaved.isEmpty)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(.bar)
    }
}
