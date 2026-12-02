import SwiftUI
import AppKit

// MARK: - Colors

extension NSColor {
    convenience init(hex: UInt32, alpha: CGFloat = 1) {
        self.init(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255,
                  green: CGFloat((hex >> 8) & 0xFF) / 255,
                  blue: CGFloat(hex & 0xFF) / 255,
                  alpha: alpha)
    }

    /// Asset-free light/dark color.
    static func dynamic(light: NSColor, dark: NSColor) -> NSColor {
        NSColor(name: nil) { ap in
            switch ap.bestMatch(from: [.aqua, .darkAqua, .vibrantLight, .vibrantDark]) {
            case .darkAqua?, .vibrantDark?: return dark
            default: return light
            }
        }
    }
}

extension Color {
    init(light: UInt32, dark: UInt32, alpha: CGFloat = 1) {
        self.init(nsColor: .dynamic(light: NSColor(hex: light, alpha: alpha), dark: NSColor(hex: dark, alpha: alpha)))
    }
    init(light: NSColor, dark: NSColor) {
        self.init(nsColor: .dynamic(light: light, dark: dark))
    }
}

/// The honey & forest bear palette.
enum BP {
    // Surfaces
    static let paper = Color(light: 0xFFF8EC, dark: 0x1E1612)
    static let paperNS = NSColor.dynamic(light: NSColor(hex: 0xFFF8EC), dark: NSColor(hex: 0x1E1612))
    static let sidebar = Color(light: 0xF8ECD9, dark: 0x18110E)
    static let card = Color(light: 0xFFFDF8, dark: 0x2A201A)
    static let well = Color(light: 0xF6EAD6, dark: 0x352920)
    static let zebra = Color(light: NSColor(hex: 0xF6EAD6, alpha: 0.55), dark: NSColor(hex: 0x352920, alpha: 0.55))
    static let line = Color(light: NSColor(hex: 0x3B2A20, alpha: 0.08), dark: NSColor(hex: 0xF6EADB, alpha: 0.08))
    static let shadow = Color(light: NSColor(hex: 0x6B4423, alpha: 0.10), dark: NSColor(white: 0, alpha: 0.40))

    // Text
    static let ink = Color(light: 0x3B2A20, dark: 0xF6EADB)
    static let ink2 = Color(light: 0x76604F, dark: 0xCDB9A6)
    static let ink3 = Color(light: 0x9A8470, dark: 0x9A8573)

    // Accents (fills)
    static let honey = Color(light: 0xF2A93B, dark: 0xF5B24E)
    static let forest = Color(light: 0x3FA66B, dark: 0x58C285)
    static let berry = Color(light: 0xD9455F, dark: 0xF06B80)
    static let sky = Color(light: 0x4FA3E0, dark: 0x6DB8EE)
    static let peach = Color(light: 0xF28C5B, dark: 0xF7A27A)
    static let lavender = Color(light: 0x8E7CC3, dark: 0xA996DE)
    static let teal = Color(light: 0x3BA39C, dark: 0x56C1B9)
    static let bark = Color(light: 0x9C7458, dark: 0xB89276)

    // Accents readable as text on paper/card
    static let honeyInk = Color(light: 0xA9620A, dark: 0xF5B24E)
    static let forestInk = Color(light: 0x2C7F50, dark: 0x6FD097)
    static let berryInk = Color(light: 0xBE334E, dark: 0xF58A9B)
    static let skyInk = Color(light: 0x2D7DB8, dark: 0x7FC2F1)
    static let peachInk = Color(light: 0xC2622F, dark: 0xF9B08D)

    /// Text on a honey fill.
    static let onHoney = Color(hex: 0x3B2A20)
}

extension Color {
    init(hex: UInt32) { self.init(nsColor: NSColor(hex: hex)) }
}

extension BearState {
    /// Fill color for the state.
    var tint: Color {
        switch self {
        case .off: return BP.bark
        case .attention, .connecting: return BP.honey
        case .connected: return BP.forest
        case .degraded: return BP.honey
        case .error: return BP.berry
        }
    }
    /// The state color, readable as text.
    var ink: Color {
        switch self {
        case .off: return BP.ink2
        case .attention, .connecting, .degraded: return BP.honeyInk
        case .connected: return BP.forestInk
        case .error: return BP.berryInk
        }
    }
}

// MARK: - Type

extension Font {
    /// SF Pro Rounded.
    static func r(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font {
        .system(size: size, weight: weight, design: .rounded)
    }
}

enum Motion {
    static let spring = Animation.spring(response: 0.42, dampingFraction: 0.82)
    static let soft = Animation.easeInOut(duration: 0.22)
}

// MARK: - Surfaces

struct BearCardBackground: ViewModifier {
    var radius: CGFloat = 20
    var fill: Color = BP.card
    var shadow = true
    func body(content: Content) -> some View {
        content.background(
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .fill(fill)
                .shadow(color: shadow ? BP.shadow : .clear, radius: 14, x: 0, y: 5)
        )
    }
}

/// A soft colored card (banners, hints).
struct TintedCard: ViewModifier {
    var tint: Color
    var radius: CGFloat = 18
    func body(content: Content) -> some View {
        content.background(
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .fill(tint.opacity(0.13))
                .background(RoundedRectangle(cornerRadius: radius, style: .continuous).fill(BP.card))
        )
    }
}

extension View {
    func bearCard(radius: CGFloat = 20, fill: Color = BP.card, shadow: Bool = true) -> some View {
        modifier(BearCardBackground(radius: radius, fill: fill, shadow: shadow))
    }
    func tintedCard(_ tint: Color, radius: CGFloat = 18) -> some View {
        modifier(TintedCard(tint: tint, radius: radius))
    }
}

// MARK: - Buttons

enum PillKind {
    case honey, calm, berry, ghost
}

/// Big friendly capsule button with gentle hover and press.
struct PillButtonStyle: ButtonStyle {
    var kind: PillKind = .honey
    var height: CGFloat = 40
    var fullWidth = false

    func makeBody(configuration: Configuration) -> some View {
        PillBody(configuration: configuration, kind: kind, height: height, fullWidth: fullWidth)
    }

    private struct PillBody: View {
        let configuration: Configuration
        let kind: PillKind
        let height: CGFloat
        let fullWidth: Bool
        @State private var hover = false
        @Environment(\.isEnabled) private var enabled

        var body: some View {
            configuration.label
                .font(.r(height >= 40 ? 15 : 13, .medium))
                .lineLimit(1)
                .foregroundStyle(fg)
                .padding(.horizontal, height >= 40 ? 20 : 14)
                .frame(maxWidth: fullWidth ? .infinity : nil, minHeight: height)
                .background(Capsule(style: .continuous).fill(bg))
                .overlay(Capsule(style: .continuous).fill(Color.white.opacity(hover && enabled ? 0.10 : 0)))
                .shadow(color: shadowColor, radius: hover && enabled ? 10 : 6, x: 0, y: hover && enabled ? 4 : 2)
                .scaleEffect(configuration.isPressed ? 0.97 : (hover && enabled ? 1.012 : 1))
                .opacity(enabled ? 1 : 0.5)
                .contentShape(Capsule())
                .animation(Motion.spring, value: configuration.isPressed)
                .animation(Motion.soft, value: hover)
                .onHover { hover = $0 }
        }

        private var bg: Color {
            switch kind {
            case .honey: return BP.honey
            case .calm: return BP.well
            case .berry: return BP.berry
            case .ghost: return BP.ink.opacity(hover ? 0.07 : 0.0001)
            }
        }
        private var fg: Color {
            switch kind {
            case .honey: return BP.onHoney
            case .calm, .ghost: return BP.ink
            case .berry: return .white
            }
        }
        private var shadowColor: Color {
            switch kind {
            case .honey: return BP.honey.opacity(0.35)
            case .berry: return BP.berry.opacity(0.3)
            case .calm, .ghost: return .clear
            }
        }
    }
}

/// Small tinted text button (e.g. "Clear", "Choose…").
struct SoftButtonStyle: ButtonStyle {
    var tint: Color = BP.honeyInk
    func makeBody(configuration: Configuration) -> some View {
        SoftBody(configuration: configuration, tint: tint)
    }
    private struct SoftBody: View {
        let configuration: Configuration
        let tint: Color
        @State private var hover = false
        @Environment(\.isEnabled) private var enabled
        var body: some View {
            configuration.label
                .font(.r(13, .medium))
                .foregroundStyle(tint)
                .padding(.horizontal, 12).padding(.vertical, 6)
                .background(Capsule(style: .continuous).fill(tint.opacity(hover && enabled ? 0.18 : 0.11)))
                .scaleEffect(configuration.isPressed ? 0.96 : 1)
                .opacity(enabled ? 1 : 0.45)
                .contentShape(Capsule())
                .animation(Motion.spring, value: configuration.isPressed)
                .animation(Motion.soft, value: hover)
                .onHover { hover = $0 }
        }
    }
}

/// Small spinner that matches the palette.
struct Spinner: View {
    var tint: Color = BP.ink2
    var body: some View {
        ProgressView().controlSize(.small).tint(tint)
    }
}

/// A round icon badge (SF Symbol on a tinted disc or rounded square).
struct IconBadge: View {
    var symbol: String
    var tint: Color
    var size: CGFloat = 30
    var solid = false
    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: size * 0.34, style: .continuous)
                .fill(solid ? tint : tint.opacity(0.16))
            Image(systemName: symbol)
                .font(.system(size: size * 0.46, weight: .medium))
                .foregroundStyle(solid ? Color.white : tint)
        }
        .frame(width: size, height: size)
    }
}

/// Capsule switch tinted forest. Drawn by hand so it keeps its tint whatever
/// the app's active state (the system switch turns gray in an inactive app).
/// The label is only drawn with `showsLabel`; VoiceOver always gets it (through
/// the accessibility representation, a standard toggle).
struct BearSwitchStyle: ToggleStyle {
    var showsLabel = false
    func makeBody(configuration: Configuration) -> some View {
        BearSwitch(configuration: configuration, showsLabel: showsLabel)
    }

    private struct BearSwitch: View {
        let configuration: Configuration
        let showsLabel: Bool
        @Environment(\.isEnabled) private var enabled
        @Environment(\.controlSize) private var controlSize

        var body: some View {
            let small = controlSize == .small || controlSize == .mini
            let w: CGFloat = small ? 32 : 40, h: CGFloat = small ? 18 : 22
            let on = configuration.isOn
            HStack(spacing: 8) {
                if showsLabel { configuration.label }
                ZStack(alignment: on ? .trailing : .leading) {
                    Capsule(style: .continuous).fill(on ? BP.forest : BP.ink3.opacity(0.35))
                    Circle().fill(Color.white)
                        .shadow(color: .black.opacity(0.18), radius: 1.5, y: 1)
                        .padding(2)
                }
                .frame(width: w, height: h)
                .contentShape(Capsule())
                .onTapGesture { if enabled { configuration.isOn.toggle() } }
                .animation(Motion.spring, value: on)
            }
            .opacity(enabled ? 1 : 0.5)
            .accessibilityRepresentation {
                Toggle(isOn: configuration.$isOn) { configuration.label }
            }
        }
    }
}

extension View {
    func bearSwitch(showsLabel: Bool = false) -> some View {
        self.toggleStyle(BearSwitchStyle(showsLabel: showsLabel))
    }
}
