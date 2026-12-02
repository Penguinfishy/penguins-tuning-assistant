import Foundation

/// Exponential (log) sine sweep, Farina method.
public struct LogSweep: Codable, Equatable, Sendable {
    public var sampleRate: Double
    public var startHz: Double
    public var endHz: Double
    public var durationSeconds: Double
    public var levelDBFS: Double
    /// Silence recorded after the sweep so the room tail and harmonics are captured.
    public var tailSeconds: Double
    public var fadeSeconds: Double

    public init(sampleRate: Double, startHz: Double = 10, endHz: Double? = nil, durationSeconds: Double = 6,
                levelDBFS: Double = -20, tailSeconds: Double = 1.5, fadeSeconds: Double = 0.05) {
        self.sampleRate = sampleRate
        self.startHz = startHz
        self.endHz = endHz ?? min(24_000, sampleRate * 0.45)
        self.durationSeconds = durationSeconds
        self.levelDBFS = min(levelDBFS, SafetyLimits.absoluteOutputCeilingDBFS)
        self.tailSeconds = tailSeconds
        self.fadeSeconds = fadeSeconds
    }

    public var sweepSampleCount: Int { Int(durationSeconds * sampleRate) }
    public var totalSampleCount: Int { sweepSampleCount + Int(tailSeconds * sampleRate) }
    private var L: Double { durationSeconds / log(endHz / startHz) }

    /// Sweep samples (unit peak scaled to levelDBFS), with short fades, followed by the silent tail.
    public func samples() -> [Double] {
        let n = sweepSampleCount
        let amp = levelDBFS.dBToLinear
        let k = 2 * Double.pi * startHz * L
        let fadeN = max(1, Int(fadeSeconds * sampleRate))
        var out = [Double](repeating: 0, count: totalSampleCount)
        for i in 0..<n {
            let t = Double(i) / sampleRate
            var s = sin(k * (exp(t / L) - 1))
            if i < fadeN { s *= 0.5 - 0.5 * cos(Double.pi * Double(i) / Double(fadeN)) }
            if i > n - fadeN { s *= 0.5 - 0.5 * cos(Double.pi * Double(n - i) / Double(fadeN)) }
            out[i] = s * amp
        }
        return out
    }

    /// Inverse filter: time-reversed sweep with a -6 dB/oct envelope so sweep ⊗ inverse ≈ delayed impulse.
    public func inverseFilter() -> [Double] {
        let n = sweepSampleCount
        let amp = levelDBFS.dBToLinear
        let k = 2 * Double.pi * startHz * L
        var out = [Double](repeating: 0, count: n)
        for i in 0..<n {
            let t = Double(n - 1 - i) / sampleRate
            // Gain rises 6 dB/oct with the original sweep frequency so sweep ⊗ inverse is flat.
            let env = exp(t / L) * startHz / endHz
            out[i] = sin(k * (exp(t / L) - 1)) * env / amp
        }
        // Normalize so that the passband gain of sweep ⊗ inverse is 1.
        let probe = FFT.convolve(Array(samples().prefix(n)), out)
        let peak = probe.map { abs($0) }.max() ?? 1
        let norm = peak > 0 ? 1 / peak : 1
        // Peak of an ideal band-limited impulse == passband gain × bandwidth fraction; normalize via spectrum instead:
        let spec = FFT.forward(real: probe)
        let midBin = Int(1000.0 / sampleRate * Double(spec.count))
        let midGain = spec[max(1, midBin)].magnitude
        let scale = midGain > 0 ? 1 / midGain : norm
        return out.map { $0 * scale }
    }

    /// Time offset (seconds) of the 2nd…Nth harmonic impulse responses before the linear one.
    public func harmonicOffsetSeconds(order: Int) -> Double { L * log(Double(order)) }
}

/// Result of turning a recorded sweep into an impulse and frequency response.
public struct MeasurementResult: Codable, Equatable, Sendable {
    public var sampleRate: Double
    /// Windowed linear impulse response (starts `preRollSamples` before the main peak).
    public var impulse: [Double]
    public var preRollSamples: Int
    /// Arrival time of the direct sound relative to the sweep start (ms), from the IR peak, after latency compensation.
    public var arrivalMs: Double
    /// True if the main IR peak is negative (speaker probably inverted).
    public var peakIsNegative: Bool
    public var response: FrequencyResponse
    /// Rough total harmonic distortion estimate (%) around 100 Hz–1 kHz from the harmonic IRs. Warn-only.
    public var thdPercent: Double?
    public var noiseFloorDB: Double
    public var peakDBFS: Double
    public var clipped: Bool

    public var snrDB: Double { (impulse.map { abs($0) }.max() ?? 0).linearToDB - noiseFloorDB }
}

public enum SweepAnalyzer {
    /// Deconvolves `recording` with the sweep's inverse filter.
    /// - latencySamples: known round-trip latency of the interface (subtracted from arrival time).
    public static func analyze(recording: [Double], sweep: LogSweep, latencySamples: Int = 0,
                               windowMs: Double = 500, calibration: MicCalibration = .flat,
                               gridPointsPerOctave: Int = 48) -> MeasurementResult {
        let fs = sweep.sampleRate
        let peakIn = recording.map { abs($0) }.max() ?? 0
        let clipped = peakIn >= 0.999
        let inv = sweep.inverseFilter()
        let full = FFT.convolve(recording, inv)
        // The linear IR sits at index (sweepSampleCount - 1) + delay.
        let zeroIndex = sweep.sweepSampleCount - 1
        let searchEnd = min(full.count, zeroIndex + Int(fs * 0.5)) // look up to 500 ms for direct sound
        var peakIdx = zeroIndex
        var peakVal = 0.0
        if zeroIndex < searchEnd {
            for i in zeroIndex..<searchEnd where abs(full[i]) > abs(peakVal) { peakVal = full[i]; peakIdx = i }
        }
        let preRoll = Int(0.002 * fs)
        let start = max(zeroIndex, peakIdx - preRoll)
        let winLen = Int(windowMs / 1000 * fs)
        let end = min(full.count, start + winLen)
        var ir = Array(full[start..<end])
        // Half-Hann fade on the last 20 %
        let fadeLen = max(1, ir.count / 5)
        for i in 0..<fadeLen {
            let w = 0.5 + 0.5 * cos(Double.pi * Double(i) / Double(fadeLen))
            ir[ir.count - fadeLen + i] *= w
        }
        // Noise floor from the region before the 2nd harmonic group and before the linear IR (pre-arrival noise)
        let noiseRegionEnd = max(0, zeroIndex - Int(sweep.harmonicOffsetSeconds(order: 2) * fs) - Int(0.05 * fs))
        let noiseRegionStart = max(0, noiseRegionEnd - Int(0.2 * fs))
        let noiseRMS: Double = {
            guard noiseRegionEnd > noiseRegionStart else { return 1e-9 }
            let seg = full[noiseRegionStart..<noiseRegionEnd]
            return (seg.reduce(0) { $0 + $1 * $1 } / Double(seg.count)).squareRoot()
        }()

        // Frequency response from the windowed IR
        let n = FFT.nextPowerOfTwo(max(ir.count, Int(fs / 2)))
        let spec = FFT.forward(real: ir, size: n)
        let grid = FrequencyResponse.logGrid(from: 20, to: min(20_000, fs * 0.45), pointsPerOctave: gridPointsPerOctave)
        var mags = [Double](), phRad = [Double]()
        let preRollSeconds = Double(peakIdx - start) / fs
        for f in grid {
            let bin = f / fs * Double(n)
            let b0 = Int(bin), b1 = min(b0 + 1, n / 2)
            let t = bin - Double(b0)
            let c = spec[b0] * (1 - t) + spec[b1] * t
            mags.append(c.dB + calibration.correctionDB(at: f))
            // Remove the pre-roll so phase is referenced to the direct-sound arrival
            phRad.append(c.phase + 2 * Double.pi * f * preRollSeconds)
        }
        let response = FrequencyResponse(frequencies: grid, magnitudeDB: mags, phaseDeg: unwrapPhaseDegrees(phRad))

        let arrivalSamples = Double(peakIdx - zeroIndex - latencySamples)
        return MeasurementResult(
            sampleRate: fs, impulse: ir, preRollSamples: peakIdx - start,
            arrivalMs: max(0, arrivalSamples / fs * 1000), peakIsNegative: peakVal < 0, response: response,
            thdPercent: estimateTHD(full: full, zeroIndex: zeroIndex, peakOffset: peakIdx - zeroIndex, sweep: sweep),
            noiseFloorDB: noiseRMS.linearToDB, peakDBFS: peakIn.linearToDB, clipped: clipped)
    }

    /// Farina harmonic separation: harmonic IRs appear before the linear one. Energy ratio → THD estimate.
    /// Proposal, UNVERIFIED thresholds. Never stops a run on its own.
    static func estimateTHD(full: [Double], zeroIndex: Int, peakOffset: Int, sweep: LogSweep) -> Double? {
        let fs = sweep.sampleRate
        let win = Int(0.005 * fs)
        func energy(around idx: Int) -> Double {
            let a = max(0, idx - win / 4), b = min(full.count, idx + win)
            guard b > a else { return 0 }
            return full[a..<b].reduce(0) { $0 + $1 * $1 }
        }
        let linear = energy(around: zeroIndex + peakOffset)
        guard linear > 0 else { return nil }
        var harm = 0.0
        for k in 2...5 {
            let idx = zeroIndex + peakOffset - Int(sweep.harmonicOffsetSeconds(order: k) * fs)
            if idx > 0 { harm += energy(around: idx) }
        }
        return (harm / linear).squareRoot() * 100
    }
}

/// Signal generators for tests.
public enum SignalGenerator {
    /// Pink noise at the requested RMS (dBFS), from the shared normalized generator.
    public static func pinkNoise(count: Int, rmsDBFS: Double, seed: UInt64 = 0x5EED) -> [Double] {
        var g = PinkNoiseGenerator(seed: seed)
        let k = rmsDBFS.dBToLinear
        return (0..<count).map { _ in (g.next() * k).clamped(-1, 1) }
    }

    public static func sine(frequency: Double, count: Int, sampleRate: Double, peakDBFS: Double) -> [Double] {
        let a = peakDBFS.dBToLinear
        return (0..<count).map { a * sin(2 * Double.pi * frequency * Double($0) / sampleRate) }
    }
}

/// Pink noise (Paul Kellet's refined filter) normalized to unit RMS.
/// The raw filter's RMS is about 1.745 for uniform white noise in [-1, 1]; we divide that out so a requested level
/// is the real RMS level. Pink noise peaks run about 14 dB above its RMS, so peak headroom is needed on top.
public struct PinkNoiseGenerator: Sendable {
    /// Measured RMS of the raw Kellet filter output (see CoreChecks `pinkNoiseLevelIsWhatWasAskedFor`).
    public static let rawRMS = 1.7446
    /// Typical peak-to-RMS ratio of this pink noise, in dB.
    public static let crestFactorDB = 14.0
    private var b = [Double](repeating: 0, count: 7)
    private var rng: SplitMix64
    public init(seed: UInt64 = 7) { rng = SplitMix64(seed: seed) }

    @inline(__always)
    public mutating func next() -> Double {
        let w = rng.nextDouble() * 2 - 1
        b[0] = 0.99886 * b[0] + w * 0.0555179
        b[1] = 0.99332 * b[1] + w * 0.0750759
        b[2] = 0.96900 * b[2] + w * 0.1538520
        b[3] = 0.86650 * b[3] + w * 0.3104856
        b[4] = 0.55000 * b[4] + w * 0.5329522
        b[5] = -0.7616 * b[5] - w * 0.0168980
        let p = b[0] + b[1] + b[2] + b[3] + b[4] + b[5] + b[6] + w * 0.5362
        b[6] = w * 0.115926
        return p / Self.rawRMS
    }
}

/// Deterministic RNG so tests and simulations are repeatable.
public struct SplitMix64: RandomNumberGenerator, Sendable {
    private var state: UInt64
    public init(seed: UInt64) { state = seed }
    public mutating func next() -> UInt64 {
        state &+= 0x9E3779B97F4A7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        return z ^ (z >> 31)
    }
    public mutating func nextDouble() -> Double { Double(next() >> 11) / Double(1 << 53) }
}

/// RMS / peak level math used by every meter.
public struct LevelReading: Equatable, Sendable {
    public var rmsDBFS: Double
    public var peakDBFS: Double
    public init(rmsDBFS: Double, peakDBFS: Double) { self.rmsDBFS = rmsDBFS; self.peakDBFS = peakDBFS }
    public static let silent = LevelReading(rmsDBFS: -120, peakDBFS: -120)

    public static func measure(_ samples: UnsafeBufferPointer<Float>) -> LevelReading {
        guard !samples.isEmpty else { return .silent }
        var sum: Float = 0, peak: Float = 0
        for s in samples { sum += s * s; peak = max(peak, abs(s)) }
        return LevelReading(rmsDBFS: Double(sqrt(sum / Float(samples.count))).linearToDB, peakDBFS: Double(peak).linearToDB)
    }

    public static func measure(_ samples: [Double]) -> LevelReading {
        guard !samples.isEmpty else { return .silent }
        var sum = 0.0, peak = 0.0
        for s in samples { sum += s * s; peak = max(peak, abs(s)) }
        return LevelReading(rmsDBFS: (sum / Double(samples.count)).squareRoot().linearToDB, peakDBFS: peak.linearToDB)
    }
}

/// Meter zones for the preamp-level step (handout §5 proposals, all adjustable).
public struct MeterZones: Codable, Equatable, Sendable {
    // Pink noise peaks run ~14 dB above its RMS, so green sits low enough that its peaks stay clear of clipping.
    public var greenLowRMS: Double = -32
    public var greenHighRMS: Double = -22
    public var greenMaxPeak: Double = -6
    public var redPeak: Double = -2
    public var tooLowRMS: Double = -48
    public var holdSeconds: Double = 2
    public init() {}

    public enum Zone: String, Sendable { case silent, tooLow, low, green, hot, red }

    public func zone(for r: LevelReading) -> Zone {
        if r.peakDBFS >= redPeak { return .red }
        if r.rmsDBFS < -90 { return .silent }
        if r.rmsDBFS < tooLowRMS { return .tooLow }
        if r.rmsDBFS >= greenLowRMS && r.rmsDBFS <= greenHighRMS && r.peakDBFS < greenMaxPeak { return .green }
        if r.rmsDBFS > greenHighRMS || r.peakDBFS >= greenMaxPeak { return .hot }
        return .low
    }
}
