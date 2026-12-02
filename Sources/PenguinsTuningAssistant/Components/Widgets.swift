import SwiftUI
import TuningCore

/// Compact horizontal level meter (always shown next to channel names).
struct LevelMeter: View {
    @Environment(\.theme) var theme
    var level: LevelReading
    var zones: MeterZones? = nil
    var width: CGFloat = 90
    var height: CGFloat = 8

    var body: some View {
        let fracRMS = norm(level.rmsDBFS), fracPeak = norm(level.peakDBFS)
        ZStack(alignment: .leading) {
            RoundedRectangle(cornerRadius: 2).fill(Color.black.opacity(0.35))
            RoundedRectangle(cornerRadius: 2)
                .fill(LinearGradient(colors: [theme.good, theme.good, theme.warn, theme.bad], startPoint: .leading, endPoint: .trailing))
                .mask(alignment: .leading) { Rectangle().frame(width: width * fracRMS) }
            Rectangle().fill(Color.white.opacity(0.85)).frame(width: 2).offset(x: max(0, width * fracPeak - 2))
                .opacity(level.peakDBFS > -90 ? 1 : 0)
            if let z = zones {
                Rectangle().fill(theme.good.opacity(0.25))
                    .frame(width: width * (norm(z.greenHighRMS) - norm(z.greenLowRMS)))
                    .offset(x: width * norm(z.greenLowRMS))
            }
        }
        .frame(width: width, height: height)
        .animation(.linear(duration: 0.08), value: level.rmsDBFS)
    }

    private func norm(_ db: Double) -> CGFloat { CGFloat(((db + 60) / 60).clamped(0, 1)) }
}

/// Tall meter for the preamp-level cards.
struct TallMeter: View {
    @Environment(\.theme) var theme
    var level: LevelReading
    var zones: MeterZones

    var body: some View {
        GeometryReader { g in
            let h = g.size.height
            ZStack(alignment: .bottom) {
                RoundedRectangle(cornerRadius: 4).fill(Color.black.opacity(0.35))
                Rectangle().fill(theme.good.opacity(0.22))
                    .frame(height: h * (norm(zones.greenHighRMS) - norm(zones.greenLowRMS)))
                    .offset(y: -h * norm(zones.greenLowRMS))
                RoundedRectangle(cornerRadius: 4).fill(color).frame(height: h * norm(level.rmsDBFS))
                Rectangle().fill(.white).frame(height: 2).offset(y: -h * norm(level.peakDBFS)).opacity(level.peakDBFS > -90 ? 0.9 : 0)
            }
        }
        .animation(.linear(duration: 0.08), value: level.rmsDBFS)
    }
    private var color: Color {
        switch zones.zone(for: level) {
        case .green: return theme.good
        case .red: return theme.bad
        case .hot: return theme.warn
        default: return theme.accent.opacity(0.7)
        }
    }
    private func norm(_ db: Double) -> CGFloat { CGFloat(((db + 60) / 60).clamped(0, 1)) }
}

struct SectionTitle: View {
    @Environment(\.theme) var theme
    var title: String
    var subtitle: String? = nil
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.system(size: 22, weight: .bold)).foregroundStyle(theme.text)
            if let s = subtitle { Text(s).font(.system(size: 13)).foregroundStyle(theme.textDim).fixedSize(horizontal: false, vertical: true) }
        }
    }
}

struct CardTitle: View {
    @Environment(\.theme) var theme
    var text: String
    var icon: String? = nil
    var body: some View {
        HStack(spacing: 7) {
            if let i = icon { Image(systemName: i).foregroundStyle(theme.accent) }
            Text(text.uppercased()).font(.system(size: 11, weight: .bold)).tracking(0.8).foregroundStyle(theme.textDim)
        }
    }
}

struct Pill: View {
    @Environment(\.theme) var theme
    var text: String
    var color: Color
    var body: some View {
        Text(text).font(.system(size: 11, weight: .semibold))
            .padding(.horizontal, 8).padding(.vertical, 3)
            .foregroundStyle(color)
            .background(Capsule().fill(color.opacity(0.15)))
    }
}

struct StatusDot: View {
    var ok: Bool?
    @Environment(\.theme) var theme
    var body: some View {
        Circle().fill(ok == nil ? theme.textFaint : (ok! ? theme.good : theme.bad)).frame(width: 9, height: 9)
    }
}

struct InfoRow: View {
    @Environment(\.theme) var theme
    var label: String
    var value: String
    var body: some View {
        HStack {
            Text(label).foregroundStyle(theme.textDim)
            Spacer()
            Text(value).foregroundStyle(theme.text).font(.system(size: 13, design: .monospaced))
        }
        .font(.system(size: 13))
    }
}

/// Small "UNVERIFIED" tag so unchecked facts are never presented as fact.
struct UnverifiedTag: View {
    @Environment(\.theme) var theme
    var note: String
    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: "questionmark.diamond.fill")
            Text("Unverified: " + note)
        }
        .font(.system(size: 11))
        .foregroundStyle(theme.warn)
    }
}

struct ScoreRing: View {
    @Environment(\.theme) var theme
    var score: Double
    var size: CGFloat = 70
    var label: String? = nil
    var body: some View {
        ZStack {
            Circle().stroke(theme.panelRaised, lineWidth: size * 0.1)
            Circle().trim(from: 0, to: CGFloat(score / 100))
                .stroke(color, style: StrokeStyle(lineWidth: size * 0.1, lineCap: .round))
                .rotationEffect(.degrees(-90))
            VStack(spacing: 0) {
                Text(String(format: "%.0f", score)).font(.system(size: size * 0.3, weight: .bold, design: .rounded))
                if let l = label { Text(l).font(.system(size: max(9, size * 0.12))).foregroundStyle(theme.textDim) }
            }
        }
        .frame(width: size, height: size)
    }
    var color: Color { score >= 75 ? theme.good : (score >= 50 ? theme.warn : theme.bad) }
}

struct KeyValueGrid: View {
    var rows: [(String, String)]
    var body: some View {
        VStack(spacing: 6) { ForEach(Array(rows.enumerated()), id: \.offset) { _, r in InfoRow(label: r.0, value: r.1) } }
    }
}

/// A big empty-state card with an action.
struct EmptyStateCard: View {
    @Environment(\.theme) var theme
    var icon: String
    var title: String
    var message: String
    var actionTitle: String? = nil
    var action: (() -> Void)? = nil
    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: icon).font(.system(size: 34)).foregroundStyle(theme.accent.opacity(0.8))
            Text(title).font(.system(size: 16, weight: .semibold))
            Text(message).font(.system(size: 13)).foregroundStyle(theme.textDim).multilineTextAlignment(.center).frame(maxWidth: 420)
            if let t = actionTitle, let a = action { Button(t, action: a).buttonStyle(AccentButtonStyle()) }
        }
        .frame(maxWidth: .infinity)
        .padding(34)
        .panel()
    }
}
