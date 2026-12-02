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
                         subtitle: "For each speaker: 60 dB and 70 dB (each moves on by itself after 2 seconds on target; click Up/Down if your meter disagrees), then the app finds where the speaker starts to distort and marks that as its hard ceiling. At the end the mains (L, R, Sub) set one matched level so every speaker sounds the same.")
            if !model.demoMode && model.splOffsetDB == nil {
                Label("Calibrate the mics first (Mic Setup, steps 2 and 3). The quick setup uses them to find 70 dB.", systemImage: "mic.badge.xmark")
                    .foregroundStyle(theme.warn).panel(padding: 12)
            }
            if model.quickPhase == .idle || model.quickPhase == .finished { AmpCheckCard() }
            switch model.quickPhase {
            case .idle:
                startCard
            case .finished:
                FinishedLevels()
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
                            .background(Capsule().fill(i < model.quickStage || isSearch ? theme.good.opacity(0.3) : (i == model.quickStage ? theme.accent.opacity(0.35) : theme.panelRaised)))
                    }
                    Text("Distortion").font(.system(size: 13, weight: .bold, design: .rounded))
                        .padding(.horizontal, 9).padding(.vertical, 4)
                        .background(Capsule().fill(isSearch ? theme.accent.opacity(0.35) : theme.panelRaised))
                }
                Text("Speaker \(model.quickIndex + 1) of \(model.quickSpeakers.count)").font(.system(size: 13)).foregroundStyle(theme.textDim)
            }
            Text(message(mic)).font(.system(size: 17, weight: .semibold)).foregroundStyle(messageColor).fixedSize(horizontal: false, vertical: true)
            if case .needsAmp(let db) = model.quickPhase, db > 0, let sp = sp {
                BoostButton(speaker: sp.name, neededDB: db)
            }
            if isSearch {
                DistortionTable(rows: model.distortionRows[sp?.name ?? ""] ?? [])
            } else {
                LevelLine(value: mic, target: model.quickTarget, band: model.quickBand, ceiling: SafetyLimits.hardCeilingSPL)
                    .frame(height: 74)
            }
            HStack(spacing: 12) {
                Button { model.quickNudge(-3) } label: { Label("Down 3 dB", systemImage: "arrowtriangle.down.fill").frame(minWidth: 110) }
                    .buttonStyle(AccentButtonStyle(color: theme.accent)).keyboardShortcut(.downArrow, modifiers: .command)
                Button { model.quickNudge(3) } label: { Label("Up 3 dB", systemImage: "arrowtriangle.up.fill").frame(minWidth: 110) }
                    .buttonStyle(AccentButtonStyle(color: theme.accent)).keyboardShortcut(.upArrow, modifiers: .command)
                Button { model.quickNudge(-1) } label: { Text("−1") }.buttonStyle(SubtleButtonStyle()).keyboardShortcut(.downArrow, modifiers: [.command, .shift])
                Button { model.quickNudge(1) } label: { Text("+1") }.buttonStyle(SubtleButtonStyle()).keyboardShortcut(.upArrow, modifiers: [.command, .shift])
                Text("⌘↑/⌘↓ = 3 dB · ⇧⌘↑/⇧⌘↓ = 1 dB").font(.system(size: 11)).foregroundStyle(theme.textFaint)

                Spacer()
                Button { model.quickGood() } label: {
                    Label(atTop ? "Sounds clean" : "Correct: my meter reads \(Int(model.quickTarget))", systemImage: "checkmark.circle.fill").font(.system(size: 15, weight: .bold))
                }
                .buttonStyle(AccentButtonStyle(color: theme.good, large: true))
                .disabled(model.quickPhase == .ramping || isHolding || isSearch)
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
        case .searching(let spl):
            return String(format: "Finding where this speaker starts to distort: short test sweep at %.0f dB…", spl)
        case .showingCeiling(let spl):
            return String(format: "Loudest clean level: %.0f dB (%@). Playing it for 2 s, then the next speaker.", spl, model.quickCeilingReason)
        case .holding(let s): return "Holding at 80 dB (\(s) s). Listen: press I hear distortion if it crackles, buzzes or sounds harsh."
        case .needsAmp(let db):
            return db > 0
                ? String(format: "Out of room: this speaker's amp needs about %.0f dB more. Run the Amp check (Stop, then Check all amps) to set every amp at once.", db.rounded(.up))
                : String(format: "Too loud: turn the amp down about %.0f dB.", (-db).rounded(.up))
        case .fine:
            if let at = model.quickAutoConfirmAt, model.quickTarget < SafetyLimits.hardCeilingSPL || model.quickHeardDistortion {
                let left = max(0, at.timeIntervalSinceNow)
                return model.quickHeardDistortion
                    ? String(format: "Lowered for distortion. Saving this as the limit in %.0f s (click Down if it still distorts).", left.rounded(.up))
                    : String(format: "At %.0f dB. Moving on in %.0f s (click Up/Down if your meter disagrees).", model.quickTarget, left.rounded(.up))
            }
            return model.quickTarget >= SafetyLimits.hardCeilingSPL
                ? (model.quickHeardDistortion
                   ? "Click Down until it sounds clean, then press Sounds clean. That becomes this speaker's limit."
                   : "Distortion check: does it sound clean at 80 dB? Press Sounds clean, or I hear distortion.")
                : "Check your real SPL meter: if it reads \(Int(model.quickTarget)), press Correct. If not, click Up or Down until it does."
        default: return ""
        }
    }

    var isSearch: Bool {
        switch model.quickPhase { case .searching, .showingCeiling: return true; default: return false }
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


struct DistortionTable: View {
    @Environment(\.theme) var theme
    var rows: [DistortionRow]
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text("Level").frame(width: 70, alignment: .leading)
                Text("Distortion").frame(width: 100, alignment: .leading)
                Text("Compression").frame(width: 110, alignment: .leading)
                Spacer()
            }.font(.system(size: 11, weight: .bold)).foregroundStyle(theme.textDim)
            ForEach(rows) { r in
                HStack {
                    Text(String(format: "%.0f dB", r.spl)).frame(width: 70, alignment: .leading)
                    Text(r.thdPercent.map { String(format: "%.1f %%", $0) } ?? "–").frame(width: 100, alignment: .leading)
                    Text(String(format: "%.1f dB", r.compressionDB)).frame(width: 110, alignment: .leading)
                    Label(r.distorted ? "Distorts" : "Clean", systemImage: r.distorted ? "xmark.octagon.fill" : "checkmark.circle.fill")
                        .foregroundStyle(r.distorted ? theme.bad : theme.good)
                    Spacer()
                }
                .font(.system(size: 13, design: .monospaced))
            }
            if rows.isEmpty { Text("Measuring the clean baseline at 70 dB…").font(.system(size: 12)).foregroundStyle(theme.textDim) }
        }
        .padding(12).background(RoundedRectangle(cornerRadius: 8).fill(theme.panelRaised.opacity(0.5)))
    }
}

struct FinishedLevels: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.theme) var theme
    var body: some View {
        let level = model.session.splWalk?.matchedLevelSPL ?? SafetyLimits.baseSPL
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Image(systemName: "checkmark.seal.fill").font(.system(size: 30)).foregroundStyle(theme.good)
                Text(String(format: "Every speaker matched at %.0f dB", level)).font(.system(size: 24, weight: .bold))
            }
            Text("Set by the mains (L, R, Sub): their lowest clean ceiling, with 3 dB to spare, capped at 70. Sweeps and tests use this level and never go above any speaker's ceiling.")
                .font(.system(size: 13)).foregroundStyle(theme.textDim).fixedSize(horizontal: false, vertical: true)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 190), spacing: 8)], spacing: 8) {
                ForEach(model.quickSpeakers, id: \.name) { sp in
                    let c = model.cleanCeilings[sp.name] ?? model.session.splWalk?.ceilings[sp.name]
                    HStack {
                        Circle().fill(theme.color(forSpeaker: sp.name)).frame(width: 9, height: 9)
                        Text(sp.name).font(.system(size: 13, weight: .bold))
                        if sp.isPrimary { Pill(text: "main", color: theme.accent) }
                        Spacer()
                        Text(c.map { String(format: "clean to %.0f", $0) } ?? "–").font(.system(size: 12, design: .monospaced))
                            .foregroundStyle((c ?? 99) < level ? theme.warn : theme.text)
                        if model.outOfPower.contains(sp.name), let c, c < level {
                            Button("Boost…") { model.requestBoost(sp.name, neededDB: level - c) }.buttonStyle(SubtleButtonStyle())
                                .help("Ran out of amp power, not distortion. Allow a hotter signal into its amp (your call).")
                        }
                        if model.boostDB(sp.name) > 0 { Pill(text: String(format: "+%.0f", model.boostDB(sp.name)), color: theme.warn) }
                    }
                    .padding(9).background(RoundedRectangle(cornerRadius: 7).fill(theme.panelRaised.opacity(0.6)))
                }
            }
            Button("Next: Basis Room Test →") { model.page = .basis }.buttonStyle(AccentButtonStyle())
        }
        .panel()
    }
}


/// "Boost signal into the amp…" (asks first; the user decides).
struct BoostButton: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.theme) var theme
    var speaker: String
    var neededDB: Double
    var body: some View {
        HStack(spacing: 10) {
            Button {
                model.requestBoost(speaker, neededDB: neededDB)
            } label: {
                Label(String(format: "Boost signal into the amp for %@ (about +%.0f dB)…", speaker, neededDB.rounded(.up) + 1), systemImage: "bolt.fill")
            }
            .buttonStyle(AccentButtonStyle(color: theme.warn))
            if model.boostDB(speaker) > 0 {
                Text(String(format: "now +%.0f dB", model.boostDB(speaker))).font(.system(size: 12)).foregroundStyle(theme.warn)
                Button("Undo boost") { model.removeBoost(speaker) }.buttonStyle(SubtleButtonStyle())
            }
            Text("Or turn the amp up (Amp check).").font(.system(size: 12)).foregroundStyle(theme.textDim)
        }
    }
}
