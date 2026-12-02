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
