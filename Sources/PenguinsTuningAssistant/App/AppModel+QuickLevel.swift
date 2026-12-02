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
    case fine               // near target: user fine-tunes against the real meter
    case finished
}

extension AppModel {
    static let quickTarget = SafetyLimits.baseSPL
    static let quickBand: ClosedRange<Double> = 68...72

    var quickSpeakers: [Speaker] { activeSpeakers.filter { rig.speakerOutputs[$0.name] != nil } }
    var quickSpeaker: Speaker? { quickIndex < quickSpeakers.count ? quickSpeakers[quickIndex] : nil }

    /// What the seat mic hears right now (demo: simulated room plus the simulated amp knob).
    var quickMicSPL: Double? {
        if demoMode, let sp = quickSpeaker, pinkChannel != nil {
            return virtualRoom.splFor(speaker: sp.name, outputDBFS: pinkLevelDBFS) + demoAmpGainDB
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
        startPink(channel: ch, startDBFS: SafetyLimits.firstStepDBFS, targetSPL: Self.quickTarget)
        quickPhase = .ramping
        addLog(.step, "Quick level: \(sp.name) ramping toward 70 dB")
        quickTask = Task { [weak self] in await self?.quickLoop() }
    }

    /// Ramps up (big steps far from 70, small steps near it), then keeps watching for the amp-knob / fine stage.
    private func quickLoop() async {
        while !Task.isCancelled {
            try? await Task.sleep(nanoseconds: demoMode ? 80_000_000 : 250_000_000)
            if Task.isCancelled { return }
            guard let mic = quickMicSPL else { continue }
            // Hard ceiling: back off at once.
            if mic > SafetyLimits.hardCeilingSPL + 0.5 {
                setPinkQuiet(pinkLevelDBFS - 6)
                banner(.alert, "Over \(Int(SafetyLimits.hardCeilingSPL)) dB", "Backed off 6 dB. Turn the amp down a little.")
                continue
            }
            let gap = Self.quickTarget - mic
            switch quickPhase {
            case .ramping:
                if gap <= 0.3 { quickPhase = .fine; continue }
                if pinkLevelDBFS >= pinkMaxDBFS - 0.01 { quickPhase = .needsAmp(gap); continue }
                // Faster when far away; the Slow meter lags, so slow down as it closes in.
                let step = gap > 10 ? 2.0 : (gap > 4 ? 1.0 : (gap > 1.5 ? 0.5 : 0.25))
                if !demoMode && gap <= 4 { try? await Task.sleep(nanoseconds: 350_000_000) }
                setPinkQuiet(pinkLevelDBFS + step)
            case .needsAmp:
                // The user is turning the amp knob; follow the mic live.
                if abs(gap) <= 1.5 { quickPhase = .fine } else { quickPhase = .needsAmp(gap) }
            case .fine, .idle, .finished:
                continue
            }
        }
    }

    /// Fine-tune against the real meter.
    func quickNudge(_ db: Double) {
        if quickPhase == .ramping { quickTask?.cancel(); quickPhase = .fine; quickTask = Task { [weak self] in await self?.quickLoop() } }
        if db > 0, let m = quickMicSPL, m + db > SafetyLimits.hardCeilingSPL {
            banner(.warning, "That would pass \(Int(SafetyLimits.hardCeilingSPL)) dB", "Not going higher.")
            return
        }
        if db > 0 && pinkLevelDBFS >= pinkMaxDBFS - 0.01 {
            if let m = quickMicSPL { quickPhase = .needsAmp(Self.quickTarget - m) }
            return
        }
        setPinkQuiet(pinkLevelDBFS + db)
    }

    /// The user's real meter reads 70: save this speaker's level and move on.
    func quickGood() {
        guard let sp = quickSpeaker, var w = session.splWalk else { return }
        let mic = quickMicSPL
        if let i = w.readings.firstIndex(where: { $0.speaker == sp.name && $0.targetSPL == Self.quickTarget }) {
            w.readings[i].outputDBFS = pinkLevelDBFS
            w.readings[i].typed = Self.quickTarget        // the user confirmed their meter reads 70
            w.readings[i].weighting = .c
            w.readings[i].micReadingSPL = mic
        }
        session.splWalk = w
        session.basis = session.basis ?? BasisRoomTest(sampleRate: sampleRate)
        session.basis?.startingLevelsSPL[sp.name] = Self.quickTarget
        addLog(.step, String(format: "Quick level: %@ = 70 dB on the meter at %.1f dBFS (mic read %.1f)", sp.name, pinkLevelDBFS, mic ?? .nan),
               stepKey: "quick:\(sp.name)")
        saveSession()
        quickIndex += 1
        startQuickSpeaker()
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
