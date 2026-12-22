import ShekelKit
import SwiftUI

struct Inspector: View {
    @Environment(Store.self) private var store
    @State private var naming = false
    @State private var presetName = ""

    var body: some View {
        @Bindable var store = store
        // In an inspector the scroll view adds the toolbar's height twice, so it takes
        // the whole column, and the space for the toolbar is set here once.
        GeometryReader { geometry in
            ScrollView {
                VStack(spacing: 8) {
                    presets
                    quality
                    if kinds.contains(.image) { images }
                    if kinds.contains(.gif) { gif }
                    if kinds.contains(.pdf) { pdf }
                    if kinds.contains(.video) { video }
                    SettingsCard(title: "Save", symbol: "square.and.arrow.down") { DestinationFields(store: store) }
                }
                .padding(10)
                .padding(.top, geometry.safeAreaInsets.top)
            }
            .ignoresSafeArea(.container, edges: .top)
            .mask {
                Rectangle().padding(.top, geometry.safeAreaInsets.top).ignoresSafeArea(.container, edges: .top)
            }
        }
        .background(Brand.page.ignoresSafeArea())
        .onChange(of: store.recipe.imageEngine) { _, engine in
            if engine == .tinyPNG, store.recipe.imageFormat == .heic { store.recipe.imageFormat = nil }
        }
        .alert("Save preset", isPresented: $naming) {
            TextField("Name", text: $presetName)
            Button("Save") {
                let name = presetName.trimmingCharacters(in: .whitespaces)
                guard !name.isEmpty, !Preset.builtIn.contains(where: { $0.name == name }) else { return }
                store.presets.removeAll { $0.name == name }
                store.presets.append(Preset(name: name, recipe: store.recipe))
            }
            Button("Cancel", role: .cancel) {}
        }
    }

    /// Only the selected file's kind, so a photo never shows video options. With nothing
    /// selected, every kind in the list.
    private var kinds: Set<MediaKind> { store.selected.map { [$0.kind] } ?? Set(store.items.map(\.kind)) }

    private var pdf: some View {
        @Bindable var store = store
        return SettingsCard(title: "PDF", symbol: "doc") {
            FieldLabel("Image resolution, dpi")
            ChoiceGrid(label: "Image resolution", choices: [
                Choice(value: 100, title: "100", caption: "For screens"),
                Choice(value: 150, title: "150", caption: "For office printing"),
                Choice(value: 200, title: "200", caption: "Sharp when zoomed in"),
                Choice(value: 300, title: "300", caption: "For professional printing"),
            ], columns: 4, selection: $store.recipe.pdfDPI)
            .disabled(store.recipe.mode == .lossless)
            .opacity(store.recipe.mode == .lossless ? 0.4 : 1)
        }
    }

    private var video: some View {
        @Bindable var store = store
        return SettingsCard(title: "Video", symbol: "film") {
            ChoiceGrid(label: "Codec", choices: [
                Choice(value: VideoCodec.hevc, title: "HEVC", caption: "Smaller files"),
                Choice(value: .h264, title: "H.264", caption: "Plays on older devices too"),
            ], columns: 2, selection: $store.recipe.videoCodec)
            FieldLabel("Reduce size")
            ChoiceGrid(label: "Size", choices: [
                Choice(value: Int?.none, title: "Original"), Choice(value: 2160, title: "4K"),
                Choice(value: 1080, title: "1080p"), Choice(value: 720, title: "720p"),
                Choice(value: 480, title: "480p"),
            ], selection: $store.recipe.videoMaxShortSide)
            hint("Smaller videos stay as they are, never enlarged.")
            switchRow("Remove sound", $store.recipe.removeAudio)
            switchRow("Keep metadata", $store.recipe.keepMetadata).help("Date, device and the place it was filmed.")
        }
    }

    private var presets: some View {
        SettingsCard(title: "Preset", symbol: "square.stack") {
            ChoiceGrid(
                label: "Preset",
                choices: (Preset.builtIn + store.presets).map {
                    Choice(value: $0.name, title: $0.name, symbol: Self.symbols[$0.name] ?? "star")
                },
                columns: 2,
                selection: Binding(
                    get: { currentPreset ?? "" },
                    set: { name in
                        if let preset = (Preset.builtIn + store.presets).first(where: { $0.name == name }) {
                            store.recipe = preset.recipe
                        }
                    }))
            if currentPreset == nil || !store.presets.isEmpty {
                HStack {
                    if currentPreset == nil {
                        Button("Save as Preset…", systemImage: "plus.circle.fill") { presetName = ""; naming = true }
                    }
                    Spacer()
                    if !store.presets.isEmpty {
                        Menu("Remove") {
                            ForEach(store.presets) { preset in
                                Button(preset.name) { store.presets.removeAll { $0.id == preset.id } }
                            }
                        }
                        .fixedSize()
                    }
                }
                .buttonStyle(.borderless)
                .tint(.shekel)
            }
        }
    }

    private static let symbols = [
        "Balanced": "scalemass", "Web": "globe", "Email": "envelope", "Lossless": "diamond",
    ]

    private var quality: some View {
        @Bindable var store = store
        return SettingsCard(title: "Quality", symbol: "dial.medium") {
            ChoiceGrid(label: "Quality", choices: [
                Choice(value: QualityMode.automatic, title: "Automatic", symbol: "checkmark.seal"),
                Choice(value: .manual, title: "Manual", symbol: "slider.horizontal.3"),
                Choice(value: .lossless, title: "Lossless", symbol: "diamond"),
            ], selection: $store.recipe.mode)
            if store.recipe.mode == .manual { QualitySlider(value: $store.recipe.quality) }
            Text(qualityHint).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    private var images: some View {
        @Bindable var store = store
        let usesTinyPNG = store.recipe.imageEngine == .tinyPNG
        return SettingsCard(title: "Images", symbol: "photo") {
            ChoiceGrid(label: "Compress with", choices: [
                Choice(value: Engine.local, title: "This Mac", symbol: "desktopcomputer", caption: "Private, no limit"),
                Choice(value: .tinyPNG, title: "TinyPNG", symbol: "icloud.and.arrow.up", caption: "Uploads the images, 500 a month"),
            ], columns: 2, selection: $store.recipe.imageEngine)
            if usesTinyPNG { TinyPNGUsage() }
            FieldLabel("Format")
            ChoiceGrid(
                label: "Format",
                choices: [Choice(value: ImageFormat?.none, title: "Same")]
                    + ImageFormat.allCases.filter { !usesTinyPNG || $0 != .heic }.map { Choice(value: $0, title: $0.label) },
                selection: $store.recipe.imageFormat)
            longestSide
            if !usesTinyPNG {
                switchRow("Keep metadata", $store.recipe.keepMetadata)
                    .help("Camera, date and location. WebP files always go out without it.")
            }
        }
    }

    private var gif: some View {
        SettingsCard(title: "GIF", symbol: "photo.stack") { longestSide }
    }

    @ViewBuilder private var longestSide: some View {
        @Bindable var store = store
        FieldLabel("Reduce size, longest side in px")
        ChoiceGrid(
            label: "Longest side",
            choices: [Choice(value: Int?.none, title: "Original")]
                + [3840, 2560, 2000, 1600, 1200, 800].map { (side: Int) in Choice(value: side, title: "\(side)") },
            columns: 4, selection: $store.recipe.imageMaxSide)
        hint("Larger images shrink to this. Smaller ones stay as they are, never enlarged.")
    }

    private func hint(_ text: String) -> some View {
        Text(text).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }

    private func switchRow(_ title: String, _ value: Binding<Bool>) -> some View {
        Toggle(isOn: value) { Text(title).frame(maxWidth: .infinity, alignment: .leading) }
            .toggleStyle(.switch)
            .controlSize(.mini)
            .font(.subheadline)
            .tint(.shekel)
    }

    private var currentPreset: String? {
        (Preset.builtIn + store.presets).first { $0.recipe == store.recipe }?.name
    }

    private var qualityHint: String {
        let hasImages = kinds.isEmpty || kinds.contains(.image)
        let hasVideo = kinds.contains(.video)
        if kinds == [.svg] {
            return store.recipe.mode == .lossless
                ? "Removes leftovers from the design app and touches nothing else."
                : "Tidies the drawing’s code. It looks the same, at any quality."
        }
        switch store.recipe.mode {
        case .automatic:
            guard hasImages else { return "A balanced quality." }
            return "Finds the smallest image that still looks the same."
                + (kinds.count > 1 ? " Other files get a balanced quality." : "")
        case .manual: return "Lower is smaller. Check the result in the comparison."
        case .lossless:
            if kinds == [.video] { return "Video has no lossless mode. Choose Automatic or Manual." }
            return "Keeps every pixel." + (hasVideo ? " Doesn’t apply to video." : "")
        }
    }
}

struct TinyPNGUsage: View {
    @Environment(Store.self) private var store

    var body: some View {
        if !store.hasKey {
            SettingsLink { Label("Add your API key…", systemImage: "key.fill").frame(maxWidth: .infinity) }
                .buttonStyle(QuietButtonStyle())
        } else if let used = store.tinyPNGUsed {
            VStack(alignment: .leading, spacing: 4) {
                ProgressView(value: Double(min(used, TinyPNG.monthlyCap)), total: Double(TinyPNG.monthlyCap))
                Text("\(used) of \(TinyPNG.monthlyCap) free this month. Shekel stops there.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        } else {
            Text(store.tinyPNGStatus ?? "Checking this month’s usage…").font(.caption).foregroundStyle(.secondary)
        }
    }
}

struct SettingsView: View {
    @Environment(Store.self) private var store
    @State private var key = ""
    private let watch = FolderWatch.shared
    @Bindable private var updates = Updates.shared

    var body: some View {
        Form {
            Section("Appearance") {
                AppearancePicker(store: store).pickerStyle(.segmented).labelsHidden()
            }
            Section {
                LabeledContent("Folder") {
                    HStack {
                        if let folder = watch.folder {
                            Text(folder.lastPathComponent).lineLimit(1).truncationMode(.middle).help(folder.path)
                            Button("Stop") { watch.stop() }.help("Stop watching this folder")
                        }
                        Button(watch.isOn ? "Change…" : "Choose Folder…") { watch.choose() }
                    }
                }
                if let status = watch.status { Text(status).font(.caption).foregroundStyle(.secondary) }
            } header: {
                Text("Watched folder")
            } footer: {
                note("While Shekel is open, new files in this folder are compressed on this Mac with the settings in "
                    + "the sidebar. The results go to “\(WatchedFolder.outputName)” inside it, and the originals stay.")
            }
            Section {
                Toggle("Tell me about new versions", isOn: $updates.isOn)
            } header: {
                Text("Updates")
            } footer: {
                note("Asks GitHub once a day. Nothing about you or your files is sent.")
            }
            Section {
                SecureField("API key", text: $key, prompt: Text(store.hasKey ? "Saved in the Keychain" : "TinyPNG API key"))
                HStack {
                    Link("Get a free key", destination: URL(string: "https://tinypng.com/developers")!)
                    Spacer()
                    if store.hasKey { Button("Remove Key") { store.saveKey("") } }
                    Button("Save Key") { store.saveKey(key); key = "" }.disabled(key.isEmpty)
                }
                if store.hasKey { TinyPNGUsage() }
            } header: {
                Text("TinyPNG")
            } footer: {
                note("Images are uploaded only when you press Send. Each one uses 1 of the \(TinyPNG.monthlyCap) free "
                    + "compressions a month, or 2 when the format changes. Shekel asks TinyPNG for the count before "
                    + "every upload and never goes past the free ones.")
            }
        }
        .formStyle(.grouped)
        .frame(width: 460)
        .fixedSize(horizontal: false, vertical: true)
        .onAppear { store.loadKey() }
    }

    private func note(_ text: String) -> some View {
        Text(text).font(.caption).foregroundStyle(.secondary)
            .multilineTextAlignment(.leading).frame(maxWidth: .infinity, alignment: .leading)
    }
}
