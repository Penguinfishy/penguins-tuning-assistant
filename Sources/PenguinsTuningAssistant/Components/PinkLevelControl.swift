import SwiftUI
import TuningCore

/// "Turn it up until your meter reads 70 dB." The pink noise always starts quiet; the user raises it in
/// 1 or 3 dB steps (buttons, or ⌘↑ / ⌘↓) and the app never lets it pass the limit for the step.
struct PinkLevelControl: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.theme) var theme
    var weighting: SPLWeighting = .c
    var compact = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Image(systemName: "speaker.wave.2.fill").foregroundStyle(theme.accent)
                Text("Turn it up until your meter reads").font(.system(size: compact ? 13 : 15))
                Text(String(format: "%.0f dB(%@)", model.pinkTargetSPL, weighting.rawValue))
                    .font(.system(size: compact ? 18 : 24, weight: .bold, design: .rounded)).foregroundStyle(theme.accent2)
            }
            HStack(spacing: 8) {
                Button { model.nudgePink(-3) } label: { Text("−3 dB").frame(minWidth: 44) }
                    .buttonStyle(SubtleButtonStyle()).keyboardShortcut(.downArrow, modifiers: [.command, .shift])
                Button { model.nudgePink(-1) } label: { Text("−1").frame(minWidth: 30) }
                    .buttonStyle(SubtleButtonStyle()).keyboardShortcut(.downArrow, modifiers: .command)
                // Level bar from silence to the step's limit
                GeometryReader { g in
                    let lo = -90.0, hi = model.pinkMaxDBFS
                    let frac = CGFloat(((model.pinkLevelDBFS - lo) / max(hi - lo, 1)).clamped(0, 1))
                    ZStack(alignment: .leading) {
                        Capsule().fill(Color.black.opacity(0.35))
                        Capsule().fill(LinearGradient(colors: [theme.accent, theme.accent2], startPoint: .leading, endPoint: .trailing))
                            .frame(width: max(6, g.size.width * frac))
                    }
                }
                .frame(height: 10)
                Text(String(format: "%.0f dBFS", model.pinkLevelDBFS)).font(.system(size: 12, design: .monospaced)).frame(width: 72)
                Button { model.nudgePink(1) } label: { Text("+1").frame(minWidth: 30) }
                    .buttonStyle(SubtleButtonStyle()).keyboardShortcut(.upArrow, modifiers: .command)
                Button { model.nudgePink(3) } label: { Text("+3 dB").frame(minWidth: 44) }
                    .buttonStyle(SubtleButtonStyle()).keyboardShortcut(.upArrow, modifiers: [.command, .shift])
            }
            HStack(spacing: 14) {
                if let s = model.pinkSeatSPLEstimate {
                    Text(String(format: "%@ reads about %.1f dB", model.demoMode ? "Demo meter" : "Your mic", s))
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(abs(s - model.pinkTargetSPL) <= 1 ? theme.good : theme.textDim)
                } else {
                    Text("Watch your SPL meter (or phone app) at the seat.").font(.system(size: 12)).foregroundStyle(theme.textDim)
                }
                Spacer()
                Text("⌘↑ / ⌘↓ = 1 dB · ⇧⌘↑ / ⇧⌘↓ = 3 dB").font(.system(size: 11)).foregroundStyle(theme.textFaint)
                Text(String(format: "limit %.0f dBFS", model.pinkMaxDBFS)).font(.system(size: 11)).foregroundStyle(theme.textFaint)
            }
        }
        .padding(compact ? 10 : 14)
        .background(RoundedRectangle(cornerRadius: 10).fill(theme.panelRaised.opacity(0.6)))
    }
}
