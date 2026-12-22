import ShekelKit
import SwiftUI

struct Inspector: View {
    @Environment(Store.self) private var store
    @State private var naming = false
    @State private var presetName = ""

    var body: some View {
        @Bindable var store = store
        let usesTinyPNG = store.recipe.imageEngine == .tinyPNG
        Form {
            Section {
                LabeledContent("Preset") {
                    Menu(currentPreset) {
                        ForEach(Preset.builtIn + store.presets) { preset in
                            Button(preset.name) { store.recipe = preset.recipe }
                        }
                        Divider()
                        Button("Save Current Settings…") { presetName = ""; naming = true }
                        if !store.presets.isEmpty {
                            Menu("Remove") {
                                ForEach(store.presets) { preset in
                                    Button(preset.name) { store.presets.removeAll { $0.id == preset.id } }
                                }
                            }
                        }
                    }
                    .fixedSize()
                }
                Picker("Quality", selection: $store.recipe.mode) {
                    Text("Automatic").tag(QualityMode.automatic)
                    Text("Manual").tag(QualityMode.manual)
                    Text("Lossless").tag(QualityMode.lossless)
                }
                if store.recipe.mode == .manual {
                    Slider(value: Binding(
                        get: { Double(store.recipe.quality) }, set: { store.recipe.quality = Int($0) }), in: 10...100
                    ) { Text("\(store.recipe.quality)").monospacedDigit() }
                }
            } footer: {
                Text(qualityHint).font(.caption).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

            Section("Images") {
                Picker("Compress with", selection: $store.recipe.imageEngine) {
                    Text("This Mac").tag(Engine.local)
                    Text("TinyPNG").tag(Engine.tinyPNG)
                }
                if usesTinyPNG { TinyPNGUsage() }
                Picker("Format", selection: $store.recipe.imageFormat) {
                    Text("Same as original").tag(ImageFormat?.none)
                    ForEach(ImageFormat.allCases.filter { !usesTinyPNG || $0 != .heic }, id: \.self) {
                        Text($0.label).tag(ImageFormat?.some($0))
                    }
                }
                Picker("Longest side", selection: $store.recipe.imageMaxSide) {
                    Text("Original").tag(Int?.none)
                    ForEach([800, 1200, 1600, 2000, 2560, 3840], id: \.self) { Text(verbatim: "\($0) px").tag(Int?.some($0)) }
                }
                if !usesTinyPNG {
                    Toggle("Keep metadata", isOn: $store.recipe.keepMetadata)
                        .help("Camera, date and location. WebP files always go out without it.")
                }
            }

            Section("PDF") {
                Picker("Images", selection: $store.recipe.pdfDPI) {
                    Text("Screen, 100 dpi").tag(100)
                    Text("Office, 150 dpi").tag(150)
                    Text("Sharp, 200 dpi").tag(200)
                    Text("Print, 300 dpi").tag(300)
                }
                .disabled(store.recipe.mode == .lossless)
            }

            Section("Video") {
                Picker("Codec", selection: $store.recipe.videoCodec) {
                    ForEach(VideoCodec.allCases, id: \.self) { Text($0.label).tag($0) }
                }
                .help("HEVC is smaller. H.264 plays on older devices.")
                Picker("Size", selection: $store.recipe.videoMaxShortSide) {
                    Text("Original").tag(Int?.none)
                    ForEach([2160, 1080, 720, 480], id: \.self) { Text(verbatim: "\($0)p").tag(Int?.some($0)) }
                }
                Toggle("Remove sound", isOn: $store.recipe.removeAudio)
            }

            Section("Save") {
                Picker("Where", selection: $store.saveMode) {
                    Text("Next to original").tag(SaveMode.beside)
                    Text("In a folder").tag(SaveMode.folder)
                    Text("Replace original").tag(SaveMode.replace)
                }
                if store.saveMode == .folder {
                    LabeledContent(store.saveFolder?.lastPathComponent ?? "Next to original") {
                        Button("Choose…") { store.chooseSaveFolder() }
                    }
                }
            }
        }
        .formStyle(.grouped)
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

    private var currentPreset: String {
        (Preset.builtIn + store.presets).first { $0.recipe == store.recipe }?.name ?? "Custom"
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
            LabeledContent("No API key") { SettingsLink { Text("Add Key…") } }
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
