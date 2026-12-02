import SwiftUI
import AppKit
import TuningCore
import AudioIO

struct SafetyStop: LocalizedError {
    var reason: String
    var errorDescription: String? { reason }
}

extension AppModel {
    // MARK: One measurement

    /// Measures one speaker (or several at once for pair tests) with the given virtual-DSP settings in the path.
    func measure(_ speakers: [Speaker], settings: [String: SpeakerSettings], pass: Int, tag: String,
                 targetSPL: Double? = nil, levelOverrideDBFS: Double? = nil, sweepSeconds: Double? = nil) async throws -> SpeakerMeasurement {
        let name = speakers.map(\.name).joined(separator: "+")
        // Default level: the matched system level (so every speaker is measured at the same, achievable level).
        let targetSPL = targetSPL ?? (session.splWalk?.matchedLevelSPL ?? SafetyLimits.baseSPL)
        let sweepLen = sweepSeconds ?? runSettings.sweepSeconds
        if demoMode {
            try await Task.sleep(nanoseconds: 120_000_000)
            try await waitWhileNoisePaused()
            if cancelRequested { throw SafetyStop(reason: "Stopped by you.") }
            if speakers.count == 1 {
                var m = virtualRoom.measure(speakers[0], mics: rig.mics.filter { $0.inputChannel != nil }.isEmpty ? MicSlot.defaults : rig.mics.filter { $0.inputChannel != nil },
                                            settings: settings[speakers[0].name], pass: pass)
                if tag.hasPrefix("distortion") {
                    // Simulated limits: mains clean to ~80, surrounds ~77, heights ~75. Distortion and compression grow above.
                    let sp = speakers[0]
                    let knee = sp.isPrimary ? 79.0 : (sp.role == .height ? 74.5 : 76.5)
                    let over = max(0, targetSPL - knee)
                    m.thdPercent = 0.5 * pow(10, (targetSPL - knee) / 4) + (over > 0 ? over * 2 : 0)
                    m.response = m.response.offset(by: (targetSPL - 70) - over * 0.8)
                }
                return m
            }
            // Pair: complex sum of the simulated speakers
            let parts = speakers.map { virtualRoom.measure($0, mics: MicSlot.defaults, settings: settings[$0.name], pass: pass) }
            let grid = parts[0].response.frequencies
            let sum = grid.map { f in parts.reduce(Complex.zero) { $0 + $1.predicted(at: f, settings: SpeakerSettings()) } }
            return SpeakerMeasurement(speaker: name, response: FrequencyResponse(frequencies: grid, magnitudeDB: sum.map(\.dB), phaseDeg: unwrapPhaseDegrees(sum.map(\.phase))),
                                      arrivalMs: parts.map(\.arrivalMs).min() ?? 0)
        }
        guard audio.isRunning else { throw SafetyStop(reason: audioError ?? "Audio is not running.") }
        let micSlots = rig.mics.filter { $0.inputChannel != nil }
        guard !micSlots.isEmpty else { throw SafetyStop(reason: "No mic is assigned. Use Mic Setup first.") }
        var outputs: [Int: [Double]] = [:]
        let sweep = LogSweep(sampleRate: sampleRate, startHz: 10, durationSeconds: sweepLen,
                             levelDBFS: 0, tailSeconds: runSettings.tailSeconds)
        for sp in speakers {
            guard let ch = rig.speakerOutputs[sp.name] else { throw SafetyStop(reason: "\(sp.displayName) has no output assigned.") }
            // Sweep peak = pink RMS for the target + 3 dB (a sine's peak is 3 dB above its RMS), capped by the ceiling.
            // The boost check tests above the normal limit on purpose (never past -0.5 dBFS peak).
            let cap = tag.hasPrefix("distortion-comp") ? SafetyLimits.boostedPeakLimitDBFS : outputCeilingDBFS + boostDB(sp.name)
            let level = min(levelOverrideDBFS ?? (outputFor(speaker: sp.name, spl: targetSPL) + 3), cap)
            var s = LogSweep(sampleRate: sampleRate, startHz: 10, durationSeconds: sweepLen, levelDBFS: level, tailSeconds: runSettings.tailSeconds).samples()
            if let st = settings[sp.name] {
                var proc = SpeakerProcessor(settings: st, sampleRate: sampleRate)
                s = s.map { proc.process($0) }
            }
            outputs[ch] = s
        }
        let inputs = micSlots.compactMap(\.inputChannel) + (rig.sentinelInput.map { [$0] } ?? [])
        var attempt = 0
        while true {
            attempt += 1
            try await waitWhileNoisePaused()
            let compCheck = tag.hasPrefix("distortion-comp")
            if !compCheck { applyBoost(for: speakers.map(\.name)) }   // the boost check opened the limits itself
            defer { if !compCheck { applyBoost(for: []) } }
            let res: (recordings: [[Double]], blockPeaks: [[Float]])
            do {
                res = try await audio.playAndRecord(outputs: outputs, inputs: inputs, tailSeconds: runSettings.tailSeconds,
                                                    cancel: { [weak self] in (self?.cancelRequested ?? true) || (self?.noisePaused ?? false) })
            } catch AudioRigError.cancelled where noisePaused && !cancelRequested {
                addLog(.rerun, "\(name) \(tag): sweep thrown away (noise pause). It reruns after Resume.")
                continue
            }
            // Noise sentinel: throw out and re-run sweeps that overlapped a loud outside event.
            if let sIdx = rig.sentinelInput.flatMap({ inputs.firstIndex(of: $0) }) {
                let lv = res.blockPeaks.map { sIdx < $0.count ? Double($0[sIdx]).linearToDB : -120 }
                if noiseSentinel.isNoiseAffected(blockLevels: lv, baseline: sentinelBaselineDB) {
                    addLog(.rerun, "\(name) \(tag): outside noise during the sweep (sentinel). Discarded, re-running (\(attempt)/\(noiseSentinel.maxRerunsPerSweep)).",
                           stepKey: nil, data: ["speaker": name, "tag": tag])
                    if attempt >= noiseSentinel.maxRerunsPerSweep {
                        pending.append(PendingDecision(title: "Noisy sweeps on \(name)", detail: "Outside noise hit \(attempt) sweeps in a row. The last one was kept and marked noisy.", kind: .oddResult))
                    } else { continue }
                }
            }
            // Analyze each mic (the reference sweep is the unprocessed one)
            let refSweep = LogSweep(sampleRate: sampleRate, startHz: 10, durationSeconds: sweepLen,
                                    levelDBFS: min(levelOverrideDBFS ?? (outputFor(speaker: speakers[0].name, spl: targetSPL) + 3),
                                                  tag.hasPrefix("distortion-comp") ? SafetyLimits.boostedPeakLimitDBFS : outputCeilingDBFS + boostDB(speakers[0].name)),
                                    tailSeconds: runSettings.tailSeconds)
            var perMic: [String: FrequencyResponse] = [:]
            var results: [MeasurementResult] = []
            var weights: [Double] = []
            for (k, slot) in micSlots.enumerated() where k < res.recordings.count {
                let r = SweepAnalyzer.analyze(recording: res.recordings[k], sweep: refSweep, calibration: micCalibration)
                if r.clipped { throw SafetyStop(reason: "\(slot.name) clipped during \(name). Turn that preamp down a little and lock levels again.") }
                if r.snrDB < 10 { throw SafetyStop(reason: "\(slot.name) heard almost nothing from \(name). Check the mic, its cable and phantom power.") }
                if let thd = r.thdPercent, thd > 10 {
                    banner(.warning, "Possible distortion on \(name)", String(format: "About %.0f%% harmonic distortion. The app keeps going; you decide if it's too much.", thd))
                }
                perMic[slot.name] = r.response.offset(by: slot.splOffsetDB ?? splOffsetDB ?? 0)
                results.append(r)
                weights.append(slot.weight)
            }
            guard let seat = results.first else { throw SafetyStop(reason: "No recording came back.") }
            var avg = FrequencyResponse.spatialAverage(Array(perMic.values), weights: weights)
            avg.phaseDeg = seat.response.phaseDeg
            let peakSPL = (seat.peakDBFS + (splOffsetDB ?? 120))
            if splOffsetDB != nil && peakSPL > SafetyLimits.hardCeilingSPL + 12 {
                throw SafetyStop(reason: "Runaway level: the seat mic read far above 85 dB.")
            }
            return SpeakerMeasurement(speaker: name, response: avg, arrivalMs: seat.arrivalMs, peakIsNegative: seat.peakIsNegative,
                                      perMic: perMic, thdPercent: seat.thdPercent, snrDB: seat.snrDB)
        }
    }

    /// Averages repeated sweeps of the same speaker.
    func average(_ ms: [SpeakerMeasurement]) -> SpeakerMeasurement {
        guard var first = ms.first, ms.count > 1 else { return ms[0] }
        let grid = first.response.frequencies
        first.response = FrequencyResponse.spatialAverage(ms.map(\.response), grid: grid)
        first.response.phaseDeg = ms[0].response.phaseDeg
        first.arrivalMs = ms.map(\.arrivalMs).reduce(0, +) / Double(ms.count)
        return first
    }

    /// EQ fit settings from the EQ Bells page (range, boost, narrowest bell).
    var eqFitOptions: FitOptions {
        var o = FitOptions()
        o.fitToHz = eqFitToHz
        o.maxBoostDB = eqMaxBoostDB
        o.minBandwidthOct = eqMinWidthOct
        return o
    }

    // MARK: Airplane / noise pause

    /// Pauses the run right away (the sweep in progress is discarded) or resumes it.
    func toggleNoisePause() {
        if noisePaused {
            let dur = Date().timeIntervalSince(noisePauseStarted ?? Date())
            noisePaused = false
            if dur > 60 { rerunSpeakerAfterPause = true }
            addLog(.rerun, String(format: "Noise pause ended after %.0f s: %@", dur, dur > 60 ? "redoing the whole speaker" : "rerunning the interrupted sweep"))
            banner(.info, "Resumed", dur > 60 ? "That was a long pause, so this speaker's sweeps are redone." : "The interrupted sweep is rerun.")
        } else {
            noisePaused = true
            noisePauseStarted = Date()
            audio.setProgram(.silence, immediate: true)
            addLog(.rerun, "Noise pause (airplane): current sweep discarded")
            banner(.warning, "Paused for noise", "Press Resume when it's quiet. Short pause: the sweep reruns. Over a minute: the whole speaker reruns.")
        }
    }

    func waitWhileNoisePaused() async throws {
        while noisePaused && !cancelRequested { try await Task.sleep(nanoseconds: 200_000_000) }
    }

    // MARK: Safety

    func safetyStop(_ reason: String) {
        cancelRequested = true
        audio.setProgram(.silence, immediate: true)
        runPhase = .stopped(reason)
        testingWithPreviousSettings = false
        audio.allowSleep()
        banner(.alert, "Safety stop", reason)
        addLog(.safety, "Safety stop: \(reason)")
        if var st = store?.readRunState() { st.status = .stoppedForSafety; store?.writeRunState(st) }
    }

    func cancelRun() {
        cancelRequested = true
        runTask?.cancel()
        audio.setProgram(.silence, immediate: true)
        if case .countdown = runPhase { runPhase = .idle; addLog(.info, "Countdown cancelled"); return }
        runPhase = .stopped("Stopped by you.")
        testingWithPreviousSettings = false
        audio.allowSleep()
        addLog(.info, "Run stopped by user")
        if var st = store?.readRunState() { st.status = .cancelled; store?.writeRunState(st) }
    }

    // MARK: Pre-flight

    struct PreflightItem: Identifiable { var id: String; var label: String; var ok: Bool; var detail: String }

    var preflight: [PreflightItem] {
        let assignedOutputs = activeSpeakers.filter { rig.speakerOutputs[$0.name] != nil }.count
        return [
            PreflightItem(id: "audio", label: "Interface running at 48 kHz or more", ok: canMeasure, detail: measurementRateText),
            PreflightItem(id: "outs", label: "Every speaker has an output", ok: demoMode || assignedOutputs == activeSpeakers.count, detail: "\(assignedOutputs)/\(activeSpeakers.count)"),
            PreflightItem(id: "mics", label: "Mics assigned (3 taps)", ok: demoMode || seatMic != nil, detail: "\(rig.mics.filter { $0.inputChannel != nil }.count) mics"),
            PreflightItem(id: "levels", label: "Mic levels locked (green meters)", ok: demoMode || micsLocked, detail: micsLocked ? "Locked" : "Not yet"),
            PreflightItem(id: "spl", label: "SPL walk-through done", ok: demoMode || splWalkDone, detail: splWalkDone ? "Done" : "Not yet"),
            PreflightItem(id: "folder", label: "Save folder picked", ok: saveFolder != nil, detail: saveFolder?.lastPathComponent ?? "None"),
            PreflightItem(id: "check", label: "Check run passed", ok: checkRunPassed, detail: checkRunDetail),
        ]
    }

    var checkRunDetail: String {
        if case .checkRun = runPhase { return "Running…" }
        if checkRunResults.isEmpty { return "Not run" }
        return checkRunPassed ? "Passed" : "Problems found"
    }

    var checkRunPassed: Bool { !checkRunResults.isEmpty && checkRunResults.values.allSatisfy(\.ok) && checkRunResults.count >= activeSpeakers.count }

    var fullRunEstimateSeconds: Double {
        var s = runSettings
        s.mode = tuningMode
        return TimeEstimator.fullRun(layout: rig.layout, mode: rig.mode, settings: s)
    }

    var checkRunEstimateSeconds: Double { TimeEstimator.checkRun(layout: rig.layout, mode: rig.mode, settings: runSettings) }

    // MARK: Check run (attended)

    func startCheckRun() {
        guard ensureStore() != nil else { return }
        cancelRequested = false
        checkRunResults = [:]
        runTask = Task { await checkRun() }
    }

    private func checkRun() async {
        let speakers = activeSpeakers
        addLog(.runStart, "Check run started (\(speakers.count) speakers)")
        if let s = rig.sentinelInput, !demoMode {
            sentinelBaselineDB = level(input: s).rmsDBFS
            if sentinelBaselineDB < -110 {
                checkRunResults["Sentinel"] = CheckResult(ok: false, notes: ["The outdoor noise sentinel input is silent. Is the DJI receiver connected?"])
            }
        }
        for (i, sp) in speakers.enumerated() {
            if cancelRequested { break }
            runPhase = .checkRun(progress: Double(i) / Double(speakers.count), step: "Checking \(sp.displayName)")
            do {
                let m = try await measure([sp], settings: [:], pass: 0, tag: "check")
                var notes: [String] = []
                var ok = true
                if let snr = m.snrDB, snr < 25 { notes.append(String(format: "Quiet: only %.0f dB above the noise", snr)); ok = snr >= 15 }
                if m.peakIsNegative { notes.append("Looks upside down (polarity). The tune will flip it in the app.") }
                let mid = m.response.averageLevel(from: sp.isSub ? 40 : 500, to: sp.isSub ? 80 : 2000) - (splOffsetDB ?? 0)
                if !demoMode && mid < -70 { notes.append("Very low level: is this the right output?"); ok = false }
                if notes.isEmpty { notes.append(String(format: "Heard on all mics, arrives at %.2f ms", m.arrivalMs)) }
                checkRunResults[sp.name] = CheckResult(ok: ok, notes: notes)
                measurements[sp.name] = m
                addLog(.sweep, "Check \(sp.name): \(ok ? "pass" : "FAIL") – \(notes.joined(separator: "; "))", stepKey: "check:\(sp.name)")
            } catch {
                checkRunResults[sp.name] = CheckResult(ok: false, notes: [error.localizedDescription])
                addLog(.error, "Check \(sp.name) failed: \(error.localizedDescription)")
                if error is SafetyStop { safetyStop(error.localizedDescription); return }
            }
        }
        runPhase = .idle
        addLog(.runEnd, "Check run finished: \(checkRunPassed ? "all passed" : "problems found")")
        banner(checkRunPassed ? .success : .warning, checkRunPassed ? "Check run passed" : "Check run found problems",
               checkRunPassed ? "You can start the full run and leave the room." : "Fix the red items, then run the check again.")
    }

    // MARK: Full run (unattended)

    func startFullRun(resume: RunState? = nil) {
        guard let st = ensureStore() else { return }
        cancelRequested = false
        runTask = Task {
            // 15 s countdown with beeps so you can leave the room
            for n in stride(from: Int(runSettings.countdownSeconds), through: 1, by: -1) {
                if cancelRequested { return }
                runPhase = .countdown(n)
                if !demoMode { NSSound(named: n <= 3 ? "Ping" : "Tink")?.play() }
                try? await Task.sleep(nanoseconds: 1_000_000_000)
            }
            if cancelRequested { return }
            await fullRun(store: st, resume: resume)
        }
    }

    private func plannedSteps(passes: Int, speakers: [Speaker], pairs: [SpeakerPair]) -> [String] {
        var steps: [String] = []
        for p in 1...passes {
            for sp in speakers { steps.append("p\(p):measure:\(sp.name)") }
            if tuningMode == .fullAuto { for pr in pairs { steps.append("p\(p):pair:\(pr.id)") } }
            steps.append("p\(p):tune")
        }
        return steps
    }

    private func fullRun(store st: SessionStore, resume: RunState?) async {
        let speakers = activeSpeakers
        let passes = tuningMode.passes
        let pairs = rig.layout.testPairs().filter { p in speakers.contains { $0.name == p.a } && speakers.contains { $0.name == p.b } }
        let steps = resume?.plannedSteps ?? plannedSteps(passes: passes, speakers: speakers, pairs: pairs)
        var state = resume ?? RunState(kind: tuningMode.rawValue, plannedSteps: steps)
        state.status = .running
        st.writeRunState(state)
        audio.preventSleep(reason: "\(AppInfo.name) is measuring")
        addLog(.runStart, "\(resume == nil ? "Full run started" : "Full run resumed"): \(tuningMode.rawValue), \(speakers.count) speakers, \(passes) passes",
               data: ["mode": tuningMode.rawValue, "sampleRate": String(sampleRate), "demo": String(demoMode)])
        let start = Date()
        let estimate = fullRunEstimateSeconds
        var done = Double(state.completedSteps.count)
        let total = Double(steps.count)

        func complete(_ key: String) {
            state.completedSteps.append(key)
            state.lastHeartbeat = Date()
            st.writeRunState(state)
            addLog(.step, "Done: \(key)", stepKey: key)
            done += 1
        }
        func progress(_ step: String) {
            let elapsed = Date().timeIntervalSince(start)
            let frac = done / max(total, 1)
            let remaining = frac > 0.05 ? elapsed / frac * (1 - frac) : estimate * (1 - frac)
            runPhase = .running(progress: frac, step: step, remainingSeconds: max(0, remaining))
            runStatusLine = step
        }

        do {
            for p in 1...passes {
                let prev = session.latestTuning?.settings ?? [:]
                testingWithPreviousSettings = !prev.isEmpty
                var passMeasured: [String: SpeakerMeasurement] = [:]
                var passRaw: [String: SpeakerMeasurement] = [:]
                for sp in speakers {
                    let key = "p\(p):measure:\(sp.name)"
                    if state.completedSteps.contains(key),
                       let m = try? st.read(SpeakerMeasurement.self, from: st.folder.appendingPathComponent("measurements/\(sp.name)-pass\(p).json")) {
                        passMeasured[sp.name] = m
                        passRaw[sp.name] = m.removingProcessing(prev[sp.name] ?? SpeakerSettings())
                        continue
                    }
                    progress("Pass \(p) of \(passes): measuring \(sp.displayName)")
                    var reps: [SpeakerMeasurement] = []
                    var k = 1
                    while k <= tuningMode.sweepsPerSpeaker {
                        if cancelRequested { throw SafetyStop(reason: "Stopped by you.") }
                        let m = try await measure([sp], settings: prev, pass: p * 10 + k, tag: "pass\(p)-sweep\(k)")
                        if rerunSpeakerAfterPause {
                            // Long pause: conditions may have changed, so redo this speaker's sweeps from the start.
                            rerunSpeakerAfterPause = false
                            reps.removeAll(); k = 1
                            addLog(.rerun, "\(sp.name): long noise pause, redoing all of this speaker's sweeps")
                            continue
                        }
                        reps.append(m)
                        k += 1
                        addLog(.sweep, String(format: "%@ pass %d sweep %d: arrival %.2f ms, SNR %.0f dB", sp.name, p, k, m.arrivalMs, m.snrDB ?? 0),
                               data: ["speaker": sp.name, "pass": String(p), "sweep": String(k)])
                    }
                    let avg = average(reps)
                    passMeasured[sp.name] = avg
                    passRaw[sp.name] = avg.removingProcessing(prev[sp.name] ?? SpeakerSettings())
                    measurements[sp.name] = avg
                    runLiveCurves[sp.name] = avg.response
                    try? st.saveMeasurement(avg, tag: "pass\(p)")
                    complete(key)
                }
                rawMeasurements = passRaw

                // What the previous tuning actually measured like
                if !prev.isEmpty, let idx = session.tunings.firstIndex(where: { $0.number == session.latestTuning?.number }) {
                    let measuredScore = Scorer.score(layout: rig.layout, corrected: passMeasured.mapValues(\.response),
                                                     perMic: passMeasured.mapValues { Array($0.perMic.values) },
                                                     passbands: Scorer.passbands(prev, layout: rig.layout))
                    session.tunings[idx].measuredScore = measuredScore
                    addLog(.info, String(format: "Tuning %d measured score: %.1f", session.tunings[idx].number, measuredScore.overall))
                }

                // Pair and combined tests: neighbors, across the room, subs
                if tuningMode == .fullAuto {
                    for pr in pairs {
                        let key = "p\(p):pair:\(pr.id)"
                        if state.completedSteps.contains(key) { continue }
                        guard let a = speaker(pr.a), let b = speaker(pr.b) else { complete(key); continue }
                        progress("Pass \(p): \(pr.a) + \(pr.b) together")
                        let m = try await measure([a, b], settings: prev, pass: p, tag: "pair-\(pr.id)-pass\(p)")
                        if let ra = passMeasured[pr.a], let rb = passMeasured[pr.b] {
                            let grid = m.response.frequencies
                            let pred = FrequencyResponse(frequencies: grid, magnitudeDB: grid.map { f in
                                (ra.predicted(at: f, settings: SpeakerSettings()) + rb.predicted(at: f, settings: SpeakerSettings())).dB })
                            let powerSum = FrequencyResponse.spatialAverage([ra.response, rb.response], grid: grid).offset(by: 3.01)
                            let band: ClosedRange<Double> = pr.kind == .subToSub || pr.kind == .subToSpeaker ? 30...200 : 100...4000
                            // 1/6-octave smoothed so single comb notches don't count as cancellation
                            let ms = m.response.smoothed(fraction: 6), ps = powerSum.smoothed(fraction: 6)
                            let diffs = grid.filter { band.contains($0) }.map { ms.magnitude(at: $0) - ps.magnitude(at: $0) }
                            let worst = diffs.min() ?? 0
                            let mean = diffs.isEmpty ? 0 : diffs.reduce(0, +) / Double(diffs.count)
                            pairResults[pr.id] = PairResult(pair: pr, measured: m.response, predicted: pred, worstDipDB: worst, meanDB: mean)
                            addLog(.sweep, String(format: "Pair %@: mean %+.1f dB vs power sum, worst %.1f dB", pr.id, mean, worst))
                            // Banner only where cancellation is fixable by timing/phase (subs and neighbors);
                            // diagonal pairs across the room are logged, not alerted.
                            if worst < -10 && pr.kind != .across {
                                banner(.warning, "\(pr.a) and \(pr.b) cancel each other", String(format: "A %.0f dB dip where they overlap. The next pass works on their timing and phase.", -worst))
                            }
                        }
                        complete(key)
                    }
                }

                // Tune
                let tuneKey = "p\(p):tune"
                if !state.completedSteps.contains(tuneKey) {
                    progress("Pass \(p): fitting EQ, delay and crossover")
                    let opts = TuningPipeline.Options(mode: tuningMode, bellCounts: Dictionary(uniqueKeysWithValues: speakers.map { ($0.name, bellCount(for: $0)) }),
                                                      farthest: rig.layout.farthestOrder.first, dspFor: session.dspAssignments, dspTimings: session.dspTimings, fit: eqFitOptions)
                    let layout = rig.layout, mode = rig.mode, raw = passRaw
                    let out = await Task.detached(priority: .userInitiated) {
                        TuningPipeline.run(layout: layout, workingMode: mode, measurements: raw, previous: prev, options: opts)
                    }.value
                    lastFits = out.fits
                    let score = Scorer.score(layout: rig.layout, corrected: out.predicted, perMic: out.predictedPerMic, passbands: Scorer.passbands(out.settings, layout: rig.layout))
                    let changes = TuningPipeline.plainChanges(from: prev, to: out.settings)
                    let t = Tuning(number: session.nextTuningNumber, label: "\(tuningMode.rawValue) pass \(p)", settings: out.settings,
                                   score: score, predicted: out.predicted, summary: changes.prefix(12) + out.summary, basedOn: session.latestTuning?.number)
                    session.tunings.append(t)
                    try? st.saveTuning(t)
                    for a in out.alerts { banner(.alert, a) }
                    addLog(.change, String(format: "Tuning %d saved, predicted score %.1f", t.number, score.overall))
                    checkProgress()
                    saveSession()
                    complete(tuneKey)
                }
            }
            state.status = .finished
            st.writeRunState(state)
            testingWithPreviousSettings = false
            audio.allowSleep()
            runPhase = .finished(Date())
            addLog(.runEnd, "Full run finished in \(TimeEstimator.format(Date().timeIntervalSince(start)))")
            if let best = session.bestTuning {
                session.recommendedTuning = best.number
                selectedTuning = best.number
                pending.append(PendingDecision(title: "Confirm tuning \(best.number)?",
                                               detail: String(format: "It scored highest (%.0f). The app recommends it; nothing is applied until you confirm.", best.bestScore ?? 0),
                                               kind: .confirmTuning(best.number)))
            }
            saveSession()
            exportTuningReport(auto: true)
            page = .results
            banner(.success, "Run finished", "Results are ready. A before/after report was saved in the session folder.")
        } catch {
            if !(error is CancellationError) {
                if case .stopped = runPhase {} else { safetyStop(error.localizedDescription) }
            }
        }
    }

    /// Stagnation and "going backwards" alerts, comparing the last couple of tests.
    func checkProgress() {
        let scores = session.tunings.sorted { $0.number < $1.number }.compactMap(\.bestScore)
        switch ProgressWatch.verdict(scores: scores) {
        case .goingBackwards(let d):
            banner(.alert, "Score went backwards", String(format: "The last tuning scored %.1f lower. You can revert to an earlier one any time.", -d))
        case .stagnating:
            banner(.warning, "Progress is stalling", "The last couple of tests scored about the same. More passes may not help much.")
        default: break
        }
    }

    // MARK: Crash / sleep recovery

    func checkForInterruptedRuns() {
        guard let root = saveFolder else { return }
        for url in SessionStore.findInterruptedSessions(root: root) {
            if let s = try? SessionStore(root: url.deletingLastPathComponent(), sessionFolderName: url.lastPathComponent), let rs = s.interruptedRun() {
                interruptedRun = (url, rs)
                return
            }
        }
    }

    func resumeInterrupted() {
        guard let ir = interruptedRun, let s = try? SessionStore(root: ir.url.deletingLastPathComponent(), sessionFolderName: ir.url.lastPathComponent) else { return }
        if let doc = try? s.loadSession() { session = doc; rig = doc.rig }
        session.tunings = s.listTunings()
        store = s
        log = s.readLog()
        interruptedRun = nil
        addLog(.info, "Resuming from the log: \(ir.state.completedSteps.count) steps already done, \(ir.state.remainingSteps.count) left")
        page = .run
        startFullRun(resume: ir.state)
    }

    func restartInterrupted() {
        guard let ir = interruptedRun, let s = try? SessionStore(root: ir.url.deletingLastPathComponent(), sessionFolderName: ir.url.lastPathComponent) else { return }
        var st = ir.state; st.status = .cancelled; s.writeRunState(st)
        if let doc = try? s.loadSession() { session = doc; rig = doc.rig }
        store = s
        interruptedRun = nil
        page = .run
    }

    func discardInterrupted() {
        guard let ir = interruptedRun, let s = try? SessionStore(root: ir.url.deletingLastPathComponent(), sessionFolderName: ir.url.lastPathComponent) else { return }
        var st = ir.state; st.status = .cancelled; s.writeRunState(st)
        s.append(LogEntry(kind: .info, message: "Interrupted run discarded by user"))
        interruptedRun = nil
    }

    // MARK: Basis room test

    func runBasisTest() {
        guard ensureStore() != nil else { return }
        cancelRequested = false
        runTask = Task {
            var basis = session.basis ?? BasisRoomTest(sampleRate: sampleRate)
            basis.sampleRate = demoMode ? 96_000 : sampleRate
            basis.weighting = splWeighting; basis.timeConstant = splTimeConstant
            basis.farthestSpeaker = rig.layout.farthestOrder.first
            basis.dspTimings = session.dspTimings
            basis.micPositions = Dictionary(uniqueKeysWithValues: rig.mics.map { ($0.name, $0.offsetInches) })
            let speakers = activeSpeakers
            addLog(.runStart, "Basis room test started")
            do {
                for (i, sp) in speakers.enumerated() {
                    runPhase = .checkRun(progress: Double(i) / Double(speakers.count), step: "Basis: \(sp.displayName)")
                    let m = try await measure([sp], settings: [:], pass: 1, tag: "basis")
                    basis.measurements[sp.name] = m
                    basis.polarityFindings[sp.name] = m.peakIsNegative
                    rawMeasurements[sp.name] = m
                    measurements[sp.name] = m
                    try? store?.saveMeasurement(m, tag: "basis")
                }
                basis.timing = AlignmentEngine.baseTimings(measurements: Array(basis.measurements.values), farthest: basis.farthestSpeaker,
                                                           dspFor: session.dspAssignments, dspTimings: session.dspTimings,
                                                           excludeFromBasis: Set(speakers.filter(\.isSub).map(\.name)))
                for pr in rig.layout.testPairs() {
                    guard let a = basis.measurements[pr.a], let b = basis.measurements[pr.b] else { continue }
                    let band: ClosedRange<Double> = pr.kind == .neighbor || pr.kind == .across ? 150...2000 : 40...160
                    basis.pairResults[pr.id] = AlignmentEngine.pairSummation(a, SpeakerSettings(), b, SpeakerSettings(), band: band).worstDB
                }
                basis.notes = (basis.timing?.notes ?? []) + basis.polarityFindings.filter(\.value).map { "\($0.key) measured upside down (polarity)." }
                basis.createdAt = Date()
                session.basis = basis
                saveSession()
                try? store?.write(basis, to: store!.folder.appendingPathComponent("basis-room-test.json"))
                runPhase = .idle
                addLog(.runEnd, "Basis room test saved")
                banner(.success, "Basis room test saved", "All later tests and tuning start from it.")
            } catch {
                safetyStop(error.localizedDescription)
            }
        }
    }

    // MARK: Level-dependence sweeps (60 → 85 dB)

    func runLevelSweeps(speakers: [Speaker], steps: Int = 10, force: Bool = false) {
        guard ensureStore() != nil else { return }
        guard demoMode || splWalkDone || force else { banner(.warning, "Do the SPL walk first", "Level sweeps use its readings so they never overshoot 85 dB."); return }
        cancelRequested = false
        runTask = Task {
            let targets = LevelSweepSet.targets(count: steps)
            addLog(.runStart, "Level sweeps: \(speakers.map(\.name).joined(separator: ", ")), \(steps) steps 60–85 dB")
            for sp in speakers {
                var set = LevelSweepSet(speaker: sp.name, steps: [])
                for (i, t) in targets.enumerated() {
                    if cancelRequested { break }
                    if let c = session.splWalk?.ceilings[sp.name], t > c { addLog(.info, "\(sp.name): stopping at your ear ceiling"); break }
                    runPhase = .checkRun(progress: Double(i) / Double(targets.count), step: String(format: "%@ at %.1f dB", sp.displayName, t))
                    do {
                        var m: SpeakerMeasurement
                        if demoMode {
                            m = try await measure([sp], settings: [:], pass: i, tag: "level")
                            // Simulated compression and bass bloom at the top end
                            let comp = max(0, t - 80) * 0.5
                            m.response = m.response.adding { f in (t - 70) - comp * (f < 120 ? 1.6 : 1) }
                        } else {
                            m = try await measure([sp], settings: [:], pass: i, tag: "level", targetSPL: t)
                        }
                        set.steps.append(.init(targetSPL: t, outputDBFS: outputFor(speaker: sp.name, spl: t), response: m.response,
                                               clipped: false, snrDB: m.snrDB ?? 0, thdPercent: m.thdPercent))
                    } catch {
                        addLog(.error, "\(sp.name) level step \(i + 1): \(error.localizedDescription)")
                        if error is SafetyStop { safetyStop(error.localizedDescription); return }
                        break
                    }
                }
                session.levelSweeps[sp.name] = set
                try? store?.saveLevelSweep(set)
            }
            runPhase = .idle
            saveSession()
            banner(.success, "Level sweeps saved")
        }
    }

    // MARK: Compare: real DSP vs the app's virtual EQ

    func runCompare(speaker sp: Speaker) {
        guard let basisM = session.basis?.measurements[sp.name] ?? rawMeasurements[sp.name] else {
            banner(.warning, "Run the basis room test first", "The compare needs a measurement without any DSP settings."); return
        }
        let s = currentSettings[sp.name] ?? SpeakerSettings()
        cancelRequested = false
        runTask = Task {
            do {
                runPhase = .checkRun(progress: 0.5, step: "Comparing \(sp.displayName)")
                // The real DSP holds the settings now; the app's virtual DSP is bypassed for this sweep.
                var m = try await measure([sp], settings: demoMode ? [sp.name: s] : [:], pass: 99, tag: "compare")
                if demoMode { m.response = m.response.adding { f in 0.6 * sin(log2(f) * 2) } } // simulated small mismatch
                let grid = FrequencyResponse.logGrid(from: 20, to: 20_000, pointsPerOctave: 24)
                let real = FrequencyResponse(frequencies: grid, magnitudeDB: grid.map { m.response.magnitude(at: $0) - basisM.response.magnitude(at: $0) }).smoothed(fraction: 6)
                let virt = FrequencyResponse(frequencies: grid, magnitudeDB: grid.map { s.response(at: $0, includeDelay: false).dB })
                let band = grid.filter { $0 >= 30 && $0 <= 10_000 }
                let dev = band.map { abs(real.magnitude(at: $0) - virt.magnitude(at: $0)) }.max() ?? 0
                compareResults[sp.name] = CompareResult(realCurve: real, virtualCurve: virt, maxDeviationDB: dev, date: Date())
                addLog(.sweep, String(format: "Compare %@: real DSP vs virtual EQ differ by up to %.1f dB", sp.name, dev))
                if dev > 1 {
                    banner(.warning, "\(sp.name): the real DSP doesn't match the virtual EQ", String(format: "Up to %.1f dB apart. Check the bandwidth units and band values.", dev))
                } else {
                    banner(.success, "\(sp.name) matches", String(format: "Real DSP and virtual EQ agree within %.1f dB.", dev))
                }
                runPhase = .idle
            } catch { safetyStop(error.localizedDescription) }
        }
    }

    // MARK: Tunings

    func confirmTuning(_ n: Int) {
        session.confirmedTuning = n
        selectedTuning = n
        pending.removeAll { if case .confirmTuning = $0.kind { return true }; return false }
        addLog(.change, "You confirmed tuning \(n)")
        saveSession()
        banner(.success, "Tuning \(n) confirmed", "It is the one used for the settings table and any DSP push.")
    }

    func revert(to n: Int) {
        selectedTuning = n
        addLog(.change, "Reverted to tuning \(n) (earlier tunings are never overwritten)")
        banner(.info, "Reverted to tuning \(n)")
    }

    /// Manual edit of one speaker's settings: saved as a new tuning, never overwriting the old one.
    func saveEditedSettings(_ settings: [String: SpeakerSettings], label: String) {
        let base = selectedTuning ?? session.latestTuning?.number
        var predicted: [String: FrequencyResponse] = [:]
        let grid = FrequencyResponse.logGrid(from: 20, to: 20_000, pointsPerOctave: 24)
        for (name, s) in settings { if let m = rawMeasurements[name] ?? session.basis?.measurements[name] { predicted[name] = m.predictedResponse(grid: grid, settings: s) } }
        var perMic: [String: [FrequencyResponse]] = [:]
        for (name, s) in settings {
            if let m = rawMeasurements[name] ?? session.basis?.measurements[name], !m.perMic.isEmpty {
                perMic[name] = m.perMic.values.map { r in r.adding { s.response(at: $0, includeDelay: false).dB } }
            }
        }
        let score = predicted.isEmpty ? nil : Scorer.score(layout: rig.layout, corrected: predicted, perMic: perMic, passbands: Scorer.passbands(settings, layout: rig.layout))
        let old = session.tunings.first { $0.number == base }?.settings ?? [:]
        let t = Tuning(number: session.nextTuningNumber, label: label, settings: settings, score: score, predicted: predicted,
                       summary: TuningPipeline.plainChanges(from: old, to: settings), basedOn: base)
        session.tunings.append(t)
        try? store?.saveTuning(t)
        selectedTuning = t.number
        addLog(.change, "Saved \(label) as tuning \(t.number)")
        checkProgress()
        saveSession()
    }

    /// Quick tune from whatever is measured now (used by Simple mode and the Timing & EQ pages).
    func tuneNow() {
        let raw = rawMeasurements.isEmpty ? (session.basis?.measurements ?? [:]) : rawMeasurements
        guard !raw.isEmpty else { banner(.warning, "Measure first", "Run the basis room test or a full run."); return }
        let prev = currentSettings
        let opts = TuningPipeline.Options(mode: tuningMode, bellCounts: Dictionary(uniqueKeysWithValues: activeSpeakers.map { ($0.name, bellCount(for: $0)) }),
                                          farthest: rig.layout.farthestOrder.first, dspFor: session.dspAssignments, dspTimings: session.dspTimings, fit: eqFitOptions)
        let layout = rig.layout, mode = rig.mode
        runPhase = .checkRun(progress: 0.5, step: "Fitting EQ, delay and crossover")
        Task {
            let out = await Task.detached(priority: .userInitiated) {
                TuningPipeline.run(layout: layout, workingMode: mode, measurements: raw, previous: prev, options: opts)
            }.value
            lastFits = out.fits
            let score = Scorer.score(layout: rig.layout, corrected: out.predicted, perMic: out.predictedPerMic, passbands: Scorer.passbands(out.settings, layout: rig.layout))
            let t = Tuning(number: session.nextTuningNumber, label: "\(tuningMode.rawValue) from current measurements", settings: out.settings, score: score,
                           predicted: out.predicted, summary: TuningPipeline.plainChanges(from: prev, to: out.settings).prefix(12) + out.summary,
                           basedOn: session.latestTuning?.number)
            if ensureStore() != nil { try? store?.saveTuning(t) }
            session.tunings.append(t)
            selectedTuning = t.number
            for a in out.alerts { banner(.alert, a) }
            checkProgress()
            saveSession()
            runPhase = .idle
            addLog(.change, String(format: "Tuning %d created (predicted score %.1f)", t.number, score.overall))
        }
    }
}
