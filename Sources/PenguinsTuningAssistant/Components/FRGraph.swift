import SwiftUI
import TuningCore

/// One curve on a frequency-response graph.
struct GraphCurve: Identifiable {
    var id: String
    var response: FrequencyResponse
    var color: Color
    var dashed = false
    var width: CGFloat = 2
    var label: String
    var opacity: Double = 1
}

/// Log-frequency response graph, drawn by hand for a clean DAW look.
struct FRGraph: View {
    @Environment(\.theme) var theme
    var curves: [GraphCurve]
    var fMin: Double = 20
    var fMax: Double = 20_000
    var dBRange: ClosedRange<Double>? = nil
    var smoothing: Double = 12
    var shadedRanges: [ClosedRange<Double>] = []
    var markers: [(Double, String)] = []
    var showLegend = true
    @State private var hoverX: CGFloat? = nil

    private var range: ClosedRange<Double> {
        if let r = dBRange { return r }
        var lo = Double.infinity, hi = -Double.infinity
        for c in curves {
            for (f, m) in zip(c.response.frequencies, c.response.magnitudeDB) where f >= fMin && f <= fMax && m.isFinite {
                lo = min(lo, m); hi = max(hi, m)
            }
        }
        if !lo.isFinite { return -20...20 }
        let mid = (lo + hi) / 2
        let half = max((hi - lo) / 2 + 4, 12)
        return (mid - half).rounded(.down)...(mid + half).rounded(.up)
    }

    var body: some View {
        let smoothed = curves.map { c -> GraphCurve in
            var cc = c
            cc.response = smoothing > 0 ? c.response.smoothed(fraction: smoothing) : c.response
            return cc
        }
        VStack(alignment: .leading, spacing: 8) {
            GeometryReader { geo in
                let r = range
                let plot = CGRect(x: 40, y: 8, width: geo.size.width - 48, height: geo.size.height - 30)
                ZStack(alignment: .topLeading) {
                    Canvas { ctx, size in
                        drawGrid(ctx, plot: plot, r: r)
                        for s in shadedRanges {
                            let x1 = x(for: s.lowerBound, plot), x2 = x(for: s.upperBound, plot)
                            ctx.fill(Path(CGRect(x: x1, y: plot.minY, width: max(2, x2 - x1), height: plot.height)), with: .color(theme.bad.opacity(0.12)))
                        }
                        for m in markers {
                            let xx = x(for: m.0, plot)
                            var p = Path(); p.move(to: CGPoint(x: xx, y: plot.minY)); p.addLine(to: CGPoint(x: xx, y: plot.maxY))
                            ctx.stroke(p, with: .color(theme.accent2.opacity(0.5)), style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
                            ctx.draw(Text(m.1).font(.system(size: 9, weight: .medium)).foregroundColor(theme.accent2), at: CGPoint(x: xx + 3, y: plot.minY + 8), anchor: .leading)
                        }
                        for c in smoothed {
                            var path = Path()
                            var started = false
                            for (f, m) in zip(c.response.frequencies, c.response.magnitudeDB) where f >= fMin && f <= fMax && m.isFinite {
                                let pt = CGPoint(x: x(for: f, plot), y: y(for: m, plot, r))
                                if started { path.addLine(to: pt) } else { path.move(to: pt); started = true }
                            }
                            let style = c.dashed ? StrokeStyle(lineWidth: c.width, lineCap: .round, dash: [2, 4]) : StrokeStyle(lineWidth: c.width, lineCap: .round, lineJoin: .round)
                            if !c.dashed {
                                ctx.stroke(path, with: .color(c.color.opacity(0.18 * c.opacity)), style: StrokeStyle(lineWidth: c.width + 4, lineCap: .round, lineJoin: .round))
                            }
                            ctx.stroke(path, with: .color(c.color.opacity(c.opacity)), style: style)
                        }
                        if let hx = hoverX, hx >= plot.minX, hx <= plot.maxX {
                            var p = Path(); p.move(to: CGPoint(x: hx, y: plot.minY)); p.addLine(to: CGPoint(x: hx, y: plot.maxY))
                            ctx.stroke(p, with: .color(.white.opacity(0.25)), lineWidth: 1)
                        }
                    }
                    if let hx = hoverX, hx >= plot.minX, hx <= plot.maxX {
                        let f = freq(for: hx, plot)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(formatHz(f)).font(.system(size: 11, weight: .semibold, design: .monospaced))
                            ForEach(smoothed.prefix(6)) { c in
                                HStack(spacing: 4) {
                                    Circle().fill(c.color).frame(width: 6, height: 6)
                                    Text("\(c.label) \(String(format: "%.1f dB", c.response.magnitude(at: f)))").font(.system(size: 10, design: .monospaced))
                                }
                            }
                        }
                        .padding(6)
                        .background(RoundedRectangle(cornerRadius: 6).fill(theme.panelRaised.opacity(0.95)))
                        .offset(x: min(hx + 10, plot.maxX - 150), y: plot.minY + 4)
                        .allowsHitTesting(false)
                    }
                }
                .contentShape(Rectangle())
                .onContinuousHover { phase in
                    switch phase {
                    case .active(let p): hoverX = p.x
                    case .ended: hoverX = nil
                    }
                }
            }
            if showLegend && !curves.isEmpty {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 92), spacing: 8, alignment: .leading)], alignment: .leading, spacing: 4) {
                    ForEach(curves.filter { !$0.label.isEmpty }.prefix(28)) { c in
                        HStack(spacing: 5) {
                            if c.dashed {
                                HStack(spacing: 2) { ForEach(0..<3, id: \.self) { _ in Circle().fill(c.color).frame(width: 3, height: 3) } }
                            } else {
                                RoundedRectangle(cornerRadius: 1).fill(c.color).frame(width: 14, height: 3)
                            }
                            Text(c.label).font(.system(size: 11)).foregroundStyle(theme.textDim).lineLimit(1)
                        }
                    }
                }
                .padding(.leading, 40)
            }
        }
    }

    private func x(for f: Double, _ plot: CGRect) -> CGFloat {
        plot.minX + CGFloat(log10(f / fMin) / log10(fMax / fMin)) * plot.width
    }
    private func freq(for x: CGFloat, _ plot: CGRect) -> Double {
        fMin * pow(10, Double((x - plot.minX) / plot.width) * log10(fMax / fMin))
    }
    private func y(for m: Double, _ plot: CGRect, _ r: ClosedRange<Double>) -> CGFloat {
        let t = (m - r.lowerBound) / (r.upperBound - r.lowerBound)
        return plot.maxY - CGFloat(t.clamped(-0.05, 1.05)) * plot.height
    }

    private func drawGrid(_ ctx: GraphicsContext, plot: CGRect, r: ClosedRange<Double>) {
        ctx.fill(Path(roundedRect: plot, cornerRadius: 6), with: .color(theme.plotBackground))
        let decades: [Double] = [20, 30, 40, 50, 60, 70, 80, 90, 100, 200, 300, 400, 500, 600, 700, 800, 900, 1000, 2000, 3000, 4000, 5000, 6000, 7000, 8000, 9000, 10_000, 20_000]
        for f in decades where f >= fMin && f <= fMax {
            let xx = x(for: f, plot)
            var p = Path(); p.move(to: CGPoint(x: xx, y: plot.minY)); p.addLine(to: CGPoint(x: xx, y: plot.maxY))
            let major = [20.0, 50, 100, 200, 500, 1000, 2000, 5000, 10_000, 20_000].contains(f)
            ctx.stroke(p, with: .color(theme.graphGrid.opacity(major ? 1.6 : 0.8)), lineWidth: 1)
            if major {
                ctx.draw(Text(formatHz(f)).font(.system(size: 9, design: .monospaced)).foregroundColor(theme.graphLabel),
                         at: CGPoint(x: xx, y: plot.maxY + 10), anchor: .center)
            }
        }
        let span = r.upperBound - r.lowerBound
        let step: Double = span > 60 ? 10 : (span > 30 ? 5 : (span > 12 ? 3 : 1))
        var v = (r.lowerBound / step).rounded(.up) * step
        while v <= r.upperBound {
            let yy = y(for: v, plot, r)
            var p = Path(); p.move(to: CGPoint(x: plot.minX, y: yy)); p.addLine(to: CGPoint(x: plot.maxX, y: yy))
            ctx.stroke(p, with: .color(theme.graphGrid), lineWidth: 1)
            ctx.draw(Text(String(format: "%.0f", v)).font(.system(size: 9, design: .monospaced)).foregroundColor(theme.graphLabel),
                     at: CGPoint(x: plot.minX - 6, y: yy), anchor: .trailing)
            v += step
        }
    }
}

func formatHz(_ f: Double) -> String {
    f >= 1000 ? String(format: f >= 10_000 ? "%.0fk" : "%.1fk", f / 1000).replacingOccurrences(of: ".0k", with: "k") : String(format: "%.0f", f)
}

/// Impulse response mini-plot.
struct ImpulsePlot: View {
    @Environment(\.theme) var theme
    var impulse: [Double]
    var color: Color
    var body: some View {
        Canvas { ctx, size in
            guard !impulse.isEmpty else { return }
            let n = min(impulse.count, 4000)
            let peak = impulse.prefix(n).map { abs($0) }.max() ?? 1
            var p = Path()
            for i in 0..<n {
                let x = CGFloat(i) / CGFloat(n) * size.width
                let y = size.height / 2 - CGFloat(impulse[i] / max(peak, 1e-9)) * size.height * 0.45
                if i == 0 { p.move(to: CGPoint(x: x, y: y)) } else { p.addLine(to: CGPoint(x: x, y: y)) }
            }
            var mid = Path(); mid.move(to: CGPoint(x: 0, y: size.height / 2)); mid.addLine(to: CGPoint(x: size.width, y: size.height / 2))
            ctx.stroke(mid, with: .color(theme.graphGrid), lineWidth: 1)
            ctx.stroke(p, with: .color(color), lineWidth: 1.2)
        }
        .background(RoundedRectangle(cornerRadius: 6).fill(Color.black.opacity(0.2)))
    }
}
