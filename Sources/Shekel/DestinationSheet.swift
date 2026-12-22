import ShekelKit
import SwiftUI

/// The first question of a batch: replace the files or make new ones, and for new
/// ones their name and place. Changes apply on Continue.
struct DestinationSheet: View {
    let store: Store
    @Environment(\.dismiss) private var dismiss
    @State private var replaces: Bool
    @State private var usesFolder: Bool
    @State private var folder: URL?
    @State private var name: String
    @State private var asksFirst: Bool

    init(store: Store) {
        self.store = store
        _replaces = State(initialValue: store.saveMode == .replace)
        _usesFolder = State(initialValue: store.saveMode == .folder && store.saveFolder != nil)
        _folder = State(initialValue: store.saveFolder)
        _name = State(initialValue: store.namePattern.text)
        _asksFirst = State(initialValue: store.asksFirst)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text(store.items.count == 1 ? "Where should this file go?" : "Where should these \(store.items.count) files go?")
                    .font(.title2.weight(.bold))
                Text("Nothing is written until you press \(replaces ? "Replace" : "Save").").foregroundStyle(.secondary)
            }
            ChoiceGrid(label: "New files or replace", choices: [
                Choice(value: false, title: "Make new files", symbol: "doc.badge.plus", caption: "Originals stay"),
                Choice(value: true, title: "Replace originals", symbol: "arrow.triangle.2.circlepath",
                       caption: "Originals go to the Trash"),
            ], columns: 2, selection: $replaces)

            if !replaces {
                VStack(alignment: .leading, spacing: 8) {
                    FieldLabel("Name")
                    HStack {
                        TextField("Name", text: $name).textFieldStyle(.roundedBorder).controlSize(.large).labelsHidden()
                        Button("Insert Original Name") { name += NamePattern.token }
                            .disabled(name.contains(NamePattern.token))
                    }
                    Text(example).font(.callout).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)

                    FieldLabel("Location")
                    ChoiceGrid(label: "Location", choices: [
                        Choice(value: false, title: "Next to original", symbol: "doc.on.doc"),
                        Choice(value: true, title: folder?.lastPathComponent ?? "Choose folder…", symbol: "folder"),
                    ], columns: 2, selection: Binding(get: { usesFolder }, set: choose))
                    if usesFolder, let folder {
                        HStack {
                            Text((folder.path as NSString).abbreviatingWithTildeInPath).lineLimit(1).truncationMode(.head)
                                .foregroundStyle(.secondary)
                            Spacer()
                            Button("Change…", action: pickFolder)
                        }
                        .font(.callout)
                    }
                }
            }

            HStack {
                Toggle("Ask for every new batch", isOn: $asksFirst).toggleStyle(.checkbox)
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                    .buttonStyle(QuietButtonStyle())
                Button("Continue", action: apply).buttonStyle(ProminentButtonStyle()).keyboardShortcut(.defaultAction)
            }
            .padding(.top, 4)
        }
        .padding(24)
        .frame(width: 500)
        .background(Brand.card)
        .tint(.shekel)
    }

    private var example: String {
        guard let url = store.items.first?.url else { return "" }
        let new = NamePattern(name).name(for: url.deletingPathExtension().lastPathComponent)
        let ext = store.items.first?.kind == .image ? store.recipe.imageFormat?.fileExtension : nil
        let numbered = store.items.count > 1 && !name.contains(NamePattern.token) ? ", then “\(new) 2”" : ""
        return "\(url.lastPathComponent) → \(new).\(ext ?? url.pathExtension)\(numbered)"
    }

    private func choose(_ wantsFolder: Bool) {
        if wantsFolder, folder == nil { pickFolder() } else { usesFolder = wantsFolder }
    }

    private func pickFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.prompt = "Choose"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        folder = url
        usesFolder = true
    }

    private func apply() {
        store.asksFirst = asksFirst
        store.setDestination(
            replaces ? .replace : usesFolder ? .folder : .beside, folder: folder, pattern: NamePattern(name))
        dismiss()
    }
}
