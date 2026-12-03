import SwiftUI
import TuningCore

/// One page, one button: tune L, R and the Sub (EQ, crossover, delay, polarity, phase) and get a table to type in.
struct FastTuneView: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.theme) var theme

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            SectionTitle(title: "Fast Tune: L, R and Sub",
                         subtitle: "One button. Sweeps L, R and the Sub, then sets EQ (16 bands on each main, 10 on the sub), the crossover, delay, polarity and phase. About \(TimeEstimator.format(model.fastEstimateSeconds)) of sweeps. Nothing goes to the Nexia unless you send it.")
            checklist
            controls
            if !model.fastBefore.isEmpty { graph }
            if let n = model.fastTuningNumber, let t = model.session.tunings.first(where: { $0.number == n }) {
                FastSettingsTable(tuning: t, speakers: model.fastSpeakers)
            }
        }
    }

    private var checklist: some View {
        let sps = model.fastSpeakers
        let outsOK = model.demoMode || sps.allSatisfy { model.rig.speakerOutputs[$0.name] != nil }
        let micOK = model.demoMode || model.seatMic != nil
        let levelOK = model.demoMode || model.session.splWalk != nil
        return VStack(alignment: .leading, spacing: 8) {
            row(outsOK, "Outputs assigned for \(sps.map(\.name).joined(separator: ", "))", fix: .devices)
            row(micOK, "Seat mic assigned", fix: .mics)
            row(levelOK, levelOK ? "Level set (sweeps play at your matched level)" : "No level setup yet: sweeps play quietly (−37 dBFS). Fine for EQ if the room is quiet.", fix: .spl, soft: true)
            HStack(spacing: 8) {
                Image(systemName: model.outputCeilingDBFS < SafetyLimits.absoluteOutputCeilingDBFS ? "speaker.wave.1" : "speaker.wave.3")
                    .foregroundStyle(theme.textDim).frame(width: 18)
                Text(String(format: "Output ceiling %.0f dBFS", model.outputCeilingDBFS)).font(.system(size: 13))
                if model.outputCeilingDBFS < SafetyLimits.absoluteOutputCeilingDBFS {
                    Text(String(format: "(this is why everything feels about %.0f dB quiet)", SafetyLimits.absoluteOutputCeilingDBFS - model.outputCeilingDBFS))
                        .font(.system(size: 12)).foregroundStyle(theme.textDim)
                    Button(String(format: "Raise to %.0f dBFS", SafetyLimits.absoluteOutputCeilingDBFS)) {
                        model.outputCeilingDBFS = SafetyLimits.absoluteOutputCeilingDBFS
                        model.addLog(.change, "Output ceiling raised to \(SafetyLimits.absoluteOutputCeilingDBFS) dBFS (your choice, from Fast Tune)")
                    }
                    .buttonStyle(SubtleButtonStyle()).disabled(model.fastRunning)
                }
            }
        }
        .panel(padding: 14)
    }

    private func row(_ ok: Bool, _ text: String, fix: Page, soft: Bool = false) -> some View {
        HStack(spacing: 8) {
            Image(systemName: ok ? "checkmark.circle.fill" : (soft ? "exclamationmark.circle" : "xmark.circle.fill"))
                .foregroundStyle(ok ? theme.good : (soft ? theme.warn : theme.bad)).frame(width: 18)
            Text(text).font(.system(size: 13))
            if !ok { Button("Open") { model.page = fix }.buttonStyle(SubtleButtonStyle()) }
        }
    }

    private var controls: some View {
        HStack(spacing: 14) {
            if model.fastRunning {
                Button("Stop") { model.stopFastTune() }.buttonStyle(AccentButtonStyle(color: theme.bad, large: true))
                    .keyboardShortcut(.escape, modifiers: [])
                ProgressView(value: model.fastProgress).frame(width: 220)
            } else {
                Button(model.fastPhase == .done ? "Run Fast Tune again" : "Start Fast Tune") { model.startFastTune() }
                    .buttonStyle(AccentButtonStyle(large: true))
                if model.fastPhase == .done, let n = model.fastTuningNumber {
                    Button("Send tuning \(n) to DSP…") { model.selectedTuning = n; model.page = .nexia }
                        .buttonStyle(SubtleButtonStyle())
                }
            }
            switch model.fastPhase {
            case .working(let s): Text(s).font(.system(size: 13)).foregroundStyle(theme.textDim)
            case .failed(let s): Text(s).font(.system(size: 13)).foregroundStyle(theme.bad)
            case .done:
                if let n = model.fastTuningNumber, let t = model.session.tunings.first(where: { $0.number == n }) {
                    Text(String(format: "Done. Tuning %d, measured score %.0f", n, t.measuredScore?.overall ?? t.score?.overall ?? 0))
                        .font(.system(size: 13, weight: .semibold)).foregroundStyle(theme.good)
                }
            case .idle: EmptyView()
            }
            Spacer()
            if model.fastRunning {
                Button(model.noisePaused ? "Resume" : "Pause (noise)") { model.toggleNoisePause() }.buttonStyle(SubtleButtonStyle())
            }
        }
    }

    private var graph: some View {
        var curves: [GraphCurve] = []
        for sp in model.fastSpeakers {
            let c = theme.color(forSpeaker: sp.name)
            if let b = model.fastBefore[sp.name] {
                curves.append(GraphCurve(id: sp.name + "-before", response: b, color: c, dashed: true, width: 1.2, label: "\(sp.name) before", opacity: 0.55))
            }
            if let a = model.fastAfter[sp.name] {
                curves.append(GraphCurve(id: sp.name + "-after", response: a, color: c, width: 2.2, label: "\(sp.name) after"))
            }
        }
        return VStack(alignment: .leading, spacing: 6) {
            Text("Before (dashed) and after (solid), measured at the seat").font(.system(size: 13, weight: .semibold))
            FRGraph(curves: curves, smoothing: 6).frame(height: 300)
        }
        .panel(padding: 14)
    }
}

/// The settings to type into the DSP, one card per speaker.
struct FastSettingsTable: View {
    @Environment(\.theme) var theme
    var tuning: Tuning
    var speakers: [Speaker]

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Tuning \(tuning.number) settings").font(.system(size: 16, weight: .bold))
            HStack(alignment: .top, spacing: 12) {
                ForEach(speakers) { sp in card(sp, tuning.settings[sp.name] ?? SpeakerSettings()) }
            }
        }
    }

    private func card(_ sp: Speaker, _ s: SpeakerSettings) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Circle().fill(theme.color(forSpeaker: sp.name)).frame(width: 10, height: 10)
                Text(sp.displayName).font(.system(size: 14, weight: .bold))
            }
            line("Gain", String(format: "%+.1f dB", s.gainDB))
            line("Delay", String(format: "%.2f ms", s.delayMs))
            line("Polarity", s.polarityInverted ? "Inverted" : "Normal")
            line("Phase", s.phaseDeg > 0.01 ? String(format: "%.0f° at %.0f Hz (all-pass %.0f Hz)", s.phaseDeg, s.phaseReferenceHz, s.allPassCornerHz ?? 0) : "0°")
            if let hp = s.highPass { line("High-pass", String(format: "%.0f Hz, %@", hp.frequencyHz, hp.slope.label)) }
            if let lp = s.lowPass { line("Low-pass", String(format: "%.0f Hz, %@", lp.frequencyHz, lp.slope.label)) }
            Divider().overlay(theme.stroke)
            Text("EQ bands").font(.system(size: 12, weight: .semibold)).foregroundStyle(theme.textDim)
            let bands = s.peq.filter(\.enabled).sorted { $0.frequencyHz < $1.frequencyHz }
            if bands.isEmpty { Text("None needed").font(.system(size: 12)).foregroundStyle(theme.textDim) }
            ForEach(Array(bands.enumerated()), id: \.element.id) { i, b in
                Text(String(format: "%2d  %6.0f Hz  %+5.1f dB  %.2f oct", i + 1, b.frequencyHz, b.gainDB, b.bandwidthOct))
                    .font(.system(size: 12, design: .monospaced))
            }
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .panel(padding: 12)
        .textSelection(.enabled)
    }

    private func line(_ k: String, _ v: String) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(k).font(.system(size: 12)).foregroundStyle(theme.textDim).frame(width: 70, alignment: .leading)
            Text(v).font(.system(size: 12, design: .monospaced))
        }
    }
}
