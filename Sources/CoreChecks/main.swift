import Foundation

// Minimal check harness. The Command Line Tools ship without a working XCTest/swift-testing runner,
// so the core checks run as a plain executable:  swift run CoreChecks
nonisolated(unsafe) var failures: [String] = []
nonisolated(unsafe) var currentTest = ""

func expect(_ condition: @autoclosure () -> Bool, _ message: @autoclosure () -> String = "", file: StaticString = #fileID, line: UInt = #line) {
    if !condition() { failures.append("\(currentTest) (line \(line)): \(message())") }
}
func fail(_ message: String, line: UInt = #line) { failures.append("\(currentTest) (line \(line)): \(message)") }
func expectThrows(_ body: () throws -> Void, line: UInt = #line) {
    do { try body(); failures.append("\(currentTest) (line \(line)): expected an error") } catch {}
}

func runAll(_ tests: [(String, () throws -> Void)]) {
    var passed = 0
    for (name, t) in tests {
        currentTest = name
        let before = failures.count
        let start = Date()
        do { try t() } catch { failures.append("\(name): threw \(error)") }
        let ok = failures.count == before
        if ok { passed += 1 }
        print(String(format: "%@ %@ (%.2fs)", ok ? "PASS" : "FAIL", name, Date().timeIntervalSince(start)))
    }
    print("")
    for f in failures { print("  ✗ " + f) }
    print("\(passed)/\(tests.count) checks passed")
    exit(failures.isEmpty ? 0 : 1)
}

import TuningCore

struct WeightingTests {
    // Values from the handout (computed from the Wikipedia formulas). Tolerance 0.15 dB.
    func aAndCMatchHandoutTable() {
        let table: [(Double, Double, Double)] = [
            (31.5, -39.5, -3.0), (63, -26.2, -0.8), (125, -16.2, -0.2), (250, -8.7, 0.0), (500, -3.2, 0.0),
            (1000, 0.0, 0.0), (2000, 1.2, -0.2), (4000, 1.0, -0.8), (8000, -1.1, -3.0), (16000, -6.7, -8.6),
        ]
        for (f, a, c) in table {
            expect(abs(WeightingCurves.aWeightDB(f) - a) < 0.15, "A at \(f)")
            expect(abs(WeightingCurves.cWeightDB(f) - c) < 0.15, "C at \(f)")
        }
    }

    func pinkNoiseAToCOffsetIsPositiveAndPlausible() {
        let d = WeightingCurves.pinkNoiseCminusA()
        expect(d > 0.5 && d < 6, "C-A for full-band pink noise was \(d)")
        let reading = WeightingCurves.toC(reading: 70, weighting: .a)
        expect(reading.isEstimate)
        expect(reading.value > 70)
    }
}

struct FilterTests {
    func pinkNoiseLevelIsWhatWasAskedFor() {
        // The bug that made "quiet" pink noise blast: the level must be the real RMS level.
        for target in [-60.0, -40, -20] {
            let x = SignalGenerator.pinkNoise(count: 480_000, rmsDBFS: target)
            let r = LevelReading.measure(Array(x.dropFirst(48_000)))
            expect(abs(r.rmsDBFS - target) < 0.5, "asked \(target) dBFS, got \(r.rmsDBFS)")
            expect(r.peakDBFS - r.rmsDBFS < PinkNoiseGenerator.crestFactorDB + 3, "crest \(r.peakDBFS - r.rmsDBFS)")
        }
    }

    func bandwidthConversionMatchesHisNexiaTables() {
        // From his Oct 31 instruction files: 0.262 oct ↔ Q 5.499, 1.500 oct ↔ Q 0.920, 0.478 oct ↔ Q 3.004
        expect(abs(BandwidthMath.q(fromOctaves: 0.262) - 5.499) < 0.01)
        expect(abs(BandwidthMath.q(fromOctaves: 1.5) - 0.920) < 0.005)
        expect(abs(BandwidthMath.q(fromOctaves: 0.478) - 3.004) < 0.01)
        expect(abs(BandwidthMath.octaves(fromQ: 5.499) - 0.262) < 0.002)
    }

    func peakingFilterHitsItsGainAtCenter() {
        let b = Biquad.peaking(f0: 1000, gainDB: -6, q: 2, sampleRate: 96_000)
        expect(abs(b.response(at: 1000, sampleRate: 96_000).dB + 6) < 0.01)
        expect(abs(b.response(at: 20, sampleRate: 96_000).dB) < 0.05)
    }

    func linkwitzRileySumsFlat() {
        let x = CrossoverFilter(frequencyHz: 100, slope: .lr24)
        for f in [30.0, 70, 100, 140, 300] {
            var lo = Complex.one, hi = Complex.one
            for b in x.biquads(lowPass: true, sampleRate: 96_000) { lo = lo * b.response(at: f, sampleRate: 96_000) }
            for b in x.biquads(lowPass: false, sampleRate: 96_000) { hi = hi * b.response(at: f, sampleRate: 96_000) }
            expect(abs((lo + hi).dB) < 0.1, "LR4 sum at \(f) Hz was \((lo + hi).dB)")
        }
    }

    func allPassGivesRequestedPhaseAtReference() {
        var s = SpeakerSettings()
        s.phaseDeg = 45; s.phaseReferenceHz = 80
        let h = s.response(at: 80, includePEQ: false, includeDelay: false)
        expect(abs(h.magnitude - 1) < 1e-6)
        expect(abs(h.phase * 180 / .pi + 45) < 0.5)
    }

    func fftRoundTrip() {
        let x = (0..<64).map { sin(Double($0) * 0.3) + 0.2 }
        let back = FFT.inverseReal(FFT.forward(real: x))
        for i in x.indices { expect(abs(back[i] - x[i]) < 1e-9) }
    }

    func processorDelaysBySamples() {
        var s = SpeakerSettings(); s.delayMs = 1
        var p = SpeakerProcessor(settings: s, sampleRate: 1000)
        let out = (0..<5).map { p.process($0 == 0 ? 1 : 0) }
        expect(out == [0, 1, 0, 0, 0])
    }
}

struct MeasurementTests {
    func sweepAnalyzerFindsDelayAndPolarity() {
        let sweep = LogSweep(sampleRate: 48_000, startHz: 20, durationSeconds: 1.0, levelDBFS: -12, tailSeconds: 0.3)
        let rec = VirtualRoom.syntheticRecording(sweep: sweep, delayMs: 7.5, inverted: true)
        let r = SweepAnalyzer.analyze(recording: rec, sweep: sweep)
        expect(abs(r.arrivalMs - 7.5) < 0.1, "arrival \(r.arrivalMs)")
        expect(r.peakIsNegative)
        expect(!r.clipped)
        // Flat system at -6 dB
        expect(abs(r.response.magnitude(at: 1000) + 6) < 1.0, "1 kHz level \(r.response.magnitude(at: 1000))")
    }

    func micCalibrationParsesHisFileFormat() {
        let text = """
        % Microphone calibration data for Behringer ECM8000
        name = Behringer ECM8000 (SN TEST)
        sensitivity = 11.84 mV/Pa
        % Gain relative to sensitivity at 1 kHz:
        82.2387\t0.970328
        86.9073\t1.226
        1000\t0
        10000\t2.5
        """
        let c = MicCalibration.parse(text: text, fallbackName: "x")
        expect(c.name == "Behringer ECM8000 (SN TEST)")
        expect(c.sensitivityMVPerPa == 11.84)
        expect(c.points.count == 4)
        expect(abs(c.correctionDB(at: 10_000) + 2.5) < 1e-9)
    }

    func meterZones() {
        let z = MeterZones()
        // Pink noise at -26 dBFS RMS peaks around -12: that must be green, well clear of red.
        expect(z.zone(for: LevelReading(rmsDBFS: -26, peakDBFS: -12)) == .green)
        expect(z.zone(for: LevelReading(rmsDBFS: -22 + 0.5, peakDBFS: -1.5)) == .red)
        expect(z.zone(for: LevelReading(rmsDBFS: -55, peakDBFS: -42)) == .tooLow)
        expect(z.redPeak - z.greenHighRMS >= PinkNoiseGenerator.crestFactorDB + 4, "green zone too close to clipping for pink noise")
    }
}

struct FittingTests {
    func fitterReducesErrorAndNeverBoostsANull() {
        let grid = FrequencyResponse.logGrid(pointsPerOctave: 48)
        var bands: [PEQBand] = [
            PEQBand(frequencyHz: 266, gainDB: 5, bandwidthOct: 0.4),
            PEQBand(frequencyHz: 525, gainDB: 4, bandwidthOct: 0.3),
            PEQBand(frequencyHz: 90, gainDB: -14, bandwidthOct: 0.12), // deep narrow null
        ]
        bands.append(PEQBand(frequencyHz: 3000, gainDB: -3, bandwidthOct: 1))
        let measured = FrequencyResponse(frequencies: grid, magnitudeDB: grid.map { 80 + PEQFitter.eqCurveDB(bands, at: $0) })
        var o = FitOptions(); o.bandCount = 10
        let fit = PEQFitter.fit(measured: measured, options: o)
        expect(fit.rmsErrorAfterDB < fit.rmsErrorBeforeDB * 0.5, "before \(fit.rmsErrorBeforeDB) after \(fit.rmsErrorAfterDB)")
        expect(!fit.nulls.isEmpty)
        for b in fit.bands where b.frequencyHz > 75 && b.frequencyHz < 110 { expect(b.gainDB <= 1.0, "boosted the null: \(b)") }
        for b in fit.bands { expect(b.gainDB <= o.maxBoostDB + 1e-9) }
    }

    func thirtyTwoBellFitIsFastEnough() {
        let grid = FrequencyResponse.logGrid(pointsPerOctave: 48)
        var rng = SplitMix64(seed: 3)
        let measured = FrequencyResponse(frequencies: grid, magnitudeDB: grid.map { f in 80 + 4 * sin(log2(f) * 3.1) + (rng.nextDouble() - 0.5) })
        var o = FitOptions(); o.bandCount = 32
        let t0 = Date()
        let fit = PEQFitter.fit(measured: measured, options: o)
        expect(Date().timeIntervalSince(t0) < 30)
        expect(fit.bands.count <= 32)
        expect(fit.rmsErrorAfterDB < fit.rmsErrorBeforeDB)
    }

    func progressWatch() {
        expect(ProgressWatch.verdict(scores: [60, 55]) == .goingBackwards(-5))
        if case .stagnating = ProgressWatch.verdict(scores: [60, 60.2, 60.3]) {} else { fail("expected stagnation") }
        if case .improving = ProgressWatch.verdict(scores: [50, 60]) {} else { fail("expected improving") }
    }
}

struct SetupLogicTests {
    func tapAssign() {
        expect(TapAssign.decide(peaks: [0: -10, 1: -30, 2: -40]) == .assigned(channel: 0))
        expect(TapAssign.decide(peaks: [0: -10, 1: -15]) == .tooClose(channels: [0, 1]))
        expect(TapAssign.decide(peaks: [0: -80, 1: -90]) == .nothingHeard)
        // Rise above each channel's own floor: a quiet-gain mic tapped 3 times beats a hot-gain mic that's just louder.
        var quiet = [Double](repeating: -70, count: 100); quiet[10] = -40; quiet[25] = -38; quiet[40] = -41
        let hot = [Double](repeating: -35, count: 100).enumerated().map { $0.offset % 7 == 0 ? -31 : $0.element }
        expect(TapAssign.decide(series: [0: hot, 1: quiet]) == .assigned(channel: 1))
        expect(TapAssign.decide(series: [0: hot, 1: hot]) == .nothingHeard)
    }

    func splWalkNeverPredictsAbove85() {
        var plan = SPLWalkPlan(speakers: ["L"])
        expect(plan.targets.allSatisfy { $0 <= SafetyLimits.hardCeilingSPL }, "targets above the ceiling")
        expect(SafetyLimits.hardCeilingSPL == 80, "80 dB is the hard ceiling")
        expect(plan.targets.first == 60, "the walk starts at 60 dB")
        expect(plan.kind(of: plan.readings[0]) == .manualQuiet)
        expect(plan.kind(of: plan.readings[1]) == .confirm)
        expect(plan.kind(of: plan.readings[2]) == .rampAndConfirm)
        expect(plan.kind(of: plan.readings[3]) == .auto)
        expect(plan.kind(of: plan.readings.last!) == .autoTopCheck)
        // Increments shrink as it gets louder
        let above = plan.targets.filter { $0 >= 70 }
        let steps = zip(above.dropFirst(), above).map { $0 - $1 }
        expect(zip(steps.dropFirst(), steps).allSatisfy { $0 <= $1 }, "steps should get smaller: \(steps)")
        plan.readings[0].outputDBFS = -40
        plan.readings[0].typed = 60
        let next = plan.predictedOutput(for: "L", target: 65)!
        expect(abs(next - -35) < 0.01)
        plan.ceilings["L"] = 75
        expect(!plan.isAllowed(speaker: "L", target: 77.5))
        expect(!plan.isAllowed(speaker: "L", target: 85))
        // Mic compensation from the two ends: mic reads 1 dB high at 60, 3 dB low at 80
        plan.readings[0].micReadingSPL = 61
        plan.readings[7].outputDBFS = -20; plan.readings[7].typed = 80; plan.readings[7].micReadingSPL = 77
        expect(abs(plan.micCompensation(atSPL: 60) - -1) < 0.01)
        expect(abs(plan.micCompensation(atSPL: 70) - 1) < 0.01)
        plan.readings[4].micReadingSPL = 74 // no meter: mic + compensation
        expect(abs((plan.value(of: plan.readings[4]) ?? 0) - 75.8) < 0.05, "\(plan.value(of: plan.readings[4]) ?? -1)")
        // Matched level: mains set it (lowest clean ceiling minus 3 dB), capped at 70, floored at 60.
        expect(SPLWalkPlan.matchedLevel(ceilings: ["L": 80, "R": 76, "LFE": 79, "Ls": 66], primary: ["L", "R", "LFE"]) == 70)
        expect(SPLWalkPlan.matchedLevel(ceilings: ["L": 72, "R": 76, "LFE": 79], primary: ["L", "R", "LFE"]) == 69)
        expect(SPLWalkPlan.matchedLevel(ceilings: ["L": 58], primary: ["L"]) == 60)
    }

    func testPairsIncludeAcrossAndSubs() {
        let pairs = SpeakerLayout.michaelsRig.testPairs()
        expect(pairs.contains { $0.a == "L" && $0.b == "R" && $0.kind == .across })
        expect(pairs.contains { $0.kind == .subToSub })
        expect(pairs.contains { $0.a == "RearSub" && $0.b == "Lrs" })
        // Rear sub never pairs with heights
        expect(!pairs.contains { ($0.a == "RearSub" || $0.b == "RearSub") && ($0.a.hasPrefix("Lt") || $0.b.hasPrefix("Lt")) })
        expect(SpeakerLayout.michaelsRig.label.hasPrefix("7.2.4"))
    }

    func farthestSpeakerIsTheBasis() {
        let r = FrequencyResponse(frequencies: [20, 20_000], magnitudeDB: [0, 0])
        let ms = [SpeakerMeasurement(speaker: "L", response: r, arrivalMs: 5),
                  SpeakerMeasurement(speaker: "Lrs", response: r, arrivalMs: 12),
                  SpeakerMeasurement(speaker: "R", response: r, arrivalMs: 6)]
        let plan = AlignmentEngine.baseTimings(measurements: ms, farthest: "Lrs",
                                               dspFor: ["R": "nexia2"], dspTimings: [DSPTiming(id: "nexia2", name: "Nexia 2", processingDelayMs: 1)])
        expect(plan.basisSpeaker == "Lrs")
        expect(plan.delays["Lrs"] == 0)
        expect(abs(plan.delays["L"]! - 7) < 1e-9)
        expect(abs(plan.delays["R"]! - 5) < 1e-9) // 12 - (6 + 1)
    }

    func dspTimingCapsAt20UnlessAllowed() {
        expect(DSPTiming(id: "a", name: "a", processingDelayMs: 30).effectiveDelayMs == 20)
        expect(DSPTiming(id: "a", name: "a", processingDelayMs: 30, allowAboveDefaultMax: true).effectiveDelayMs == 30)
    }
}

struct FormatTests {
    func dspLayoutRoundTripsAndKeepsUnknownFields() throws {
        let json = """
        {"format":"room-tuner-dsp-layout","version":"0.2-proposal","my_tool":{"note":"keep me"},
         "devices":[{"id":"dsp1","vendor":"biamp","model":"TC","role":"mains","address":"192.168.0.50","adapter":"nexia-text","rack":3}],
         "blocks":[{"id":"peq_L","device":"dsp1","type":"peq","label":"PEQ L","speaker":"L","bands":32,"vendor_object_id":"12",
                    "params":{"freq_hz":{"min":20,"max":20000}},"color":"red"},
                   {"id":"xo","device":"dsp1","type":"crossover","label":"XO","speaker":"LFE","params":{"slope":["12","24"]}},
                   {"id":"weird","device":"dsp1","type":"ducker","label":"Ducker"}],
         "connections":[{"from":"peq_L","to":"xo"}],"canvas":{"peq_L":[10,20]},"settings":{},"output_assignments":{}}
        """
        let l = try DSPLayout.load(Data(json.utf8))
        expect(l.validate().isEmpty)
        expect(l.blocks[0].vendorObjectID == "12")
        expect(l.blocks[1].slopes == ["12", "24"])
        let again = try DSPLayout.load(try l.jsonData())
        expect(again == l)
        let text = String(data: try l.jsonData(), encoding: .utf8)!
        expect(text.contains("keep me"))
        expect(text.contains("\"rack\""))
        expect(text.contains("\"color\""))
        expect(text.contains("ducker"))
    }

    func exampleLayoutValidatesAndExportsSettings() throws {
        var s = SpeakerSettings()
        s.delayMs = 12
        s.peq = [PEQBand(frequencyHz: 90, gainDB: -3, bandwidthOct: 0.5)]
        let out = DSPLayout.example.withSettings(["L": s], assignments: ["L": "Out 1"])
        expect(out.outputAssignments["L"] == "Out 1")
        expect(out.settings["dly_L"] != nil)
        let cmds = NexiaTextAdapter().commands(for: "L", settings: s, layout: out, device: out.devices[0])
        expect(cmds.contains { $0.text.hasPrefix("SET 1 PEQFCBND") })
        // 12 ms in a 10 ms block must be flagged
        expect(cmds.contains { $0.problem?.contains("Resize") ?? false })
    }

    func positionsCSVAndRoomMapper() throws {
        let known = SpeakerLayout.michaelsRig.speakers.map(\.name)
        let csv = try PositionImport.parseCSV(PositionImport.exampleCSV, knownSpeakers: known)
        expect(csv.speakers.count == 13)
        let mapper = """
        {"format":"penguins-room-v1","units":"in","listeningHeight":46,
         "room":{"height":102,"floor":[[-80,-125],[60,-125],[60,45],[-80,45]]},
         "speakers":[{"id":"L","position":[-16,27.7,39]},{"id":"RL","position":[-64,-110.9,54]},{"id":"SUB","position":[-19.7,35.4,7.9]},{"id":"XYZ","position":[0,0,0]}],
         "mics":[{"id":0,"label":"ECM8000 (MLP)","position":[0,0,48]}]}
        """
        let p = try PositionImport.parseJSON(Data(mapper.utf8), knownSpeakers: known)
        expect(p.speakers.map(\.speaker).sorted() == ["L", "LFE", "Lrs"])
        expect(p.unmatched == ["XYZ"])
        expect(p.byDistance().first?.0 == "Lrs")
        expect(p.roomWidthIn == 140)
    }

    func rewTextRoundTrip() {
        let grid = FrequencyResponse.logGrid(pointsPerOctave: 6)
        let r = FrequencyResponse(frequencies: grid, magnitudeDB: grid.map { 70 + log10($0) }, phaseDeg: grid.map { _ in 10 })
        let back = REWText.parse(REWText.export(r, title: "t"))!
        expect(back.frequencies.count == grid.count)
        expect(abs(back.magnitudeDB[5] - r.magnitudeDB[5]) < 0.001)
    }

    func sessionStoreNeverOverwritesTunings() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("pta-test-\(UUID().uuidString)")
        let store = try SessionStore(root: dir, sessionFolderName: "s")
        let t = Tuning(number: 1, label: "first", settings: [:])
        try store.saveTuning(t)
        expectThrows { try store.saveTuning(t) }
        store.append(LogEntry(kind: .info, message: "hello\nworld", stepKey: "a"))
        store.append(LogEntry(kind: .step, message: "two", stepKey: "b"))
        expect(store.readLog().count == 2)
        store.writeRunState(RunState(runID: UUID(), kind: "full", status: .running, startedAt: Date(), lastHeartbeat: Date(),
                                     plannedSteps: ["a", "b", "c"], completedSteps: ["a"]))
        expect(store.interruptedRun()?.remainingSteps == ["b", "c"])
        expect(SessionStore.findInterruptedSessions(root: dir).count == 1)
        try? FileManager.default.removeItem(at: dir)
    }
}

struct PipelineTests {
    /// Fast Tune: mains only, 16 bells per main and 10 on the sub, with crossover, delay and a flatter result.
    func fastTuneMainsOnly() {
        let room = VirtualRoom()
        let layout = room.layout
        var meas: [String: SpeakerMeasurement] = [:]
        for sp in layout.speakers(for: .mainsLRS) { meas[sp.name] = room.measure(sp, mics: MicSlot.defaults) }
        let opts = TuningPipeline.Options(mode: .fullAuto, bellCounts: ["L": 16, "R": 16, "LFE": 10])
        let out = TuningPipeline.run(layout: layout, workingMode: .mainsLRS, measurements: meas, previous: [:], options: opts)
        let out2 = TuningPipeline.run(layout: layout, workingMode: .mainsLRS, measurements: meas, previous: out.settings, options: opts)
        for (name, cap) in [("L", 16), ("R", 16), ("LFE", 10)] {
            let n = out2.settings[name]?.peq.filter(\.enabled).count ?? -1
            expect(n >= 1 && n <= cap, "\(name) has \(n) bands (max \(cap))")
        }
        expect(out2.settings["L"]?.highPass != nil && out2.settings["LFE"]?.lowPass != nil, "crossover missing")
        expect(out2.settings["L"]?.highPass?.frequencyHz == out2.settings["LFE"]?.lowPass?.frequencyHz, "crossover points differ")
        expect(Set(["L", "R", "LFE"]).allSatisfy { (out2.settings[$0]?.delayMs ?? -1) >= 0 })
        let pb = Scorer.passbands(out2.settings, layout: layout)
        let before = Scorer.score(layout: layout, corrected: meas.mapValues(\.response), perMic: [:], passbands: pb)
        let after = Scorer.score(layout: layout, corrected: out2.predicted, perMic: [:], passbands: pb)
        expect(after.flatness > before.flatness, "before \(before.flatness) after \(after.flatness)")
    }

    func virtualRoomTuneFlipsInvertedSubAndImprovesScore() {
        let room = VirtualRoom()
        let layout = room.layout
        let mics = MicSlot.defaults
        var meas: [String: SpeakerMeasurement] = [:]
        for sp in layout.speakers(for: .atmos) { meas[sp.name] = room.measure(sp, mics: mics) }
        var opts = TuningPipeline.Options(mode: .simple, farthest: "Lrs")
        opts.bellCounts = ["L": 8, "R": 8]
        let out = TuningPipeline.run(layout: layout, workingMode: .atmos, measurements: meas, previous: [:], options: opts)
        expect(out.settings["RearSub"]?.polarityInverted == true)
        expect(out.alerts.contains { $0.contains("polarity flipped") })
        // The simulated room has a deep 90 Hz null: no speaker may get a boost there.
        for (name, st) in out.settings {
            for b in st.peq where b.gainDB > 1.5 && b.frequencyHz > 80 && b.frequencyHz < 100 { fail("\(name) boosts the 90 Hz null: \(b.gainDB) dB at \(Int(b.frequencyHz)) Hz") }
        }
        // A second pass from the same room must not announce the same flip again.
        let out2 = TuningPipeline.run(layout: layout, workingMode: .atmos, measurements: meas, previous: out.settings, options: opts)
        expect(!out2.alerts.contains { $0.contains("Rear Sub") && $0.contains("flipped") }, "repeat alert: \(out2.alerts)")
        expect(out.settings["Lrs"]?.delayMs == 0)
        expect((out.settings["L"]?.delayMs ?? 0) > 0)
        // Score before vs after
        let beforeScore = Scorer.score(layout: layout, corrected: meas.mapValues(\.response), perMic: meas.mapValues { Array($0.perMic.values) })
        let afterScore = Scorer.score(layout: layout, corrected: out.predicted, perMic: [:], passbands: Scorer.passbands(out.settings, layout: layout))
        let beforeBands = Scorer.score(layout: layout, corrected: meas.mapValues(\.response), perMic: [:], passbands: Scorer.passbands(out.settings, layout: layout))
        expect(afterScore.flatness > beforeBands.flatness, "same-band before \(beforeBands.flatness) after \(afterScore.flatness)")
        expect(afterScore.flatness > beforeScore.flatness, "before \(beforeScore.flatness) after \(afterScore.flatness)")
        // Full Auto, several passes: sub polarity must settle, not flip-flop.
        var prev: [String: SpeakerSettings] = [:]
        var history: [[Bool]] = []
        var fa = TuningPipeline.Options(mode: .fullAuto, farthest: "Lrs"); fa.bellCounts = ["L": 6, "R": 6]
        for _ in 0..<3 {
            let o = TuningPipeline.run(layout: layout, workingMode: .atmos, measurements: meas, previous: prev, options: fa)
            prev = o.settings
            history.append(["LFE", "RearSub"].map { o.settings[$0]?.polarityInverted ?? false })
        }
        expect(history[1] == history[2], "sub polarity flip-flops between passes: \(history)")
        expect(history[0] == history[1], "sub polarity changed after the first pass: \(history)")
        if let l = prev["L"], let hp = l.highPass?.frequencyHz {
            for b in l.peq where b.frequencyHz < hp { fail("L has a bell at \(Int(b.frequencyHz)) Hz, below its \(Int(hp)) Hz high-pass") }
        }
        // The app's real loop: each pass measures THROUGH the previous settings, divides them back out, re-tunes.
        var loopPrev: [String: SpeakerSettings] = [:]
        var loopPol: [[Bool]] = []
        var loopScores: [Double] = []
        for pass in 1...3 {
            var raw: [String: SpeakerMeasurement] = [:]
            for sp in layout.speakers(for: .atmos) {
                let m = room.measure(sp, mics: mics, settings: loopPrev[sp.name], pass: pass)
                raw[sp.name] = m.removingProcessing(loopPrev[sp.name] ?? SpeakerSettings())
            }
            let o = TuningPipeline.run(layout: layout, workingMode: .atmos, measurements: raw, previous: loopPrev, options: fa)
            loopPrev = o.settings
            loopPol.append(["LFE", "RearSub"].map { o.settings[$0]?.polarityInverted ?? false })
            loopScores.append(Scorer.score(layout: layout, corrected: o.predicted, perMic: o.predictedPerMic, passbands: Scorer.passbands(o.settings, layout: layout)).overall)
        }
        expect(Set(loopPol.map { $0.description }).count == 1, "polarity changes across measured passes: \(loopPol)")
        expect(loopScores.last! > loopScores.first! - 5, "score collapses across passes: \(loopScores)")
        print("    measured-loop scores: \(loopScores.map { String(format: "%.1f", $0) })")
        expect(loopPol.allSatisfy { $0[1] }, "the inverted RearSub must stay flipped in every pass: \(loopPol)")
        let est = TimeEstimator.fullRun(layout: layout, mode: .atmos, settings: RunPlanSettings())
        expect(est > 60)
    }
}

// MARK: - Runner

if let i = CommandLine.arguments.firstIndex(of: "--write-examples"), i + 1 < CommandLine.arguments.count {
    let dir = URL(fileURLWithPath: CommandLine.arguments[i + 1])
    try! DSPLayout.example.jsonData().write(to: dir.appendingPathComponent("example-dsp-layout.json"))
    try! PositionImport.exampleCSV.write(to: dir.appendingPathComponent("example-speaker-positions.csv"), atomically: true, encoding: .utf8)
    try! PositionImport.exampleJSON.write(to: dir.appendingPathComponent("example-speaker-positions.json"), atomically: true, encoding: .utf8)
    print("Wrote examples to \(dir.path)"); exit(0)
}
if CommandLine.arguments.contains("--debug") { debugScore(); exit(0) }
runAll([
    ("WeightingTests.aAndCMatchHandoutTable", { WeightingTests().aAndCMatchHandoutTable() }),
    ("WeightingTests.pinkNoiseAToCOffsetIsPositiveAndPlausible", { WeightingTests().pinkNoiseAToCOffsetIsPositiveAndPlausible() }),
    ("FilterTests.pinkNoiseLevelIsWhatWasAskedFor", { FilterTests().pinkNoiseLevelIsWhatWasAskedFor() }),
    ("FilterTests.bandwidthConversionMatchesHisNexiaTables", { FilterTests().bandwidthConversionMatchesHisNexiaTables() }),
    ("FilterTests.peakingFilterHitsItsGainAtCenter", { FilterTests().peakingFilterHitsItsGainAtCenter() }),
    ("FilterTests.linkwitzRileySumsFlat", { FilterTests().linkwitzRileySumsFlat() }),
    ("FilterTests.allPassGivesRequestedPhaseAtReference", { FilterTests().allPassGivesRequestedPhaseAtReference() }),
    ("FilterTests.fftRoundTrip", { FilterTests().fftRoundTrip() }),
    ("FilterTests.processorDelaysBySamples", { FilterTests().processorDelaysBySamples() }),
    ("MeasurementTests.sweepAnalyzerFindsDelayAndPolarity", { MeasurementTests().sweepAnalyzerFindsDelayAndPolarity() }),
    ("MeasurementTests.micCalibrationParsesHisFileFormat", { MeasurementTests().micCalibrationParsesHisFileFormat() }),
    ("MeasurementTests.meterZones", { MeasurementTests().meterZones() }),
    ("FittingTests.fitterReducesErrorAndNeverBoostsANull", { FittingTests().fitterReducesErrorAndNeverBoostsANull() }),
    ("FittingTests.thirtyTwoBellFitIsFastEnough", { FittingTests().thirtyTwoBellFitIsFastEnough() }),
    ("FittingTests.progressWatch", { FittingTests().progressWatch() }),
    ("SetupLogicTests.tapAssign", { SetupLogicTests().tapAssign() }),
    ("SetupLogicTests.splWalkNeverPredictsAbove85", { SetupLogicTests().splWalkNeverPredictsAbove85() }),
    ("SetupLogicTests.testPairsIncludeAcrossAndSubs", { SetupLogicTests().testPairsIncludeAcrossAndSubs() }),
    ("SetupLogicTests.farthestSpeakerIsTheBasis", { SetupLogicTests().farthestSpeakerIsTheBasis() }),
    ("SetupLogicTests.dspTimingCapsAt20UnlessAllowed", { SetupLogicTests().dspTimingCapsAt20UnlessAllowed() }),
    ("FormatTests.dspLayoutRoundTripsAndKeepsUnknownFields", { try FormatTests().dspLayoutRoundTripsAndKeepsUnknownFields() }),
    ("FormatTests.exampleLayoutValidatesAndExportsSettings", { try FormatTests().exampleLayoutValidatesAndExportsSettings() }),
    ("FormatTests.positionsCSVAndRoomMapper", { try FormatTests().positionsCSVAndRoomMapper() }),
    ("FormatTests.rewTextRoundTrip", { FormatTests().rewTextRoundTrip() }),
    ("FormatTests.sessionStoreNeverOverwritesTunings", { try FormatTests().sessionStoreNeverOverwritesTunings() }),
    ("PipelineTests.virtualRoomTuneFlipsInvertedSubAndImprovesScore", { PipelineTests().virtualRoomTuneFlipsInvertedSubAndImprovesScore() }),
    ("PipelineTests.fastTuneMainsOnly", { PipelineTests().fastTuneMainsOnly() })
])
