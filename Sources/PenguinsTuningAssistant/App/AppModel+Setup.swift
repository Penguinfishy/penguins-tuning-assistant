import SwiftUI
import TuningCore
import AudioIO

/// State for the tap-to-assign flow.
struct TapSession: Equatable {
    var slotID: UUID
    var secondsLeft: Double
    var peaks: [[Double]] // per tick, per channel
    var restrictTo: [Int]?
    var result: String?
    var candidates: [Int] = []
}

/// State for the preamp-level step.
struct PreampCard: Equatable {
    var greenSince: Date?
    var locked: Bool
    var lockedRMS: Double?
}

extension AppModel {
    // MARK: Tap to assign

    func startTapAssign(slot: MicSlot, restrictTo: [Int]? = nil) {
        tapSession = TapSession(slotID: slot.id, secondsLeft: 5, peaks: [], restrictTo: restrictTo)
        addLog(.info, "Tap to assign: listening for 3 taps on \(slot.name)")
        Task { await runTapWindow() }
    }

    private func runTapWindow() async {
        let ticks = 100 // 5 s at 20 Hz
        for _ in 0..<ticks {
            try? await Task.sleep(nanoseconds: 50_000_000)
            guard var t = tapSession else { return }
            if demoMode {
                // Simulate three taps on the next free input
                let taken = Set(rig.mics.compactMap(\.inputChannel))
                let target = (0..<8).first { !taken.contains($0) } ?? 0
                let k = t.peaks.count
                t.peaks.append((0..<8).map { ch in ch == target && [10, 25, 40].contains(k) ? -6.0 : -70 + Double.random(in: -3...3) })
            } else {
                t.peaks.append(rawInputLevels.map(\.peakDBFS)) // raw, not the smoothed meters: taps are short
            }
            t.secondsLeft = max(0, t.secondsLeft - 0.05)
            tapSession = t
        }
        finishTapWindow()
    }

    private func finishTapWindow() {
        guard var t = tapSession, let slotIndex = rig.mics.firstIndex(where: { $0.id == t.slotID }) else { return }
        let nCh = t.peaks.map(\.count).max() ?? 0
        var series: [Int: [Double]] = [:]
        for ch in 0..<nCh {
            if let r = t.restrictTo, !r.contains(ch) { continue }
            if ch == rig.sentinelInput { continue }
            series[ch] = t.peaks.map { ch < $0.count ? $0[ch] : -120 }
        }
        switch TapAssign.decide(series: series, marginDB: tapMarginDB) {
        case .assigned(let ch):
            if let other = rig.mics.firstIndex(where: { $0.inputChannel == ch && $0.id != t.slotID }) {
                t.result = "Input \(ch + 1) is already \(rig.mics[other].name). Reassign it?"
                t.candidates = [ch]
                tapSession = t
                return
            }
            assignMic(slotIndex: slotIndex, channel: ch)
            tapSession = nil
        case .tooClose(let chs):
            t.result = "Two inputs were too close to call: \(chs.map { "In \($0 + 1)" }.joined(separator: " and ")). Tap only that mic 3 more times, or pick one."
            t.candidates = chs
            tapSession = t
            banner(.warning, "Too close to call", t.result!)
        case .nothingHeard:
            t.result = "No input heard."
            t.candidates = []
            tapSession = t
        }
    }

    func assignMic(slotIndex: Int, channel: Int) {
        for i in rig.mics.indices where rig.mics[i].inputChannel == channel && i != slotIndex { rig.mics[i].inputChannel = nil }
        rig.mics[slotIndex].inputChannel = channel
        rig.mics[slotIndex].lockedLevelDBFS = nil
        preampCards[rig.mics[slotIndex].id] = nil
        tapSession = nil
        configureSPLProbe()
        saveRigProfiles()
        banner(.success, "\(rig.mics[slotIndex].name) is input \(channel + 1)", "", logIt: true)
    }

    // MARK: Pink-noise level control ("turn it up until your meter reads the target")

    static var pinkAbsoluteMax: Double { SafetyLimits.absoluteOutputCeilingDBFS - PinkNoiseGenerator.crestFactorDB }

    // MARK: Conscious boost (more signal into a weak amp)

    func boostDB(_ speaker: String) -> Double { rig.outputBoostDB?[speaker] ?? 0 }
    func speakerOn(channel: Int) -> String? { rig.speakerOutputs.first { $0.value == channel }?.key }

    /// Highest pink level for a speaker: the normal limit plus any boost the user chose.
    func pinkMax(for speaker: String?) -> Double {
        let b = speaker.map(boostDB) ?? 0
        let peak = min(SafetyLimits.absoluteOutputCeilingDBFS + b, SafetyLimits.boostedPeakLimitDBFS)
        return min(peak, outputCeilingDBFS + b) - PinkNoiseGenerator.crestFactorDB
    }

    /// Lifts the output limits while a boosted speaker plays (or puts them back).
    func applyBoost(for speakers: [String]) {
        let b = speakers.map(boostDB).max() ?? 0
        audio.setBoostedPeak(b > 0 ? SafetyLimits.absoluteOutputCeilingDBFS + b : nil)
        audio.setCeiling(dBFS: outputCeilingDBFS + b)
    }

    /// Asks before boosting: the user decides.
    func requestBoost(_ speaker: String, neededDB: Double) {
        let current = boostDB(speaker)
        let want = min(SafetyLimits.maxConsciousBoostDB, (current + max(neededDB, 1) + 1).rounded(.up))
        pendingBoost = (speaker, want)
    }

    func confirmBoost() {
        guard let (sp, db) = pendingBoost else { return }
        pendingBoost = nil
        var map = rig.outputBoostDB ?? [:]
        map[sp] = db
        rig.outputBoostDB = map
        saveRigProfiles()
        addLog(.change, String(format: "Conscious decision: %@ may play up to %.0f dB hotter into its amp", sp, db), stepKey: "boost:\(sp)")
        banner(.warning, String(format: "%@ boosted +%.0f dB", sp, db), "Your call. Watch for distortion; its distortion ceiling still protects it.")
        // Pick up where it stopped.
        if let i = quickSpeakers.firstIndex(where: { $0.name == sp }), quickPhase != .idle {
            quickIndex = i
            startQuickSpeaker()
        }
    }

    func removeBoost(_ speaker: String) {
        rig.outputBoostDB?[speaker] = nil
        saveRigProfiles()
        addLog(.change, "Boost removed for \(speaker)")
    }

    /// Starts pink noise quietly on one output. The user raises it toward `targetSPL` with nudgePink.
    func startPink(channel: Int, startDBFS: Double, targetSPL: Double, maxDBFS: Double? = nil) {
        pinkChannel = channel
        pinkTargetSPL = targetSPL
        let sp = speakerOn(channel: channel)
        applyBoost(for: sp.map { [$0] } ?? [])
        let limit = pinkMax(for: sp)
        pinkMaxDBFS = min(maxDBFS ?? limit, limit)
        pinkLevelDBFS = min(startDBFS, pinkMaxDBFS)
        if !demoMode { audio.playPink(channel: channel, levelDBFS: pinkLevelDBFS) }
        addLog(.info, String(format: "Pink noise on output %d at %.0f dBFS (quiet start, aim for %.0f dB at the seat)", channel + 1, pinkLevelDBFS, targetSPL))
    }

    /// Raise or lower the pink noise. Never above the current limit.
    func nudgePink(_ deltaDB: Double) {
        guard pinkChannel != nil else { return }
        let new = (pinkLevelDBFS + deltaDB).clamped(-90, pinkMaxDBFS)
        if deltaDB > 0 && new <= pinkLevelDBFS {
            banner(.warning, "That's the limit for this step", String(format: "The app won't go above %.0f dBFS here. If your meter still reads low, check your amp volume.", pinkMaxDBFS))
        }
        pinkLevelDBFS = new
        if !demoMode { audio.setPinkLevel(new) }
    }

    func stopPink() {
        audio.setProgram(.silence)
        pinkChannel = nil
        applyBoost(for: [])
    }

    /// What the seat should read at the current fader level (demo: simulated; real: from the mic if calibrated).
    var pinkSeatSPLEstimate: Double? {
        if demoMode, let ch = pinkChannel, let sp = rig.speakerOutputs.first(where: { $0.value == ch })?.key {
            return virtualRoom.splFor(speaker: sp, outputDBFS: pinkLevelDBFS)
        }
        return liveSPL
    }

    // MARK: Preamp level step

    func startPreampStep(output: Int?) {
        guard let ch = output ?? rig.speakerOutputs["L"] ?? rig.speakerOutputs.values.min() else {
            banner(.warning, "Assign a speaker output first", "Devices & Routing → speaker outputs.")
            return
        }
        preampNoiseOutput = ch
        startPink(channel: ch, startDBFS: SafetyLimits.preampStartDBFS, targetSPL: SafetyLimits.baseSPL)
    }

    func stopPreampStep() {
        stopPink()
        preampNoiseOutput = nil
        pinkAt70 = nil
    }

    /// Called every meter tick while the preamp step is active: green for 2 s locks the card.
    /// Tracks how long each mic has sat in the green zone (shown on its card). Locking is the user's button press.
    func updatePreampCards() {
        guard preampNoiseOutput != nil || pinkAt70 != nil else { return }
        for m in rig.mics {
            guard let ch = m.inputChannel else { continue }
            var card = preampCards[m.id] ?? PreampCard(greenSince: nil, locked: m.lockedLevelDBFS != nil)
            if card.locked { preampCards[m.id] = card; continue }
            let lvl = demoMode ? LevelReading(rmsDBFS: -26, peakDBFS: -12) : level(input: ch)
            if meterZones.zone(for: lvl) == .green {
                if card.greenSince == nil { card.greenSince = Date() }
            } else { card.greenSince = nil }
            preampCards[m.id] = card
        }
    }

    /// Step 2: the user's real meter reads 70 dB at the seat with the pink noise playing. Keep it playing for step 3.
    func confirmPinkAt70(weighting: SPLWeighting) {
        guard let ch = pinkChannel else { return }
        pinkAt70 = (ch, pinkLevelDBFS, weighting)
        preampNoiseOutput = ch
        addLog(.step, String(format: "Pink noise reads 70 dB(%@) on the user's meter at %.1f dBFS (output %d)", weighting.rawValue, pinkLevelDBFS, ch + 1),
               stepKey: "pink70")
        banner(.success, "Pink noise is at 70 dB", "Now set each mic's preamp until its meter is green, then press Lock.")
    }

    /// Step 3: lock one mic. With pink at 70 confirmed, this also calibrates the mic so it reads 70 dB(C) right now.
    func lockMic(_ m: MicSlot) {
        guard let i = rig.mics.firstIndex(where: { $0.id == m.id }), let ch = m.inputChannel else { return }
        let lvl = demoMode ? LevelReading(rmsDBFS: -26 + Double.random(in: -0.3...0.3), peakDBFS: -12) : level(input: ch)
        guard lvl.rmsDBFS > -100 else { banner(.warning, "\(m.name) hears nothing", "Check phantom power, the cable and the gain."); return }
        rig.mics[i].lockedLevelDBFS = lvl.rmsDBFS
        preampCards[m.id] = PreampCard(greenSince: nil, locked: true, lockedRMS: lvl.rmsDBFS)
        if let p = pinkAt70 {
            let target = WeightingCurves.toC(reading: 70, weighting: p.weighting).value
            // Per-mic offset (pink noise, unweighted RMS) so all mics read the same SPL.
            rig.mics[i].splOffsetDB = target - lvl.rmsDBFS
            // The seat mic also drives the live SPL meter (C-weighted probe).
            if m.id == seatMic?.id {
                let probe = demoMode ? -50.0 : liveSPLdBFS
                splOffsetDB = target - probe
                session.splCalibrationOffsetDB = splOffsetDB
            }
            addLog(.change, String(format: "%@ locked at %.1f dBFS and calibrated to read %.0f dB(C) (offset %.1f dB)", m.name, lvl.rmsDBFS, target, target - lvl.rmsDBFS),
                   stepKey: "preamp:\(m.name)")
        } else {
            addLog(.change, String(format: "%@ preamp level locked at %.1f dBFS (not calibrated: do step 2 first)", m.name, lvl.rmsDBFS))
        }
        if meterZones.zone(for: lvl) != .green {
            banner(.warning, "\(m.name) locked outside the green zone", "That works, but measurements may be noisier (too low) or clip (too hot).")
        }
        saveRigProfiles()
        if micsLocked {
            banner(.success, "All mics locked\(pinkAt70 != nil ? " and reading 70 dB" : "")",
                   "Don't touch the preamp knobs from here on. Next: the SPL walk-through.")
            stopPreampStep()
        }
    }

    func unlockPreamp(_ m: MicSlot) {
        preampCards[m.id] = nil
        if let i = rig.mics.firstIndex(where: { $0.id == m.id }) { rig.mics[i].lockedLevelDBFS = nil; rig.mics[i].splOffsetDB = nil }
    }

    /// Live SPL for any calibrated mic (unweighted RMS + its own offset).
    func micSPL(_ m: MicSlot) -> Double? {
        guard let off = m.splOffsetDB, let ch = m.inputChannel else { return nil }
        let lv = demoMode ? (pinkSeatSPLEstimate.map { $0 - off } ?? -60) : level(input: ch).rmsDBFS
        return lv + off
    }

    var micsLocked: Bool {
        let assigned = rig.mics.filter { $0.inputChannel != nil }
        return !assigned.isEmpty && assigned.allSatisfy { $0.lockedLevelDBFS != nil }
    }

    /// On later sessions: any channel whose level drifted more than 1 dB from its lock is flagged.
    func checkPreampDrift(currentRMS: [UUID: Double]) {
        for m in rig.mics {
            if let locked = m.lockedLevelDBFS, let now = currentRMS[m.id], abs(now - locked) > 1 {
                banner(.warning, "\(m.name) level moved", String(format: "It's %.1f dB away from where it was locked. Was a preamp knob bumped?", now - locked))
            }
        }
    }

    // MARK: SPL calibration

    /// User typed their meter reading while pink noise plays: sets the dBFS→SPL offset (C is the internal reference).
    func calibrateSPL(typed: Double, weighting: SPLWeighting) {
        let c = WeightingCurves.toC(reading: typed, weighting: weighting)
        let micDBFS = demoMode ? (c.value - 120 + Double.random(in: -0.6...0.6)) : liveSPLdBFS
        if !demoMode && micDBFS < -100 {
            banner(.warning, "The seat mic isn't hearing anything", "Play pink noise and turn it up until your meter reads about 70 dB, then calibrate.")
            return
        }
        let previous = splOffsetDB
        splOffsetDB = c.value - micDBFS
        session.splCalibrationOffsetDB = splOffsetDB
        addLog(.change, String(format: "SPL calibrated: meter %.1f dB(%@) → %.1f dB(C)%@, offset %.1f dB",
                               typed, weighting.rawValue, c.value, c.isEstimate ? " (estimated A→C for pink noise)" : "", splOffsetDB ?? 0))
        if let p = previous, abs(p - splOffsetDB!) > splMismatchThresholdDB {
            banner(.warning, "Mic and meter disagree", String(format: "The mic reading moved %.1f dB from the last calibration. Check the preamp knobs and the meter position.", splOffsetDB! - p))
        } else {
            banner(.success, "SPL meter calibrated", String(format: "Your mics now read SPL. Offset %.1f dB.", splOffsetDB!))
        }
    }

    // MARK: SPL walk-through
    //
    // Per speaker: 60 dB set by hand on the real meter → 65 dB played from the prediction and confirmed →
    // 70 dB reached by a slow automatic ramp and confirmed on the meter → 73, 75.5, 77.5, 79 ramped and read by the
    // calibrated mic automatically → 80 dB (top) ramped, then checked on the real meter. The meter readings at the
    // quiet and loud ends correct the mic in between. Nothing ever passes 80 dB.

    func startSPLWalk() {
        let names = activeSpeakers.map(\.name)
        if session.splWalk == nil || session.splWalk?.speakers != names || session.splWalk?.targets != SPLWalkPlan.defaultTargets.filter({ $0 <= SafetyLimits.hardCeilingSPL }) {
            session.splWalk = SPLWalkPlan(speakers: names, meterDescription: "\(splMeterKind.rawValue) \(splMeterDescription)")
        }
        splWalkIndex = session.splWalk.flatMap { w in w.readings.firstIndex { w.value(of: $0) == nil } } ?? 0
        playCurrentWalkStep()
    }

    var currentWalkReading: SPLReading? {
        guard let w = session.splWalk, splWalkIndex >= 0, splWalkIndex < w.readings.count else { return nil }
        return w.readings[splWalkIndex]
    }

    var currentWalkKind: SPLWalkPlan.StepKind? {
        guard let w = session.splWalk, let r = currentWalkReading else { return nil }
        return w.kind(of: r)
    }

    /// The mic's live reading, corrected toward the meter (nil when the mic isn't calibrated).
    var walkMicReading: Double? {
        if demoMode, let r = currentWalkReading {
            // Simulated mic: reads a little high when quiet and low when loud, so the correction has work to do.
            let truth = virtualRoom.splFor(speaker: r.speaker, outputDBFS: pinkLevelDBFS)
            return truth + 1 - (truth - 60) * 0.12
        }
        return liveSPL
    }

    var walkMicCorrected: Double? {
        guard let m = walkMicReading else { return nil }
        return m + (session.splWalk?.micCompensation(atSPL: m) ?? 0)
    }

    /// Starts the current step's pink noise. Quiet for a speaker's first step, else from the prediction.
    func playCurrentWalkStep() {
        walkRampTask?.cancel(); walkRamping = false
        guard var w = session.splWalk, splWalkIndex < w.readings.count else { stopPink(); return }
        var r = w.readings[splWalkIndex]
        guard w.isAllowed(speaker: r.speaker, target: r.targetSPL) else { advanceWalk(skipSpeaker: true); return }
        let kind = w.kind(of: r)
        var start = SafetyLimits.firstStepDBFS
        var maxLevel: Double? = nil
        if kind != .manualQuiet, let pred = w.predictedOutput(for: r.speaker, target: r.targetSPL) {
            maxLevel = pred + SafetyLimits.maxAbovePredictionDB
            switch kind {
            case .confirm: start = pred               // play the prediction; the user confirms
            case .rampAndConfirm: start = min(pinkLevelDBFS, pred - 4) // ramp up from a little below
            default: start = min(pinkLevelDBFS, pred) // continue upward from where we are
            }
            if pinkChannel != rig.speakerOutputs[r.speaker] { start = min(start, pred - 4) }
        }
        r.outputDBFS = start
        w.readings[splWalkIndex] = r
        session.splWalk = w
        guard let ch = rig.speakerOutputs[r.speaker] else {
            banner(.warning, "\(r.speaker) has no output", "Assign it on Devices & Routing first."); return
        }
        if pinkChannel == ch {
            pinkTargetSPL = r.targetSPL
            pinkMaxDBFS = min(maxLevel ?? Self.pinkAbsoluteMax, Self.pinkAbsoluteMax, outputCeilingDBFS - PinkNoiseGenerator.crestFactorDB)
            nudgePink(start - pinkLevelDBFS)
        } else {
            startPink(channel: ch, startDBFS: start, targetSPL: r.targetSPL, maxDBFS: maxLevel)
        }
        addLog(.step, String(format: "SPL walk: %@ %.1f dB (%@), starts at %.1f dBFS", r.speaker, r.targetSPL, "\(kind)", start))
        // Above 70 the app carries on by itself (only when the mic can read SPL).
        if (kind == .auto || kind == .autoTopCheck) && walkMicReading != nil && walkAutoContinue {
            startWalkRamp(autoRecord: kind == .auto)
        }
    }

    /// Slowly raises the level until the corrected mic reading reaches the step's target (or the step's limit).
    /// Smaller increments the louder it gets. Backs off instantly if anything reads over the hard ceiling.
    func startWalkRamp(autoRecord: Bool) {
        guard let r = currentWalkReading else { return }
        walkRampTask?.cancel()
        walkRamping = true
        let target = r.targetSPL
        walkRampTask = Task { [weak self] in
            guard let self else { return }
            while !Task.isCancelled {
                let stepDB = target >= 75 ? 0.25 : 0.5
                try? await Task.sleep(nanoseconds: demoMode ? 120_000_000 : 600_000_000) // let the Slow meter settle
                if Task.isCancelled { return }
                let mic = walkMicCorrected
                if let m = mic, m > SafetyLimits.hardCeilingSPL + 0.5 {
                    nudgePink(-3)
                    session.splWalk?.ceilings[r.speaker] = target - 0.01
                    walkRamping = false
                    banner(.alert, "Over \(Int(SafetyLimits.hardCeilingSPL)) dB", "Backed off 3 dB. \(r.speaker) stops climbing here.")
                    return
                }
                let reached = mic.map { $0 >= target - 0.2 } ?? false
                let atLimit = pinkLevelDBFS >= pinkMaxDBFS - 0.01
                if reached || atLimit {
                    walkRamping = false
                    if atLimit && !reached && mic != nil {
                        banner(.warning, "\(r.speaker) reached this step's limit before \(target) dB", "Check the amp volume, or type your meter reading.")
                    }
                    if autoRecord && reached {
                        try? await Task.sleep(nanoseconds: demoMode ? 300_000_000 : 1_500_000_000) // hold, then read
                        if Task.isCancelled { return }
                        submitWalkReading(nil, weighting: .c, distortion: false)
                    }
                    return
                }
                nudgePink(stepDB)
            }
        }
    }

    func stopWalkRamp() {
        walkRampTask?.cancel()
        walkRamping = false
        walkAutoContinue = false
        addLog(.info, "SPL walk: automatic ramp stopped by you")
    }

    /// Records the step. `value` is the user's meter reading; nil accepts the (corrected) mic reading.
    func submitWalkReading(_ value: Double?, weighting: SPLWeighting, distortion: Bool) {
        guard var w = session.splWalk, splWalkIndex < w.readings.count else { return }
        var r = w.readings[splWalkIndex]
        let kind = w.kind(of: r)
        let needsMeter = kind == .manualQuiet || kind == .rampAndConfirm || kind == .autoTopCheck || walkMicReading == nil
        if value == nil && needsMeter {
            banner(.warning, "Type your meter reading", kind == .autoTopCheck ? "The loud end is checked on your real meter." : "This step is checked on your real meter.")
            return
        }
        let predictedAtLevel: Double? = w.fit(for: r.speaker).map { $0.slope * pinkLevelDBFS + $0.intercept }
        r.outputDBFS = pinkLevelDBFS
        r.typed = value
        r.weighting = weighting
        r.distortionHeard = distortion
        r.micReadingSPL = walkMicReading
        w.readings[splWalkIndex] = r
        let cValue = w.value(of: r) ?? r.targetSPL
        r.flag = SPLWalkPlan.plausibility(typed: cValue, expected: r.targetSPL, weighting: .c)
        if let t = r.asC?.value, let m = r.micReadingSPL, abs(t - m) > splMismatchThresholdDB + 1 {
            r.flag = (r.flag.map { $0 + " " } ?? "") + String(format: "Mic and meter differ by %.1f dB; the app will correct the mic by that.", t - m)
        }
        w.readings[splWalkIndex] = r
        if distortion {
            w.ceilings[r.speaker] = r.targetSPL - 0.01
            banner(.warning, "Ceiling set for \(r.speaker)", String(format: "You heard distortion at about %.0f dB. The app won't go above that for this speaker.", cValue))
        }
        if cValue > SafetyLimits.hardCeilingSPL + 0.5 {
            w.ceilings[r.speaker] = min(w.ceilings[r.speaker] ?? 999, r.targetSPL - 0.01)
            nudgePink(-3)
            banner(.alert, "Louder than \(Int(SafetyLimits.hardCeilingSPL)) dB", "\(r.speaker) read \(String(format: "%.1f", cValue)) dB. Stopping this speaker here.")
        } else if let p = predictedAtLevel, cValue > p + 3, kind != .manualQuiet {
            w.ceilings[r.speaker] = r.targetSPL - 0.01
            banner(.warning, "\(r.speaker) came in louder than expected", "The walk stops climbing on this speaker.")
        }
        if let f = r.flag, value != nil { banner(.warning, "Check that reading", f) }
        session.splWalk = w
        addLog(.step, String(format: "SPL walk: %@ %.1f dB → %@ at %.1f dBFS%@", r.speaker, r.targetSPL,
                             value.map { String(format: "meter %.1f dB(%@)", $0, weighting.rawValue) } ?? String(format: "mic %.1f (corrected %.1f)", r.micReadingSPL ?? 0, cValue),
                             pinkLevelDBFS, distortion ? ", distortion heard" : ""),
               stepKey: "spl:\(r.speaker):\(r.stepIndex)")
        if r.targetSPL == SafetyLimits.baseSPL {
            session.basis = session.basis ?? BasisRoomTest(sampleRate: sampleRate)
            session.basis?.startingLevelsSPL[r.speaker] = cValue
        }
        if kind == .rampAndConfirm { walkAutoContinue = true } // from 70 on, carry on by itself
        saveSession()
        advanceWalk(skipSpeaker: distortion)
    }

    func advanceWalk(skipSpeaker: Bool) {
        guard let w = session.splWalk else { return }
        var i = splWalkIndex + 1
        if skipSpeaker, splWalkIndex < w.readings.count {
            let sp = w.readings[splWalkIndex].speaker
            while i < w.readings.count && w.readings[i].speaker == sp { i += 1 }
        }
        while i < w.readings.count && !w.isAllowed(speaker: w.readings[i].speaker, target: w.readings[i].targetSPL) { i += 1 }
        let speakerChanged = i < w.readings.count && splWalkIndex < w.readings.count && w.readings[i].speaker != w.readings[splWalkIndex].speaker
        if speakerChanged { walkAutoContinue = false; stopPink() } // next speaker starts quiet again
        splWalkIndex = i
        if i >= w.readings.count {
            stopPink()
            banner(.success, "SPL walk finished", "Each speaker's levels are saved; 70 dB is the baseline.")
        } else {
            playCurrentWalkStep()
        }
    }

    func walkBack() {
        guard splWalkIndex > 0 else { return }
        walkAutoContinue = false
        splWalkIndex -= 1
        playCurrentWalkStep()
    }

    func walkForward() {
        guard let w = session.splWalk, splWalkIndex < w.readings.count - 1 else { return }
        walkAutoContinue = false
        splWalkIndex += 1
        playCurrentWalkStep()
    }

    func stopWalk() { walkRampTask?.cancel(); walkRamping = false; stopPink() }

    var splWalkDone: Bool {
        guard let w = session.splWalk else { return false }
        return w.speakers.allSatisfy { sp in w.readings(for: sp).contains { $0.targetSPL == SafetyLimits.baseSPL && w.value(of: $0) != nil } }
    }

    /// Output dBFS (pink RMS) that should give `spl` dB(C) at the seat for a speaker, from the walk.
    func outputFor(speaker: String, spl: Double) -> Double {
        let cap = min(spl, SafetyLimits.hardCeilingSPL, session.splWalk?.ceilings[speaker] ?? .infinity)
        if let w = session.splWalk, let o = w.predictedOutput(for: speaker, target: cap) { return min(o, outputCeilingDBFS + boostDB(speaker)) }
        return min(-40, outputCeilingDBFS)
    }

    func demoSuggestedReading() -> Double? {
        guard demoMode, let r = currentWalkReading else { return nil }
        return (virtualRoom.splFor(speaker: r.speaker, outputDBFS: pinkLevelDBFS) * 10).rounded() / 10
    }
}
