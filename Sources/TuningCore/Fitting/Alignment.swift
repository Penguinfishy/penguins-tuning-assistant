import Foundation

/// One speaker's measured response at the seat (spatial average) plus its arrival time.
public struct SpeakerMeasurement: Codable, Equatable, Sendable {
    public var speaker: String
    public var response: FrequencyResponse
    public var arrivalMs: Double
    public var peakIsNegative: Bool
    public var perMic: [String: FrequencyResponse]
    public var thdPercent: Double?
    public var snrDB: Double?

    public init(speaker: String, response: FrequencyResponse, arrivalMs: Double, peakIsNegative: Bool = false,
                perMic: [String: FrequencyResponse] = [:], thdPercent: Double? = nil, snrDB: Double? = nil) {
        self.speaker = speaker; self.response = response; self.arrivalMs = arrivalMs
        self.peakIsNegative = peakIsNegative; self.perMic = perMic; self.thdPercent = thdPercent; self.snrDB = snrDB
    }

    /// Complex response at the seat with the given virtual-DSP settings applied (includes the arrival delay).
    public func predicted(at f: Double, settings: SpeakerSettings, extraLatencyMs: Double = 0) -> Complex {
        let mag = response.magnitude(at: f).dBToLinear
        let ph = (response.phase(at: f) ?? 0) * Double.pi / 180 - 2 * Double.pi * f * (arrivalMs + extraLatencyMs) / 1000
        return Complex.polar(mag, ph) * settings.response(at: f)
    }

    public func predictedResponse(grid: [Double], settings: SpeakerSettings) -> FrequencyResponse {
        let c = grid.map { predicted(at: f0($0), settings: settings) }
        return FrequencyResponse(frequencies: grid, magnitudeDB: c.map(\.dB), phaseDeg: unwrapPhaseDegrees(c.map(\.phase)))
    }
    @inline(__always) private func f0(_ f: Double) -> Double { f }

    /// A measurement taken WITH the virtual DSP in the path, with that processing divided back out.
    /// Each pass measures through the previous settings, and the pipeline works from the raw room response.
    public func removingProcessing(_ s: SpeakerSettings) -> SpeakerMeasurement {
        var out = self
        let f = response.frequencies
        var mags: [Double] = [], phs: [Double] = []
        for (i, fr) in f.enumerated() {
            let h = s.response(at: fr, includeDelay: false)
            mags.append(response.magnitudeDB[i] - h.dB)
            phs.append((response.phaseDeg?[i] ?? 0) - h.phase * 180 / Double.pi)
        }
        out.response = FrequencyResponse(frequencies: f, magnitudeDB: mags, phaseDeg: response.phaseDeg == nil ? nil : phs)
        out.perMic = perMic.mapValues { r in r.adding { -s.response(at: $0, includeDelay: false).dB } }
        out.arrivalMs = max(0, arrivalMs - s.delayMs)
        if s.polarityInverted { out.peakIsNegative.toggle() }
        return out
    }
}

/// A DSP unit's whole-device input-to-output processing delay (the "multiple DSPs timing" page). Typed, no presets.
public struct DSPTiming: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var name: String
    public var processingDelayMs: Double
    public var allowAboveDefaultMax: Bool
    public static let defaultMaxMs: Double = 20
    public init(id: String, name: String, processingDelayMs: Double = 0, allowAboveDefaultMax: Bool = false) {
        self.id = id; self.name = name; self.processingDelayMs = processingDelayMs; self.allowAboveDefaultMax = allowAboveDefaultMax
    }
    public var effectiveDelayMs: Double { allowAboveDefaultMax ? max(0, processingDelayMs) : processingDelayMs.clamped(0, Self.defaultMaxMs) }
}

public struct TimingPlan: Codable, Equatable, Sendable {
    /// Base delay to dial in per speaker (ms), so every speaker lines up with the basis.
    public var delays: [String: Double]
    public var basisSpeaker: String
    public var arrivals: [String: Double]
    public var notes: [String]
}

public enum AlignmentEngine {
    // MARK: Base timings from the farthest speaker

    /// The farthest speaker (marked by the user) is the basis: it gets 0 ms, every other speaker is delayed to arrive with it.
    /// DSP processing delays are added per speaker based on which DSP feeds it.
    public static func baseTimings(measurements: [SpeakerMeasurement], farthest: String?,
                                   dspFor: [String: String] = [:], dspTimings: [DSPTiming] = [],
                                   excludeFromBasis: Set<String> = []) -> TimingPlan {
        var arrivals: [String: Double] = [:]
        for m in measurements {
            let dspDelay = dspFor[m.speaker].flatMap { id in dspTimings.first { $0.id == id }?.effectiveDelayMs } ?? 0
            arrivals[m.speaker] = m.arrivalMs + dspDelay
        }
        // Subs are excluded from choosing the basis: their IR peak is smeared by the low-pass, so they are
        // timed by the crossover/phase search instead.
        let latest = arrivals.filter { !excludeFromBasis.contains($0.key) }.max { $0.value < $1.value }
        let basis = farthest.flatMap { arrivals[$0] != nil ? $0 : nil } ?? latest?.key ?? ""
        var notes: [String] = []
        if let f = farthest, let l = latest, l.key != f, (l.value - (arrivals[f] ?? 0)) > 0.3 {
            notes.append(String(format: "%@ arrives %.2f ms after the marked farthest speaker %@. Using %@ as the basis so no speaker needs a negative delay.", l.key, l.value - (arrivals[f] ?? 0), f, l.key))
        }
        let ref = max(arrivals[basis] ?? 0, latest?.value ?? 0)
        let basisUsed = (latest.map { $0.value > (arrivals[basis] ?? 0) + 0.3 } ?? false) ? latest!.key : basis
        var delays: [String: Double] = [:]
        for (s, a) in arrivals { delays[s] = max(0, ref - a) }
        return TimingPlan(delays: delays, basisSpeaker: basisUsed, arrivals: arrivals, notes: notes)
    }

    // MARK: Pair metrics

    /// How well two speakers sum in a band: 0 dB means a perfect coherent sum; negative means cancellation.
    /// Each point is a 1/6-octave power average, so it measures real cancellation in the overlap rather than
    /// single-frequency comb notches that any two speakers at different distances will show.
    /// Returns the mean over the band and the worst 1/6-octave band.
    public static func pairSummation(_ a: SpeakerMeasurement, _ sa: SpeakerSettings,
                                     _ b: SpeakerMeasurement, _ sb: SpeakerSettings,
                                     band: ClosedRange<Double>, pointsPerOctave: Int = 12) -> (meanDB: Double, worstDB: Double) {
        let grid = FrequencyResponse.logGrid(from: band.lowerBound, to: band.upperBound, pointsPerOctave: pointsPerOctave)
        let offsets = (-4...4).map { pow(2, Double($0) / 48) } // ±1/12 octave in 1/48-octave steps
        var sum = 0.0, worst = 0.0
        for f in grid {
            var pc = 0.0, pi = 0.0
            for k in offsets {
                let ha = a.predicted(at: f * k, settings: sa), hb = b.predicted(at: f * k, settings: sb)
                pc += (ha + hb).magnitudeSquared
                let ideal = ha.magnitude + hb.magnitude
                pi += ideal * ideal
            }
            let rel = (pc / max(pi, 1e-24)).powerToDB
            sum += rel
            worst = min(worst, rel)
        }
        return (sum / Double(grid.count), worst)
    }

    public struct PhaseSearchResult: Codable, Equatable, Sendable {
        public var settings: SpeakerSettings
        public var meanDB: Double
        public var worstDB: Double
        public var polarityFlipped: Bool
        public var finestStepReached: Double
        public var log: [String]
    }

    /// Progressive search on speaker B against A: polarity both ways, phase in 15° → 5° → 1° steps, and a small delay trim.
    /// Goal: no nulls or cancellation between the two in their overlap band.
    public static func alignPair(fixed a: SpeakerMeasurement, _ sa: SpeakerSettings,
                                 adjust b: SpeakerMeasurement, _ sbIn: SpeakerSettings,
                                 overlap: ClosedRange<Double>, delayTrimRangeMs: Double = 1.0,
                                 allowPolarityFlip: Bool = true, flipMarginDB: Double = 0.25) -> PhaseSearchResult {
        var best = sbIn
        var bestScore = score(pairSummation(a, sa, b, best, band: overlap))
        var log: [String] = []
        let ref = sqrt(overlap.lowerBound * overlap.upperBound)

        // Polarity
        if allowPolarityFlip {
            var flipped = best
            flipped.polarityInverted.toggle()
            let s = score(pairSummation(a, sa, b, flipped, band: overlap))
            // Hysteresis: once polarity was chosen in an earlier pass, only a clear gain flips it again.
            if s > bestScore + flipMarginDB {
                best = flipped; bestScore = s
                log.append("Polarity flipped on \(b.speaker): it was cancelling \(a.speaker).")
            }
        }
        var finest = 15.0
        for step in [15.0, 5.0, 1.0] {
            let center = best.phaseDeg
            let span = step == 15 ? 180.0 : step * 3
            var improved = false
            var p = max(0, center - span)
            while p <= min(180, center + span) {
                var t = best
                t.phaseDeg = p
                t.phaseReferenceHz = ref
                let s = score(pairSummation(a, sa, b, t, band: overlap))
                if s > bestScore + 0.01 { bestScore = s; best = t; improved = true }
                p += step
            }
            // Delay trim at matching resolution (1° at the reference frequency)
            let dStep = step / 360 / ref * 1000
            var d = best.delayMs - delayTrimRangeMs * (step / 15)
            while d <= best.delayMs + delayTrimRangeMs * (step / 15) {
                var t = best
                t.delayMs = max(0, d)
                let s = score(pairSummation(a, sa, b, t, band: overlap))
                if s > bestScore + 0.01 { bestScore = s; best = t; improved = true }
                d += dStep
            }
            finest = step
            log.append(String(format: "%@ vs %@: %.0f° steps → phase %.0f°, delay %.2f ms", b.speaker, a.speaker, step, best.phaseDeg, best.delayMs))
            if !improved && step < 15 { break }
        }
        let final = pairSummation(a, sa, b, best, band: overlap)
        return PhaseSearchResult(settings: best, meanDB: final.meanDB, worstDB: final.worstDB,
                                 polarityFlipped: best.polarityInverted != sbIn.polarityInverted,
                                 finestStepReached: finest, log: log)
    }

    private static func score(_ r: (meanDB: Double, worstDB: Double)) -> Double { r.meanDB + 0.3 * r.worstDB }

    // MARK: Crossover choice

    public struct CrossoverChoice: Codable, Equatable, Sendable {
        public var frequencyHz: Double
        public var slope: CrossoverSlope
        public var subSettings: SpeakerSettings
        public var mainSettings: [String: SpeakerSettings]
        public var flatnessDB: Double
        public var summary: String
    }

    /// Chooses the mains↔sub crossover from measurements: tries frequencies and slopes, aligns the sub for each,
    /// and keeps the one with the flattest summed response through the crossover region.
    public static func chooseCrossover(mains: [SpeakerMeasurement], mainSettings: [String: SpeakerSettings],
                                       sub: SpeakerMeasurement, subSettings: SpeakerSettings,
                                       candidates: [Double] = [60, 70, 80, 90, 100, 110, 120],
                                       slopes: [CrossoverSlope] = [.lr24], flipMarginDB: Double = 0.25) -> CrossoverChoice {
        var best: CrossoverChoice?
        for fc in candidates {
            for slope in slopes {
                var sub2 = subSettings
                sub2.lowPass = CrossoverFilter(frequencyHz: fc, slope: slope)
                sub2.highPass = nil
                var mains2 = mainSettings
                for m in mains { mains2[m.speaker, default: SpeakerSettings()].highPass = CrossoverFilter(frequencyHz: fc, slope: slope) }
                let overlap = (fc / 2)...(fc * 2)
                // Align the sub against the first main (usually L)
                guard let ref = mains.first else { continue }
                let aligned = alignPair(fixed: ref, mains2[ref.speaker] ?? SpeakerSettings(), adjust: sub, sub2,
                                        overlap: overlap, delayTrimRangeMs: 3, flipMarginDB: flipMarginDB)
                sub2 = aligned.settings
                // Flatness of the summed response 30 Hz – 4·fc
                let grid = FrequencyResponse.logGrid(from: 30, to: fc * 4, pointsPerOctave: 24)
                var mags: [Double] = []
                for f in grid {
                    var h = sub.predicted(at: f, settings: sub2)
                    for m in mains { h = h + m.predicted(at: f, settings: mains2[m.speaker] ?? SpeakerSettings()) * (1.0 / Double(mains.count)) }
                    mags.append(h.dB)
                }
                let mean = mags.reduce(0, +) / Double(mags.count)
                let sd = (mags.reduce(0) { $0 + ($1 - mean) * ($1 - mean) } / Double(mags.count)).squareRoot()
                if best == nil || sd < best!.flatnessDB {
                    best = CrossoverChoice(frequencyHz: fc, slope: slope, subSettings: sub2, mainSettings: mains2, flatnessDB: sd,
                                           summary: String(format: "Crossover %.0f Hz (%@). Summed bass is within ±%.1f dB.", fc, slope.label, sd))
                }
            }
        }
        return best!
    }

    // MARK: Rear sub options (handout: "C, getting each signal to match the different options")

    public struct RearSubOption: Codable, Equatable, Sendable, Identifiable {
        public var id: String { name }
        public var name: String
        public var settings: SpeakerSettings
        public var perSpeakerMeanDB: [String: Double]
        public var worstNullDB: Double
        public var score: Double
    }

    /// Tries aligning the rear sub to each rear speaker in turn, plus a compromise, and scores all of them.
    /// The app recommends the best; the user confirms.
    public static func rearSubOptions(rearSub: SpeakerMeasurement, rearSubSettings: SpeakerSettings,
                                      rears: [(SpeakerMeasurement, SpeakerSettings)], overlap: ClosedRange<Double>,
                                      flipMarginDB: Double = 0.25) -> [RearSubOption] {
        var options: [RearSubOption] = []
        func evaluate(_ name: String, _ s: SpeakerSettings) -> RearSubOption {
            var means: [String: Double] = [:]
            var worst = 0.0
            for (m, ms) in rears {
                let r = pairSummation(m, ms, rearSub, s, band: overlap)
                means[m.speaker] = r.meanDB
                worst = min(worst, r.worstDB)
            }
            let avg = means.values.reduce(0, +) / Double(max(means.count, 1))
            return RearSubOption(name: name, settings: s, perSpeakerMeanDB: means, worstNullDB: worst, score: avg + 0.3 * worst)
        }
        for (m, ms) in rears {
            let r = alignPair(fixed: m, ms, adjust: rearSub, rearSubSettings, overlap: overlap, delayTrimRangeMs: 3, flipMarginDB: flipMarginDB)
            options.append(evaluate("Matched to \(m.speaker)", r.settings))
        }
        // Compromise: average delay and phase of the individual matches
        if options.count > 1 {
            var c = rearSubSettings
            c.delayMs = options.map(\.settings.delayMs).reduce(0, +) / Double(options.count)
            c.phaseDeg = options.map(\.settings.phaseDeg).reduce(0, +) / Double(options.count)
            c.phaseReferenceHz = sqrt(overlap.lowerBound * overlap.upperBound)
            let flips = options.filter { $0.settings.polarityInverted }.count
            c.polarityInverted = flips * 2 > options.count
            options.append(evaluate("Compromise across all rears", c))
        }
        // An option that changes polarity from what was set before must win by the margin.
        func ranked(_ o: RearSubOption) -> Double {
            o.settings.polarityInverted != rearSubSettings.polarityInverted ? o.score - min(flipMarginDB, 1e6) : o.score
        }
        return options.sorted { ranked($0) > ranked($1) }
    }

    // MARK: Sub to sub

    /// Dedicated sub-to-sub alignment with extra passes. Returns the adjusted second-sub settings and a pass log.
    public static func alignSubs(front: SpeakerMeasurement, _ fs: SpeakerSettings, rear: SpeakerMeasurement, _ rs: SpeakerSettings,
                                 band: ClosedRange<Double> = 25...120, passes: Int = 3, flipMarginDB: Double = 0.25) -> PhaseSearchResult {
        var current = rs
        var log: [String] = []
        var last: PhaseSearchResult?
        for p in 1...passes {
            // Level match first: same average level in band
            let la = front.response.averageLevel(from: band.lowerBound, to: band.upperBound) + fs.gainDB
            let lb = rear.response.averageLevel(from: band.lowerBound, to: band.upperBound) + current.gainDB
            current.gainDB += (la - lb) * 0.5
            let r = alignPair(fixed: front, fs, adjust: rear, current, overlap: band, delayTrimRangeMs: 5 / Double(p), flipMarginDB: flipMarginDB)
            current = r.settings
            log.append(String(format: "Sub pass %d: level %+.1f dB, delay %.2f ms, phase %.0f°, %@, summed mean %.2f dB, worst %.1f dB",
                              p, current.gainDB, current.delayMs, current.phaseDeg, current.polarityInverted ? "inverted" : "normal", r.meanDB, r.worstDB))
            last = r
        }
        var result = last!
        result.settings = current
        result.log = log + result.log
        return result
    }
}
