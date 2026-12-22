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
                VStack(spacing: 12) {
                    presets
                    quality
                    images
                    SettingsCard(title: "PDF", symbol: "doc") {
                        FieldLabel("Image resolution, dpi")
                        ChoiceGrid(label: "Image resolution", choices: [
                            Choice(value: 100, title: "100", caption: "Screen"),
                            Choice(value: 150, title: "150", caption: "Office"),
                            Choice(value: 200, title: "200", caption: "Sharp"),
                            Choice(value: 300, title: "300", caption: "Print"),
                        ], columns: 4, selection: $store.recipe.pdfDPI)
                        .disabled(store.recipe.mode == .lossless)
                        .opacity(store.recipe.mode == .lossless ? 0.4 : 1)
                    }
                    SettingsCard(title: "Video", symbol: "film") {
                        ChoiceGrid(label: "Codec", choices: [
                            Choice(value: VideoCodec.hevc, title: "HEVC", caption: "Smaller"),
                            Choice(value: .h264, title: "H.264", caption: "Plays anywhere"),
                        ], columns: 2, selection: $store.recipe.videoCodec)
                        FieldLabel("Size")
                        ChoiceGrid(label: "Size", choices: [
                            Choice(value: Int?.none, title: "Original"), Choice(value: 2160, title: "4K"),
                            Choice(value: 1080, title: "1080p"), Choice(value: 720, title: "720p"),
                            Choice(value: 480, title: "480p"),
                        ], selection: $store.recipe.videoMaxShortSide)
                        switchRow("Remove sound", $store.recipe.removeAudio)
                    }
                }
                .padding(12)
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

    private var presets: some View {
        SettingsCard(title: "Preset", symbol: "square.stack") {
            ChoiceGrid(
                label: "Preset",
                choices: (Preset.builtIn + store.presets).map {
                    Choice(value: $0.name, title: $0.name, symbol: Self.symbols[$0.name] ?? "star")
                },
                columns: 4,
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
                Choice(value: .tinyPNG, title: "TinyPNG", symbol: "icloud.and.arrow.up", caption: "500 a month"),
            ], columns: 2, selection: $store.recipe.imageEngine)
            if usesTinyPNG { TinyPNGUsage() }
            FieldLabel("Format")
            ChoiceGrid(
                label: "Format",
                choices: [Choice(value: ImageFormat?.none, title: "Same")]
                    + ImageFormat.allCases.filter { !usesTinyPNG || $0 != .heic }.map { Choice(value: $0, title: $0.label) },
                selection: $store.recipe.imageFormat)
            FieldLabel("Longest side, px")
            ChoiceGrid(
                label: "Longest side",
                choices: [Choice(value: Int?.none, title: "Original")]
                    + [3840, 2560, 2000, 1600, 1200, 800].map { (side: Int) in Choice(value: side, title: "\(side)") },
                columns: 4, selection: $store.recipe.imageMaxSide)
            if !usesTinyPNG {
                switchRow("Keep metadata", $store.recipe.keepMetadata)
                    .help("Camera, date and location. WebP files always go out without it.")
            }
        }
    }

    private func switchRow(_ title: String, _ value: Binding<Bool>) -> some View {
        Toggle(isOn: value) { Text(title).frame(maxWidth: .infinity, alignment: .leading) }
            .toggleStyle(.switch)
            .tint(.shekel)
            .padding(.top, 2)
    }

    private var currentPreset: String? {
        (Preset.builtIn + store.presets).first { $0.recipe == store.recipe }?.name
    }

    private var qualityHint: String {
        switch store.recipe.mode {
        case .automatic: "Finds the smallest image that still looks the same. PDF and video use a balanced quality."
        case .manual: "Lower is smaller. Check the result in the comparison."
        case .lossless: "Keeps every pixel of JPEG, PNG and PDF images. Doesn’t apply to video."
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

    var body: some View {
        Form {
            Section("Appearance") {
                AppearancePicker(store: store).pickerStyle(.segmented).labelsHidden()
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
                Text("Images are uploaded only when you press Send. Each one uses 1 of the \(TinyPNG.monthlyCap) free "
                    + "compressions a month, or 2 when the format changes. Shekel asks TinyPNG for the count before "
                    + "every upload and never goes past the free ones.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .frame(width: 460)
        .fixedSize(horizontal: false, vertical: true)
        .onAppear { store.loadKey() }
    }
}
