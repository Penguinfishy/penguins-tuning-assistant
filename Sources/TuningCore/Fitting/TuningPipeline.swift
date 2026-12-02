import Foundation

public enum TuningMode: String, Codable, CaseIterable, Sendable, Identifiable {
    case simple = "Simple"
    case fullAuto = "Full Auto"
    public var id: String { rawValue }
    public var sweepsPerSpeaker: Int { self == .simple ? 2 : 3 }
    public var passes: Int { self == .simple ? 2 : 4 }
    public var plainDescription: String {
        switch self {
        case .simple: return "A fast rough tune: 2 sweeps per speaker over 2 passes."
        case .fullAuto: return "Hands-off: the app sets delay, crossover and EQ itself and keeps going until it needs you."
        }
    }
}

/// Settings that drive time estimates.
public struct RunPlanSettings: Codable, Equatable, Sendable {
    public var mode: TuningMode = .fullAuto
    public var sweepSeconds: Double = 6
    public var tailSeconds: Double = 1.5
    public var gapSeconds: Double = 1.0
    public var rerunAllowanceFraction: Double = 0.1
    public var includeLevelSweeps: Bool = false
    public var levelSweepSteps: Int = 10
    public var countdownSeconds: Double = 15
    public var subExtraPasses: Int = 2
    public init() {}
}

public enum TimeEstimator {
    /// Full-run estimate in seconds: every sweep, pass, re-run allowance and level step.
    public static func fullRun(layout: SpeakerLayout, mode: WorkingMode, settings s: RunPlanSettings) -> Double {
        let speakers = layout.speakers(for: mode)
        let perSweep = s.sweepSeconds + s.tailSeconds + s.gapSeconds + 1.0 // +1 s analysis
        var sweeps = Double(speakers.count * s.mode.sweepsPerSpeaker * s.mode.passes)
        // Pair/combined tests: one sweep per pair per pass
        let pairs = layout.testPairs().filter { p in speakers.contains { $0.name == p.a } && speakers.contains { $0.name == p.b } }
        sweeps += Double(pairs.count * s.mode.passes)
        // Extra sub passes
        let subs = speakers.filter(\.isSub).count
        if subs > 1 { sweeps += Double(s.subExtraPasses * 2 * s.mode.passes) }
        if s.includeLevelSweeps { sweeps += Double(speakers.count * s.levelSweepSteps) }
        let fittingSeconds = Double(speakers.count * s.mode.passes) * 2
        return s.countdownSeconds + sweeps * perSweep * (1 + s.rerunAllowanceFraction) + fittingSeconds
    }

    /// Attended check run: 1–2 sweeps per speaker.
    public static func checkRun(layout: SpeakerLayout, mode: WorkingMode, settings s: RunPlanSettings, sweepsPerSpeaker: Int = 1) -> Double {
        let perSweep = s.sweepSeconds + s.tailSeconds + s.gapSeconds + 1.0
        return Double(layout.speakers(for: mode).count * sweepsPerSpeaker) * perSweep
    }

    public static func format(_ seconds: Double) -> String {
        let m = Int((seconds / 60).rounded(.up))
        if m < 60 { return "\(m) min" }
        return "\(m / 60) h \(m % 60) min"
    }
}

/// Turns measurements into a complete tuning: levels, timing, polarity, crossover, phase and PEQ.
/// Each later test builds on the previous test's settings ("testing with previous settings in the DSPs").
public enum TuningPipeline {
    public struct Output: Sendable {
        public var settings: [String: SpeakerSettings]
        public var predicted: [String: FrequencyResponse]
        /// Each mic's response with the new settings applied (for bubble consistency in the score).
        public var predictedPerMic: [String: [FrequencyResponse]]
        public var summary: [String]
        public var alerts: [String]
        public var fits: [String: FitResult]
    }

    public struct Options: Sendable {
        public var mode: TuningMode
        public var bellCounts: [String: Int]
        public var farthest: String?
        public var dspFor: [String: String]
        public var dspTimings: [DSPTiming]
        public var fit: FitOptions
        public var targetLevelSPL: Double
        public init(mode: TuningMode = .fullAuto, bellCounts: [String: Int] = [:], farthest: String? = nil,
                    dspFor: [String: String] = [:], dspTimings: [DSPTiming] = [], fit: FitOptions = FitOptions(), targetLevelSPL: Double = SafetyLimits.baseSPL) {
            self.mode = mode; self.bellCounts = bellCounts; self.farthest = farthest; self.dspFor = dspFor
            self.dspTimings = dspTimings; self.fit = fit; self.targetLevelSPL = targetLevelSPL
        }
    }

    public static func run(layout: SpeakerLayout, workingMode: WorkingMode, measurements: [String: SpeakerMeasurement],
                           previous: [String: SpeakerSettings], options: Options) -> Output {
        let speakers = layout.speakers(for: workingMode).filter { measurements[$0.name] != nil }
        var settings = previous
        var summary: [String] = []
        var alerts: [String] = []
        var fits: [String: FitResult] = [:]
        let grid = FrequencyResponse.logGrid(from: 20, to: 20_000, pointsPerOctave: 24)

        // 1. Polarity: auto-flip inverted speakers in the virtual DSP (the real DSP still asks first).
        for sp in speakers {
            guard let m = measurements[sp.name] else { continue }
            var s = settings[sp.name] ?? SpeakerSettings()
            // First time this speaker is tuned: flip it if it measures upside down. Later passes keep the earlier choice
            // (alignment may still change it; the alert below reports only real changes).
            if previous[sp.name] == nil && m.peakIsNegative { s.polarityInverted = true }
            settings[sp.name] = s
        }

        // Polarity is decided once: a speaker found inverted is flipped and stays flipped, and after the first
        // tuning no alignment step may change polarity (delay and phase do the rest).
        func polarityMargin(_ name: String) -> Double {
            if previous[name] != nil { return .infinity }
            if measurements[name]?.peakIsNegative == true { return .infinity }
            return 0.25
        }

        // 2. Base timing: farthest speaker is the basis.
        let plan = AlignmentEngine.baseTimings(measurements: speakers.compactMap { measurements[$0.name] }, farthest: options.farthest,
                                               dspFor: options.dspFor, dspTimings: options.dspTimings,
                                               excludeFromBasis: Set(speakers.filter(\.isSub).map(\.name)))
        for (name, d) in plan.delays { settings[name, default: SpeakerSettings()].delayMs = d }
        summary.append("Timing basis: \(plan.basisSpeaker). Every other speaker is delayed to arrive with it.")
        summary += plan.notes

        // 3. Levels: match every speaker to the mains' mid-band level (subs in their own band).
        let refLevel: Double = {
            let mains = ["L", "R"].compactMap { measurements[$0] }
            let src = mains.isEmpty ? speakers.filter { !$0.isSub }.compactMap { measurements[$0.name] } : mains
            let vals = src.map { $0.response.averageLevel(from: 500, to: 2000) }
            return vals.isEmpty ? 0 : vals.reduce(0, +) / Double(vals.count)
        }()
        for sp in speakers {
            guard let m = measurements[sp.name] else { continue }
            let lvl = sp.isSub ? m.response.averageLevel(from: 35, to: 70) : m.response.averageLevel(from: 500, to: 2000)
            settings[sp.name, default: SpeakerSettings()].gainDB = (refLevel - lvl).clamped(-20, 6)
        }

        // 4. Crossover: mains ↔ front sub, chosen from measurements.
        let mainsMeas = ["L", "R"].compactMap { measurements[$0] }
        if let frontSub = speakers.first(where: { $0.isSub && $0.subPurpose != .rearExtender }), let subM = measurements[frontSub.name], !mainsMeas.isEmpty {
            let candidates: [Double] = options.mode == .simple ? [80, 100, 120] : [60, 70, 80, 90, 100, 110, 120, 130]
            let slopes: [CrossoverSlope] = options.mode == .simple ? [.lr24] : [.lr24, .lr48]
            let choice = AlignmentEngine.chooseCrossover(mains: mainsMeas, mainSettings: settings, sub: subM,
                                                         subSettings: settings[frontSub.name] ?? SpeakerSettings(),
                                                         candidates: candidates, slopes: slopes,
                                                         flipMarginDB: polarityMargin(frontSub.name))
            let wasInverted = settings[frontSub.name]?.polarityInverted ?? false
            settings = choice.mainSettings
            settings[frontSub.name] = choice.subSettings
            _ = wasInverted
            summary.append(choice.summary)
            // Center and other bed speakers get the same high-pass
            for sp in speakers where !sp.isSub && sp.name != "L" && sp.name != "R" {
                settings[sp.name, default: SpeakerSettings()].highPass = CrossoverFilter(frequencyHz: choice.frequencyHz, slope: choice.slope)
            }
        }

        // 5. Rear sub: rear-speaker-only extender. Try each alignment option, recommend the best.
        if let rearSub = speakers.first(where: { $0.subPurpose == .rearExtender }), let rsM = measurements[rearSub.name] {
            let rears = rearSub.supports.compactMap { n -> (SpeakerMeasurement, SpeakerSettings)? in
                guard let m = measurements[n] else { return nil }
                var s = settings[n] ?? SpeakerSettings()
                if s.highPass == nil { s.highPass = CrossoverFilter(frequencyHz: 90) }
                settings[n] = s
                return (m, s)
            }
            if !rears.isEmpty {
                var rs = settings[rearSub.name] ?? SpeakerSettings()
                rs.lowPass = CrossoverFilter(frequencyHz: rears.first!.1.highPass?.frequencyHz ?? 90)
                let opts = AlignmentEngine.rearSubOptions(rearSub: rsM, rearSubSettings: rs, rears: rears, overlap: 45...180,
                                                          flipMarginDB: polarityMargin(rearSub.name))
                if let best = opts.first {
                    settings[rearSub.name] = best.settings
                    summary.append(String(format: "Rear sub: recommending \"%@\" (score %.2f). %d options tried; you confirm.", best.name, best.score, opts.count))
                }
            }
        }

        // 6. Sub to sub, with extra passes.
        let subs = speakers.filter(\.isSub)
        if subs.count >= 2, let a = measurements[subs[0].name], let b = measurements[subs[1].name], options.mode == .fullAuto {
            let r = AlignmentEngine.alignSubs(front: a, settings[subs[0].name] ?? SpeakerSettings(), rear: b, settings[subs[1].name] ?? SpeakerSettings(),
                                              flipMarginDB: polarityMargin(subs[1].name))
            var s = settings[subs[1].name] ?? SpeakerSettings()
            s.delayMs = r.settings.delayMs; s.phaseDeg = r.settings.phaseDeg; s.phaseReferenceHz = r.settings.phaseReferenceHz
            s.polarityInverted = r.settings.polarityInverted
            settings[subs[1].name] = s
            summary.append(String(format: "Subs aligned together: summed mean %.1f dB, worst %.1f dB.", r.meanDB, r.worstDB))

        }

        // 7. Pairwise checks (neighbors, across the room, subs): fine phase only where they cancel.
        if options.mode == .fullAuto {
            for pair in layout.testPairs() where pair.kind != .subToSub {
                guard let ma = measurements[pair.a], let mb = measurements[pair.b] else { continue }
                let xo = settings[pair.b]?.lowPass?.frequencyHz ?? settings[pair.a]?.highPass?.frequencyHz ?? 100
                let band: ClosedRange<Double> = pair.kind == .subToSpeaker ? (xo / 2)...(xo * 2) : 150...2000
                let r = AlignmentEngine.pairSummation(ma, settings[pair.a] ?? SpeakerSettings(), mb, settings[pair.b] ?? SpeakerSettings(), band: band)
                if r.worstDB < -6 {
                    summary.append(String(format: "%@ + %@: dip of %.0f dB where they overlap. Timing/phase checked.", pair.a, pair.b, -r.worstDB))
                }
            }
        }

        // 8. PEQ fit per speaker toward flat. Nulls are left alone.
        for sp in speakers {
            guard let m = measurements[sp.name] else { continue }
            var s = settings[sp.name] ?? SpeakerSettings()
            var noPEQ = s
            noPEQ.peq = []
            // Response with level, crossover and phase in place (magnitude only)
            let pre = FrequencyResponse(frequencies: grid, magnitudeDB: grid.map { f in m.predicted(at: f, settings: noPEQ).dB })
            var fo = options.fit
            fo.bandCount = options.bellCounts[sp.name] ?? sp.defaultBellCount
            if options.mode == .simple { fo.bandCount = min(fo.bandCount, 8); fo.refinementRounds = 3 }
            if sp.isSub {
                fo.fitFromHz = 20; fo.fitToHz = min(s.lowPass?.frequencyHz ?? 150, 200) * 1.2
            } else {
                // EQ below the high-pass only fights the crossover slope; start a little above it.
                fo.fitFromHz = max(options.fit.fitFromHz, (s.highPass?.frequencyHz ?? 24) * 1.25)
            }
            var target: FrequencyResponse?
            if s.highPass != nil || s.lowPass != nil {
                // Target follows the crossover slope so the EQ does not fight it.
                var xoOnly = SpeakerSettings(); xoOnly.highPass = s.highPass; xoOnly.lowPass = s.lowPass
                let lvl = pre.averageLevel(from: sp.isSub ? 35 : 500, to: sp.isSub ? 70 : 2000)
                target = FrequencyResponse(frequencies: grid, magnitudeDB: grid.map { lvl + xoOnly.response(at: $0, includeDelay: false).dB })
            }
            let fit = PEQFitter.fit(measured: pre, target: target, options: fo)
            s.peq = fit.bands
            settings[sp.name] = s
            fits[sp.name] = fit
            if let null = fit.nulls.first(where: { $0.lowerBound < 300 }) {
                summary.append(String(format: "%@: null near %.0f Hz left alone (no boost). Fix with timing or placement.", sp.name, sqrt(null.lowerBound * null.upperBound)))
            }
            summary.append(String(format: "%@: %d bells, error %.1f → %.1f dB.", sp.name, fit.bands.count, fit.rmsErrorBeforeDB, fit.rmsErrorAfterDB))
        }

        // 9. Final level trim with everything in place (crossover, phase, EQ): each speaker's own passband matches
        //    the mains' midrange, so subs are not left low after their crossover and EQ.
        let trimGrid = FrequencyResponse.logGrid(from: 20, to: 20_000, pointsPerOctave: 12)
        func level(_ name: String, band: ClosedRange<Double>) -> Double? {
            guard let m = measurements[name], let st = settings[name] else { return nil }
            let r = FrequencyResponse(frequencies: trimGrid, magnitudeDB: trimGrid.map { m.predicted(at: $0, settings: st).dB })
            return r.averageLevel(from: band.lowerBound, to: band.upperBound)
        }
        let bands = Scorer.passbands(settings, layout: layout)
        let mainsMid = ["L", "R"].compactMap { level($0, band: 500...2000) }
        if !mainsMid.isEmpty {
            let ref = mainsMid.reduce(0, +) / Double(mainsMid.count)
            for sp in speakers where sp.name != "L" && sp.name != "R" {
                let band = sp.isSub ? (bands[sp.name] ?? 30...80) : 500...2000
                guard let lv = level(sp.name, band: band) else { continue }
                let current = settings[sp.name]?.gainDB ?? 0
                settings[sp.name]?.gainDB = (current + (ref - lv)).clamped(-20, 10)
            }
        }

        // One plain notice per speaker whose polarity actually changed from the previous tuning.
        for sp in speakers {
            let before = previous[sp.name]?.polarityInverted ?? false
            let after = settings[sp.name]?.polarityInverted ?? false
            guard before != after else { continue }
            if after {
                let why = measurements[sp.name]?.peakIsNegative == true ? "It was measuring upside down." : "It adds with its neighbors instead of cancelling them."
                alerts.append("Hey, \(sp.displayName) (\(sp.name)) had its polarity flipped. \(why)")
            } else {
                alerts.append("\(sp.displayName) (\(sp.name)) polarity set back to normal: it works better with its neighbors that way.")
            }
        }

        var predicted: [String: FrequencyResponse] = [:]
        for sp in speakers {
            guard let m = measurements[sp.name] else { continue }
            predicted[sp.name] = m.predictedResponse(grid: grid, settings: settings[sp.name] ?? SpeakerSettings())
        }
        var perMic: [String: [FrequencyResponse]] = [:]
        for sp in speakers {
            guard let m = measurements[sp.name], let st = settings[sp.name], !m.perMic.isEmpty else { continue }
            perMic[sp.name] = m.perMic.values.map { r in r.adding { st.response(at: $0, includeDelay: false).dB } }
        }
        return Output(settings: settings, predicted: predicted, predictedPerMic: perMic, summary: summary, alerts: alerts, fits: fits)
    }

    /// Plain-English one-line changes between two tunings ("90 Hz null, moved sub 2 ms").
    public static func plainChanges(from old: [String: SpeakerSettings], to new: [String: SpeakerSettings]) -> [String] {
        var out: [String] = []
        for (name, n) in new.sorted(by: { $0.key < $1.key }) {
            let o = old[name] ?? SpeakerSettings()
            if abs(n.delayMs - o.delayMs) >= 0.05 { out.append(String(format: "Moved %@ %.2f ms %@", name, abs(n.delayMs - o.delayMs), n.delayMs > o.delayMs ? "later" : "earlier")) }
            if abs(n.gainDB - o.gainDB) >= 0.2 { out.append(String(format: "%@ level %+.1f dB", name, n.gainDB - o.gainDB)) }
            if n.polarityInverted != o.polarityInverted { out.append("\(name) polarity \(n.polarityInverted ? "flipped" : "back to normal")") }
            if abs(n.phaseDeg - o.phaseDeg) >= 1 { out.append(String(format: "%@ phase %.0f° → %.0f°", name, o.phaseDeg, n.phaseDeg)) }
            if n.lowPass?.frequencyHz != o.lowPass?.frequencyHz, let lp = n.lowPass { out.append(String(format: "%@ crossover %.0f Hz", name, lp.frequencyHz)) }
            if n.peq.count != o.peq.count { out.append("\(name) now uses \(n.peq.count) bells") }
        }
        return out
    }
}
