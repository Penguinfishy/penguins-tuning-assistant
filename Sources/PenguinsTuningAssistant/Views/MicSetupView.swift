import SwiftUI
import UniformTypeIdentifiers
import TuningCore

struct MicSetupView: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.theme) var theme
    @State private var meterReading = ""
    @State private var meterWeighting: SPLWeighting = .c
    @State private var calibratingNoise = false

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            SectionTitle(title: "Mic Setup", subtitle: "In this order: 1) assign each mic with 3 taps, 2) set the preamp levels until the meters go green, 3) calibrate the SPL meter. Mic levels must be locked before any speaker level step.")

            // 1. Tap to assign
            VStack(alignment: .leading, spacing: 12) {
                HStack { stepBadge(1); CardTitle(text: "Tap to assign", icon: "hand.tap") }
                Text("Pick a slot, then tap the top of that mic 3 times. The loudest input wins (it has to beat the next one by \(Int(model.tapMarginDB)) dB).")
                    .font(.system(size: 12)).foregroundStyle(theme.textDim)
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 300), spacing: 12)], spacing: 12) {
                    ForEach(model.rig.mics) { mic in MicSlotCard(mic: mic) }
                }
                if let t = model.tapSession {
                    TapStatus(session: t)
                }
                HStack {
                    Button("Add mic slot") {
                        let colors = ["#B18CFF", "#3FD2C7", "#FF8A65", "#9CCC65"]
                        model.rig.mics.append(MicSlot(name: "Mic \(model.rig.mics.count + 1)", colorHex: colors[model.rig.mics.count % colors.count], weight: 1))
                    }.buttonStyle(SubtleButtonStyle())
                    Spacer()
                }
            }
            .panel()

            // 2. Preamp levels
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    stepBadge(2); CardTitle(text: "Set mic preamp levels", icon: "dial.medium")
                    Spacer()
                    if model.preampNoiseOutput == nil {
                        Button("Play pink noise") { model.withSafetyWarning { model.startPreampStep(output: nil) } }
                            .buttonStyle(AccentButtonStyle()).disabled(model.seatMic == nil && !model.demoMode)
                    } else {
                        Button("Stop noise") { model.stopPreampStep() }.buttonStyle(AccentButtonStyle(color: theme.bad))
                    }
                }
                Text("Pink noise plays quietly through \(model.rig.speakerOutputs["L"] != nil ? "the left speaker" : "the first speaker"). Turn each preamp knob until its meter sits green for 2 seconds. The card then locks. The app can't see the knob, only its effect, so later sessions flag any channel that drifted more than 1 dB.")
                    .font(.system(size: 12)).foregroundStyle(theme.textDim).fixedSize(horizontal: false, vertical: true)
                HStack(alignment: .bottom, spacing: 18) {
                    ForEach(model.rig.mics.filter { $0.inputChannel != nil }) { mic in PreampCardView(mic: mic) }
                    if model.rig.mics.allSatisfy({ $0.inputChannel == nil }) {
                        Text("Assign at least one mic first.").foregroundStyle(theme.textFaint)
                    }
                    Spacer()
                    VStack(alignment: .leading, spacing: 4) {
                        Legend(color: theme.good, text: String(format: "Green: %.0f to %.0f dBFS RMS, peaks under %.0f", model.meterZones.greenLowRMS, model.meterZones.greenHighRMS, model.meterZones.greenMaxPeak))
                        Legend(color: theme.warn, text: "Yellow: near the edge")
                        Legend(color: theme.bad, text: String(format: "Red: peaks over %.0f dBFS or clipping", model.meterZones.redPeak))
                        Legend(color: theme.accent, text: String(format: "Too low: under %.0f dBFS", model.meterZones.tooLowRMS))
                    }.font(.system(size: 11))
                }
            }
            .panel()

            // 3. SPL calibration
            HStack(alignment: .top, spacing: 16) {
                VStack(alignment: .leading, spacing: 12) {
                    HStack { stepBadge(3); CardTitle(text: "Calibrate the SPL meter", icon: "gauge.with.needle") }
                    Text("With pink noise playing at the seat, type what your meter says. The app then reads SPL from your mics, and the meter at the top should match your real meter.")
                        .font(.system(size: 12)).foregroundStyle(theme.textDim).fixedSize(horizontal: false, vertical: true)
                    HStack {
                        Picker("Meter", selection: $model.splMeterKind) { ForEach(AppModel.MeterKind.allCases) { Text($0.rawValue).tag($0) } }.frame(width: 240)
                        TextField("Which app or model", text: $model.splMeterDescription).textFieldStyle(.roundedBorder)
                    }
                    if model.splMeterKind == .phoneApp {
                        Text("A phone app is the minimum (for example Frequency Analyzer on iPhone). Accuracy varies by phone and app, and phone mics are weak in the bass. Check which weightings your app offers.")
                            .font(.system(size: 11)).foregroundStyle(theme.warn).fixedSize(horizontal: false, vertical: true)
                    }
                    HStack {
                        Button(calibratingNoise ? "Stop noise" : "Play pink noise") {
                            if calibratingNoise { model.stopAllOutput(); calibratingNoise = false }
                            else { model.withSafetyWarning { if let ch = model.rig.speakerOutputs["L"] ?? model.rig.speakerOutputs.values.min() { model.audio.playPink(channel: ch, levelDBFS: -30) }; calibratingNoise = true } }
                        }.buttonStyle(SubtleButtonStyle())
                        TextField("Meter reading", text: $meterReading).textFieldStyle(.roundedBorder).frame(width: 120)
                            .onSubmit { submitCal() }
                        Picker("", selection: $meterWeighting) { ForEach([SPLWeighting.c, .a]) { Text($0.label).tag($0) } }.labelsHidden().frame(width: 80)
                        Button("Calibrate") { submitCal() }.buttonStyle(AccentButtonStyle()).disabled(Double(meterReading) == nil)
                    }
                    Text("dB(C) is recommended, dB(A) is fine: C is the app's internal reference and A readings are converted with the A→C curve for pink noise (an estimate).")
                        .font(.system(size: 11)).foregroundStyle(theme.textFaint).fixedSize(horizontal: false, vertical: true)
                    HStack {
                        StatusDot(ok: model.splOffsetDB != nil)
                        Text(model.splOffsetDB.map { String(format: "Calibrated, offset %.1f dB", $0) } ?? "Not calibrated").font(.system(size: 12, weight: .semibold))
                    }
                }
                .frame(maxWidth: .infinity).panel()

                VStack(alignment: .leading, spacing: 12) {
                    CardTitle(text: "Mic correction curve", icon: "waveform.path")
                    Picker("", selection: Binding(get: { model.micKind }, set: { k in if k == .sm58 { model.useSM58Curve() } else { model.micKind = .measurement; if model.micCalibration.isApproximate { model.micCalibration = .flat } } })) {
                        ForEach(AppModel.MicKind.allCases) { Text($0.rawValue).tag($0) }
                    }.pickerStyle(.segmented).labelsHidden()
                    Text(model.micCalibration.name).font(.system(size: 13, weight: .semibold))
                    if let s = model.micCalibration.sensitivityMVPerPa { Text(String(format: "Sensitivity %.2f mV/Pa", s)).font(.system(size: 12)).foregroundStyle(theme.textDim) }
                    if !model.micCalibration.points.isEmpty {
                        let grid = FrequencyResponse.logGrid(pointsPerOctave: 12)
                        FRGraph(curves: [GraphCurve(id: "cal", response: FrequencyResponse(frequencies: grid, magnitudeDB: grid.map { model.micCalibration.deviationDB(at: $0) }),
                                                    color: theme.accent2, label: "Mic deviation")], dBRange: -15...10, smoothing: 0, showLegend: false)
                            .frame(height: 130)
                    }
                    Button("Load calibration file…") {
                        if let u = model.openFile(types: [.plainText, .text, UTType(filenameExtension: "cal") ?? .data, UTType(filenameExtension: "frd") ?? .data], message: "A mic calibration file (frequency and dB columns, like the ECM8000 files).") {
                            model.loadMicCalibration(from: u)
                        }
                    }.buttonStyle(SubtleButtonStyle())
                    if model.micKind == .sm58 { UnverifiedTag(note: "the built-in SM58 curve is a rough reading of Shure's published response, not measured.") }
                }
                .frame(width: 380).panel()
            }
        }
    }

    func submitCal() {
        guard let v = Double(meterReading) else { return }
        model.calibrateSPL(typed: v, weighting: meterWeighting)
        meterReading = ""
    }

    func stepBadge(_ n: Int) -> some View {
        Text("\(n)").font(.system(size: 12, weight: .bold)).frame(width: 22, height: 22).background(Circle().fill(theme.accent.opacity(0.25)))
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
    var mic: MicSlot
    var body: some View {
        let active = model.tapSession?.slotID == mic.id
        HStack(spacing: 12) {
            ZStack {
                Circle().fill(Color(hexString: mic.colorHex).opacity(0.2)).frame(width: 42, height: 42)
                Image(systemName: "mic.fill").foregroundStyle(Color(hexString: mic.colorHex))
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(mic.name).font(.system(size: 14, weight: .semibold))
                Text(mic.inputChannel.map { "Input \($0 + 1)" } ?? "Not assigned").font(.system(size: 12)).foregroundStyle(mic.inputChannel == nil ? theme.warn : theme.textDim)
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
        let locked = card?.locked == true || mic.lockedLevelDBFS != nil
        let lvl = model.demoMode && model.preampNoiseOutput != nil ? LevelReading(rmsDBFS: -21, peakDBFS: -11) : model.level(input: mic.inputChannel)
        VStack(spacing: 8) {
            TallMeter(level: lvl, zones: model.meterZones).frame(width: 34, height: 150)
            Text(mic.name).font(.system(size: 12, weight: .semibold))
            if locked {
                Label(String(format: "%.1f", mic.lockedLevelDBFS ?? card?.lockedRMS ?? 0), systemImage: "lock.fill").font(.system(size: 11)).foregroundStyle(theme.good)
                Button("Unlock") { model.unlockPreamp(mic) }.buttonStyle(.plain).font(.system(size: 10)).foregroundStyle(theme.textDim)
            } else if let since = card?.greenSince {
                Text(String(format: "hold %.0f s", max(0, model.meterZones.holdSeconds - Date().timeIntervalSince(since)))).font(.system(size: 11)).foregroundStyle(theme.good)
            } else {
                Text(zoneText(model.meterZones.zone(for: lvl))).font(.system(size: 11)).foregroundStyle(theme.textDim)
            }
        }
        .frame(width: 90)
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 10).fill(locked ? theme.good.opacity(0.08) : theme.panelRaised.opacity(0.5)))
    }
    func zoneText(_ z: MeterZones.Zone) -> String {
        switch z { case .silent: return "no signal"; case .tooLow: return "turn up"; case .low: return "a bit more"; case .green: return "right level"; case .hot: return "a bit less"; case .red: return "too hot!" }
    }
}
