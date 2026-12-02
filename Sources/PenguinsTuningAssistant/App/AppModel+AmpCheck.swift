import SwiftUI
import TuningCore

/// One speaker's amp advice from the survey.
struct AmpSurveyResult: Identifiable, Equatable {
    var id: String { speaker }
    var speaker: String
    /// dB to turn this speaker's amp channel (positive = up). 0 = leave it.
    var changeDB: Double
    /// Mic reading at the reference level during the survey.
    var micAtReference: Double?
    var note: String
    var muchQuieter = false
    var needsChange: Bool { abs(changeDB) >= 1 }
}

enum AmpPhase: Equatable {
    case idle, surveying(String), surveyDone, adjusting, done
}

/// Amp check: one quick survey of every speaker, one list of amp changes, then a full-window screen to make each
/// change from across the room, with the calibrated mic as the trusted reference.
///
/// Reference: each speaker should read 70 dB at a digital level 3 dB under the app's output limit, which
/// leaves 3 dB of headroom for fine level setting later. Nothing in the survey goes above 70 dB.
extension AppModel {
    static let ampTarget = SafetyLimits.baseSPL
    static let ampHeadroomDB = 3.0
    static let ampBand: ClosedRange<Double> = 69...71

    var ampReferenceDBFS: Double { min(Self.pinkAbsoluteMax, outputCeilingDBFS - PinkNoiseGenerator.crestFactorDB) - Self.ampHeadroomDB }
    var ampToAdjust: [AmpSurveyResult] { ampSurvey.filter(\.needsChange) }
    var ampCurrent: AmpSurveyResult? { ampScreenIndex < ampToAdjust.count ? ampToAdjust[ampScreenIndex] : nil }

    func demoAmpGain(_ speaker: String) -> Double { demoAmpGains[speaker] ?? demoAmpGainDB }

    /// Mic reading for a speaker right now (demo: simulated with its own amp knob).
    func ampMic(_ speaker: String) -> Double? {
        if demoMode { return pinkChannel == nil ? nil : virtualRoom.splFor(speaker: speaker, outputDBFS: pinkLevelDBFS) + demoAmpGain(speaker) }
        return pinkChannel == nil ? nil : liveSPL
    }

    private func useFastMeter(_ on: Bool) {
        if on { if savedTimeConstant == nil { savedTimeConstant = splTimeConstant }; splTimeConstant = .fast }
        else if let t = savedTimeConstant { splTimeConstant = t; savedTimeConstant = nil }
    }

    // MARK: Survey

    func startAmpSurvey() {
        guard demoMode || splOffsetDB != nil else {
            banner(.warning, "Calibrate the mics first", "Mic Setup, steps 2 and 3. The amp check uses the mic as its reference."); return
        }
        stopQuickLevel()
        ampSurvey = []
        useFastMeter(true)
        ampTask?.cancel()
        ampTask = Task { [weak self] in await self?.surveyLoop() }
    }

    private func surveyLoop() async {
        let ref = ampReferenceDBFS
        for sp in quickSpeakers {
            guard let ch = rig.speakerOutputs[sp.name] else { continue }
            if Task.isCancelled { break }
            ampPhase = .surveying(sp.displayName)
            startPink(channel: ch, startDBFS: SafetyLimits.firstStepDBFS, targetSPL: Self.ampTarget)
            var reached: Double? = nil
            // Fast ramp; never past 70 dB.
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: demoMode ? 40_000_000 : 160_000_000)
                guard let m = ampMic(sp.name) else { continue }
                if m >= Self.ampTarget - 0.5 { reached = pinkLevelDBFS; break }
                if pinkLevelDBFS >= ref - 0.01 { break }
                let gap = Self.ampTarget - m
                setPinkQuiet(min(ref, pinkLevelDBFS + (gap > 8 ? 3 : (gap > 3 ? 1.5 : 0.5))))
            }
            try? await Task.sleep(nanoseconds: demoMode ? 150_000_000 : 600_000_000) // settle
            let mic = ampMic(sp.name)
            var change = 0.0
            var note = ""
            if let lv = reached {
                // Reached 70 below the reference level: the amp could come DOWN by the spare room.
                let spare = ref - lv
                if spare > 20 { change = -(spare - 12).rounded(); note = "Very loud amp setting; turning it down lowers hiss." }
                else { note = "Fine as it is." }
            } else if let m = mic {
                change = (Self.ampTarget - m).rounded(.up)
                note = m < 45 ? "Very quiet: check this amp channel is on and connected." : "Needs more amp gain to reach 70 dB with headroom."
            } else {
                note = "No reading from the mic."
            }
            ampSurvey.append(AmpSurveyResult(speaker: sp.name, changeDB: change, micAtReference: mic, note: note))
            addLog(.step, String(format: "Amp check: %@ %@ (%@)", sp.name, change == 0 ? "no change" : String(format: "amp %+.0f dB", change), note))
            setPinkQuiet(SafetyLimits.firstStepDBFS)
        }
        // A speaker much quieter than the others at the same signal usually has a cause worth checking.
        let mics = ampSurvey.compactMap(\.micAtReference).sorted()
        if mics.count >= 3 {
            let median = mics[mics.count / 2]
            for i in ampSurvey.indices {
                if let m = ampSurvey[i].micAtReference, median - m >= 10 {
                    ampSurvey[i].note = String(format: "%.0f dB quieter than the others. Check: its amp gain/bridge switch, the interface output trim, the Nexia output level, the speaker wire and ohm tap, and the drivers (a blown tweeter or woofer).", median - m)
                    ampSurvey[i].muchQuieter = true
                }
            }
        }
        stopPink()
        useFastMeter(false)
        ampPhase = .surveyDone
    }

    // MARK: Full-window adjust

    func startAmpAdjust() {
        guard !ampToAdjust.isEmpty else { ampPhase = .done; return }
        ampScreenIndex = 0
        ampPhase = .adjusting
        useFastMeter(true)
        playAmpReference()
    }

    private func playAmpReference() {
        ampTask?.cancel()
        guard let cur = ampCurrent, let ch = rig.speakerOutputs[cur.speaker] else { finishAmpAdjust(); return }
        ampInBandSince = nil
        // Start under the reference so a hot amp can't jump past 80; settle at the reference.
        startPink(channel: ch, startDBFS: ampReferenceDBFS - 6, targetSPL: Self.ampTarget, maxDBFS: ampReferenceDBFS)
        ampTask = Task { [weak self] in await self?.adjustLoop() }
    }

    private func adjustLoop() async {
        try? await Task.sleep(nanoseconds: 300_000_000)
        setPinkQuiet(ampReferenceDBFS)
        while !Task.isCancelled {
            try? await Task.sleep(nanoseconds: 150_000_000)
            guard let cur = ampCurrent, let m = ampMic(cur.speaker) else { continue }
            if m > SafetyLimits.hardCeilingSPL - 2 {
                // Way too loud: drop the noise until the amp comes down.
                setPinkQuiet(ampReferenceDBFS - 10)
                banner(.alert, "Too loud: turn \(cur.speaker)'s amp DOWN", "The test noise was lowered.")
                continue
            }
            if pinkLevelDBFS < ampReferenceDBFS && m < Self.ampTarget - 6 { setPinkQuiet(ampReferenceDBFS) }
            if Self.ampBand.contains(m) && pinkLevelDBFS >= ampReferenceDBFS - 0.01 {
                if ampInBandSince == nil { ampInBandSince = Date() }
                if Date().timeIntervalSince(ampInBandSince!) >= 2 { ampNext(); return }
            } else {
                ampInBandSince = nil
            }
        }
    }

    /// How far the amp still has to move for the current speaker (positive = up).
    var ampRemainingDB: Double? {
        guard let cur = ampCurrent, let m = ampMic(cur.speaker) else { return nil }
        return Self.ampTarget - m - (ampReferenceDBFS - pinkLevelDBFS)
    }

    func ampNext() {
        if let cur = ampCurrent { addLog(.change, String(format: "Amp check: %@ amp set (mic %.1f dB at the reference level)", cur.speaker, ampMic(cur.speaker) ?? .nan)) }
        ampScreenIndex += 1
        if ampCurrent == nil { finishAmpAdjust() } else { playAmpReference() }
    }

    func finishAmpAdjust() {
        ampTask?.cancel()
        stopPink()
        useFastMeter(false)
        ampPhase = .done
        banner(.success, "Amps are set", "Next: the level set (60 / 70 / 80). It won't ask you to touch the amps again.")
    }

    func stopAmpCheck() {
        ampTask?.cancel()
        stopPink()
        useFastMeter(false)
        if ampPhase == .adjusting || { if case .surveying = ampPhase { return true }; return false }() { ampPhase = ampSurvey.isEmpty ? .idle : .surveyDone }
    }
}

// MARK: - Page 2: compensation check (how much software/DSP boost can help each amp, without clipping)

struct CompensationResult: Identifiable, Equatable {
    var id: String { speaker }
    var speaker: String
    var targetSPL: Double
    /// Extra digital level above the normal limit this speaker needs to reach the target (dB).
    var neededDB: Double
    /// Largest boost that stayed clean (no digital clipping, no amp-input distortion).
    var safeBoostDB: Double
    /// Level it reaches at the safe boost.
    var reachesSPL: Double?
    var thdPercent: Double?
    var note: String
}

extension AppModel {
    var compensationTarget: Double { session.splWalk?.matchedLevelSPL ?? SafetyLimits.baseSPL }

    func startCompensationCheck() {
        guard demoMode || splOffsetDB != nil else {
            banner(.warning, "Calibrate the mics first", "Mic Setup, steps 2 and 3."); return
        }
        stopQuickLevel()
        compensation = []
        compensationRunning = true
        ampTask?.cancel()
        ampTask = Task { [weak self] in await self?.compensationLoop() }
    }

    private func compensationLoop() async {
        let target = compensationTarget
        let normalMax = Self.pinkAbsoluteMax
        let hardMax = SafetyLimits.boostedPeakLimitDBFS - PinkNoiseGenerator.crestFactorDB   // no digital clipping
        // Temporarily open the digital headroom for the check only.
        audio.setBoostedPeak(SafetyLimits.boostedPeakLimitDBFS)
        audio.setCeiling(dBFS: SafetyLimits.boostedPeakLimitDBFS)
        defer { audio.setBoostedPeak(nil); audio.setCeiling(dBFS: outputCeilingDBFS) }
        for sp in quickSpeakers {
            guard let ch = rig.speakerOutputs[sp.name], !Task.isCancelled else { continue }
            compensationStatus = "Checking \(sp.displayName)…"
            // Ramp toward the target, allowed up to the no-clip limit.
            pinkChannel = ch
            pinkMaxDBFS = hardMax
            pinkLevelDBFS = SafetyLimits.firstStepDBFS
            if !demoMode { audio.playPink(channel: ch, levelDBFS: pinkLevelDBFS) }
            var reachedAt: Double?
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: demoMode ? 40_000_000 : 160_000_000)
                guard let m = ampMic(sp.name) else { continue }
                if m >= target - 0.5 { reachedAt = pinkLevelDBFS; break }
                if m > SafetyLimits.hardCeilingSPL || pinkLevelDBFS >= hardMax - 0.01 { break }
                let gap = target - m
                setPinkQuiet(min(hardMax, pinkLevelDBFS + (gap > 8 ? 3 : (gap > 3 ? 1.5 : 0.5))))
            }
            try? await Task.sleep(nanoseconds: demoMode ? 150_000_000 : 600_000_000)
            let micAtLevel = ampMic(sp.name)
            let level = reachedAt ?? pinkLevelDBFS
            let needed = max(0, level - normalMax)
            var safe = needed
            var thd: Double?
            var note = needed == 0 ? "No boost needed." : ""
            setPinkQuiet(SafetyLimits.firstStepDBFS)
            if needed > 0 {
                // Is the amp input clean at that boost? Short sweeps, backing off 2 dB at a time.
                var baseline: Double?
                if let b = try? await measure([sp], settings: [:], pass: 0, tag: "distortion-comp-base", targetSPL: target - 6,
                                              levelOverrideDBFS: normalMax - 6 + 3, sweepSeconds: demoMode ? 1 : 2) { baseline = b.thdPercent }
                for _ in 0..<4 {
                    if Task.isCancelled { break }
                    let out = normalMax + safe
                    let m = try? await measure([sp], settings: [:], pass: 0, tag: "distortion-comp", targetSPL: target - (needed - safe),
                                               levelOverrideDBFS: min(out + 3, SafetyLimits.boostedPeakLimitDBFS), sweepSeconds: demoMode ? 1 : 2)
                    thd = m?.thdPercent
                    let bad = thd.map { $0 > max(3, 3 * (baseline ?? 1)) } ?? false
                    if !bad || safe <= 0 { break }
                    safe = max(0, safe - 2)
                }
                note = safe >= needed ? "A software boost gets it all the way." : (safe > 0 ? "Partly: more would distort the amp input." : "Any boost distorts: needs more amp, not more signal.")
            }
            let reach: Double? = micAtLevel.map { $0 - (needed - safe) }
            compensation.append(CompensationResult(speaker: sp.name, targetSPL: target, neededDB: needed.rounded(), safeBoostDB: safe.rounded(.down),
                                                   reachesSPL: reach, thdPercent: thd, note: note))
            addLog(.step, String(format: "Compensation %@: needs +%.0f dB, safe +%.0f dB, reaches %.1f dB", sp.name, needed, safe, reach ?? .nan))
        }
        stopPink()
        compensationStatus = ""
        compensationRunning = false
    }

    /// Applies suggested boosts (after the user confirmed).
    func applyCompensation(_ rows: [CompensationResult]) {
        var map = rig.outputBoostDB ?? [:]
        for r in rows where r.safeBoostDB > 0 { map[r.speaker] = r.safeBoostDB }
        rig.outputBoostDB = map
        saveRigProfiles()
        let list = rows.filter { $0.safeBoostDB > 0 }.map { String(format: "%@ +%.0f", $0.speaker, $0.safeBoostDB) }.joined(separator: ", ")
        addLog(.change, "Conscious decision: software boost applied: \(list)")
        banner(.warning, "Software boost applied", list)
    }
}
