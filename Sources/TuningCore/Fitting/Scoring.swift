import Foundation

/// Score = flatness at the seat + how well L, R and sub match + consistency across the 12–16 inch bubble (option C).
/// The app sets the weights (per speaker and per metric). They are shown read-only so nothing is hidden.
public struct ScoreWeights: Codable, Equatable, Sendable {
    public var flatness: Double = 0.5
    public var matching: Double = 0.3
    public var consistency: Double = 0.2
    public var primarySpeakerWeight: Double = 3
    public var secondarySpeakerWeight: Double = 1
    public var band: ClosedRange<Double> = 30...12_000
    public init() {}

    public func weight(for speaker: Speaker) -> Double { speaker.isPrimary ? primarySpeakerWeight : secondarySpeakerWeight }
    public static let standard = ScoreWeights()
}

public struct SpeakerScore: Codable, Equatable, Sendable, Identifiable {
    public var id: String { speaker }
    public var speaker: String
    public var flatness: Double
    public var consistency: Double
    public var total: Double
    public var rmsDeviationDB: Double
    public var spreadDB: Double
}

public struct TuningScore: Codable, Equatable, Sendable {
    public var overall: Double
    public var flatness: Double
    public var matching: Double
    public var consistency: Double
    public var perSpeaker: [SpeakerScore]
    public var weights: ScoreWeights
}

public enum Scorer {
    /// Maps an RMS deviation in dB to 0…100 (0 dB → 100, 6 dB → ~0).
    static func points(fromDeviation d: Double) -> Double { (100 * exp(-d / 2.2)).clamped(0, 100) }

    static func rmsDeviation(_ r: FrequencyResponse, band: ClosedRange<Double>) -> Double {
        let grid = FrequencyResponse.logGrid(from: max(band.lowerBound, r.frequencies.first ?? 20),
                                             to: min(band.upperBound, r.frequencies.last ?? 20_000), pointsPerOctave: 12)
        let sm = r.smoothed(fraction: 6)
        let vals = grid.map { sm.magnitude(at: $0) }
        let mean = vals.reduce(0, +) / Double(max(vals.count, 1))
        return (vals.reduce(0) { $0 + ($1 - mean) * ($1 - mean) } / Double(max(vals.count, 1))).squareRoot()
    }

    /// - corrected: per speaker, predicted response at the seat after the tuning (spatial average).
    /// - perMic: per speaker, per mic predicted responses (for bubble consistency).
    /// Passband to judge a speaker over, from its crossover filters (a high-passed main is not judged in the deep bass).
    public static func passbands(_ settings: [String: SpeakerSettings], layout: SpeakerLayout, weights: ScoreWeights = .standard) -> [String: ClosedRange<Double>] {
        var out: [String: ClosedRange<Double>] = [:]
        for sp in layout.speakers {
            let s = settings[sp.name]
            var lo = sp.isSub ? 25.0 : weights.band.lowerBound
            var hi = sp.isSub ? 200.0 : weights.band.upperBound
            if let hp = s?.highPass { lo = max(lo, hp.frequencyHz * 1.5) }
            if let lp = s?.lowPass { hi = min(hi, lp.frequencyHz / 1.5) }
            if hi > lo * 1.5 { out[sp.name] = lo...hi }
        }
        return out
    }

    public static func score(layout: SpeakerLayout, corrected: [String: FrequencyResponse],
                             perMic: [String: [FrequencyResponse]], weights: ScoreWeights = .standard,
                             passbands: [String: ClosedRange<Double>] = [:]) -> TuningScore {
        var perSpeaker: [SpeakerScore] = []
        var wSum = 0.0, flatSum = 0.0, consSum = 0.0
        for sp in layout.speakers {
            guard let r = corrected[sp.name] else { continue }
            let band = passbands[sp.name] ?? (sp.isSub ? 20.0...200.0 : weights.band)
            let dev = rmsDeviation(r, band: band)
            let flat = points(fromDeviation: dev)
            // Bubble consistency: spread between mics around the seat
            var spread = 0.0
            if let mics = perMic[sp.name], mics.count > 1 {
                let grid = FrequencyResponse.logGrid(from: band.lowerBound, to: min(band.upperBound, 8000), pointsPerOctave: 6)
                var total = 0.0
                for f in grid {
                    let v = mics.map { $0.smoothed(fraction: 3).magnitude(at: f) }
                    let m = v.reduce(0, +) / Double(v.count)
                    total += (v.reduce(0) { $0 + ($1 - m) * ($1 - m) } / Double(v.count)).squareRoot()
                }
                spread = total / Double(grid.count)
            }
            let cons = points(fromDeviation: spread)
            let speakerTotal = (weights.flatness * flat + weights.consistency * cons) / (weights.flatness + weights.consistency)
            perSpeaker.append(SpeakerScore(speaker: sp.name, flatness: flat, consistency: cons, total: speakerTotal, rmsDeviationDB: dev, spreadDB: spread))
            let w = weights.weight(for: sp)
            wSum += w; flatSum += w * flat; consSum += w * cons
        }
        // Matching: L vs R difference, and main-sub level match through the crossover region.
        var matchDev: [Double] = []
        if let l = corrected["L"], let r = corrected["R"] {
            let grid = FrequencyResponse.logGrid(from: 40, to: 10_000, pointsPerOctave: 6)
            let d = grid.map { l.smoothed(fraction: 3).magnitude(at: $0) - r.smoothed(fraction: 3).magnitude(at: $0) }
            matchDev.append((d.reduce(0) { $0 + $1 * $1 } / Double(d.count)).squareRoot())
        }
        if let sub = layout.subs.first(where: { $0.subPurpose != .rearExtender }), let s = corrected[sub.name], let l = corrected["L"] {
            // Compare the sub inside its own passband (below its crossover) with the mains' midrange.
            let sb = passbands[sub.name] ?? 30...80
            matchDev.append(abs(s.averageLevel(from: sb.lowerBound, to: sb.upperBound) - l.averageLevel(from: 200, to: 2000)))
        }
        let matching = matchDev.isEmpty ? 100 : points(fromDeviation: matchDev.reduce(0, +) / Double(matchDev.count))
        let flatness = wSum > 0 ? flatSum / wSum : 0
        let consistency = wSum > 0 ? consSum / wSum : 0
        let tw = weights.flatness + weights.matching + weights.consistency
        let overall = (weights.flatness * flatness + weights.matching * matching + weights.consistency * consistency) / tw
        return TuningScore(overall: overall, flatness: flatness, matching: matching, consistency: consistency,
                           perSpeaker: perSpeaker, weights: weights)
    }
}

/// Stagnation and "going backwards" checks over the last couple of tests. Alerts are a banner + a log note.
public enum ProgressWatch {
    public enum Verdict: Equatable, Sendable {
        case improving(Double), stagnating(Double), goingBackwards(Double), notEnoughData
    }

    public static func verdict(scores: [Double], stagnationThreshold: Double = 0.5) -> Verdict {
        guard scores.count >= 2 else { return .notEnoughData }
        let last = scores[scores.count - 1], prev = scores[scores.count - 2]
        let delta = last - prev
        if delta < -stagnationThreshold { return .goingBackwards(delta) }
        if scores.count >= 3 {
            let prev2 = scores[scores.count - 3]
            if abs(last - prev) < stagnationThreshold && abs(prev - prev2) < stagnationThreshold { return .stagnating(delta) }
        } else if abs(delta) < stagnationThreshold { return .stagnating(delta) }
        return .improving(delta)
    }
}
