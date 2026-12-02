import SwiftUI
import TuningCore

/// The SPL page: Quick level setup (default) or the detailed 60→80 walk.
struct SPLPage: View {
    @EnvironmentObject var model: AppModel
    @State private var detailed = false
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Picker("", selection: $detailed) {
                Text("Quick level setup").tag(false)
                Text("Detailed walk (60 → 80 dB)").tag(true)
            }
            .pickerStyle(.segmented).labelsHidden().frame(width: 380)
            .onChange(of: detailed) { _, _ in model.stopQuickLevel(); model.stopWalk() }
            if detailed { SPLWalkView() } else { QuickLevelView() }
        }
    }
}

struct QuickLevelView: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.theme) var theme

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            SectionTitle(title: "Quick level setup",
                         subtitle: "Sets each speaker's level: 60 dB, then 70 dB, checked on your real meter (press Correct, or adjust Up/Down first). Then a distortion check: it holds at 80 dB for 4 seconds while you listen. The app brings each step up using the mic and tells you if your amp needs turning up.")
            if !model.demoMode && model.splOffsetDB == nil {
                Label("Calibrate the mics first (Mic Setup, steps 2 and 3). The quick setup uses them to find 70 dB.", systemImage: "mic.badge.xmark")
                    .foregroundStyle(theme.warn).panel(padding: 12)
            }
            if model.quickPhase == .idle || model.quickPhase == .finished { AmpCheckCard() }
            switch model.quickPhase {
            case .idle:
                startCard
            case .finished:
                EmptyStateCard(icon: "checkmark.seal", title: "Every speaker is at 70 dB", message: "Levels are saved as the baseline. Next: the basis room test.",
                               actionTitle: "Go to Basis Room Test") { model.page = .basis }
            default:
                speakerCard
            }
            doneList
        }
        .onDisappear { model.stopQuickLevel() }
    }

    var startCard: some View {
        VStack(spacing: 14) {
            Image(systemName: "dial.medium").font(.system(size: 44)).foregroundStyle(theme.accent)
            Text("\(model.quickSpeakers.count) speakers, one at a time").font(.system(size: 15, weight: .semibold))
            Text("Each one starts quiet and comes up on its own. Sit at the listening seat with your SPL meter. Nothing goes above \(Int(SafetyLimits.hardCeilingSPL)) dB.")
                .font(.system(size: 13)).foregroundStyle(theme.textDim).multilineTextAlignment(.center).frame(maxWidth: 520)
            GatedButton(title: "Start", blockedReason: (model.demoMode || model.splOffsetDB != nil) ? nil : "calibrate the mics first",
                        style: AccentButtonStyle(large: true)) {
                model.withSafetyWarning { model.startQuickLevel() }
            }
            .disabled(!model.canMeasure)
        }
        .frame(maxWidth: .infinity).padding(34).panel()
    }

    var speakerCard: some View {
        let sp = model.quickSpeaker
        let mic = model.quickMicSPL
        return VStack(alignment: .leading, spacing: 18) {
            HStack(alignment: .firstTextBaseline) {
                HStack(spacing: 10) {
                    Circle().fill(theme.color(forSpeaker: sp?.name ?? "")).frame(width: 16, height: 16)
                    Text(sp?.displayName ?? "").font(.system(size: 38, weight: .bold))
                }
                Spacer()
                HStack(spacing: 6) {
                    ForEach(Array(AppModel.quickTargets.enumerated()), id: \.offset) { i, t in
                        Text("\(Int(t))").font(.system(size: 13, weight: .bold, design: .rounded))
                            .padding(.horizontal, 9).padding(.vertical, 4)
                            .background(Capsule().fill(i < model.quickStage ? theme.good.opacity(0.3) : (i == model.quickStage ? theme.accent.opacity(0.35) : theme.panelRaised)))
                    }
                }
                Text("Speaker \(model.quickIndex + 1) of \(model.quickSpeakers.count)").font(.system(size: 13)).foregroundStyle(theme.textDim)
            }
            Text(message(mic)).font(.system(size: 17, weight: .semibold)).foregroundStyle(messageColor).fixedSize(horizontal: false, vertical: true)
            LevelLine(value: mic, target: model.quickTarget, band: model.quickBand, ceiling: SafetyLimits.hardCeilingSPL)
                .frame(height: 74)
            HStack(spacing: 12) {
                Button { model.quickNudge(-3) } label: { Label("Down 3 dB", systemImage: "arrowtriangle.down.fill").frame(minWidth: 110) }
                    .buttonStyle(AccentButtonStyle(color: theme.accent)).keyboardShortcut(.downArrow, modifiers: .command)
                Button { model.quickNudge(3) } label: { Label("Up 3 dB", systemImage: "arrowtriangle.up.fill").frame(minWidth: 110) }
                    .buttonStyle(AccentButtonStyle(color: theme.accent)).keyboardShortcut(.upArrow, modifiers: .command)
                Button { model.quickNudge(-1) } label: { Text("−1") }.buttonStyle(SubtleButtonStyle()).keyboardShortcut(.downArrow, modifiers: [.command, .shift])
                Button { model.quickNudge(1) } label: { Text("+1") }.buttonStyle(SubtleButtonStyle()).keyboardShortcut(.upArrow, modifiers: [.command, .shift])
                Text("⌘↑/⌘↓ = 3 dB · ⇧⌘↑/⇧⌘↓ = 1 dB").font(.system(size: 11)).foregroundStyle(theme.textFaint)
                if atTop && !isHolding && model.quickPhase != .ramping {
                    Button { model.quickDistortion() } label: { Label("I hear distortion", systemImage: "waveform.badge.exclamationmark") }
                        .buttonStyle(AccentButtonStyle(color: theme.bad))
                }
                Spacer()
                Button { model.quickGood() } label: {
                    Label(atTop ? "Sounds clean" : "Correct: my meter reads \(Int(model.quickTarget))", systemImage: "checkmark.circle.fill").font(.system(size: 15, weight: .bold))
                }
                .buttonStyle(AccentButtonStyle(color: theme.good, large: true))
                .disabled(model.quickPhase == .ramping || isHolding)
                .keyboardShortcut(.return, modifiers: [])
            }
            HStack {
                Text(String(format: "Playing %.1f dBFS (limit %.0f)", model.pinkLevelDBFS, model.pinkMaxDBFS))
                    .font(.system(size: 11, design: .monospaced)).foregroundStyle(theme.textFaint)
                if model.demoMode {
                    Text("Demo amp knob").font(.system(size: 11)).foregroundStyle(theme.accent2)
                    Slider(value: $model.demoAmpGainDB, in: -30...10).frame(width: 160)
                }
                Spacer()
                Button("Skip this speaker") { model.quickSkip() }.buttonStyle(SubtleButtonStyle())
                Button("Stop") { model.stopQuickLevel() }.buttonStyle(SubtleButtonStyle())
            }
        }
        .padding(24).panel(padding: 0)
    }

    func message(_ mic: Double?) -> String {
        switch model.quickPhase {
        case .ramping:
            return model.quickTarget >= SafetyLimits.hardCeilingSPL
                ? "Creeping up to 80 dB, the loudest it will go…"
                : String(format: "Bringing it up to %.0f dB… (the mic is listening)", model.quickTarget)
        case .holding(let s): return "Holding at 80 dB for \(s) s. Listen for distortion (crackle, buzz, harshness)."
        case .needsAmp(let db):
            return db > 0
                ? String(format: "Out of room: this speaker's amp needs about %.0f dB more. Run the Amp check (Stop, then Check all amps) to set every amp at once.", db.rounded(.up))
                : String(format: "Too loud: turn the amp down about %.0f dB.", (-db).rounded(.up))
        case .fine:
            return model.quickTarget >= SafetyLimits.hardCeilingSPL
                ? (model.quickHeardDistortion
                   ? "Click Down until it sounds clean, then press Sounds clean. That becomes this speaker's limit."
                   : "Distortion check: does it sound clean at 80 dB? Press Sounds clean, or I hear distortion.")
                : "Check your real SPL meter: if it reads \(Int(model.quickTarget)), press Correct. If not, click Up or Down until it does."
        default: return ""
        }
    }

    var atTop: Bool { model.quickTarget >= SafetyLimits.hardCeilingSPL }
    var isHolding: Bool { if case .holding = model.quickPhase { return true }; return false }

    var messageColor: Color {
        if case .needsAmp = model.quickPhase { return theme.warn }
        return model.quickPhase == .fine ? theme.good : theme.text
    }

    var doneList: some View {
        let w = model.session.splWalk
        let done = model.quickSpeakers.compactMap { sp -> (String, Double)? in
            guard let r = w?.readings.first(where: { $0.speaker == sp.name && $0.targetSPL == SafetyLimits.baseSPL && $0.typed != nil }) else { return nil }
            return (sp.name, r.outputDBFS)
        }
        return Group {
            if !done.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    CardTitle(text: "Set to 70 dB", icon: "checkmark.circle")
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 8)], spacing: 6) {
                        ForEach(done, id: \.0) { name, lv in
                            HStack {
                                Circle().fill(theme.color(forSpeaker: name)).frame(width: 8, height: 8)
                                Text(name).font(.system(size: 12, weight: .semibold))
                                Spacer()
                                Text(String(format: "%.1f dBFS", lv)).font(.system(size: 11, design: .monospaced)).foregroundStyle(theme.textDim)
                            }
                            .padding(7).background(RoundedRectangle(cornerRadius: 6).fill(theme.panelRaised.opacity(0.5)))
                        }
                    }
                }
                .panel()
            }
        }
    }
}

/// A horizontal level line: 50–85 dB, green band around the target, red above the ceiling, a live marker for the mic.
struct LevelLine: View {
    @Environment(\.theme) var theme
    var value: Double?
    var target: Double
    var band: ClosedRange<Double>
    var ceiling: Double
    let lo = 50.0, hi = 86.0

    var body: some View {
        GeometryReader { g in
            let w = g.size.width
            let lo = self.lo, hi = self.hi
            let x: (Double) -> CGFloat = { v in CGFloat((v.clamped(lo, hi) - lo) / (hi - lo)) * w }
            ZStack(alignment: .topLeading) {
                RoundedRectangle(cornerRadius: 6).fill(Color.black.opacity(0.3)).frame(height: 28).offset(y: 14)
                Rectangle().fill(theme.good.opacity(0.35)).frame(width: x(band.upperBound) - x(band.lowerBound), height: 28).offset(x: x(band.lowerBound), y: 14)
                Rectangle().fill(theme.bad.opacity(0.35)).frame(width: w - x(ceiling), height: 28).offset(x: x(ceiling), y: 14)
                Rectangle().fill(theme.good).frame(width: 2, height: 36).offset(x: x(target) - 1, y: 10)
                ForEach([50.0, 55, 60, 65, 70, 75, 80, 85], id: \.self) { t in
                    Text("\(Int(t))").font(.system(size: 10, design: .monospaced)).foregroundStyle(theme.textFaint)
                        .position(x: x(t), y: 54)
                }
                if let v = value {
                    VStack(spacing: 2) {
                        Text(String(format: "%.1f", v)).font(.system(size: 12, weight: .bold, design: .monospaced))
                        Image(systemName: "arrowtriangle.down.fill").font(.system(size: 12))
                    }
                    .foregroundStyle(band.contains(v) ? theme.good : (v > ceiling ? theme.bad : theme.text))
                    .position(x: x(v), y: 6)
                    Capsule().fill(band.contains(v) ? theme.good : theme.accent).frame(width: 6, height: 28).position(x: x(v), y: 28)
                        .animation(.easeOut(duration: 0.2), value: v)
                }
            }
        }
    }
}
