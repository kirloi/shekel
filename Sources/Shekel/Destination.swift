import ShekelKit
import SwiftUI

/// Replace the files or make new ones, and for new ones their name and place.
/// Used in the sidebar and, larger, on the welcome screen.
struct DestinationFields: View {
    @Bindable var store: Store
    var large = false

    var body: some View {
        VStack(alignment: .leading, spacing: large ? 10 : 7) {
            ChoiceGrid(label: "New files or replace", choices: [
                Choice(value: false, title: large ? "Make new files" : "New files", symbol: "doc.badge.plus",
                       caption: "Originals stay"),
                Choice(value: true, title: large ? "Replace originals" : "Replace", symbol: "arrow.triangle.2.circlepath",
                       caption: "Originals go to the Trash"),
            ], columns: 2, large: large, selection: Binding(
                get: { store.saveMode == .replace },
                set: { store.saveMode = $0 ? .replace : .beside }))

            if store.saveMode != .replace {
                FieldLabel("Name")
                HStack(spacing: 6) {
                    TextField("Name", text: $store.namePattern.text).textFieldStyle(.roundedBorder).labelsHidden()
                    if !store.namePattern.text.contains(NamePattern.token) {
                        Button("Add Original Name", systemImage: "text.badge.plus") {
                            store.namePattern.text += NamePattern.token
                        }
                        .labelStyle(.iconOnly)
                        .help("Adds {name}, which stands for the original’s name")
                    }
                }
                Text(example).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)

                FieldLabel("Location")
                ChoiceGrid(label: "Location", choices: [
                    Choice(value: false, title: large ? "Next to original" : "Beside", symbol: "doc.on.doc",
                           caption: large ? nil : "Next to each original"),
                    Choice(value: true, title: store.saveFolder?.lastPathComponent ?? "Folder…", symbol: "folder",
                           caption: large ? nil : store.saveFolder?.path),
                ], columns: 2, large: large, selection: Binding(
                    get: { store.saveMode == .folder },
                    set: { wantsFolder in
                        if !wantsFolder { store.saveMode = .beside }
                        else if store.saveFolder == nil { store.chooseSaveFolder() }
                        else { store.saveMode = .folder }
                    }))
                if store.saveMode == .folder {
                    Button("Change Folder…") { store.chooseSaveFolder() }
                        .buttonStyle(.link).font(.caption)
                }
            }
        }
    }

    private var example: String {
        let item = store.selected ?? store.items.first
        let file = item?.url ?? URL(fileURLWithPath: "/photo.jpg")
        let format = item?.kind == .image ? store.recipe.imageFormat?.fileExtension
            : ["mkv", "webm"].contains(file.pathExtension.lowercased()) ? "mp4" : nil
        let new = store.namePattern.name(for: file.deletingPathExtension().lastPathComponent)
        return "\(file.lastPathComponent) → \(new).\(format ?? file.pathExtension)"
    }
}

/// Shown once, on the first launch.
struct WelcomeSheet: View {
    let store: Store
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 18) {
            if let logo = NSImage(named: "Logo") {
                Image(nsImage: logo).resizable().scaledToFit().frame(width: 104, height: 104).accessibilityHidden(true)
            }
            VStack(spacing: 4) {
                Text("Welcome to Shekel").font(.title.weight(.semibold))
                Text("Where should compressed files go? You can change this later in the sidebar.")
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
            DestinationFields(store: store, large: true)
            Button("Get Started") { dismiss() }
                .buttonStyle(ProminentButtonStyle(large: true))
                .keyboardShortcut(.defaultAction)
        }
        .padding(28)
        .frame(width: 460)
        .background(Brand.card)
        .tint(.shekel)
    }
}
