import SwiftUI

/// A button that can be blocked by a setup step. Normally a blocked button is disabled.
/// With Test bench on (Settings), a blocked button stays clickable: one click says why it's blocked,
/// a double-click runs it anyway and logs the override. Safety limits (80 dB, the limiter) are never overridable.
struct GatedButton<Style: ButtonStyle>: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.theme) var theme
    var title: String
    var blockedReason: String?
    var style: Style
    var action: () -> Void

    var body: some View {
        if let reason = blockedReason {
            if model.testBench {
                Text(title)
                    .modifier(StyleWrapper(style: style))
                    .opacity(0.55)
                    .overlay(alignment: .topTrailing) { Image(systemName: "wrench.and.screwdriver.fill").font(.system(size: 9)).foregroundStyle(theme.warn).offset(x: 4, y: -4) }
                    .onTapGesture(count: 2) {
                        model.addLog(.change, "Test bench override: \(title) (was blocked: \(reason))")
                        model.banner(.warning, "Overridden: \(title)", reason)
                        action()
                    }
                    .onTapGesture(count: 1) { model.banner(.info, "Blocked: \(reason)", "Test bench is on: double-click to override.", logIt: false) }
                    .help("Blocked: \(reason). Double-click to override (test bench).")
            } else {
                Button(title, action: action).buttonStyle(style).disabled(true).help("Blocked: \(reason)")
            }
        } else {
            Button(title, action: action).buttonStyle(style)
        }
    }
}

/// Renders a label with a ButtonStyle's look without making it a Button.
private struct StyleWrapper<Style: ButtonStyle>: ViewModifier {
    var style: Style
    func body(content: Content) -> some View {
        Button(action: {}) { content }.buttonStyle(style).allowsHitTesting(false)
    }
}
