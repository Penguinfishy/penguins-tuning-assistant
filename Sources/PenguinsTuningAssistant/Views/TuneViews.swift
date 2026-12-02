import SwiftUI
import TuningCore

/// Per speaker: delay, phase (fine steps) and a single polarity toggle. Pair and sub-to-sub alignment.
struct AlignmentView: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.theme) var theme
    @State private var draft: [String: SpeakerSettings] = [:]
    @State private var pairA = "L"
    @State private var pairB = "LFE"
    @State private var searchLog: [String] = []
    @State private var rearOptions: [AlignmentEngine.RearSubOption] = []

    var measurementsAvailable: [String: SpeakerMeasurement] { model.rawMeasurements.isEmpty ? (model.session.basis?.measurements ?? [:]) : model.rawMeasurements }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(alignment: .top) {
                SectionTitle(title: "Timing & Phase", subtitle: model.w(
                    "Every speaker gets its own delay, phase and polarity so they all work together instead of against each other. Delay does most of the work, polarity fixes upside-down speakers, and phase does the final blend where a sub meets a speaker.",
                    "Per-device delay, all-pass phase (15° → 5° → 1° progressive search) and polarity. Pairwise and combined tests against neighbors, subs and the speaker across the room."))
                Spacer()
                Button("Save as new tuning") { model.saveEditedSettings(draft, label: "Timing & phase edit") }
                    .buttonStyle(AccentButtonStyle()).disabled(draft == model.currentSettings || draft.isEmpty)
            }

            HStack(alignment: .top, spacing: 16) {
                VStack(alignment: .leading, spacing: 6) {
                    CardTitle(text: "Per speaker", icon: "slider.horizontal.3")
                    HStack {
                        Text("Speaker").frame(width: 90, alignment: .leading)
                        Text("Delay (ms)").frame(width: 190, alignment: .leading)
                        Text(model.w("Phase (15° / 5° / 1° steps)", "All-pass phase")).frame(width: 260, alignment: .leading)
                        Text("Polarity").frame(width: 90, alignment: .leading)
                        Text("Level").frame(width: 120, alignment: .leading)
                    }.font(.system(size: 11, weight: .bold)).foregroundStyle(theme.textDim)
                    ForEach(model.activeSpeakers, id: \.name) { sp in
                        SpeakerTimingRow(speaker: sp, settings: Binding(get: { draft[sp.name] ?? SpeakerSettings() }, set: { draft[sp.name] = $0 }))
                    }
                    Text("Phase is made with a first-order all-pass filter, set as degrees at a reference frequency. Whether your DSP has all-pass or polarity controls is UNVERIFIED; check before relying on it.")
                        .font(.system(size: 11)).foregroundStyle(theme.textFaint).fixedSize(horizontal: false, vertical: true)
                }
                .panel()
            }

            HStack(alignment: .top, spacing: 16) {
                VStack(alignment: .leading, spacing: 10) {
                    CardTitle(text: "Line up two speakers", icon: "arrow.left.and.right.righttriangle.left.righttriangle.right")
                    HStack {
                        Picker("Keep", selection: $pairA) { ForEach(model.activeSpeakers, id: \.name) { Text($0.name).tag($0.name) } }.frame(width: 140)
                        Picker("Adjust", selection: $pairB) { ForEach(model.activeSpeakers, id: \.name) { Text($0.name).tag($0.name) } }.frame(width: 150)
                        Button("Find best phase & timing") { alignPair() }.buttonStyle(AccentButtonStyle()).disabled(measurementsAvailable[pairA] == nil || measurementsAvailable[pairB] == nil || pairA == pairB)
                    }
                    if let a = measurementsAvailable[pairA], let b = measurementsAvailable[pairB] {
                        let grid = FrequencyResponse.logGrid(from: 20, to: 2000, pointsPerOctave: 24)
                        let sa = draft[pairA] ?? SpeakerSettings(), sb = draft[pairB] ?? SpeakerSettings()
                        let sum = grid.map { a.predicted(at: $0, settings: sa) + b.predicted(at: $0, settings: sb) }
                        FRGraph(curves: [
                            GraphCurve(id: "a", response: a.predictedResponse(grid: grid, settings: sa), color: theme.color(forSpeaker: pairA), width: 1.2, label: pairA, opacity: 0.6),
                            GraphCurve(id: "b", response: b.predictedResponse(grid: grid, settings: sb), color: theme.color(forSpeaker: pairB), width: 1.2, label: pairB, opacity: 0.6),
                            GraphCurve(id: "s", response: FrequencyResponse(frequencies: grid, magnitudeDB: sum.map(\.dB)), color: .white, width: 2.2, label: "Together"),
                        ], fMax: 2000, smoothing: 12).frame(height: 230)
                    }
                    ForEach(searchLog, id: \.self) { Text($0).font(.system(size: 11, design: .monospaced)).foregroundStyle(theme.textDim) }
                }
                .frame(maxWidth: .infinity).panel()

                VStack(alignment: .leading, spacing: 10) {
                    CardTitle(text: "Subs together", icon: "speaker.wave.3")
                    let subs = model.rig.layout.subs
                    if subs.count >= 2 {
                        Text("Dedicated front-sub to rear-sub alignment: level, delay, phase and summed response, in extra passes.")
                            .font(.system(size: 12)).foregroundStyle(theme.textDim)
                        Button("Align \(subs[0].name) and \(subs[1].name) (3 passes)") { alignSubs(subs[0].name, subs[1].name) }
                            .buttonStyle(SubtleButtonStyle()).disabled(measurementsAvailable[subs[0].name] == nil || measurementsAvailable[subs[1].name] == nil)
                    } else {
                        Text("Only one sub in this layout.").font(.system(size: 12)).foregroundStyle(theme.textFaint)
                    }
                    if let rs = subs.first(where: { $0.subPurpose == .rearExtender }) {
                        Divider().overlay(theme.stroke)
                        Text("Rear sub options").font(.system(size: 13, weight: .semibold))
                        Text("Tries matching \(rs.name) to each rear speaker and a compromise, scores them, and recommends the best. You confirm.")
                            .font(.system(size: 12)).foregroundStyle(theme.textDim).fixedSize(horizontal: false, vertical: true)
                        Button("Try the options") { tryRearOptions(rs) }.buttonStyle(SubtleButtonStyle()).disabled(measurementsAvailable[rs.name] == nil)
                        ForEach(Array(rearOptions.enumerated()), id: \.offset) { i, o in
                            HStack {
                                if i == 0 { Image(systemName: "star.fill").foregroundStyle(theme.accent2) }
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(o.name).font(.system(size: 12, weight: .semibold))
                                    Text(String(format: "delay %.2f ms · phase %.0f° · %@ · worst dip %.1f dB", o.settings.delayMs, o.settings.phaseDeg, o.settings.polarityInverted ? "inverted" : "normal", o.worstNullDB))
                                        .font(.system(size: 10, design: .monospaced)).foregroundStyle(theme.textDim)
                                }
                                Spacer()
                                Button("Use") { draft[rs.name] = o.settings; model.addLog(.change, "Rear sub option chosen: \(o.name)") }.buttonStyle(SubtleButtonStyle())
                            }
                        }
                    }
                }
                .frame(width: 400).panel()
            }
        }
        .onAppear { if draft.isEmpty { draft = model.currentSettings } }
        .onChange(of: model.selectedTuning) { _, _ in draft = model.currentSettings }
    }

    func alignPair() {
        guard let a = measurementsAvailable[pairA], let b = measurementsAvailable[pairB] else { return }
        let spA = model.speaker(pairA), spB = model.speaker(pairB)
        let xo = draft[pairB]?.lowPass?.frequencyHz ?? draft[pairA]?.highPass?.frequencyHz ?? 100
        let band: ClosedRange<Double> = (spA?.isSub == true || spB?.isSub == true) ? (xo / 2)...(xo * 2) : 150...2000
        let r = AlignmentEngine.alignPair(fixed: a, draft[pairA] ?? SpeakerSettings(), adjust: b, draft[pairB] ?? SpeakerSettings(), overlap: band, delayTrimRangeMs: 2)
        draft[pairB] = r.settings
        searchLog = r.log + [String(format: "Result: summed %.2f dB on average, worst dip %.1f dB. Finest step reached: %.0f°.", r.meanDB, r.worstDB, r.finestStepReached)]
        if r.polarityFlipped { model.banner(.alert, "Hey, \(pairB) had its polarity flipped", "In the app's virtual DSP only. Sending it to your DSP still asks you first.") }
        model.addLog(.change, "Aligned \(pairB) to \(pairA): " + (searchLog.last ?? ""))
    }

    func alignSubs(_ a: String, _ b: String) {
        guard let ma = measurementsAvailable[a], let mb = measurementsAvailable[b] else { return }
        let r = AlignmentEngine.alignSubs(front: ma, draft[a] ?? SpeakerSettings(), rear: mb, draft[b] ?? SpeakerSettings())
        draft[b] = r.settings
        searchLog = r.log
        if r.polarityFlipped { model.banner(.alert, "Hey, \(b) had its polarity flipped", "So the two subs add instead of cancel.") }
        model.addLog(.change, "Sub-to-sub alignment: " + (r.log.first ?? ""))
    }

    func tryRearOptions(_ rs: Speaker) {
        guard let m = measurementsAvailable[rs.name] else { return }
        let rears = rs.supports.compactMap { n in measurementsAvailable[n].map { ($0, draft[n] ?? SpeakerSettings()) } }
        rearOptions = AlignmentEngine.rearSubOptions(rearSub: m, rearSubSettings: draft[rs.name] ?? SpeakerSettings(), rears: rears, overlap: 45...180)
        if let best = rearOptions.first {
            model.pending.append(PendingDecision(title: "Rear sub: \(best.name)?", detail: "Recommended by score. Press Use on the Timing & Phase page to confirm.", kind: .rearSubOption))
        }
    }
}

struct PhaseStepButton: View {
    @Environment(\.theme) var theme
    var label: String
    var action: () -> Void
    var body: some View {
        Button(action: action) {
            Text(label).font(.system(size: 10, weight: .semibold, design: .monospaced)).frame(width: 28, height: 20)
                .background(RoundedRectangle(cornerRadius: 5).fill(theme.panelRaised))
        }
        .buttonStyle(.plain)
    }
}

struct SpeakerTimingRow: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.theme) var theme
    var speaker: Speaker
    @Binding var settings: SpeakerSettings
    var body: some View {
        HStack {
            HStack(spacing: 6) { Circle().fill(theme.color(forSpeaker: speaker.name)).frame(width: 8, height: 8); Text(speaker.name).fontWeight(.semibold) }
                .frame(width: 90, alignment: .leading)
            HStack(spacing: 6) {
                Slider(value: $settings.delayMs, in: 0...20).frame(width: 110)
                TextField("", value: $settings.delayMs, format: .number.precision(.fractionLength(2))).textFieldStyle(.roundedBorder).frame(width: 64)
            }.frame(width: 190, alignment: .leading)
            HStack(spacing: 3) {
                ForEach([-15.0, -5, -1], id: \.self) { d in PhaseStepButton(label: "\(Int(d))") { settings.phaseDeg = max(0, settings.phaseDeg + d) } }
                Text(String(format: "%.0f°", settings.phaseDeg)).font(.system(size: 12, weight: .semibold, design: .monospaced)).frame(width: 40)
                ForEach([1.0, 5, 15], id: \.self) { d in PhaseStepButton(label: "+\(Int(d))") { settings.phaseDeg = min(180, settings.phaseDeg + d) } }
            }.fixedSize().frame(width: 260, alignment: .leading)
            Toggle(isOn: $settings.polarityInverted) { Text(settings.polarityInverted ? "Inverted" : "Normal").font(.system(size: 12)) }
                .toggleStyle(.button).frame(width: 90, alignment: .leading)
            HStack(spacing: 4) {
                TextField("", value: $settings.gainDB, format: .number.precision(.fractionLength(1))).textFieldStyle(.roundedBorder).frame(width: 56)
                Text("dB").font(.system(size: 11)).foregroundStyle(theme.textDim)
            }.frame(width: 120, alignment: .leading)
        }
        .font(.system(size: 13))
        .padding(.vertical, 2)
    }
}

/// PEQ bells: fit from the measurement (flat target, set bell count), step through each bell before anything is sent.
struct EQView: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.theme) var theme
    @State private var speakerName = "L"
    @State private var step = 0
    @State private var fit: FitResult?
    @State private var editing: [PEQBand] = []
    @State private var fitting = false

    var measurement: SpeakerMeasurement? { model.rawMeasurements[speakerName] ?? model.session.basis?.measurements[speakerName] }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(alignment: .top) {
                SectionTitle(title: "EQ Bells", subtitle: model.w("The app fits bell-shaped EQ to make the speaker flat at your seat. Step through every bell and see the curve change before anything is sent anywhere. Deep room dips are left alone (EQ can't fill them).",
                                                                   "Parametric bells fitted to a flat target at the MLP. Values are in Nexia units (Hz, dB, bandwidth in octaves; Q shown). Nulls are excluded from boost."))
                Spacer()
            }
            HStack {
                Picker("Speaker", selection: $speakerName) { ForEach(model.activeSpeakers, id: \.name) { Text($0.displayName).tag($0.name) } }.frame(width: 240)
                Stepper("Bells: \(model.speaker(speakerName).map { model.bellCount(for: $0) } ?? 10)",
                        value: Binding(get: { model.speaker(speakerName).map { model.bellCount(for: $0) } ?? 10 }, set: { model.bellCounts[speakerName] = $0 }), in: 1...32)
                Picker("Up to", selection: $model.eqFitToHz) { ForEach([8000.0, 12000, 16000, 20000], id: \.self) { Text(formatHz($0)).tag($0) } }.frame(width: 120)
                Stepper(String(format: "Max boost %.0f dB", model.eqMaxBoostDB), value: $model.eqMaxBoostDB, in: 0...12).frame(width: 160)
                Picker("Narrowest", selection: $model.eqMinWidthOct) { ForEach([0.05, 0.08, 0.12, 0.2], id: \.self) { Text(String(format: "%.2f oct", $0)).tag($0) } }.frame(width: 150)
                    .help("Narrower bells can chase sharp peaks (often hardware resonances). Deep room nulls are still never boosted.")
                Button(fitting ? "Fitting…" : "Fit bells") { runFit() }.buttonStyle(AccentButtonStyle()).disabled(measurement == nil || fitting)
                Spacer()
                Button("Save bells as new tuning") {
                    var s = model.currentSettings
                    s[speakerName, default: SpeakerSettings()].peq = editing
                    model.saveEditedSettings(s, label: "EQ edit \(speakerName)")
                }.buttonStyle(SubtleButtonStyle()).disabled(editing.isEmpty)
            }
            if let m = measurement {
                let shown = Array(editing.prefix(step))
                let (before, after, eqCurve) = curves(m, shown: shown)
                let ref = before.averageLevel(from: 300, to: 3000)
                VStack(alignment: .leading, spacing: 10) {
                    FRGraph(curves: [
                        GraphCurve(id: "before", response: before.offset(by: -ref), color: theme.textDim, dashed: true, width: 1.3, label: "Before EQ"),
                        GraphCurve(id: "eq", response: eqCurve, color: theme.accent2, width: 1.5, label: "EQ curve", opacity: 0.8),
                        GraphCurve(id: "after", response: after.offset(by: -ref), color: theme.color(forSpeaker: speakerName), width: 2.2, label: "After \(step) bell\(step == 1 ? "" : "s")"),
                    ], dBRange: -24...14, shadedRanges: fit?.nulls ?? [], markers: shown.last.map { [($0.frequencyHz, "Bell \(step)")] } ?? [])
                    .frame(height: 360)
                    HStack {
                        Button { step = max(0, step - 1) } label: { Image(systemName: "chevron.left") }.buttonStyle(SubtleButtonStyle())
                        Slider(value: Binding(get: { Double(step) }, set: { step = Int($0.rounded()) }), in: 0...Double(max(editing.count, 1)), step: 1)
                        Button { step = min(editing.count, step + 1) } label: { Image(systemName: "chevron.right") }.buttonStyle(SubtleButtonStyle())
                        Text("\(step) / \(editing.count)").font(.system(size: 12, design: .monospaced)).frame(width: 60)
                    }
                    if let f = fit, step > 0, step <= f.steps.count {
                        Text("Bell \(step): " + f.steps[step - 1].reason).font(.system(size: 13)).foregroundStyle(theme.textDim)
                    }
                }
                .panel()

                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("#").frame(width: 30, alignment: .leading)
                        Text("Frequency").frame(width: 120, alignment: .leading)
                        Text(model.w("Boost / cut", "Gain")).frame(width: 110, alignment: .leading)
                        Text(model.w("Width (octaves)", "Bandwidth (oct)")).frame(width: 130, alignment: .leading)
                        Text("Q").frame(width: 70, alignment: .leading)
                        Text("On").frame(width: 40)
                        Spacer()
                    }.font(.system(size: 11, weight: .bold)).foregroundStyle(theme.textDim)
                    ForEach(Array(editing.enumerated()), id: \.element.id) { i, _ in
                        HStack {
                            Text("\(i + 1)").frame(width: 30, alignment: .leading).foregroundStyle(i < step ? theme.text : theme.textFaint)
                            TextField("", value: $editing[i].frequencyHz, format: .number.precision(.fractionLength(0))).textFieldStyle(.roundedBorder).frame(width: 90)
                            Spacer().frame(width: 30)
                            TextField("", value: $editing[i].gainDB, format: .number.precision(.fractionLength(1))).textFieldStyle(.roundedBorder).frame(width: 80)
                            Spacer().frame(width: 30)
                            TextField("", value: $editing[i].bandwidthOct, format: .number.precision(.fractionLength(3))).textFieldStyle(.roundedBorder).frame(width: 90)
                            Spacer().frame(width: 40)
                            Text(String(format: "%.3f", editing[i].q)).font(.system(size: 12, design: .monospaced)).frame(width: 70, alignment: .leading)
                            Toggle("", isOn: $editing[i].enabled).labelsHidden().frame(width: 40)
                            Spacer()
                        }
                        .font(.system(size: 13))
                    }
                    Text("Nexia ranges used: 20–20000 Hz, −30…+15 dB, bandwidth 0.010–4.000. Bandwidth units are UNVERIFIED (assumed octaves). Use Compare on the Send to DSP page to check against the real unit.")
                        .font(.system(size: 11)).foregroundStyle(theme.textFaint)
                }
                .panel()
            } else {
                EmptyStateCard(icon: "slider.vertical.3", title: "Measure \(speakerName) first", message: "Bells are fitted from a real measurement, never guessed.",
                               actionTitle: "Go to Basis Room Test") { model.page = .basis }
            }
        }
        .onAppear(perform: loadExisting)
        .onChange(of: speakerName) { _, _ in loadExisting() }
    }

    func curves(_ m: SpeakerMeasurement, shown: [PEQBand]) -> (FrequencyResponse, FrequencyResponse, FrequencyResponse) {
        let s = model.currentSettings[speakerName] ?? SpeakerSettings()
        let grid = FrequencyResponse.logGrid(pointsPerOctave: 24)
        var noPEQ = s; noPEQ.peq = []
        var withPEQ = s; withPEQ.peq = shown
        return (FrequencyResponse(frequencies: grid, magnitudeDB: grid.map { m.predicted(at: $0, settings: noPEQ).dB }),
                FrequencyResponse(frequencies: grid, magnitudeDB: grid.map { m.predicted(at: $0, settings: withPEQ).dB }),
                FrequencyResponse(frequencies: grid, magnitudeDB: grid.map { PEQFitter.eqCurveDB(shown, at: $0) }))
    }

    func loadExisting() {
        editing = model.currentSettings[speakerName]?.peq ?? []
        fit = model.lastFits[speakerName]
        step = editing.count
    }

    func runFit() {
        guard let m = measurement, let sp = model.speaker(speakerName) else { return }
        fitting = true
        let s = model.currentSettings[speakerName] ?? SpeakerSettings()
        var opts = model.eqFitOptions
        opts.bandCount = model.bellCount(for: sp)
        if sp.isSub { opts.fitFromHz = 20; opts.fitToHz = min(s.lowPass?.frequencyHz ?? 150, 200) * 1.2 }
        else if let hp = s.highPass { opts.fitFromHz = hp.frequencyHz * 0.9 }
        Task {
            let grid = FrequencyResponse.logGrid(pointsPerOctave: 24)
            var noPEQ = s; noPEQ.peq = []
            let pre = FrequencyResponse(frequencies: grid, magnitudeDB: grid.map { m.predicted(at: $0, settings: noPEQ).dB })
            var target: FrequencyResponse?
            if s.highPass != nil || s.lowPass != nil {
                var xo = SpeakerSettings(); xo.highPass = s.highPass; xo.lowPass = s.lowPass
                let lvl = pre.averageLevel(from: sp.isSub ? 35 : 500, to: sp.isSub ? 70 : 2000)
                target = FrequencyResponse(frequencies: grid, magnitudeDB: grid.map { lvl + xo.response(at: $0, includeDelay: false).dB })
            }
            let o = opts, t = target
            let f = await Task.detached { PEQFitter.fit(measured: pre, target: t, options: o) }.value
            fit = f
            editing = f.steps.map(\.band).count == f.bands.count ? f.bands : f.bands
            step = 0
            fitting = false
            model.lastFits[speakerName] = f
            model.addLog(.info, String(format: "Fitted %d bells for %@: error %.1f → %.1f dB", f.bands.count, speakerName, f.rmsErrorBeforeDB, f.rmsErrorAfterDB))
            // Animate stepping through the bells
            for i in 1...max(f.bands.count, 1) { try? await Task.sleep(nanoseconds: 120_000_000); step = min(i, f.bands.count) }
        }
    }
}

/// 60 → 85 dB in about 10 steps. A smooth slider morphs between the level curves.
struct LevelSweepView: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.theme) var theme
    @State private var speakerName = "L"
    @State private var position = 0.0
    @State private var selected: Set<String> = ["L", "R"]

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(alignment: .top) {
                SectionTitle(title: "Level Sweeps", subtitle: "About 10 sweeps per speaker from 60 up to 85 dB SPL (about 2.8 dB per step), quietest first. Slide to see how each speaker changes with level. Set the preamps for the loudest step so the mics don't clip.")
                Spacer()
                GatedButton(title: "Run level sweeps", blockedReason: (model.demoMode || model.splWalkDone) ? nil : "do the SPL walk first (it keeps sweeps under 80 dB)",
                            style: AccentButtonStyle(large: true)) {
                    model.withSafetyWarning { model.runLevelSweeps(speakers: model.activeSpeakers.filter { selected.contains($0.name) }, force: true) }
                }
                .disabled(selected.isEmpty || !model.canMeasure)
            }
            HStack {
                Text("Speakers:").foregroundStyle(theme.textDim)
                ForEach(model.activeSpeakers, id: \.name) { sp in
                    Toggle(sp.name, isOn: Binding(get: { selected.contains(sp.name) }, set: { if $0 { selected.insert(sp.name) } else { selected.remove(sp.name) } }))
                        .toggleStyle(.button).controlSize(.small)
                }
            }
            UnverifiedTag(note: "whether these sweeps should run unattended. Your ear check for distortion still needs you, so stay in the room for now.")
            if let set = model.session.levelSweeps[speakerName] ?? model.session.levelSweeps.values.first, !set.steps.isEmpty {
                let steps = set.steps
                let i0 = min(Int(position), steps.count - 1), i1 = min(i0 + 1, steps.count - 1)
                let t = position - Double(i0)
                let grid = steps[0].response.frequencies
                let morph = FrequencyResponse(frequencies: grid, magnitudeDB: grid.indices.map { k in
                    steps[i0].response.magnitudeDB[k] * (1 - t) + steps[i1].response.magnitude(at: grid[k]) * t })
                let ref = steps[0].response.averageLevel(from: 300, to: 3000) - (steps[0].targetSPL - 60)
                let spl = steps[i0].targetSPL * (1 - t) + steps[i1].targetSPL * t
                VStack(alignment: .leading, spacing: 10) {
                    Picker("Speaker", selection: $speakerName) { ForEach(Array(model.session.levelSweeps.keys).sorted(), id: \.self) { Text($0).tag($0) } }.frame(width: 220)
                    FRGraph(curves: steps.map { s in
                        GraphCurve(id: "\(s.targetSPL)", response: s.response.offset(by: -ref), color: theme.textFaint, width: 1, label: "", opacity: 0.35)
                    } + [GraphCurve(id: "m", response: morph.offset(by: -ref), color: theme.color(forSpeaker: set.speaker), width: 2.6, label: String(format: "%.1f dB SPL", spl))],
                            showLegend: false)
                        .frame(height: 380)
                    HStack {
                        Text("60 dB").font(.system(size: 11))
                        Slider(value: $position, in: 0...Double(steps.count - 1))
                        Text("\(Int(steps.last!.targetSPL)) dB").font(.system(size: 11))
                        Text(String(format: "%.1f dB", spl)).font(.system(size: 18, weight: .bold, design: .rounded)).frame(width: 90)
                    }
                    HStack(spacing: 16) {
                        ForEach(Array(steps.enumerated()), id: \.offset) { _, s in
                            VStack(spacing: 1) {
                                Text(String(format: "%.0f", s.targetSPL)).font(.system(size: 10, weight: .semibold))
                                Text(String(format: "SNR %.0f", s.snrDB)).font(.system(size: 9)).foregroundStyle(s.snrDB < 30 ? theme.warn : theme.textFaint)
                                if let thd = s.thdPercent { Text(String(format: "%.1f%%", thd)).font(.system(size: 9)).foregroundStyle(thd > 3 ? theme.warn : theme.textFaint) }
                            }
                        }
                    }
                }
                .panel()
            } else {
                EmptyStateCard(icon: "waveform.path.ecg", title: "No level sweeps yet", message: "Pick speakers above and run them. Each step saves as its own file.")
            }
        }
    }
}
