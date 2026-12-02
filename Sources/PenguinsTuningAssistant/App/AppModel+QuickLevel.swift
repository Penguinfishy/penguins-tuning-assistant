import SwiftUI
import TuningCore

/// Quick level setup: the simple, sane SPL walk.
/// For each speaker the app ramps pink noise up from quiet until the calibrated mic reads 70 dB (faster when far,
/// slower when close). If the output runs out of room first, it tells you how far to turn your amp up and shows the
/// mic level moving live while you do. Then you fine-tune with ▲/▼ against your real meter and press Good.
enum QuickPhase: Equatable {
    case idle
    case ramping
    case needsAmp(Double)   // dB the amp needs to come up
    case holding(Int)       // at the loud end: holding steady so the meter settles (seconds left)
    case fine               // near target: user fine-tunes against the real meter
    case finished
}

extension AppModel {
    /// Per speaker: the quiet end, the 70 dB base, and the loud end (the hard ceiling). All confirmed on the real meter.
    static let quickTargets: [Double] = [60, SafetyLimits.baseSPL, SafetyLimits.hardCeilingSPL]
    static let holdSecondsAtTop = 4
    var quickTarget: Double { Self.quickTargets[min(quickStage, Self.quickTargets.count - 1)] }
    var quickBand: ClosedRange<Double> { (quickTarget - 2)...(quickTarget + 2) }

    var quickSpeakers: [Speaker] { activeSpeakers.filter { rig.speakerOutputs[$0.name] != nil } }
    var quickSpeaker: Speaker? { quickIndex < quickSpeakers.count ? quickSpeakers[quickIndex] : nil }

    /// What the seat mic hears right now (demo: simulated room plus the simulated amp knob).
    var quickMicSPL: Double? {
        if demoMode, let sp = quickSpeaker, pinkChannel != nil {
            return virtualRoom.splFor(speaker: sp.name, outputDBFS: pinkLevelDBFS) + demoAmpGain(sp.name)
        }
        return pinkChannel == nil ? nil : liveSPL
    }

    func startQuickLevel(from index: Int = 0) {
        guard demoMode || splOffsetDB != nil else {
            banner(.warning, "Calibrate the mics first", "Mic Setup, steps 2 and 3. The quick setup uses the mic to find 70 dB.")
            return
        }
        let names = activeSpeakers.map(\.name)
        if session.splWalk?.speakers != names { session.splWalk = SPLWalkPlan(speakers: names, meterDescription: "\(splMeterKind.rawValue) \(splMeterDescription)") }
        quickIndex = index
        startQuickSpeaker()
    }

    func startQuickSpeaker() {
        quickTask?.cancel()
        guard let sp = quickSpeaker, let ch = rig.speakerOutputs[sp.name] else {
            stopPink(); quickPhase = .finished
            banner(.success, "All speakers set to 70 dB", "Levels are saved. Next: the basis room test.")
            return
        }
        quickStage = 0
        startPink(channel: ch, startDBFS: SafetyLimits.firstStepDBFS, targetSPL: quickTarget)
        beginQuickStage()
    }

    /// Starts ramping toward the current stage's target, continuing from the current level.
    func beginQuickStage() {
        quickTask?.cancel()
        pinkTargetSPL = quickTarget
        quickUserAdjustedStep = false
        quickPhase = .ramping
        addLog(.step, String(format: "Quick level: %@ ramping toward %.0f dB", quickSpeaker?.name ?? "", quickTarget))
        quickTask = Task { [weak self] in await self?.quickLoop() }
    }

    /// Ramps up (big steps far from 70, small steps near it), then keeps watching for the amp-knob / fine stage.
    /// Ramp loop. Decisions use an AVERAGE of readings taken after the meter has settled, so one wobbly pink-noise
    /// reading can't end the ramp early. If it sits short of the target with no input from you, it ramps again.
    private func quickLoop() async {
        var history: [Double] = []          // readings since the last level change
        var lastStep = Date.distantPast
        let tick: UInt64 = demoMode ? 100_000_000 : 250_000_000
        let settle: TimeInterval = demoMode ? 0.3 : 1.2   // Slow meter lag before readings count
        while !Task.isCancelled {
            try? await Task.sleep(nanoseconds: tick)
            if Task.isCancelled { return }
            guard let mic = quickMicSPL else { continue }
            // Hard ceiling: back off at once.
            if mic > SafetyLimits.hardCeilingSPL + 0.75 {
                setPinkQuiet(pinkLevelDBFS - 3)
                history.removeAll(); lastStep = Date()
                banner(.alert, "Over \(Int(SafetyLimits.hardCeilingSPL)) dB", "Backed off 3 dB.")
                continue
            }
            if Date().timeIntervalSince(lastStep) >= settle { history.append(mic) }
            if history.count > 6 { history.removeFirst() }
            let avg = history.isEmpty ? mic : history.reduce(0, +) / Double(history.count)
            let gap = quickTarget - avg
            let atTop = quickTarget >= SafetyLimits.hardCeilingSPL
            switch quickPhase {
            case .ramping:
                // Far below: climb without waiting for the meter. Close: wait for a settled average first.
                let far = (quickTarget - mic) > 6
                if !far && history.count < 3 { continue }
                if gap <= 0.4 {
                    if atTop { await holdAtTop() } else { quickPhase = .fine }
                    continue
                }
                if pinkLevelDBFS >= pinkMaxDBFS - 0.01 { quickPhase = .needsAmp(gap); continue }
                let step = atTop && gap <= 6 ? (gap > 2 ? 0.5 : 0.25) : (gap > 10 ? 1.0 : (gap > 3 ? 0.5 : 0.25))
                setPinkQuiet(pinkLevelDBFS + min(step, max(gap, 0.25)))
                history.removeAll(); lastStep = Date()
            case .fine:
                // Sitting short of the target and you haven't adjusted recently: keep going.
                // Only if you haven't touched Up/Down on this step: your real meter outranks the mic.
                if !atTop, !quickUserAdjustedStep, history.count >= 4, gap > 1.0, Date().timeIntervalSince(quickLastUserNudge) > 4 {
                    quickPhase = .ramping
                }
            case .needsAmp:
                if abs(gap) <= 1.5 { quickPhase = .fine }
                else if pinkLevelDBFS < pinkMaxDBFS - 0.5 && gap > 0 { quickPhase = .ramping }
                else { quickPhase = .needsAmp(gap) }
            case .idle, .finished, .holding:
                continue
            }
        }
    }

    /// Holds the loud end steady for a few seconds so a real meter (Slow) settles, then asks for confirmation.
    private func holdAtTop() async {
        for left in stride(from: Self.holdSecondsAtTop, through: 1, by: -1) {
            if Task.isCancelled { return }
            quickPhase = .holding(left)
            try? await Task.sleep(nanoseconds: demoMode ? 300_000_000 : 1_000_000_000)
        }
        quickPhase = .fine
    }

    /// Fine-tune against the real meter.
    func quickNudge(_ db: Double) {
        quickLastUserNudge = Date()
        quickUserAdjustedStep = true
        if quickPhase == .ramping { quickTask?.cancel(); quickPhase = .fine; quickTask = Task { [weak self] in await self?.quickLoop() } }
        if db > 0, let m = quickMicSPL, m + db > SafetyLimits.hardCeilingSPL {
            banner(.warning, "That would pass \(Int(SafetyLimits.hardCeilingSPL)) dB", "Not going higher.")
            return
        }
        if db > 0 && pinkLevelDBFS >= pinkMaxDBFS - 0.01 {
            if let m = quickMicSPL { quickPhase = .needsAmp(quickTarget - m) }
            return
        }
        setPinkQuiet(pinkLevelDBFS + db)
    }

    /// 80 dB is a distortion check: the user heard distortion, so drop 2 dB and let them find where it's clean.
    func quickDistortion() {
        quickHeardDistortion = true
        setPinkQuiet(pinkLevelDBFS - 2)
        addLog(.flag, "Quick level: \(quickSpeaker?.name ?? "") distorts near 80 dB; lowering to find the clean level")
    }

    /// The user's real meter reads the stage's target (60 / 70), or at 80 it sounds clean: save it and move on.
    func quickGood() {
        guard let sp = quickSpeaker, var w = session.splWalk else { return }
        let mic = quickMicSPL
        let target = quickTarget
        if target >= SafetyLimits.hardCeilingSPL {
            // Distortion check. If it was lowered to sound clean, that level becomes this speaker's limit.
            let level = mic ?? target
            if quickHeardDistortion || level < target - 0.5 {
                w.ceilings[sp.name] = (level * 2).rounded(.down) / 2
                banner(.warning, "\(sp.displayName): clean up to about \(String(format: "%.1f", level)) dB", "That's its loudness limit; sweeps and tests stay under it.")
                addLog(.change, String(format: "%@ loudness limit set to %.1f dB (distortion above)", sp.name, level))
            } else {
                addLog(.step, "\(sp.name) sounds clean at 80 dB")
            }
            quickHeardDistortion = false
        }
        if let i = w.readings.firstIndex(where: { $0.speaker == sp.name && $0.targetSPL == target }), target < SafetyLimits.hardCeilingSPL || !quickHeardDistortion {
            w.readings[i].outputDBFS = pinkLevelDBFS
            w.readings[i].typed = target            // confirmed on the user's real meter
            w.readings[i].weighting = .c
            w.readings[i].micReadingSPL = mic
        }
        session.splWalk = w
        if target == SafetyLimits.baseSPL {
            session.basis = session.basis ?? BasisRoomTest(sampleRate: sampleRate)
            session.basis?.startingLevelsSPL[sp.name] = target
        }
        addLog(.step, String(format: "Quick level: %@ = %.0f dB on the meter at %.1f dBFS (mic read %.1f)", sp.name, target, pinkLevelDBFS, mic ?? .nan),
               stepKey: "quick:\(sp.name):\(Int(target))")
        saveSession()
        if quickStage + 1 < Self.quickTargets.count {
            quickStage += 1
            beginQuickStage()
        } else {
            // Back down before switching speakers.
            setPinkQuiet(SafetyLimits.firstStepDBFS)
            quickIndex += 1
            startQuickSpeaker()
        }
    }

    func quickSkip() { quickIndex += 1; startQuickSpeaker() }

    func stopQuickLevel() {
        quickTask?.cancel()
        stopPink()
        quickPhase = .idle
    }

    /// Level change without the "that's the limit" banner (used by automatic ramps).
    func setPinkQuiet(_ level: Double) {
        let new = level.clamped(-90, pinkMaxDBFS)
        pinkLevelDBFS = new
        if !demoMode { audio.setPinkLevel(new) }
    }
}
