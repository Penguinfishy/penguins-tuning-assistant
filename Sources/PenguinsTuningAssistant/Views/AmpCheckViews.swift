import SwiftUI
import TuningCore

/// Amp check, two pages: 1 physical amps, 2 software boost (compensation).
struct AmpCheckCard: View {
    @State private var page = 0
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Picker("", selection: $page) {
                Text("1 · Physical amps").tag(0)
                Text("2 · Software boost").tag(1)
            }.pickerStyle(.segmented).labelsHidden().frame(width: 340)
            if page == 0 { PhysicalAmpCard() } else { CompensationCard() }
        }
    }
}

/// Page 1: one pass over every speaker, one list of amp knob changes.
struct PhysicalAmpCard: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.theme) var theme

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                CardTitle(text: "Amp check (do this first)", icon: "slider.horizontal.3")
                Spacer()
                switch model.ampPhase {
                case .surveying(let name):
                    ProgressView().controlSize(.small)
                    Text("Checking \(name)…").font(.system(size: 12)).foregroundStyle(theme.textDim)
                    Button("Stop") { model.stopAmpCheck() }.buttonStyle(SubtleButtonStyle())
                default:
                    GatedButton(title: model.ampSurvey.isEmpty ? "Check all amps" : "Check again",
                                blockedReason: (model.demoMode || model.splOffsetDB != nil) ? nil : "calibrate the mics first",
                                style: AccentButtonStyle()) { model.withSafetyWarning { model.startAmpSurvey() } }
                        .disabled(!model.canMeasure)
                }
            }
            Text("Plays each speaker quietly in turn (never above 70 dB) and works out how much to turn each amp so every speaker can reach 70 dB with room to spare. One list, then one full-screen adjustment per amp.")
                .font(.system(size: 12)).foregroundStyle(theme.textDim).fixedSize(horizontal: false, vertical: true)
            if !model.ampSurvey.isEmpty {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 230), spacing: 8)], spacing: 8) {
                    ForEach(model.ampSurvey) { r in
                        HStack(spacing: 10) {
                            Circle().fill(theme.color(forSpeaker: r.speaker)).frame(width: 9, height: 9)
                            Text(r.speaker).font(.system(size: 14, weight: .bold))
                            Spacer()
                            if r.needsChange {
                                Label(String(format: "%@ %.0f dB", r.changeDB > 0 ? "Up" : "Down", abs(r.changeDB)),
                                      systemImage: r.changeDB > 0 ? "arrow.up.circle.fill" : "arrow.down.circle.fill")
                                    .font(.system(size: 14, weight: .bold)).foregroundStyle(r.changeDB > 0 ? theme.warn : theme.accent)
                            } else {
                                Label("Fine", systemImage: "checkmark.circle.fill").font(.system(size: 14, weight: .bold)).foregroundStyle(theme.good)
                            }
                        }
                        .padding(10)
                        .background(RoundedRectangle(cornerRadius: 8).fill(r.muchQuieter ? theme.warn.opacity(0.15) : theme.panelRaised.opacity(0.6)))
                        .overlay(RoundedRectangle(cornerRadius: 8).stroke(r.muchQuieter ? theme.warn : .clear))
                        .help(r.note)
                    }
                }
                ForEach(model.ampSurvey.filter(\.muchQuieter)) { r in
                    VStack(alignment: .leading, spacing: 6) {
                        Label("\(r.speaker): \(r.note)", systemImage: "exclamationmark.triangle.fill")
                            .font(.system(size: 12)).foregroundStyle(theme.warn).fixedSize(horizontal: false, vertical: true)
                        if r.changeDB > 0 { BoostButton(speaker: r.speaker, neededDB: r.changeDB) }
                    }
                }
                if model.ampPhase == .surveyDone || model.ampPhase == .done {
                    HStack {
                        if model.ampToAdjust.isEmpty {
                            Label("No amp changes needed.", systemImage: "checkmark.seal.fill").foregroundStyle(theme.good)
                        } else if model.ampPhase == .done {
                            Label("Amps set.", systemImage: "checkmark.seal.fill").foregroundStyle(theme.good)
                        } else {
                            Button {
                                model.startAmpAdjust()
                            } label: {
                                Label("Adjust \(model.ampToAdjust.count) amp\(model.ampToAdjust.count == 1 ? "" : "s") (full screen)", systemImage: "arrow.up.left.and.arrow.down.right")
                            }
                            .buttonStyle(AccentButtonStyle(large: true))
                        }
                        Spacer()
                    }
                }
            }
        }
        .panel()
    }
}

/// Full-window screen readable from across the room: which way to turn the amp, by how much, and a tall level bar.
struct AmpAdjustScreen: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.theme) var theme

    var body: some View {
        let cur = model.ampCurrent
        let remaining = model.ampRemainingDB
        let mic = cur.flatMap { model.ampMic($0.speaker) }
        let state: (String, String, Color) = {
            guard let r = remaining else { return ("LISTENING", "ear", theme.textDim) }
            if abs(r) <= 1 { return ("GOOD", "checkmark.circle.fill", theme.good) }
            return r > 0 ? (String(format: "UP %.1f dB", r), "arrow.up.circle.fill", theme.warn)
                         : (String(format: "DOWN %.1f dB", -r), "arrow.down.circle.fill", theme.accent)
        }()
        return ZStack {
            theme.background.ignoresSafeArea()
            HStack(spacing: 40) {
                VStack(alignment: .leading, spacing: 18) {
                    Text("AMP \(model.ampScreenIndex + 1) OF \(model.ampToAdjust.count)").font(.system(size: 20, weight: .bold)).foregroundStyle(theme.textDim)
                    HStack(spacing: 16) {
                        Circle().fill(theme.color(forSpeaker: cur?.speaker ?? "")).frame(width: 34, height: 34)
                        Text(model.speaker(cur?.speaker ?? "")?.displayName ?? cur?.speaker ?? "").font(.system(size: 64, weight: .heavy))
                    }
                    Spacer()
                    Image(systemName: state.1).font(.system(size: 150, weight: .bold)).foregroundStyle(state.2)
                    Text(state.0).font(.system(size: 110, weight: .heavy, design: .rounded)).foregroundStyle(state.2)
                        .minimumScaleFactor(0.4).lineLimit(1)
                    Text(state.0 == "GOOD" ? "Hold it there…" : "Turn this speaker's amp knob")
                        .font(.system(size: 30, weight: .semibold)).foregroundStyle(theme.textDim)
                    Spacer()
                    HStack(spacing: 14) {
                        Button("Next speaker →") { model.ampNext() }.buttonStyle(AccentButtonStyle(large: true))
                        Button("Stop") { model.stopAmpCheck() }.buttonStyle(SubtleButtonStyle())
                        if model.demoMode, let c = cur {
                            Text("Demo amp knob").foregroundStyle(theme.accent2)
                            Slider(value: Binding(get: { model.demoAmpGain(c.speaker) }, set: { model.demoAmpGains[c.speaker] = $0 }), in: -30...15).frame(width: 220)
                        }
                    }
                }
                BigLevelBar(value: mic, band: AppModel.ampBand, ceiling: SafetyLimits.hardCeilingSPL)
                    .frame(width: 170)
            }
            .padding(50)
        }
    }
}

/// Tall vertical bar: 50–85 dB, green band, red above the ceiling, a thick live marker.
struct BigLevelBar: View {
    @Environment(\.theme) var theme
    var value: Double?
    var band: ClosedRange<Double>
    var ceiling: Double
    let lo = 50.0, hi = 86.0

    var body: some View {
        GeometryReader { g in
            let h = g.size.height
            let lo = self.lo, hi = self.hi
            let y: (Double) -> CGFloat = { v in h - CGFloat((v.clamped(lo, hi) - lo) / (hi - lo)) * h }
            ZStack(alignment: .topLeading) {
                RoundedRectangle(cornerRadius: 14).fill(Color.black.opacity(0.35)).frame(width: 90)
                Rectangle().fill(theme.bad.opacity(0.4)).frame(width: 90, height: y(ceiling))
                Rectangle().fill(theme.good.opacity(0.45)).frame(width: 90, height: y(band.lowerBound) - y(band.upperBound)).offset(y: y(band.upperBound))
                ForEach([50.0, 60, 70, 80], id: \.self) { t in
                    Text("\(Int(t))").font(.system(size: 22, weight: .bold, design: .monospaced)).foregroundStyle(theme.textDim)
                        .position(x: 130, y: y(t))
                }
                if let v = value {
                    RoundedRectangle(cornerRadius: 6).fill(band.contains(v) ? theme.good : theme.text)
                        .frame(width: 120, height: 14).offset(x: -15, y: y(v) - 7)
                        .animation(.easeOut(duration: 0.15), value: v)
                }
            }
        }
    }
}


/// Page 2: how much software/DSP output can help each amp above line level without clipping.
struct CompensationCard: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.theme) var theme
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                CardTitle(text: "Software boost check (after the amps are set)", icon: "bolt.badge.automatic")
                Spacer()
                if model.compensationRunning {
                    ProgressView().controlSize(.small)
                    Text(model.compensationStatus).font(.system(size: 12)).foregroundStyle(theme.textDim)
                    Button("Stop") { model.ampTask?.cancel(); model.stopPink(); model.compensationRunning = false }.buttonStyle(SubtleButtonStyle())
                } else {
                    GatedButton(title: model.compensation.isEmpty ? "Run boost check" : "Check again",
                                blockedReason: (model.demoMode || model.splOffsetDB != nil) ? nil : "calibrate the mics first",
                                style: AccentButtonStyle()) { model.withSafetyWarning { model.startCompensationCheck() } }
                        .disabled(!model.canMeasure)
                }
            }
            Text(String(format: "For each speaker: how much more signal (above the normal limit, but never clipping digitally) it needs to reach %.0f dB, and how much of that its amp takes cleanly. Nothing is applied until you choose.", model.compensationTarget))
                .font(.system(size: 12)).foregroundStyle(theme.textDim).fixedSize(horizontal: false, vertical: true)
            if !model.compensation.isEmpty {
                HStack {
                    Text("Speaker").frame(width: 90, alignment: .leading)
                    Text("Needs").frame(width: 70, alignment: .leading)
                    Text("Safe boost").frame(width: 90, alignment: .leading)
                    Text("Reaches").frame(width: 80, alignment: .leading)
                    Text("Amp input").frame(width: 90, alignment: .leading)
                    Spacer()
                }.font(.system(size: 11, weight: .bold)).foregroundStyle(theme.textDim)
                ForEach(model.compensation) { r in
                    HStack {
                        HStack(spacing: 6) { Circle().fill(theme.color(forSpeaker: r.speaker)).frame(width: 8, height: 8); Text(r.speaker).fontWeight(.bold) }
                            .frame(width: 90, alignment: .leading)
                        Text(r.neededDB > 0 ? String(format: "+%.0f dB", r.neededDB) : "–").frame(width: 70, alignment: .leading)
                        Text(r.safeBoostDB > 0 ? String(format: "+%.0f dB", r.safeBoostDB) : "–").frame(width: 90, alignment: .leading)
                            .foregroundStyle(r.safeBoostDB < r.neededDB ? theme.warn : theme.text)
                        Text(r.reachesSPL.map { String(format: "%.1f dB", $0) } ?? "–").frame(width: 80, alignment: .leading)
                            .foregroundStyle((r.reachesSPL ?? 0) >= r.targetSPL - 1 ? theme.good : theme.warn)
                        Text(r.thdPercent.map { String(format: "%.1f %%", $0) } ?? "–").frame(width: 90, alignment: .leading)
                        Text(r.note).font(.system(size: 11)).foregroundStyle(theme.textDim).lineLimit(2)
                        Spacer()
                        if r.safeBoostDB > 0 {
                            if model.boostDB(r.speaker) == r.safeBoostDB {
                                Pill(text: "Applied", color: theme.warn)
                            } else {
                                Button("Apply…") { model.pendingCompensation = [r] }.buttonStyle(SubtleButtonStyle())
                            }
                        }
                    }
                    .font(.system(size: 13, design: .monospaced))
                    .padding(.vertical, 3)
                }
                let applicable = model.compensation.filter { $0.safeBoostDB > 0 }
                if !applicable.isEmpty {
                    Button("Apply all suggested boosts…") { model.pendingCompensation = applicable }.buttonStyle(AccentButtonStyle(color: theme.warn))
                }
            }
        }
        .panel()
        .alert("Apply software boost?", isPresented: Binding(get: { model.pendingCompensation != nil }, set: { if !$0 { model.pendingCompensation = nil } })) {
            Button("Cancel", role: .cancel) { model.pendingCompensation = nil }
            Button("Apply") { if let r = model.pendingCompensation { model.applyCompensation(r) }; model.pendingCompensation = nil }
        } message: {
            Text((model.pendingCompensation ?? []).map { String(format: "%@ +%.0f dB", $0.speaker, $0.safeBoostDB) }.joined(separator: ", ")
                 + ". These speakers get a hotter signal into their amps, above the normal limit (never clipping digitally). Their amps were checked clean at these levels, and 80 dB and each speaker's distortion ceiling still apply. Your call; saved with your rig, undo any time.")
        }
    }
}
