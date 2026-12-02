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
    case searching(Double)  // distortion search: sweeping at this SPL
    case showingCeiling(Double) // playing the found ceiling for 2 s
    case finished
}

/// One step of a speaker's distortion search.
struct DistortionRow: Identifiable, Equatable {
    var id: Double { spl }
    var spl: Double
    var thdPercent: Double?
    var compressionDB: Double
    var distorted: Bool
}

extension AppModel {
    /// Per speaker: the quiet end, the 70 dB base, and the loud end (the hard ceiling). All confirmed on the real meter.
    static let quickTargets: [Double] = [60, SafetyLimits.baseSPL]
    static let searchLevels: [Double] = [72, 74, 76, 78, 80]
    static let holdSecondsAtTop = 2
    /// Seconds the level must sit right (or after your last Up/Down click) before it confirms itself and moves on.
    static let autoConfirmSeconds = 2.0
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
        useFastMeterForQuick(true)
        startQuickSpeaker()
    }

    func startQuickSpeaker() {
        quickTask?.cancel()
        guard let sp = quickSpeaker, let ch = rig.speakerOutputs[sp.name] else {
            stopPink(); quickPhase = .finished
            useFastMeterForQuick(false)
            finishQuickWithMatchedLevel()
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
        quickAutoConfirmAt = nil
        quickPhase = .ramping
        addLog(.step, String(format: "Quick level: %@ ramping toward %.0f dB", quickSpeaker?.name ?? "", quickTarget))
        quickTask = Task { [weak self] in await self?.quickLoop() }
    }

    /// Ramps up (big steps far from 70, small steps near it), then keeps watching for the amp-knob / fine stage.
    /// Fast level finder (about 5 s per step): climb in 3 dB jumps until the mic clearly hears the speaker,
    /// then calculate the needed level from that reading and jump straight there, settle briefly (fast meter),
    /// correct once if needed. Within ±1 dB is done. The 80 dB check creeps its last 2 dB.
    private func quickLoop() async {
        let tick: UInt64 = demoMode ? 60_000_000 : 120_000_000
        let settleTicks = demoMode ? 3 : 5             // ~0.6 s on the fast meter
        var corrections = 0
        while !Task.isCancelled {
            try? await Task.sleep(nanoseconds: tick)
            if Task.isCancelled { return }
            guard quickPhase == .ramping else {
                if case .needsAmp = quickPhase, let m = quickMicSPL, abs(quickTarget - m) <= 1.5 { enterFine() }
                // Sat on the right level (or the distortion-limited level) long enough: confirm and move on.
                if quickPhase == .fine, let at = quickAutoConfirmAt, Date() >= at { quickAutoConfirmAt = nil; quickGood(); return }
                continue
            }
            guard let mic = quickMicSPL else { continue }
            let atTop = quickTarget >= SafetyLimits.hardCeilingSPL
            if mic > SafetyLimits.hardCeilingSPL + 0.75 { setPinkQuiet(pinkLevelDBFS - 3); continue }
            let gap = quickTarget - mic
            // 1. Far away (or still in the room noise): fast 3 dB jumps.
            if gap > 12 {
                if pinkLevelDBFS >= pinkMaxDBFS - 0.01 { quickPhase = .needsAmp(gap); continue }
                setPinkQuiet(pinkLevelDBFS + 3)
                continue
            }
            // 2. Close: average a few settled readings, then jump by exactly what's missing.
            var readings: [Double] = []
            for _ in 0..<settleTicks {
                try? await Task.sleep(nanoseconds: tick)
                if let m = quickMicSPL { readings.append(m) }
            }
            if Task.isCancelled || readings.isEmpty { continue }
            let avg = readings.reduce(0, +) / Double(readings.count)
            let miss = quickTarget - avg
            if abs(miss) <= 1.0 || corrections >= 4 {
                if atTop { await holdAtTop() } else { enterFine() }
                continue
            }
            if miss > 0 && pinkLevelDBFS >= pinkMaxDBFS - 0.01 { quickPhase = .needsAmp(miss); continue }
            // At the loud end, never jump onto 80: land 2 dB under, then small steps.
            let jump = atTop ? (miss > 2.5 ? miss - 2 : min(miss, 0.75)) : miss
            setPinkQuiet(pinkLevelDBFS + jump)
            corrections += 1
        }
    }

    /// Holds the loud end steady for a few seconds so a real meter (Slow) settles, then asks for confirmation.
    private func holdAtTop() async {
        for left in stride(from: Self.holdSecondsAtTop, through: 1, by: -1) {
            if Task.isCancelled { return }
            quickPhase = .holding(left)
            try? await Task.sleep(nanoseconds: demoMode ? 300_000_000 : 1_000_000_000)
            if quickHeardDistortion { break }
        }
        quickPhase = .fine
        // No distortion reported during the hold: clean, move on. (Distortion: quickDistortion set the timer.)
        quickAutoConfirmAt = quickHeardDistortion ? (quickAutoConfirmAt ?? Date().addingTimeInterval(Self.autoConfirmSeconds)) : Date()
    }

    func enterFine() {
        quickPhase = .fine
        quickAutoConfirmAt = Date().addingTimeInterval(Self.autoConfirmSeconds)
    }

    /// Fine-tune against the real meter.
    func quickNudge(_ db: Double) {
        quickLastUserNudge = Date()
        quickUserAdjustedStep = true
        // Restart the 2-second auto-confirm from this click.
        quickAutoConfirmAt = Date().addingTimeInterval(Self.autoConfirmSeconds)
        if quickPhase == .ramping { quickTask?.cancel(); quickPhase = .fine; quickTask = Task { [weak self] in await self?.quickLoop() } }
        if case .holding = quickPhase { quickPhase = .fine }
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
        // Sit on the lowered level for 2 seconds, then save it as this speaker's limit and move on.
        quickAutoConfirmAt = Date().addingTimeInterval(Self.autoConfirmSeconds)
        if case .holding = quickPhase {} else { quickPhase = .fine }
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
            // 60 and 70 set: now find where this speaker starts to distort.
            startDistortionSearch(sp)
        }
    }

    // MARK: Distortion search (finds each speaker's hard ceiling by itself)

    /// Short sweeps at 72 → 80 dB. Distortion = harmonic distortion jumps (over 3 %, or 3× the clean baseline)
    /// or the speaker compresses (gets more than 1.5 dB less loud than it should). The last clean level is its
    /// hard ceiling. Running out of amp power also ends the search.
    func startDistortionSearch(_ sp: Speaker) {
        quickTask?.cancel()
        stopPink()
        distortionRows[sp.name] = []
        outOfPower.remove(sp.name)
        quickTask = Task { [weak self] in await self?.distortionSearch(sp) }
    }

    private func distortionSearch(_ sp: Speaker) async {
        guard let w = session.splWalk else { return }
        let sweepLen = demoMode ? 1.0 : 2.0
        var ceiling = SafetyLimits.baseSPL
        var reason = "clean all the way to \(Int(SafetyLimits.hardCeilingSPL)) dB"
        var baselineTHD: Double?
        var baselineLevel: Double?
        do {
            quickPhase = .searching(SafetyLimits.baseSPL)
            guard let out70 = w.predictedOutput(for: sp.name, target: SafetyLimits.baseSPL) else { return }
            let base = try await measure([sp], settings: [:], pass: 0, tag: "distortion-70", targetSPL: SafetyLimits.baseSPL,
                                         levelOverrideDBFS: out70 + 3, sweepSeconds: sweepLen)
            baselineTHD = base.thdPercent
            baselineLevel = base.response.averageLevel(from: 200, to: 2000)
            var found = false
            for target in Self.searchLevels {
                if Task.isCancelled { return }
                quickPhase = .searching(target)
                guard let out = w.predictedOutput(for: sp.name, target: target), out <= pinkMax(for: sp.name) else {
                    reason = "out of amp power above \(Int(ceiling)) dB"; found = true
                    outOfPower.insert(sp.name)
                    break
                }
                let m = try await measure([sp], settings: [:], pass: 0, tag: "distortion-\(Int(target))", targetSPL: target,
                                          levelOverrideDBFS: out + 3, sweepSeconds: sweepLen)
                let gain = m.response.averageLevel(from: 200, to: 2000) - (baselineLevel ?? 0)
                let compression = (target - SafetyLimits.baseSPL) - gain
                let thd = m.thdPercent
                let thdBad = thd.map { $0 > max(3, 3 * (baselineTHD ?? 1)) } ?? false
                let distorted = thdBad || compression > 1.5
                distortionRows[sp.name, default: []].append(DistortionRow(spl: target, thdPercent: thd, compressionDB: compression, distorted: distorted))
                addLog(.sweep, String(format: "Distortion search %@ %.0f dB: THD %.1f%%, compression %.1f dB%@", sp.name, target, thd ?? -1, compression, distorted ? "  DISTORTED" : ""))
                if distorted {
                    reason = thdBad ? String(format: "distortion %.0f%% at %.0f dB", thd ?? 0, target) : String(format: "compressing %.1f dB at %.0f dB", compression, target)
                    found = true; break
                }
                ceiling = target
            }
            if !found { reason = "clean all the way to \(Int(SafetyLimits.hardCeilingSPL)) dB" }
        } catch {
            // A safety stop (clipping, runaway level) during the search also marks the limit.
            reason = "stopped: \(error.localizedDescription)"
        }
        session.splWalk?.ceilings[sp.name] = ceiling
        cleanCeilings[sp.name] = ceiling
        addLog(.change, String(format: "%@ hard ceiling %.0f dB (%@)", sp.name, ceiling, reason), stepKey: "ceiling:\(sp.name)")
        // Sit on the ceiling for 2 seconds so you can hear it, then move on.
        if let out = session.splWalk?.predictedOutput(for: sp.name, target: ceiling), let ch = rig.speakerOutputs[sp.name] {
            quickPhase = .showingCeiling(ceiling)
            quickCeilingReason = reason
            startPink(channel: ch, startDBFS: out - 3, targetSPL: ceiling, maxDBFS: out)
            setPinkQuiet(out)
            try? await Task.sleep(nanoseconds: demoMode ? 600_000_000 : 2_000_000_000)
        }
        setPinkQuiet(SafetyLimits.firstStepDBFS)
        saveSession()
        quickIndex += 1
        startQuickSpeaker()
    }

    /// After every speaker: the mains set one matched level that every speaker gets set to.
    func finishQuickWithMatchedLevel() {
        let primary = rig.layout.speakers.filter(\.isPrimary).map(\.name)
        let level = SPLWalkPlan.matchedLevel(ceilings: cleanCeilings, primary: primary)
        session.splWalk?.matchedLevelSPL = level
        let short = cleanCeilings.filter { $0.value < level }.map(\.key).sorted()
        addLog(.change, String(format: "Matched system level %.0f dB (set by the mains)%@", level, short.isEmpty ? "" : "; can't quite reach it: " + short.joined(separator: ", ")))
        banner(short.isEmpty ? .success : .warning, String(format: "Every speaker matched at %.0f dB", level),
               short.isEmpty ? "Sweeps and tests use this level." : "\(short.joined(separator: ", ")) can't quite reach it and will play as close as they can.")
        saveSession()
    }

    func quickSkip() { quickIndex += 1; startQuickSpeaker() }

    func stopQuickLevel() {
        useFastMeterForQuick(false)
        quickTask?.cancel()
        stopPink()
        quickPhase = .idle
    }

    func useFastMeterForQuick(_ on: Bool) {
        if on { if savedTimeConstant == nil { savedTimeConstant = splTimeConstant }; splTimeConstant = .fast }
        else if let t = savedTimeConstant { splTimeConstant = t; savedTimeConstant = nil }
    }

    /// Level change without the "that's the limit" banner (used by automatic ramps).
    func setPinkQuiet(_ level: Double) {
        let new = level.clamped(-90, pinkMaxDBFS)
        pinkLevelDBFS = new
        if !demoMode { audio.setPinkLevel(new) }
    }
}
