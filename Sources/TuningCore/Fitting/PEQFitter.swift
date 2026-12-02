import Foundation

/// Allowed ranges for one PEQ. Defaults are the Nexia PEQ ranges from Biamp's help page
/// (PEQFCBND 20–20000, PEQLVLBND -30…15, PEQBWBND 0.010–4.000). Bandwidth units are UNVERIFIED (assumed octaves).
public struct PEQLimits: Codable, Equatable, Sendable {
    public var minHz: Double = 20
    public var maxHz: Double = 20_000
    public var minGainDB: Double = -30
    public var maxGainDB: Double = 15
    public var minBandwidthOct: Double = 0.01
    public var maxBandwidthOct: Double = 4
    public init() {}
    public static let nexia = PEQLimits()

    public func clamp(_ b: PEQBand) -> PEQBand {
        var c = b
        c.frequencyHz = b.frequencyHz.clamped(minHz, maxHz)
        c.gainDB = b.gainDB.clamped(minGainDB, maxGainDB)
        c.bandwidthOct = b.bandwidthOct.clamped(minBandwidthOct, maxBandwidthOct)
        return c
    }
}

public struct FitOptions: Codable, Equatable, Sendable {
    public var bandCount: Int = 10
    public var fitFromHz: Double = 30
    public var fitToHz: Double = 16_000
    /// Most boost a bell may add. Cuts are cheap; boosts cost headroom.
    public var maxBoostDB: Double = 6
    /// Deep, narrow dips deeper than this below the local average are treated as room nulls: never boosted.
    public var nullDepthDB: Double = 6
    /// Narrowest bell the fitter will use (octaves). Keeps the fit from chasing comb-filter noise.
    public var minBandwidthOct: Double = 0.12
    public var smoothingFraction: Double = 6 // 1/6 octave
    public var limits: PEQLimits = .nexia
    public var refinementRounds: Int = 8
    public init() {}
}

/// One click-through step of the fit: the bell that was added and what the curve looked like after it.
public struct FitStep: Codable, Equatable, Sendable, Identifiable {
    public var id: Int { index }
    public var index: Int
    public var band: PEQBand
    public var rmsErrorAfterDB: Double
    public var reason: String
}

public struct FitResult: Codable, Equatable, Sendable {
    public var bands: [PEQBand]
    public var steps: [FitStep]
    public var before: FrequencyResponse
    public var after: FrequencyResponse
    public var target: FrequencyResponse
    public var rmsErrorBeforeDB: Double
    public var rmsErrorAfterDB: Double
    /// Frequency ranges flagged as nulls (left alone; fix with delay, crossover or polarity instead).
    public var nulls: [ClosedRange<Double>]
}

/// Fits parametric bells to a measurement toward a flat (or given) target.
/// Same contract as the 4 Nov 2026 engine: flat target, set bell count, returns frequency/gain/bandwidth, step-through.
/// Written fresh in Swift (not a port of AutoEQ) so the core stays dependency-free.
public enum PEQFitter {
    public static func eqCurveDB(_ bands: [PEQBand], at f: Double, sampleRate: Double = 96_000) -> Double {
        var h = Complex.one
        for b in bands where b.enabled { h = h * b.biquad(sampleRate: sampleRate).response(at: f, sampleRate: sampleRate) }
        return h.dB
    }

    /// Fast analytic magnitude of a bell in dB (analog prototype; matches the digital filter well below fs/4).
    @inline(__always)
    static func bellDB(_ b: PEQBand, f: Double) -> Double {
        guard b.enabled, abs(b.gainDB) > 0.0001 else { return 0 }
        let A = pow(10, b.gainDB / 40)
        let q = b.q
        let x = f / b.frequencyHz
        let re = 1 - x * x
        let numIm = x * A / q
        let denIm = x / (A * q)
        let num = re * re + numIm * numIm
        let den = re * re + denIm * denIm
        return 10 * log10(num / den)
    }

    /// Finds room nulls in an error curve (measured minus target, smoothed): a narrow dip at least `depthDB` below
    /// its own 1-octave average, or anything `depthDB` or more below the target. Those are never boosted.
    public static func detectNulls(_ error: FrequencyResponse, depthDB: Double, from f1: Double, to f2: Double) -> [ClosedRange<Double>] {
        let wide = error.smoothed(fraction: 1)
        var out: [ClosedRange<Double>] = []
        var start: Double?
        for (i, f) in error.frequencies.enumerated() where f >= f1 && f <= f2 {
            let narrowDip = wide.magnitudeDB[i] - error.magnitudeDB[i] >= depthDB
            let deepBelowTarget = error.magnitudeDB[i] <= -depthDB
            let isNull = narrowDip || deepBelowTarget
            if isNull && start == nil { start = f }
            if !isNull, let s = start { out.append(s...f); start = nil }
        }
        if let s = start { out.append(s...f2) }
        return out
    }

    public static func fit(measured: FrequencyResponse, target: FrequencyResponse? = nil, options: FitOptions = FitOptions()) -> FitResult {
        let grid = FrequencyResponse.logGrid(from: max(options.fitFromHz, 20), to: options.fitToHz, pointsPerOctave: 24)
        let smooth = measured.smoothed(fraction: options.smoothingFraction).resampled(to: grid)
        // Flat target at the average level of the fit band.
        let level = smooth.averageLevel(from: max(options.fitFromHz, 200), to: min(options.fitToHz, 4000))
        let tgt = target?.resampled(to: grid) ?? FrequencyResponse(frequencies: grid, magnitudeDB: grid.map { _ in level })
        let errorCurve = FrequencyResponse(frequencies: grid, magnitudeDB: grid.indices.map { smooth.magnitudeDB[$0] - tgt.magnitudeDB[$0] })
        let nulls = detectNulls(errorCurve, depthDB: options.nullDepthDB, from: grid.first!, to: grid.last!)
        // Guard band: no boost within a third of an octave of a null either.
        let guarded = nulls.map { ($0.lowerBound * pow(2, -1.0 / 3))...($0.upperBound * pow(2, 1.0 / 3)) }
        let inNull: [Bool] = grid.map { f in nulls.contains { $0.contains(f) } }
        let noBoost: [Bool] = grid.map { f in guarded.contains { $0.contains(f) } }
        // Weight: nulls do not count; lowest and highest edges count a little less.
        let weights: [Double] = grid.enumerated().map { i, f in
            if inNull[i] { return 0 }
            let edge = min(log2(f / grid.first!), log2(grid.last! / f))
            return edge < 0.5 ? 0.5 : 1
        }
        let wSum = max(weights.reduce(0, +), 1e-9)

        // Cost works on a cached EQ-sum curve so refinement is O(grid) per trial.
        func curve(_ b: PEQBand) -> [Double] { grid.map { bellDB(b, f: $0) } }
        func sumCurves(_ bands: [PEQBand]) -> [Double] {
            var s = [Double](repeating: 0, count: grid.count)
            for b in bands { let c = curve(b); for i in s.indices { s[i] += c[i] } }
            return s
        }
        func error(_ eqSum: [Double]) -> [Double] {
            grid.indices.map { i in smooth.magnitudeDB[i] + eqSum[i] - tgt.magnitudeDB[i] }
        }
        func costOf(eqSum: [Double], bands: [PEQBand]) -> Double {
            var c = 0.0
            for i in grid.indices {
                let e = smooth.magnitudeDB[i] + eqSum[i] - tgt.magnitudeDB[i]
                c += weights[i] * e * e
            }
            for b in bands where b.gainDB > 0 && nulls.contains(where: { $0.contains(b.frequencyHz) }) {
                c += 50 * b.gainDB * b.gainDB * wSum / Double(grid.count)
            }
            return c / wSum
        }
        func clampBand(_ b: PEQBand) -> PEQBand {
            var c = options.limits.clamp(b)
            c.frequencyHz = c.frequencyHz.clamped(grid.first!, grid.last!)
            c.gainDB = min(c.gainDB, options.maxBoostDB)
            c.bandwidthOct = max(c.bandwidthOct, options.minBandwidthOct)
            // Never boost into a room null (or its guard band): fix those with delay, crossover or polarity.
            if guarded.contains(where: { $0.contains(c.frequencyHz) }) { c.gainDB = min(c.gainDB, 0) }
            // A wide boost whose skirt reaches into a null is limited too.
            if c.gainDB > 0 {
                let lo = c.frequencyHz * pow(2, -c.bandwidthOct / 2), hi = c.frequencyHz * pow(2, c.bandwidthOct / 2)
                if nulls.contains(where: { $0.overlaps(lo...hi) }) { c.gainDB = min(c.gainDB, 1) }
            }
            return c
        }
        /// Coordinate descent over (log frequency, gain, log bandwidth) with shrinking steps.
        func refine(_ input: [PEQBand], only: Set<Int>? = nil, rounds: Int) -> [PEQBand] {
            var bands = input
            var curves = bands.map(curve)
            var total = [Double](repeating: 0, count: grid.count)
            for c in curves { for i in total.indices { total[i] += c[i] } }
            var best = costOf(eqSum: total, bands: bands)
            var fStep = 0.08, gStep = 1.0, bStep = 0.25
            for _ in 0..<rounds {
                for k in bands.indices where only?.contains(k) ?? true {
                    for param in 0..<3 {
                        for dir in [1.0, -1.0] {
                            var b = bands[k]
                            switch param {
                            case 0: b.frequencyHz *= pow(2, dir * fStep)
                            case 1: b.gainDB += dir * gStep
                            default: b.bandwidthOct *= pow(2, dir * bStep)
                            }
                            b = clampBand(b)
                            let nc = curve(b)
                            var trialTotal = total
                            for i in trialTotal.indices { trialTotal[i] += nc[i] - curves[k][i] }
                            var trialBands = bands
                            trialBands[k] = b
                            let c = costOf(eqSum: trialTotal, bands: trialBands)
                            if c < best {
                                best = c; bands = trialBands; curves[k] = nc; total = trialTotal
                                break
                            }
                        }
                    }
                }
                fStep *= 0.6; gStep *= 0.6; bStep *= 0.6
            }
            return bands
        }

        let rmsBefore = costOf(eqSum: sumCurves([]), bands: []).squareRoot()
        var bands: [PEQBand] = []
        var steps: [FitStep] = []

        for k in 0..<options.bandCount {
            let e = error(sumCurves(bands))
            var bestI = -1
            var bestScore = 0.0
            for i in grid.indices where weights[i] > 0 {
                let dev = e[i]
                if dev < 0 && noBoost[i] { continue } // a dip next to a null: leave it for timing/placement
                // Peaks (need a cut) are preferred over dips; dips are capped at the boost limit.
                var score = dev > 0 ? dev : min(-dev, options.maxBoostDB) * 0.7
                // Don't stack bells on top of each other: a spot already covered by a bell within 1/4 octave counts less.
                if bands.contains(where: { abs(log2($0.frequencyHz / grid[i])) < 0.25 }) { score *= 0.5 }
                if score > bestScore { bestScore = score; bestI = i }
            }
            guard bestI >= 0, bestScore > 0.5 else { break }
            let dev = e[bestI]
            var lo = bestI, hi = bestI
            while lo > 0 && abs(e[lo]) > abs(dev) / 2 && (e[lo] > 0) == (dev > 0) { lo -= 1 }
            while hi < grid.count - 1 && abs(e[hi]) > abs(dev) / 2 && (e[hi] > 0) == (dev > 0) { hi += 1 }
            let bw = max(log2(grid[hi] / grid[lo]), options.minBandwidthOct)
            bands.append(clampBand(PEQBand(frequencyHz: grid[bestI], gainDB: -dev, bandwidthOct: bw)))
            bands = refine(bands, only: [bands.count - 1], rounds: 5)
            if bands.count % 4 == 0 { bands = refine(bands, rounds: 2) }
            let reason = dev > 0
                ? String(format: "Peak of %.1f dB at %.0f Hz, cut it", dev, grid[bestI])
                : String(format: "Dip of %.1f dB at %.0f Hz, gentle lift", -dev, grid[bestI])
            steps.append(FitStep(index: k + 1, band: bands[bands.count - 1],
                                 rmsErrorAfterDB: costOf(eqSum: sumCurves(bands), bands: bands).squareRoot(), reason: reason))
        }
        bands = refine(bands, rounds: options.refinementRounds)
        bands = bands.filter { abs($0.gainDB) >= 0.1 }.sorted { $0.frequencyHz < $1.frequencyHz }
        let after = FrequencyResponse(frequencies: measured.frequencies,
                                      magnitudeDB: zip(measured.frequencies, measured.magnitudeDB).map { f, m in m + bands.reduce(0) { $0 + bellDB($1, f: f) } },
                                      phaseDeg: nil)
        return FitResult(bands: bands, steps: steps, before: measured, after: after, target: tgt,
                         rmsErrorBeforeDB: rmsBefore, rmsErrorAfterDB: costOf(eqSum: sumCurves(bands), bands: bands).squareRoot(), nulls: nulls)
    }
}
