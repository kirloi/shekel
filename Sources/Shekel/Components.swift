import SwiftUI

/// Black, white, light grey and one red. Red marks headings, the total and the
/// main action; a selected option is ink, so the two never compete.
enum Brand {
    static let page = adaptive(light: 0xF2F2F5, dark: 0x161617)
    static let card = adaptive(light: 0xFFFFFF, dark: 0x242426)
    static let tile = adaptive(light: 0xF2F2F5, dark: 0x343437)
    static let tileHover = adaptive(light: 0xE5E5EA, dark: 0x444448)
    static let ink = adaptive(light: 0x1D1D1F, dark: 0xF5F5F7)
    static let onInk = adaptive(light: 0xFFFFFF, dark: 0x1D1D1F)
    /// The red as a button fill: a little deeper, so white text stays readable.
    static let redFill = adaptive(light: 0xE62B21, dark: 0xE62B21)

    static func adaptive(light: Int, dark: Int) -> Color {
        func color(_ hex: Int) -> NSColor {
            NSColor(
                srgbRed: Double(hex >> 16 & 255) / 255, green: Double(hex >> 8 & 255) / 255,
                blue: Double(hex & 255) / 255, alpha: 1)
        }
        return Color(nsColor: NSColor(name: nil) {
            $0.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? color(dark) : color(light)
        })
    }
}

/// The main action: Save, Choose Files.
struct ProminentButtonStyle: ButtonStyle {
    var large = false

    func makeBody(configuration: Configuration) -> some View { Face(configuration: configuration, large: large) }

    private struct Face: View {
        let configuration: Configuration
        let large: Bool
        @Environment(\.isEnabled) private var isEnabled
        @State private var hovers = false

        var body: some View {
            configuration.label
                .font(large ? .title3.weight(.semibold) : .body.weight(.semibold))
                .foregroundStyle(isEnabled ? AnyShapeStyle(.white) : AnyShapeStyle(.secondary))
                .padding(.horizontal, large ? 24 : 18)
                .frame(height: large ? 44 : 34)
                .background(isEnabled ? Brand.redFill : Brand.tileHover, in: Capsule())
                .overlay { Capsule().fill(.black.opacity(!isEnabled ? 0 : configuration.isPressed ? 0.2 : hovers ? 0.08 : 0)) }
                .contentShape(Capsule())
                .onHover { hovers = $0 }
        }
    }
}

/// A second action that still has to be noticed: Send, Add Files.
struct QuietButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { Face(configuration: configuration) }

    private struct Face: View {
        let configuration: Configuration
        @State private var hovers = false

        var body: some View {
            configuration.label
                .font(.body.weight(.semibold))
                .foregroundStyle(Brand.ink)
                .padding(.horizontal, 16)
                .frame(height: 34)
                .background(hovers ? Brand.tileHover : Brand.tile, in: Capsule())
                .opacity(configuration.isPressed ? 0.7 : 1)
                .contentShape(Capsule())
                .onHover { hovers = $0 }
        }
    }
}

/// A button in the settings: a grey tile, so it never reads as a label. Red when it takes something away.
struct TileButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { Face(configuration: configuration) }

    private struct Face: View {
        let configuration: Configuration
        @Environment(\.isEnabled) private var isEnabled
        @State private var hovers = false

        var body: some View {
            configuration.label
                .font(.callout.weight(.medium))
                .lineLimit(1)
                .foregroundStyle(configuration.role == .destructive ? Color.shekel : Brand.ink)
                .padding(.horizontal, 10)
                .frame(minHeight: 28)
                .background(configuration.isPressed || hovers ? Brand.tileHover : Brand.tile, in: RoundedRectangle(cornerRadius: 7))
                .contentShape(Rectangle())
                .opacity(isEnabled ? 1 : 0.4)
                .onHover { hovers = $0 && isEnabled }
        }
    }
}

/// A line that is on or off, with its switch at the end.
struct SwitchRow: View {
    let title: String
    @Binding var isOn: Bool

    var body: some View {
        Toggle(isOn: $isOn) { Text(title).font(.callout).frame(maxWidth: .infinity, alignment: .leading) }
            .toggleStyle(.switch)
            .controlSize(.mini)
    }
}

struct Choice<Value: Hashable>: Identifiable {
    let value: Value
    let title: String
    var symbol: String?
    var caption: String?
    var id: Value { value }
}

/// Every option in view, one click each. The selected one is solid ink.
struct ChoiceGrid<Value: Hashable>: View {
    let label: String
    let choices: [Choice<Value>]
    var columns = 3
    /// Tall tiles with the caption in view, for the welcome screen. In the sidebar
    /// a tile is one line and the caption is its tooltip.
    var large = false
    @Binding var selection: Value

    var body: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 5), count: columns), spacing: 5) {
            ForEach(choices) { choice in
                Tile(choice: choice, isSelected: choice.value == selection, large: large) { selection = choice.value }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(label)
    }

    private struct Tile: View {
        let choice: Choice<Value>
        let isSelected: Bool
        let large: Bool
        let action: () -> Void
        @State private var hovers = false
        @Environment(\.accessibilityReduceMotion) private var reduceMotion

        var body: some View {
            Button(action: action) {
                let layout = large ? AnyLayout(VStackLayout(spacing: 3)) : AnyLayout(HStackLayout(spacing: 5))
                layout {
                    if let symbol = choice.symbol {
                        Image(systemName: symbol).font(.system(size: large ? 17 : 11, weight: .medium))
                            .frame(height: large ? 22 : nil)
                    }
                    Text(verbatim: choice.title)
                        .font((large ? Font.callout : .subheadline).weight(isSelected ? .semibold : .regular))
                        .lineLimit(1).minimumScaleFactor(0.85)
                    if large, let caption = choice.caption {
                        Text(verbatim: caption).font(.caption2).opacity(0.65).lineLimit(1)
                    }
                }
                .foregroundStyle(isSelected ? Brand.onInk : Brand.ink)
                .padding(.horizontal, 4)
                .frame(maxWidth: .infinity, minHeight: large ? 70 : 26)
                .background(
                    isSelected ? Brand.ink : hovers ? Brand.tileHover : Brand.tile, in: RoundedRectangle(cornerRadius: large ? 10 : 7))
                .contentShape(RoundedRectangle(cornerRadius: large ? 10 : 7))
            }
            .buttonStyle(.plain)
            .onHover { hovers = $0 }
            .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: isSelected)
            .help(large ? "" : choice.caption ?? "")
            .accessibilityHint(choice.caption ?? "")
            .accessibilityAddTraits(isSelected ? .isSelected : [])
        }
    }
}

/// One group of settings: a borderless card under a red heading.
struct SettingsCard<Content: View>: View {
    let title: String
    let symbol: String
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 6) {
                Image(systemName: symbol).font(.system(size: 11, weight: .semibold))
                Text(title).font(.subheadline.weight(.semibold))
            }
            .foregroundStyle(.tint)
            .accessibilityAddTraits(.isHeader)
            content
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(Brand.card, in: RoundedRectangle(cornerRadius: 14))
    }
}

struct FieldLabel: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(text).font(.caption.weight(.medium)).foregroundStyle(.secondary)
    }
}

/// The quality slider: an ink track and the number large.
struct QualitySlider: View {
    @Binding var value: Int
    private let range = 10...100

    var body: some View {
        VStack(spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Text("Smaller").font(.caption).foregroundStyle(.secondary)
                Spacer()
                Text("\(value)").font(.title3.weight(.semibold)).monospacedDigit()
                Spacer()
                Text("Better").font(.caption).foregroundStyle(.secondary)
            }
            GeometryReader { geometry in
                let knob = 22.0, travel = max(1, geometry.size.width - knob)
                let x = Double(value - range.lowerBound) / Double(range.count - 1) * travel
                ZStack(alignment: .leading) {
                    Capsule().fill(Brand.tileHover).frame(height: 6)
                    Capsule().fill(Brand.ink).frame(width: x + knob / 2, height: 6)
                    Circle().fill(.white).frame(width: knob, height: knob)
                        .shadow(color: .black.opacity(0.3), radius: 2, y: 1)
                        .offset(x: x)
                }
                .frame(height: knob)
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0).onChanged { drag in
                    let part = min(1, max(0, (drag.location.x - knob / 2) / travel))
                    value = range.lowerBound + Int((part * Double(range.count - 1)).rounded())
                })
            }
            .frame(height: 22)
            .focusable()
            .onMoveCommand { direction in
                if direction == .left { step(-1) } else if direction == .right { step(1) }
            }
            .accessibilityElement()
            .accessibilityLabel("Quality")
            .accessibilityValue("\(value)")
            .accessibilityAdjustableAction { step($0 == .increment ? 5 : -5) }
        }
    }

    private func step(_ amount: Int) { value = min(range.upperBound, max(range.lowerBound, value + amount)) }
}
