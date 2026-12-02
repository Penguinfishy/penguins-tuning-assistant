import SwiftUI
import TuningCore

struct BasisView: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.theme) var theme

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(alignment: .top) {
                SectionTitle(title: "Basis Room Test", subtitle: "A good test of everything: each speaker's response, level, timing, polarity, and how pairs and subs add up. It does not assume speaker levels match. All later tests and tuning start from it.")
                Spacer()
                Button(model.session.basis == nil ? "Run basis test" : "Run it again") {
                    model.withSafetyWarning { model.runBasisTest() }
                }
                .buttonStyle(AccentButtonStyle(large: true)).disabled(!model.canMeasure || isBusy)
            }
            if let b = model.session.basis {
                HStack(alignment: .top, spacing: 16) {
                    VStack(alignment: .leading, spacing: 10) {
                        CardTitle(text: "Baseline response graphs", icon: "chart.xyaxis.line")
                        FRGraph(curves: model.activeSpeakers.compactMap { sp in
                            b.measurements[sp.name].map { GraphCurve(id: sp.name, response: $0.response.normalized(from: sp.isSub ? 40 : 300, to: sp.isSub ? 80 : 3000), color: theme.color(forSpeaker: sp.name), width: 1.5, label: sp.name) }
                        }, dBRange: -30...15).frame(height: 340)
                    }
                    .frame(maxWidth: .infinity).panel()
                    VStack(alignment: .leading, spacing: 8) {
                        CardTitle(text: "Room data", icon: "doc.text")
                        KeyValueGrid(rows: [
                            ("Saved", b.createdAt.formatted(date: .abbreviated, time: .shortened)),
                            ("Sample rate", String(format: "%.0f Hz", b.sampleRate)),
                            ("Weighting", "\(b.weighting.label) \(b.timeConstant.rawValue)"),
                            ("Timing basis", b.timing?.basisSpeaker ?? "–"),
                            ("Mics", "\(b.micPositions.count)"),
                            ("DSP delays", b.dspTimings.isEmpty ? "none" : b.dspTimings.map { "\($0.name) \(String(format: "%.1f", $0.effectiveDelayMs)) ms" }.joined(separator: ", ")),
                        ])
                        Divider().overlay(theme.stroke)
                        Text("Starting levels (as they were)").font(.system(size: 12, weight: .semibold))
                        ForEach(b.startingLevelsSPL.sorted { $0.key < $1.key }, id: \.key) { k, v in InfoRow(label: k, value: String(format: "%.1f dB(C)", v)) }
                        if b.startingLevelsSPL.isEmpty { Text("From the SPL walk. Not done yet.").font(.system(size: 12)).foregroundStyle(theme.textFaint) }
                        Divider().overlay(theme.stroke)
                        ForEach(b.notes, id: \.self) { Text("• " + $0).font(.system(size: 12)).foregroundStyle(theme.warn) }
                        if b.polarityFindings.values.allSatisfy({ !$0 }) { Text("No speaker measured upside down.").font(.system(size: 12)).foregroundStyle(theme.good) }
                    }
                    .frame(width: 340).panel()
                }
                VStack(alignment: .leading, spacing: 8) {
                    CardTitle(text: "Pairs and subs: how they add up", icon: "arrow.triangle.merge")
                    Text("Worst dip where two speakers overlap, before any tuning. 0 dB is perfect, big negative numbers mean they cancel.")
                        .font(.system(size: 12)).foregroundStyle(theme.textDim)
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 170), spacing: 10)], spacing: 8) {
                        ForEach(b.pairResults.sorted { $0.value < $1.value }, id: \.key) { k, v in
                            HStack {
                                Text(k.replacingOccurrences(of: "+", with: " + ")).font(.system(size: 12, weight: .semibold))
                                Spacer()
                                Text(String(format: "%.1f dB", v)).font(.system(size: 12, design: .monospaced)).foregroundStyle(v < -10 ? theme.bad : (v < -4 ? theme.warn : theme.good))
                            }
                            .padding(8).background(RoundedRectangle(cornerRadius: 7).fill(theme.panelRaised.opacity(0.6)))
                        }
                    }
                }
                .panel()
            } else {
                EmptyStateCard(icon: "square.stack.3d.up", title: "No basis yet", message: "Takes one sweep per speaker. Do the SPL walk-through first so levels are known.")
            }
        }
    }

    var isBusy: Bool {
        switch model.runPhase { case .running, .checkRun, .countdown: return true; default: return false }
    }
}

struct RunView: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.theme) var theme

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            SectionTitle(title: "Run", subtitle: "Set up, do a quick check run while you're in the room, then start the full run and leave. It runs hands-off. Anything that needs you waits until you're back.")
            HStack(alignment: .top, spacing: 16) {
                VStack(alignment: .leading, spacing: 14) {
                    CardTitle(text: "Mode", icon: "dial.low")
                    Picker("", selection: $model.tuningMode) { ForEach(TuningMode.allCases) { Text($0.rawValue).tag($0) } }.pickerStyle(.segmented).labelsHidden()
                    Text(model.tuningMode.plainDescription).font(.system(size: 13)).foregroundStyle(theme.textDim)
                    Toggle("Include 60–85 dB level sweeps in the estimate", isOn: $model.runSettings.includeLevelSweeps).font(.system(size: 12))
                    HStack {
                        Text("Sweep length")
                        Picker("", selection: $model.runSettings.sweepSeconds) { ForEach([3.0, 6, 10], id: \.self) { Text("\(Int($0)) s").tag($0) } }.labelsHidden().frame(width: 80)
                    }.font(.system(size: 12))
                    Divider().overlay(theme.stroke)
                    HStack(spacing: 20) {
                        VStack(alignment: .leading) {
                            Text("Check run").font(.system(size: 11)).foregroundStyle(theme.textDim)
                            Text(TimeEstimator.format(model.checkRunEstimateSeconds)).font(.system(size: 22, weight: .bold, design: .rounded))
                        }
                        VStack(alignment: .leading) {
                            Text("Full run").font(.system(size: 11)).foregroundStyle(theme.textDim)
                            Text(TimeEstimator.format(model.fullRunEstimateSeconds)).font(.system(size: 22, weight: .bold, design: .rounded))
                        }
                    }
                    Text("Covers every sweep, pass, re-run allowance and level step, and updates when you change the mode, layout or settings.")
                        .font(.system(size: 11)).foregroundStyle(theme.textFaint).fixedSize(horizontal: false, vertical: true)
                }
                .frame(width: 360).panel()

                VStack(alignment: .leading, spacing: 10) {
                    CardTitle(text: "Ready to leave the room?", icon: "checklist")
                    ForEach(model.preflight) { item in
                        HStack {
                            Image(systemName: item.ok ? "checkmark.circle.fill" : "xmark.circle").foregroundStyle(item.ok ? theme.good : theme.bad)
                            Text(item.label).font(.system(size: 13))
                            Spacer()
                            Text(item.detail).font(.system(size: 12)).foregroundStyle(theme.textDim)
                        }
                    }
                    Divider().overlay(theme.stroke)
                    HStack {
                        Button("Check run (1 sweep each)") { model.withSafetyWarning { model.startCheckRun() } }
                            .buttonStyle(SubtleButtonStyle()).disabled(!model.canMeasure || busy)
                        Spacer()
                        if case .countdown(let n) = model.runPhase {
                            Button("Cancel (\(n))") { model.cancelRun() }.buttonStyle(AccentButtonStyle(color: theme.warn, large: true))
                        } else if busy {
                            Button("Stop run") { model.cancelRun() }.buttonStyle(AccentButtonStyle(color: theme.bad, large: true))
                        } else {
                            GatedButton(title: "Start full run",
                                        blockedReason: model.preflight.first { !$0.ok && $0.id != "audio" && $0.id != "folder" }.map { "not done: \($0.label.lowercased())" },
                                        style: AccentButtonStyle(large: true)) {
                                model.withSafetyWarning { model.startFullRun() }
                            }
                            .disabled(!model.canMeasure || model.saveFolder == nil)
                        }
                    }
                    Text("After you press Start, a 15 second countdown with beeps runs so you can leave. It's cancelable. The Mac is kept awake during the run, and every step is written to disk as it happens.")
                        .font(.system(size: 11)).foregroundStyle(theme.textFaint).fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity).panel()
            }

            if case .countdown(let n) = model.runPhase {
                VStack(spacing: 8) {
                    Text("\(n)").font(.system(size: 110, weight: .heavy, design: .rounded)).foregroundStyle(theme.warn).contentTransition(.numericText())
                    Text("Leave the room now. Sweeps start when this reaches zero.").font(.system(size: 16, weight: .semibold))
                }
                .frame(maxWidth: .infinity).padding(30).panel()
            }

            if !model.checkRunResults.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    CardTitle(text: "Check run results", icon: "stethoscope")
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 260), spacing: 10)], spacing: 8) {
                        ForEach(model.checkRunResults.sorted { $0.key < $1.key }, id: \.key) { k, r in
                            HStack(alignment: .top) {
                                StatusDot(ok: r.ok).padding(.top, 4)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(model.speaker(k)?.displayName ?? k).font(.system(size: 13, weight: .semibold))
                                    ForEach(r.notes, id: \.self) { Text($0).font(.system(size: 11)).foregroundStyle(theme.textDim) }
                                }
                                Spacer()
                            }
                            .padding(10).background(RoundedRectangle(cornerRadius: 8).fill((r.ok ? theme.good : theme.bad).opacity(0.07)))
                        }
                    }
                }
                .panel()
            }

            if !model.runLiveCurves.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    CardTitle(text: "Live measurements", icon: "waveform")
                    Text(model.runStatusLine).font(.system(size: 12)).foregroundStyle(theme.textDim)
                    FRGraph(curves: model.runLiveCurves.sorted { $0.key < $1.key }.map { k, r in
                        GraphCurve(id: k, response: r.normalized(), color: theme.color(forSpeaker: k), width: 1.4, label: k)
                    }, dBRange: -30...15).frame(height: 280)
                }
                .panel()
            }
            if case .stopped(let why) = model.runPhase {
                Label(why, systemImage: "hand.raised.fill").foregroundStyle(theme.bad).panel(padding: 12)
            }
        }
    }

    var busy: Bool {
        switch model.runPhase { case .running, .checkRun, .countdown: return true; default: return false }
    }
}
