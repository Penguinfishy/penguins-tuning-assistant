import Foundation

/// One typed reading in the SPL walk-through.
public struct SPLReading: Codable, Equatable, Sendable, Identifiable {
    public var id: String { "\(speaker)#\(stepIndex)" }
    public var speaker: String
    public var stepIndex: Int
    public var targetSPL: Double
    public var outputDBFS: Double
    public var typed: Double?
    public var weighting: SPLWeighting
    public var distortionHeard: Bool
    public var micReadingSPL: Double?
    public var flag: String?

    /// The typed reading converted to the internal C reference.
    public var asC: (value: Double, isEstimate: Bool)? {
        guard let t = typed else { return nil }
        return WeightingCurves.toC(reading: t, weighting: weighting)
    }
}

/// Learns the output→SPL slope per speaker and predicts the next step so the walk never overshoots 85 dB.
public struct SPLWalkPlan: Codable, Equatable, Sendable {
    public var speakers: [String]
    public var targets: [Double]
    public var readings: [SPLReading]
    public var meterDescription: String
    /// Per-speaker hard ceiling (found by the distortion search, or by ear). Never stepped above.
    public var ceilings: [String: Double]
    /// One level every speaker is set to so they all sound the same. Set by the mains' clean ceilings
    /// (capped at 70, never below 60). nil until the distortion search has run.
    public var matchedLevelSPL: Double?

    /// Mains (L, R, front sub) set the matched level: their lowest clean ceiling minus headroom.
    public static func matchedLevel(ceilings: [String: Double], primary: [String], headroomDB: Double = 3) -> Double {
        let mains = primary.compactMap { ceilings[$0] }
        guard let weakest = mains.min() else { return SafetyLimits.baseSPL }
        return (weakest - headroomDB).clamped(60, SafetyLimits.baseSPL)
    }

    /// Default: a quiet probe step first (fixed low output, to learn the speaker), then the 70 dB base, then up to the ceiling.
    /// The 60 → 85 dB level-dependence test lives elsewhere.
    /// 60 and 65 are set and confirmed by hand; from 70 the app ramps itself, in smaller steps the louder it gets.
    public static let defaultTargets: [Double] = [60, 65, 70, 73, 75.5, 77.5, 79, 80]

    public enum StepKind: Equatable, Sendable {
        case manualQuiet      // 60: turn up by hand until the meter reads it; meter reading required
        case confirm          // 65: app plays its prediction; confirm with the meter (or accept the mic)
        case rampAndConfirm   // 70: app ramps itself up to it; confirm with the meter
        case auto             // above 70: app ramps and records the mic by itself
        case autoTopCheck     // the top (80): app ramps; check the real meter at the loud extreme
    }

    public func kind(of r: SPLReading) -> StepKind {
        if r.targetSPL <= 60 { return .manualQuiet }
        if r.targetSPL < SafetyLimits.baseSPL { return .confirm }
        if r.targetSPL == SafetyLimits.baseSPL { return .rampAndConfirm }
        let top = readings(for: r.speaker).map(\.targetSPL).max() ?? r.targetSPL
        return r.targetSPL >= top ? .autoTopCheck : .auto
    }

    /// Mic correction from the steps where both the real meter and the mic were read (the quiet and loud ends):
    /// meter − mic, interpolated by level and clamped, so the mic can stand in for the meter in between.
    public func micCompensation(atSPL spl: Double) -> Double {
        let pts = readings.compactMap { r -> (Double, Double)? in
            guard let c = r.asC?.value, let m = r.micReadingSPL else { return nil }
            return (c, c - m)
        }.sorted { $0.0 < $1.0 }
        guard let first = pts.first, let last = pts.last else { return 0 }
        if pts.count == 1 || last.0 - first.0 < 3 { return (pts.map(\.1).reduce(0, +) / Double(pts.count)).clamped(-6, 6) }
        let t = ((spl - first.0) / (last.0 - first.0)).clamped(0, 1)
        return (first.1 + t * (last.1 - first.1)).clamped(-6, 6)
    }

    /// The level to use for a step: the meter reading if typed, otherwise the mic reading corrected toward the meter.
    public func value(of r: SPLReading) -> Double? {
        if let c = r.asC?.value { return c }
        guard let m = r.micReadingSPL else { return nil }
        return m + micCompensation(atSPL: m)
    }
    public static let probeTarget: Double = 60

    public init(speakers: [String], targets: [Double] = SPLWalkPlan.defaultTargets, meterDescription: String = "") {
        self.speakers = speakers
        self.targets = targets.filter { $0 <= SafetyLimits.hardCeilingSPL }
        self.meterDescription = meterDescription
        self.ceilings = [:]
        readings = []
        for s in speakers {
            for (i, t) in self.targets.enumerated() {
                readings.append(SPLReading(speaker: s, stepIndex: i, targetSPL: t, outputDBFS: SafetyLimits.firstStepDBFS,
                                           typed: nil, weighting: .c, distortionHeard: false))
            }
        }
    }

    public func readings(for speaker: String) -> [SPLReading] { readings.filter { $0.speaker == speaker } }

    /// Least-squares fit of SPL(C) vs output dBFS for a speaker. Slope defaults to 1 dB/dB until two readings exist.
    public func fit(for speaker: String) -> (slope: Double, intercept: Double)? {
        let pts = readings(for: speaker).compactMap { r -> (Double, Double)? in
            guard let c = value(of: r) else { return nil }
            return (r.outputDBFS, c)
        }
        guard let first = pts.first else { return nil }
        if pts.count == 1 { return (1, first.1 - first.0) }
        let n = Double(pts.count)
        let mx = pts.map(\.0).reduce(0, +) / n, my = pts.map(\.1).reduce(0, +) / n
        let sxx = pts.reduce(0) { $0 + ($1.0 - mx) * ($1.0 - mx) }
        let sxy = pts.reduce(0) { $0 + ($1.0 - mx) * ($1.1 - my) }
        let slope = sxx > 0 ? (sxy / sxx).clamped(0.3, 1.5) : 1
        return (slope, my - slope * mx)
    }

    /// Output setting for a target SPL. Treated as a limit: the step never goes above it.
    /// Uses the steeper of the fitted slope and 1 dB/dB, so a speaker that tracks badly is approached cautiously.
    public func predictedOutput(for speaker: String, target: Double) -> Double? {
        guard let f = fit(for: speaker) else { return nil }
        let slope = max(f.slope, 1.0)
        // Anchor on the last reading to avoid extrapolating the intercept
        guard let last = readings(for: speaker).last(where: { value(of: $0) != nil }), let c = value(of: last) else { return nil }
        let out = last.outputDBFS + (target - c) / slope
        return min(out, SafetyLimits.boostedPeakLimitDBFS)
    }

    /// True if this step is allowed: under 85 dB, under the user's ear ceiling, and no earlier step came in hot.
    public func isAllowed(speaker: String, target: Double) -> Bool {
        if target > SafetyLimits.hardCeilingSPL { return false }
        if let c = ceilings[speaker], target > c { return false }
        return true
    }

    /// Validates a typed value. Missing or implausible readings are flagged, never silently accepted.
    public static func plausibility(typed: Double, expected: Double, weighting: SPLWeighting) -> String? {
        if typed < 30 || typed > 130 { return "That reading looks off (\(Int(typed)) dB). Check the meter and type it again." }
        let tolerance = weighting == .a ? 15.0 : 8.0
        if abs(typed - expected) > tolerance {
            return String(format: "Expected about %.0f dB, got %.0f. Check the meter weighting and position.", expected, typed)
        }
        return nil
    }

    /// Where the speaker stops tracking the output level (compression or limiting).
    public func compressionPoint(for speaker: String) -> Double? {
        let pts = readings(for: speaker).compactMap { r -> (Double, Double)? in
            guard let c = value(of: r) else { return nil }
            return (r.outputDBFS, c)
        }.sorted { $0.0 < $1.0 }
        guard pts.count >= 3 else { return nil }
        for i in 2..<pts.count {
            let s1 = (pts[i - 1].1 - pts[i - 2].1) / max(pts[i - 1].0 - pts[i - 2].0, 0.1)
            let s2 = (pts[i].1 - pts[i - 1].1) / max(pts[i].0 - pts[i - 1].0, 0.1)
            if s1 > 0.5 && s2 < s1 * 0.6 { return pts[i - 1].1 }
        }
        return nil
    }
}

/// Tap-to-assign: the loudest input during three taps wins, if it beats the runner-up by the margin.
public enum TapAssign {
    public enum Outcome: Equatable, Sendable {
        case assigned(channel: Int)
        case tooClose(channels: [Int])
        case nothingHeard
    }

    /// - peaks: per input channel, the peak dBFS seen during the tap window.
    public static func decide(peaks: [Int: Double], marginDB: Double = 12, minimumPeakDBFS: Double = -50) -> Outcome {
        let sorted = peaks.sorted { $0.value > $1.value }
        guard let top = sorted.first, top.value > minimumPeakDBFS else { return .nothingHeard }
        if sorted.count > 1 {
            let second = sorted[1]
            if top.value - second.value < marginDB { return .tooClose(channels: [top.key, second.key]) }
        }
        return .assigned(channel: top.key)
    }

    /// Decides from each channel's raw peak series during the tap window. Each channel is judged by how far its
    /// loudest moment rises above its OWN quiet floor, so mics on different preamp gains compare fairly.
    public static func decide(series: [Int: [Double]], marginDB: Double = 10, minimumRiseDB: Double = 12) -> Outcome {
        var rise: [Int: Double] = [:]
        for (ch, s) in series where !s.isEmpty {
            let sorted = s.sorted()
            let floor = sorted[sorted.count / 2]
            let r = (sorted.last ?? floor) - floor
            if r >= minimumRiseDB { rise[ch] = r }
        }
        let ranked = rise.sorted { $0.value > $1.value }
        guard let top = ranked.first else { return .nothingHeard }
        if ranked.count > 1, top.value - ranked[1].value < marginDB { return .tooClose(channels: [top.key, ranked[1].key]) }
        return .assigned(channel: top.key)
    }

    /// Counts distinct taps (transients) in a stream of per-block peak values.
    public static func countTaps(blockPeaksDBFS: [Double], thresholdAboveFloorDB: Double = 20, minGapBlocks: Int = 3) -> Int {
        guard !blockPeaksDBFS.isEmpty else { return 0 }
        let floor = blockPeaksDBFS.sorted()[blockPeaksDBFS.count / 4]
        var taps = 0, last = -minGapBlocks
        for (i, p) in blockPeaksDBFS.enumerated() where p > floor + thresholdAboveFloorDB && i - last >= minGapBlocks {
            taps += 1; last = i
        }
        return taps
    }
}

/// Outdoor noise sentinel: flags sweeps that overlapped a loud outside event.
public struct NoiseSentinel: Codable, Equatable, Sendable {
    public var thresholdAboveBaselineDB: Double = 12
    public var maxRerunsPerSweep: Int = 3
    public init() {}

    /// - blockLevels: RMS dBFS per block recorded from the sentinel input during the sweep.
    /// - baseline: the sentinel's quiet level measured before the run.
    public func isNoiseAffected(blockLevels: [Double], baseline: Double) -> Bool {
        blockLevels.contains { $0 > baseline + thresholdAboveBaselineDB }
    }
}
