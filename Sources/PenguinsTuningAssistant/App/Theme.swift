import SwiftUI

/// Theme layer: every color comes from here so the look can change later (handout §13).
struct Theme {
    var background = Color(hex: 0x15171B)
    var sidebar = Color(hex: 0x1B1E23)
    var panel = Color(hex: 0x21252B)
    var panelRaised = Color(hex: 0x2A2F37)
    var stroke = Color.white.opacity(0.07)
    var text = Color(hex: 0xE8EAED)
    var textDim = Color(hex: 0x9AA1AC)
    var textFaint = Color(hex: 0x6B7280)
    var accent = Color(hex: 0x4FB3FF)
    var accent2 = Color(hex: 0xF2A65A)
    var good = Color(hex: 0x52D273)
    var warn = Color(hex: 0xF5C542)
    var bad = Color(hex: 0xF0605D)
    var graphGrid = Color.white.opacity(0.06)
    var plotBackground = Color.black.opacity(0.18)
    var graphLabel = Color(hex: 0x7C8592)
    var badgeCream = Color(hex: 0xF3E6CF)
    var terracotta = Color(hex: 0xD9774F)
    var sage = Color(hex: 0x8FB39A)
    var mustard = Color(hex: 0xE3B448)

    /// Curve colors per speaker, stable across the app.
    func color(forSpeaker name: String) -> Color {
        let palette: [Color] = [Color(hex: 0x4FB3FF), Color(hex: 0xF2A65A), Color(hex: 0x52D273), Color(hex: 0xE76F9A), Color(hex: 0xB18CFF),
                                Color(hex: 0x3FD2C7), Color(hex: 0xF5C542), Color(hex: 0xFF8A65), Color(hex: 0x9CCC65), Color(hex: 0x7986CB),
                                Color(hex: 0xF06292), Color(hex: 0x4DD0E1), Color(hex: 0xFFD54F), Color(hex: 0xA1887F)]
        let fixed = ["L": 0, "R": 1, "LFE": 2, "C": 3, "RearSub": 4, "Ls": 5, "Rs": 6, "Lrs": 7, "Rrs": 8, "Ltf": 9, "Rtf": 10, "Ltr": 11, "Rtr": 12]
        if let i = fixed[name] { return palette[i] }
        let h = name.unicodeScalars.reduce(0) { ($0 &* 31 &+ Int($1.value)) & 0xFFFF }
        return palette[h % palette.count]
    }

    static let standard = Theme()
}

private struct ThemeKey: EnvironmentKey { static let defaultValue = Theme.standard }
extension EnvironmentValues {
    var theme: Theme {
        get { self[ThemeKey.self] }
        set { self[ThemeKey.self] = newValue }
    }
}

extension Color {
    init(hex: UInt32, alpha: Double = 1) {
        self.init(.sRGB, red: Double((hex >> 16) & 0xFF) / 255, green: Double((hex >> 8) & 0xFF) / 255,
                  blue: Double(hex & 0xFF) / 255, opacity: alpha)
    }

    init(hexString: String) {
        let s = hexString.trimmingCharacters(in: CharacterSet(charactersIn: "#"))
        self.init(hex: UInt32(s, radix: 16) ?? 0x888888)
    }
}

// MARK: - Common styles

struct PanelStyle: ViewModifier {
    @Environment(\.theme) var theme
    var padding: CGFloat = 16
    func body(content: Content) -> some View {
        content
            .padding(padding)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(theme.panel))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(theme.stroke, lineWidth: 1))
    }
}

extension View {
    func panel(padding: CGFloat = 16) -> some View { modifier(PanelStyle(padding: padding)) }
}

struct AccentButtonStyle: ButtonStyle {
    @Environment(\.theme) var theme
    @Environment(\.isEnabled) var isEnabled
    var color: Color? = nil
    var large = false
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: large ? 15 : 13, weight: .semibold))
            .padding(.horizontal, large ? 22 : 14)
            .padding(.vertical, large ? 11 : 7)
            .foregroundStyle(Color.black.opacity(isEnabled ? 0.85 : 0.4))
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill((color ?? theme.accent).opacity(isEnabled ? (configuration.isPressed ? 0.75 : 1) : 0.35)))
            .contentShape(Rectangle())
    }
}

struct SubtleButtonStyle: ButtonStyle {
    @Environment(\.theme) var theme
    @Environment(\.isEnabled) var isEnabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12, weight: .medium))
            .padding(.horizontal, 11)
            .padding(.vertical, 6)
            .foregroundStyle(theme.text.opacity(isEnabled ? 1 : 0.4))
            .background(RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(theme.panelRaised.opacity(configuration.isPressed ? 0.6 : 1)))
            .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).stroke(theme.stroke))
            .contentShape(Rectangle())
    }
}
