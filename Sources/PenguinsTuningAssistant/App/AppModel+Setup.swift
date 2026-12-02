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
                t.peaks.append(inputLevels.map(\.peakDBFS))
            }
            t.secondsLeft = max(0, t.secondsLeft - 0.05)
            tapSession = t
        }
        finishTapWindow()
    }

    private func finishTapWindow() {
        guard var t = tapSession, let slotIndex = rig.mics.firstIndex(where: { $0.id == t.slotID }) else { return }
        let nCh = t.peaks.map(\.count).max() ?? 0
        var maxPeak: [Int: Double] = [:]
        for ch in 0..<nCh {
            if let r = t.restrictTo, !r.contains(ch) { continue }
            if ch == rig.sentinelInput { continue }
            let series = t.peaks.map { ch < $0.count ? $0[ch] : -120 }
            let taps = TapAssign.countTaps(blockPeaksDBFS: series)
            if taps >= 2 { maxPeak[ch] = series.max() ?? -120 }
        }
        switch TapAssign.decide(peaks: maxPeak, marginDB: tapMarginDB) {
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

    // MARK: Preamp level step

    func startPreampStep(output: Int?) {
        guard let ch = output ?? rig.speakerOutputs["L"] ?? rig.speakerOutputs.values.min() else {
            banner(.warning, "Assign a speaker output first", "Devices & Routing → speaker outputs.")
            return
        }
        preampNoiseOutput = ch
        if !demoMode { audio.playPink(channel: ch, levelDBFS: SafetyLimits.firstStepDBFS + 10) }
        addLog(.info, "Preamp step: pink noise on output \(ch + 1)")
    }

    func stopPreampStep() {
        audio.setProgram(.silence)
        preampNoiseOutput = nil
    }

    /// Called every meter tick while the preamp step is active: green for 2 s locks the card.
    func updatePreampCards() {
        guard preampNoiseOutput != nil else { return }
        for m in rig.mics {
            guard let ch = m.inputChannel else { continue }
            var card = preampCards[m.id] ?? PreampCard(greenSince: nil, locked: false)
            if card.locked { continue }
            let lvl = demoMode ? LevelReading(rmsDBFS: -21, peakDBFS: -11) : level(input: ch)
            if meterZones.zone(for: lvl) == .green {
                if card.greenSince == nil { card.greenSince = Date() }
                if Date().timeIntervalSince(card.greenSince!) >= meterZones.holdSeconds {
                    card.locked = true
                    card.lockedRMS = lvl.rmsDBFS
                    if let i = rig.mics.firstIndex(where: { $0.id == m.id }) { rig.mics[i].lockedLevelDBFS = lvl.rmsDBFS }
                    addLog(.step, String(format: "%@ preamp locked at %.1f dBFS RMS", m.name, lvl.rmsDBFS), stepKey: "preamp:\(m.name)")
                }
            } else { card.greenSince = nil }
            preampCards[m.id] = card
        }
        if rig.mics.filter({ $0.inputChannel != nil }).allSatisfy({ preampCards[$0.id]?.locked == true }) {
            stopPreampStep()
            saveRigProfiles()
            banner(.success, "Mic levels locked", "Don't touch the preamp knobs from here on: every SPL number depends on them.")
        }
    }

    func unlockPreamp(_ m: MicSlot) {
        preampCards[m.id] = nil
        if let i = rig.mics.firstIndex(where: { $0.id == m.id }) { rig.mics[i].lockedLevelDBFS = nil }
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

    func startSPLWalk() {
        let names = activeSpeakers.map(\.name)
        if session.splWalk == nil || session.splWalk?.speakers != names {
            session.splWalk = SPLWalkPlan(speakers: names, meterDescription: "\(splMeterKind.rawValue) \(splMeterDescription)")
        }
        splWalkIndex = session.splWalk?.readings.firstIndex { $0.typed == nil } ?? 0
        playCurrentWalkStep()
    }

    var currentWalkReading: SPLReading? {
        guard let w = session.splWalk, splWalkIndex >= 0, splWalkIndex < w.readings.count else { return nil }
        return w.readings[splWalkIndex]
    }

    /// Plays pink noise for the current step at the predicted output (never above the prediction for its target).
    func playCurrentWalkStep() {
        guard var w = session.splWalk, splWalkIndex < w.readings.count else { audio.setProgram(.silence); return }
        var r = w.readings[splWalkIndex]
        guard w.isAllowed(speaker: r.speaker, target: r.targetSPL) else {
            // Above this speaker's ear ceiling: skip ahead to the next speaker
            advanceWalk(skipSpeaker: true)
            return
        }
        if r.stepIndex == 0 {
            r.outputDBFS = SafetyLimits.firstStepDBFS
        } else if let pred = w.predictedOutput(for: r.speaker, target: r.targetSPL) {
            r.outputDBFS = pred
        }
        w.readings[splWalkIndex] = r
        session.splWalk = w
        if !demoMode, let ch = rig.speakerOutputs[r.speaker] {
            audio.playPink(channel: ch, levelDBFS: r.outputDBFS)
        }
        addLog(.step, String(format: "SPL walk: %@ step %d, target %.0f dB, output %.1f dBFS", r.speaker, r.stepIndex + 1, r.targetSPL, r.outputDBFS))
    }

    /// Enter pressed: record the typed value, check it, and move on automatically.
    func submitWalkReading(_ value: Double, weighting: SPLWeighting, distortion: Bool) {
        guard var w = session.splWalk, splWalkIndex < w.readings.count else { return }
        var r = w.readings[splWalkIndex]
        r.typed = value
        r.weighting = weighting
        r.distortionHeard = distortion
        let expected = w.predictedOutput(for: r.speaker, target: r.targetSPL).map { _ in r.targetSPL } ?? r.targetSPL
        r.flag = r.stepIndex == 0 ? (value < 30 || value > 130 ? "That reading looks off." : nil)
                                  : SPLWalkPlan.plausibility(typed: value, expected: expected, weighting: weighting)
        if let s = liveSPL { r.micReadingSPL = s }
        w.readings[splWalkIndex] = r
        let cValue = r.asC?.value ?? value
        if distortion {
            w.ceilings[r.speaker] = r.targetSPL - 0.01
            banner(.warning, "Ceiling set for \(r.speaker)", String(format: "You heard distortion at about %.0f dB. The app won't go above that for this speaker.", cValue))
        }
        if cValue > SafetyLimits.hardCeilingSPL + 1 {
            w.ceilings[r.speaker] = min(w.ceilings[r.speaker] ?? 999, r.targetSPL - 0.01)
            banner(.alert, "Louder than expected", "\(r.speaker) read \(Int(cValue)) dB. Stopping this speaker here.")
        } else if r.stepIndex > 0, cValue > r.targetSPL + 2 {
            // Came in higher than predicted: stop going up on this speaker
            w.ceilings[r.speaker] = r.targetSPL - 0.01
            banner(.warning, "\(r.speaker) came in hot", "Reading was above the prediction, so the walk stops climbing on this speaker.")
        }
        if let f = r.flag { banner(.warning, "Check that reading", f) }
        session.splWalk = w
        addLog(.step, String(format: "SPL walk: %@ step %d typed %.1f dB(%@)%@", r.speaker, r.stepIndex + 1, value, weighting.rawValue, distortion ? ", distortion heard" : ""),
               stepKey: "spl:\(r.speaker):\(r.stepIndex)")
        if r.targetSPL == SafetyLimits.baseSPL { session.basis = session.basis ?? BasisRoomTest(sampleRate: sampleRate); session.basis?.startingLevelsSPL[r.speaker] = cValue }
        saveSession()
        advanceWalk(skipSpeaker: false)
    }

    func advanceWalk(skipSpeaker: Bool) {
        guard let w = session.splWalk else { return }
        var i = splWalkIndex + 1
        if skipSpeaker, splWalkIndex < w.readings.count {
            let sp = w.readings[splWalkIndex].speaker
            while i < w.readings.count && w.readings[i].speaker == sp { i += 1 }
        }
        // Skip steps above a speaker's ceiling
        while i < w.readings.count && !w.isAllowed(speaker: w.readings[i].speaker, target: w.readings[i].targetSPL) { i += 1 }
        splWalkIndex = i
        if i >= w.readings.count {
            audio.setProgram(.silence)
            banner(.success, "SPL walk finished", "Each speaker's starting level is saved as the baseline.")
        } else {
            playCurrentWalkStep()
        }
    }

    func walkBack() {
        guard splWalkIndex > 0 else { return }
        splWalkIndex -= 1
        playCurrentWalkStep()
    }

    func walkForward() {
        guard let w = session.splWalk, splWalkIndex < w.readings.count - 1 else { return }
        splWalkIndex += 1
        playCurrentWalkStep()
    }

    func stopWalk() { audio.setProgram(.silence) }

    var splWalkDone: Bool {
        guard let w = session.splWalk else { return false }
        return Set(w.readings.filter { $0.typed != nil }.map(\.speaker)) == Set(w.speakers)
    }

    /// Output dBFS (pink RMS) that should give `spl` dB(C) at the seat for a speaker, from the walk.
    func outputFor(speaker: String, spl: Double) -> Double {
        if let w = session.splWalk, let o = w.predictedOutput(for: speaker, target: spl) { return min(o, outputCeilingDBFS) }
        return min(-30, outputCeilingDBFS)
    }

    func demoSuggestedReading() -> Double? {
        guard demoMode, let r = currentWalkReading else { return nil }
        return (virtualRoom.splFor(speaker: r.speaker, outputDBFS: r.outputDBFS) * 10).rounded() / 10
    }
}
