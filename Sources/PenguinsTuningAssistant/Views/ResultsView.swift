import SwiftUI
import TuningCore

/// Leads with all three: a status per speaker, the before/after graph biggest, and a plain-English summary.
struct ResultsView: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.theme) var theme
    @State private var showBefore = true
    @State private var focus: String? = nil
    @State private var showWeights = false
    @State private var showAll = false

    var tuning: Tuning? { model.session.tunings.first { $0.number == (model.selectedTuning ?? model.session.latestTuning?.number) } }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(alignment: .top) {
                SectionTitle(title: "Results", subtitle: tuning.map { "Tuning \($0.number): \($0.label)" } ?? "No tuning yet")
                Spacer()
                if !model.session.tunings.isEmpty {
                    Picker("Tuning", selection: Binding(get: { model.selectedTuning ?? model.session.latestTuning?.number ?? 0 }, set: { model.revert(to: $0) })) {
                        ForEach(model.session.tunings.sorted { $0.number > $1.number }) { t in
                            Text("Tuning \(t.number)" + (t.bestScore.map { String(format: " · %.0f", $0) } ?? "") + (t.number == model.session.recommendedTuning ? " ★" : "")).tag(t.number)
                        }
                    }.frame(width: 220)
                }
                Button("Tune from current measurements") { model.tuneNow() }.buttonStyle(SubtleButtonStyle())
                Button("Export report…") { model.exportTuningReport(auto: false) }.buttonStyle(SubtleButtonStyle())
            }

            ForEach(model.pending) { p in
                HStack(spacing: 12) {
                    Image(systemName: "star.circle.fill").font(.system(size: 26)).foregroundStyle(theme.accent2)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(p.title).font(.system(size: 15, weight: .semibold))
                        Text(p.detail).font(.system(size: 12)).foregroundStyle(theme.textDim)
                    }
                    Spacer()
                    if case .confirmTuning(let n) = p.kind {
                        Button("Not now") { model.pending.removeAll { $0.id == p.id } }.buttonStyle(SubtleButtonStyle())
                        Button("Confirm tuning \(n)") { model.confirmTuning(n) }.buttonStyle(AccentButtonStyle())
                    } else {
                        Button("OK") { model.pending.removeAll { $0.id == p.id } }.buttonStyle(SubtleButtonStyle())
                    }
                }
                .padding(14)
                .background(RoundedRectangle(cornerRadius: 12).fill(theme.accent2.opacity(0.1)))
                .overlay(RoundedRectangle(cornerRadius: 12).stroke(theme.accent2.opacity(0.5)))
            }

            if let t = tuning {
                // Per-speaker status
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 10) {
                        ForEach(model.activeSpeakers, id: \.name) { sp in
                            let s = (t.measuredScore ?? t.score)?.perSpeaker.first { $0.speaker == sp.name }
                            Button { focus = focus == sp.name ? nil : sp.name } label: {
                                VStack(alignment: .leading, spacing: 6) {
                                    HStack(spacing: 6) {
                                        Circle().fill(theme.color(forSpeaker: sp.name)).frame(width: 8, height: 8)
                                        Text(sp.name).font(.system(size: 13, weight: .bold))
                                        Spacer()
                                        if t.settings[sp.name]?.polarityInverted == true { Image(systemName: "arrow.up.arrow.down").font(.system(size: 10)).foregroundStyle(theme.accent2).help("Polarity flipped") }
                                    }
                                    Text(s.map { String(format: "%.0f", $0.total) } ?? "–").font(.system(size: 24, weight: .bold, design: .rounded))
                                        .foregroundStyle(color(for: s?.total))
                                    Text(s.map { String(format: "±%.1f dB", $0.rmsDeviationDB) } ?? "").font(.system(size: 10)).foregroundStyle(theme.textDim)
                                }
                                .frame(width: 92)
                                .padding(10)
                                .background(RoundedRectangle(cornerRadius: 10).fill(focus == sp.name ? theme.accent.opacity(0.15) : theme.panel))
                                .overlay(RoundedRectangle(cornerRadius: 10).stroke(focus == sp.name ? theme.accent : theme.stroke))
                            }.buttonStyle(.plain)
                        }
                    }
                }

                HStack(alignment: .top, spacing: 16) {
                    // Big before/after graph
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            CardTitle(text: "Before and after", icon: "chart.xyaxis.line")
                            Spacer()
                            Toggle("All speakers", isOn: $showAll).toggleStyle(.switch).controlSize(.small)
                            Toggle("Show before (dotted)", isOn: $showBefore).toggleStyle(.switch).controlSize(.small)
                        }
                        FRGraph(curves: curves(t), dBRange: -24...12,
                                shadedRanges: focus.flatMap { model.lastFits[$0]?.nulls } ?? [],
                                markers: crossoverMarkers(t))
                            .frame(height: 400)
                    }
                    .frame(maxWidth: .infinity).panel()

                    VStack(alignment: .leading, spacing: 12) {
                        if let sc = t.measuredScore ?? t.score {
                            HStack(spacing: 16) {
                                ScoreRing(score: sc.overall, size: 92, label: t.measuredScore != nil ? "measured" : "predicted")
                                VStack(alignment: .leading, spacing: 6) {
                                    ScoreBar(label: model.w("Flat at the seat", "Flatness"), value: sc.flatness)
                                    ScoreBar(label: model.w("L, R and sub match", "Matching"), value: sc.matching)
                                    ScoreBar(label: model.w("Same around your head", "Bubble consistency"), value: sc.consistency)
                                }
                            }
                            Button(showWeights ? "Hide how the score is weighted" : "How the score is weighted") { showWeights.toggle() }
                                .buttonStyle(.plain).font(.system(size: 11)).foregroundStyle(theme.accent)
                            if showWeights {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(String(format: "Flatness %.0f%% · Matching %.0f%% · Consistency %.0f%%", sc.weights.flatness * 100, sc.weights.matching * 100, sc.weights.consistency * 100))
                                    Text(String(format: "Mains (L, R, Sub) count ×%.0f, every other speaker ×%.0f", sc.weights.primarySpeakerWeight, sc.weights.secondarySpeakerWeight))
                                    Text("Set by the app, shown here so nothing is hidden.").foregroundStyle(theme.textFaint)
                                }.font(.system(size: 11)).foregroundStyle(theme.textDim)
                            }
                        }
                        Divider().overlay(theme.stroke)
                        CardTitle(text: "What happened", icon: "text.bubble")
                        ScrollView {
                            VStack(alignment: .leading, spacing: 5) {
                                ForEach(Array(t.summary.enumerated()), id: \.offset) { _, line in
                                    HStack(alignment: .top, spacing: 6) {
                                        Text("•").foregroundStyle(theme.accent)
                                        Text(line).font(.system(size: 12)).fixedSize(horizontal: false, vertical: true)
                                    }
                                }
                            }
                        }.frame(maxHeight: 220)
                        HStack {
                            if model.session.confirmedTuning == t.number { Pill(text: "Confirmed", color: theme.good) }
                            else { Button("Confirm this tuning") { model.confirmTuning(t.number) }.buttonStyle(AccentButtonStyle()) }
                            Button("Settings table") { model.page = .nexia }.buttonStyle(SubtleButtonStyle())
                        }
                    }
                    .frame(width: 360).panel()
                }
                if !model.pairResults.isEmpty { PairResultsCard() }
            } else {
                EmptyStateCard(icon: "chart.xyaxis.line", title: "No results yet", message: "Run the full run, or measure the basis and press \"Tune from current measurements\".",
                               actionTitle: "Go to Run") { model.page = .run }
            }
        }
    }

    func color(for s: Double?) -> Color {
        guard let s else { return theme.textDim }
        return s >= 75 ? theme.good : (s >= 50 ? theme.warn : theme.bad)
    }

    func curves(_ t: Tuning) -> [GraphCurve] {
        // Mains (L, R, front sub) by default; every speaker with the switch; one speaker when its card is selected.
        let speakers = focus.map { f in model.activeSpeakers.filter { $0.name == f } }
            ?? (showAll ? model.activeSpeakers : model.activeSpeakers.filter(\.isPrimary))
        var out: [GraphCurve] = []
        for sp in speakers {
            let band: (Double, Double) = sp.isSub ? (40, 80) : (300, 3000)
            let after = t.predicted[sp.name]
            let ref = after?.averageLevel(from: band.0, to: band.1) ?? 0
            if showBefore, let before = model.rawMeasurements[sp.name]?.response ?? model.session.basis?.measurements[sp.name]?.response {
                let bref = before.averageLevel(from: band.0, to: band.1)
                out.append(GraphCurve(id: sp.name + "-b", response: before.offset(by: -bref), color: theme.color(forSpeaker: sp.name), dashed: true, width: 1.3, label: "\(sp.name) before", opacity: 0.7))
            }
            if let a = after { out.append(GraphCurve(id: sp.name, response: a.offset(by: -ref), color: theme.color(forSpeaker: sp.name), width: focus == nil ? 1.6 : 2.4, label: sp.name)) }
        }
        return out
    }

    func crossoverMarkers(_ t: Tuning) -> [(Double, String)] {
        let xs = Set(t.settings.values.compactMap { $0.lowPass?.frequencyHz })
        return xs.sorted().map { ($0, "XO \(Int($0)) Hz") }
    }
}

struct ScoreBar: View {
    @Environment(\.theme) var theme
    var label: String
    var value: Double
    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack { Text(label).font(.system(size: 11)); Spacer(); Text(String(format: "%.0f", value)).font(.system(size: 11, weight: .semibold, design: .monospaced)) }
            GeometryReader { g in
                ZStack(alignment: .leading) {
                    Capsule().fill(theme.panelRaised)
                    Capsule().fill(value >= 75 ? theme.good : (value >= 50 ? theme.warn : theme.bad)).frame(width: g.size.width * CGFloat(value / 100))
                }
            }.frame(height: 5)
        }
        .frame(width: 170)
    }
}

struct PairResultsCard: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.theme) var theme
    @State private var selected: String?
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            CardTitle(text: "Pair and combined tests (measured together)", icon: "arrow.triangle.merge")
            HStack(alignment: .top, spacing: 14) {
                ScrollView {
                    VStack(spacing: 4) {
                        ForEach(model.pairResults.values.sorted { $0.worstDipDB < $1.worstDipDB }, id: \.pair.id) { r in
                            Button { selected = r.pair.id } label: {
                                HStack {
                                    Text(r.pair.a + " + " + r.pair.b).font(.system(size: 12, weight: .semibold))
                                    Text(r.pair.kind.rawValue).font(.system(size: 10)).foregroundStyle(theme.textDim)
                                    Spacer()
                                    Text(String(format: "%.1f dB", r.worstDipDB)).font(.system(size: 11, design: .monospaced))
                                        .foregroundStyle(r.worstDipDB < -10 ? theme.bad : (r.worstDipDB < -4 ? theme.warn : theme.good))
                                }
                                .padding(6)
                                .background(RoundedRectangle(cornerRadius: 6).fill(selected == r.pair.id ? theme.accent.opacity(0.15) : .clear))
                                .contentShape(Rectangle())
                            }.buttonStyle(.plain)
                        }
                    }
                }.frame(width: 280, height: 240)
                if let id = selected ?? model.pairResults.keys.sorted().first, let r = model.pairResults[id] {
                    FRGraph(curves: [
                        GraphCurve(id: "m", response: r.measured.normalized(), color: theme.accent, label: "Measured together"),
                        GraphCurve(id: "p", response: r.predicted.normalized(), color: theme.accent2, dashed: true, label: "Expected from each alone"),
                    ], dBRange: -30...12).frame(height: 240)
                }
            }
        }
        .panel()
    }
}
