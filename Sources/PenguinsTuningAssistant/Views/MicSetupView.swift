import SwiftUI
import UniformTypeIdentifiers
import TuningCore

struct MicSetupView: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.theme) var theme
    @State private var meterWeighting: SPLWeighting = .c

    var assignedMics: [MicSlot] { model.rig.mics.filter { $0.inputChannel != nil } }
    var calSpeakerName: String { model.rig.speakerOutputs["L"] != nil ? "Left" : (model.activeSpeakers.first { model.rig.speakerOutputs[$0.name] != nil }?.displayName ?? "first") }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            SectionTitle(title: "Mic Setup", subtitle: "Three steps, in order. Your SPL meter (or phone app) goes right at the listening seat, next to the mics.")

            // 1. Assign
            VStack(alignment: .leading, spacing: 12) {
                StepHeader(n: 1, title: "Tell the app which input each mic is on", done: !assignedMics.isEmpty)
                Text("Press \"Tap to assign\" on a slot, then tap the top of that mic 3 times within 5 seconds. Or pick the input from the menu on the card.")
                    .font(.system(size: 12)).foregroundStyle(theme.textDim)
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 300), spacing: 12)], spacing: 12) {
                    ForEach($model.rig.mics) { $mic in MicSlotCard(mic: $mic) }
                }
                if let t = model.tapSession { TapStatus(session: t) }
                Button("Add mic slot") {
                    let colors = ["#B18CFF", "#3FD2C7", "#FF8A65", "#9CCC65"]
                    model.rig.mics.append(MicSlot(name: "Mic \(model.rig.mics.count + 1)", colorHex: colors[model.rig.mics.count % colors.count], weight: 1))
                }.buttonStyle(SubtleButtonStyle())
            }
            .panel()

            // 2. Pink to 70 on the real meter
            VStack(alignment: .leading, spacing: 12) {
                StepHeader(n: 2, title: "Set the pink noise to 70 dB on your meter", done: model.pinkAt70 != nil)
                Text("Pink noise plays through the \(calSpeakerName) speaker only. This step just sets a known level for calibrating the mics; the SPL walk-through later does every speaker. It starts quiet: turn it up until your meter at the seat reads 70, then press the green button.")
                    .font(.system(size: 12)).foregroundStyle(theme.textDim).fixedSize(horizontal: false, vertical: true)
                HStack {
                    Picker("My meter", selection: $model.splMeterKind) { ForEach(AppModel.MeterKind.allCases) { Text($0.rawValue).tag($0) } }.frame(width: 250)
                    TextField("Which app or model", text: $model.splMeterDescription).textFieldStyle(.roundedBorder).frame(width: 200)
                    Picker("", selection: $meterWeighting) { Text("dB(C)").tag(SPLWeighting.c); Text("dB(A)").tag(SPLWeighting.a) }
                        .pickerStyle(.segmented).labelsHidden().frame(width: 120)
                    Spacer()
                }
                if model.splMeterKind == .phoneApp {
                    Text("Phone apps are the minimum. They vary by phone and are weak in the bass. Use C weighting if your app has it.")
                        .font(.system(size: 11)).foregroundStyle(theme.warn)
                }
                if model.pinkChannel == nil {
                    Button(model.pinkAt70 == nil ? "Play pink noise (starts quiet)" : "Play pink noise again") {
                        model.withSafetyWarning {
                            guard let ch = model.rig.speakerOutputs["L"] ?? model.rig.speakerOutputs.values.min() else {
                                model.banner(.warning, "Assign a speaker output first", "Devices & Routing."); return
                            }
                            model.startPink(channel: ch, startDBFS: model.pinkAt70?.levelDBFS ?? SafetyLimits.firstStepDBFS, targetSPL: SafetyLimits.baseSPL)
                        }
                    }
                    .buttonStyle(AccentButtonStyle()).disabled(assignedMics.isEmpty && !model.demoMode)
                } else {
                    PinkLevelControl(weighting: meterWeighting)
                    HStack {
                        Button {
                            model.confirmPinkAt70(weighting: meterWeighting)
                        } label: {
                            Label("My meter reads 70, Good", systemImage: "checkmark.circle.fill").font(.system(size: 15, weight: .bold))
                        }
                        .buttonStyle(AccentButtonStyle(color: theme.good, large: true))
                        Spacer()
                        Button("Stop noise") { model.stopPreampStep() }.buttonStyle(SubtleButtonStyle())
                    }
                }
                if let p = model.pinkAt70 {
                    Label(String(format: "70 dB(%@) = %.1f dBFS on output %d. Leave the noise playing for step 3.", p.weighting.rawValue, p.levelDBFS, p.channel + 1), systemImage: "checkmark.seal.fill")
                        .font(.system(size: 12, weight: .semibold)).foregroundStyle(theme.good)
                }
            }
            .panel()

            // 3. Match each mic, then lock
            VStack(alignment: .leading, spacing: 12) {
                StepHeader(n: 3, title: "Match each mic to the 70 dB, then lock it", done: model.micsLocked)
                Text(model.pinkAt70 == nil
                     ? "Do step 2 first so the mics can be matched to a known 70 dB. (You can still lock levels without it; they just won't read in dB.)"
                     : "With the pink noise still at 70, turn each mic's preamp knob until its meter is in the green band, then press Lock. Locking sets that mic to read 70 dB. After this, don't touch the preamp knobs.")
                    .font(.system(size: 12)).foregroundStyle(theme.textDim).fixedSize(horizontal: false, vertical: true)
                HStack(alignment: .bottom, spacing: 16) {
                    ForEach(assignedMics) { mic in PreampCardView(mic: mic) }
                    if assignedMics.isEmpty { Text("Assign at least one mic in step 1.").foregroundStyle(theme.textFaint) }
                    Spacer()
                    VStack(alignment: .leading, spacing: 4) {
                        Legend(color: theme.good, text: String(format: "Green: %.0f to %.0f dBFS (peaks stay clear of clipping)", model.meterZones.greenLowRMS, model.meterZones.greenHighRMS))
                        Legend(color: theme.warn, text: "Yellow: a bit hot")
                        Legend(color: theme.bad, text: "Red: clipping, turn the preamp down")
                        Legend(color: theme.accent, text: "Blue: too low, turn the preamp up")
                    }.font(.system(size: 11))
                }
                if !assignedMics.isEmpty && !model.micsLocked {
                    Button("Lock all mics now") { for m in assignedMics where m.lockedLevelDBFS == nil { model.lockMic(m) } }
                        .buttonStyle(SubtleButtonStyle())
                }
                if model.micsLocked {
                    Label(model.splOffsetDB != nil
                          ? "Mics locked and reading SPL. The app now uses them as its level reference (about 80 % trust); the SPL walk-through still checks your real meter at the quiet and loud ends."
                          : "Mic levels locked (not calibrated to dB, since step 2 wasn't done).", systemImage: "lock.fill")
                        .font(.system(size: 12, weight: .semibold)).foregroundStyle(theme.good).fixedSize(horizontal: false, vertical: true)
                    Button("Next: SPL walk-through →") { model.page = .spl }.buttonStyle(AccentButtonStyle())
                }
            }
            .panel()

            // Mic correction curve (optional)
            VStack(alignment: .leading, spacing: 12) {
                CardTitle(text: "Mic correction curve (optional)", icon: "waveform.path")
                HStack(alignment: .top, spacing: 16) {
                    VStack(alignment: .leading, spacing: 8) {
                        Picker("", selection: Binding(get: { model.micKind }, set: { k in if k == .sm58 { model.useSM58Curve() } else { model.micKind = .measurement; if model.micCalibration.isApproximate { model.micCalibration = .flat } } })) {
                            ForEach(AppModel.MicKind.allCases) { Text($0.rawValue).tag($0) }
                        }.pickerStyle(.segmented).labelsHidden().frame(width: 360)
                        Text(model.micCalibration.name).font(.system(size: 13, weight: .semibold))
                        if let s = model.micCalibration.sensitivityMVPerPa { Text(String(format: "Sensitivity %.2f mV/Pa", s)).font(.system(size: 12)).foregroundStyle(theme.textDim) }
                        Button("Load calibration file…") {
                            if let u = model.openFile(types: [.plainText, .text, UTType(filenameExtension: "cal") ?? .data, UTType(filenameExtension: "frd") ?? .data], message: "A mic calibration file (frequency and dB columns, like the ECM8000 files).") {
                                model.loadMicCalibration(from: u)
                            }
                        }.buttonStyle(SubtleButtonStyle())
                        if model.micKind == .sm58 { UnverifiedTag(note: "the built-in SM58 curve is a rough reading of Shure's published response, not measured.") }
                    }
                    if !model.micCalibration.points.isEmpty {
                        let grid = FrequencyResponse.logGrid(pointsPerOctave: 12)
                        FRGraph(curves: [GraphCurve(id: "cal", response: FrequencyResponse(frequencies: grid, magnitudeDB: grid.map { model.micCalibration.deviationDB(at: $0) }),
                                                    color: theme.accent2, label: "Mic deviation")], dBRange: -15...10, smoothing: 0, showLegend: false)
                            .frame(height: 130)
                    }
                }
            }
            .panel()
        }
    }
}

struct StepHeader: View {
    @Environment(\.theme) var theme
    var n: Int
    var title: String
    var done: Bool
    var body: some View {
        HStack(spacing: 10) {
            ZStack {
                Circle().fill(done ? theme.good.opacity(0.25) : theme.accent.opacity(0.25)).frame(width: 26, height: 26)
                if done { Image(systemName: "checkmark").font(.system(size: 12, weight: .bold)).foregroundStyle(theme.good) }
                else { Text("\(n)").font(.system(size: 13, weight: .bold)) }
            }
            Text(title).font(.system(size: 16, weight: .semibold))
            Spacer()
            if done { Pill(text: "Done", color: theme.good) }
        }
    }
}

struct Legend: View {
    var color: Color
    var text: String
    var body: some View { HStack(spacing: 6) { RoundedRectangle(cornerRadius: 2).fill(color).frame(width: 10, height: 10); Text(text) } }
}

struct MicSlotCard: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.theme) var theme
    @Binding var mic: MicSlot
    var body: some View {
        let active = model.tapSession?.slotID == mic.id
        HStack(spacing: 12) {
            ZStack {
                Circle().fill(Color(hexString: mic.colorHex).opacity(0.2)).frame(width: 42, height: 42)
                Image(systemName: "mic.fill").foregroundStyle(Color(hexString: mic.colorHex))
            }
            VStack(alignment: .leading, spacing: 4) {
                Text(mic.name).font(.system(size: 14, weight: .semibold))
                Picker("", selection: Binding(get: { mic.inputChannel ?? -1 }, set: { mic.inputChannel = $0 < 0 ? nil : $0; model.configureSPLProbe(); model.saveRigProfiles() })) {
                    Text("Not assigned").tag(-1)
                    ForEach(0..<max(model.inputDevice?.inputChannels ?? 0, model.demoMode ? 8 : 0), id: \.self) { i in
                        Text(model.inputDevice?.inputLabel(i) ?? "In \(i + 1)").tag(i)
                    }
                }.labelsHidden().frame(width: 150).controlSize(.small)
                LevelMeter(level: model.level(input: mic.inputChannel), width: 100, height: 5)
            }
            Spacer()
            Button(active ? "Listening…" : "Tap to assign") { model.startTapAssign(slot: mic) }.fixedSize()
                .buttonStyle(AccentButtonStyle(color: active ? theme.warn : nil)).disabled(model.tapSession != nil && !active)
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 10).fill(active ? theme.warn.opacity(0.08) : theme.panelRaised.opacity(0.6)))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(active ? theme.warn : theme.stroke))
    }
}

struct TapStatus: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.theme) var theme
    var session: TapSession
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if session.result == nil {
                HStack {
                    ProgressView(value: 5 - session.secondsLeft, total: 5).frame(width: 200)
                    Text("Tap the top of the mic 3 times now…").font(.system(size: 13, weight: .semibold))
                }
            } else if let r = session.result {
                Text(r).font(.system(size: 13, weight: .semibold)).foregroundStyle(theme.warn)
                if r == "No input heard." {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("• Phantom power (48V) is on for the ECM8000")
                        Text("• The cable is plugged in at both ends")
                        Text("• The preamp gain isn't at zero")
                        Text("• Nothing is covering the mic")
                    }.font(.system(size: 12)).foregroundStyle(theme.textDim)
                }
                HStack {
                    if let slot = model.rig.mics.firstIndex(where: { $0.id == session.slotID }) {
                        if session.candidates.count > 1 {
                            Button("Tap that mic 3 more times") { model.startTapAssign(slot: model.rig.mics[slot], restrictTo: session.candidates) }.buttonStyle(SubtleButtonStyle())
                        }
                        ForEach(session.candidates, id: \.self) { ch in
                            Button("Use input \(ch + 1)") { model.assignMic(slotIndex: slot, channel: ch) }.buttonStyle(SubtleButtonStyle())
                        }
                        Button("Try again") { model.startTapAssign(slot: model.rig.mics[slot]) }.buttonStyle(SubtleButtonStyle())
                    }
                    Button("Cancel") { model.tapSession = nil }.buttonStyle(SubtleButtonStyle())
                }
            }
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 8).fill(theme.panelRaised))
    }
}

struct PreampCardView: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.theme) var theme
    var mic: MicSlot
    var body: some View {
        let card = model.preampCards[mic.id]
        let locked = mic.lockedLevelDBFS != nil
        let lvl = model.demoMode && model.pinkChannel != nil ? LevelReading(rmsDBFS: -26, peakDBFS: -12) : model.level(input: mic.inputChannel)
        let zone = model.meterZones.zone(for: lvl)
        VStack(spacing: 8) {
            TallMeter(level: lvl, zones: model.meterZones).frame(width: 34, height: 150)
            Text(mic.name).font(.system(size: 12, weight: .semibold))
            if let spl = model.micSPL(mic) {
                Text(String(format: "%.1f dB", spl)).font(.system(size: 13, weight: .bold, design: .monospaced))
                    .foregroundStyle(model.pinkAt70 != nil && abs(spl - 70) <= 1 ? theme.good : theme.text)
            } else {
                Text(zoneText(zone)).font(.system(size: 11)).foregroundStyle(zone == .green ? theme.good : theme.textDim)
            }
            if locked {
                Label("Locked", systemImage: "lock.fill").font(.system(size: 11, weight: .semibold)).foregroundStyle(theme.good)
                Button("Unlock") { model.unlockPreamp(mic) }.buttonStyle(.plain).font(.system(size: 10)).foregroundStyle(theme.textDim)
            } else {
                Button { model.lockMic(mic) } label: { Label("Lock", systemImage: "lock.open.fill").frame(minWidth: 60) }
                    .buttonStyle(AccentButtonStyle(color: zone == .green ? theme.good : theme.panelRaised))
                    .help(zone == .green ? "Lock this mic's level\(model.pinkAt70 != nil ? " and calibrate it to read 70 dB" : "")" : "Not green yet. You can still lock it.")
                if card?.greenSince != nil { Text("green").font(.system(size: 10)).foregroundStyle(theme.good) }
            }
        }
        .frame(width: 100)
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 10).fill(locked ? theme.good.opacity(0.08) : theme.panelRaised.opacity(0.5)))
    }
    func zoneText(_ z: MeterZones.Zone) -> String {
        switch z { case .silent: return "no signal"; case .tooLow: return "turn up"; case .low: return "a bit more"; case .green: return "right level"; case .hot: return "a bit less"; case .red: return "too hot!" }
    }
}
