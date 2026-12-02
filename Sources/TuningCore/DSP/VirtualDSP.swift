import Foundation

/// One parametric bell. Stored in Nexia's own units (frequency, level dB, bandwidth in octaves).
/// UNVERIFIED: Biamp's help page lists PEQBWBND as 0.010–4.000 without units. Octaves is the working assumption,
/// confirmed by nothing yet — the compare function exists to check this on the real unit.
public struct PEQBand: Codable, Equatable, Hashable, Identifiable, Sendable {
    public var id: UUID
    public var frequencyHz: Double
    public var gainDB: Double
    public var bandwidthOct: Double
    public var enabled: Bool

    public init(id: UUID = UUID(), frequencyHz: Double, gainDB: Double, bandwidthOct: Double, enabled: Bool = true) {
        self.id = id
        self.frequencyHz = frequencyHz
        self.gainDB = gainDB
        self.bandwidthOct = bandwidthOct
        self.enabled = enabled
    }

    public var q: Double { BandwidthMath.q(fromOctaves: bandwidthOct) }

    public func biquad(sampleRate: Double) -> Biquad {
        guard enabled, abs(gainDB) > 0.001 else { return .identity }
        return .peaking(f0: frequencyHz, gainDB: gainDB, q: q, sampleRate: sampleRate)
    }
}

public enum CrossoverSlope: Int, Codable, CaseIterable, Sendable, Identifiable {
    case lr12 = 12, lr24 = 24, lr48 = 48
    public var id: Int { rawValue }
    public var label: String { "\(rawValue) dB/oct LR" }
}

/// Linkwitz-Riley crossover filter on one side (low or high).
public struct CrossoverFilter: Codable, Equatable, Hashable, Sendable {
    public var frequencyHz: Double
    public var slope: CrossoverSlope
    public init(frequencyHz: Double, slope: CrossoverSlope = .lr24) {
        self.frequencyHz = frequencyHz; self.slope = slope
    }

    /// LR = two cascaded Butterworth filters of half the order.
    public func biquads(lowPass: Bool, sampleRate fs: Double) -> [Biquad] {
        let f = frequencyHz
        switch slope {
        case .lr12:
            // LR2 = two cascaded 1st-order Butterworth
            let one = Biquad.firstOrder(lowPass: lowPass, f0: f, sampleRate: fs)
            return [one, one]
        case .lr24:
            let s = lowPass ? Biquad.lowPass(f0: f, q: 1 / 2.0.squareRoot(), sampleRate: fs)
                            : Biquad.highPass(f0: f, q: 1 / 2.0.squareRoot(), sampleRate: fs)
            return [s, s]
        case .lr48:
            let q1 = 0.54119610, q2 = 1.3065630 // 4th-order Butterworth sections
            let a = lowPass ? Biquad.lowPass(f0: f, q: q1, sampleRate: fs) : Biquad.highPass(f0: f, q: q1, sampleRate: fs)
            let b = lowPass ? Biquad.lowPass(f0: f, q: q2, sampleRate: fs) : Biquad.highPass(f0: f, q: q2, sampleRate: fs)
            return [a, b, a, b]
        }
    }
}

/// Everything the app can set on one speaker in its virtual DSP. Mirrors what gets typed into (or pushed to) the real DSP.
public struct SpeakerSettings: Codable, Equatable, Hashable, Sendable {
    public var gainDB: Double = 0
    public var delayMs: Double = 0
    public var polarityInverted: Bool = false
    /// Phase rotation in degrees (0…180) at `phaseReferenceHz`, made with a first-order all-pass.
    /// Progressive search uses 15°, then 5°, then 1° steps (handout §3).
    public var phaseDeg: Double = 0
    public var phaseReferenceHz: Double = 80
    public var highPass: CrossoverFilter? = nil
    public var lowPass: CrossoverFilter? = nil
    public var peq: [PEQBand] = []
    public var muted: Bool = false

    public init() {}

    /// The all-pass corner that gives `phaseDeg` of lag at the reference frequency.
    public var allPassCornerHz: Double? {
        guard phaseDeg > 0.01 else { return nil }
        let theta = min(phaseDeg, 179.0) * Double.pi / 180
        // 1st-order AP phase = -2·atan(f/f0); want -theta at fRef → f0 = fRef / tan(theta/2)
        return phaseReferenceHz / tan(theta / 2)
    }

    public func biquads(sampleRate fs: Double, includePEQ: Bool = true) -> [Biquad] {
        var out: [Biquad] = []
        if let hp = highPass { out += hp.biquads(lowPass: false, sampleRate: fs) }
        if let lp = lowPass { out += lp.biquads(lowPass: true, sampleRate: fs) }
        if let ap = allPassCornerHz { out.append(.firstOrderAllPass(f0: ap, sampleRate: fs)) }
        if includePEQ { out += peq.map { $0.biquad(sampleRate: fs) }.filter { $0 != .identity } }
        return out
    }

    /// Complex transfer function at f, including gain, polarity and delay.
    public func response(at f: Double, sampleRate fs: Double = 96_000, includePEQ: Bool = true, includeDelay: Bool = true) -> Complex {
        if muted { return .zero }
        var h = Complex(gainDB.dBToLinear * (polarityInverted ? -1 : 1))
        for b in biquads(sampleRate: fs, includePEQ: includePEQ) { h = h * b.response(at: f, sampleRate: fs) }
        if includeDelay && delayMs != 0 {
            h = h * Complex.polar(1, -2 * Double.pi * f * delayMs / 1000)
        }
        return h
    }
}

/// Real-time-capable processor for one channel (used by the test-media player and the virtual DSP preview).
public struct SpeakerProcessor: Sendable {
    private var cascade: BiquadCascade
    private var gain: Double
    private var delayLine: [Double]
    private var writeIndex = 0
    private let delaySamples: Int

    public init(settings: SpeakerSettings, sampleRate: Double) {
        cascade = BiquadCascade(settings.biquads(sampleRate: sampleRate))
        gain = settings.muted ? 0 : settings.gainDB.dBToLinear * (settings.polarityInverted ? -1 : 1)
        delaySamples = max(0, Int((settings.delayMs / 1000 * sampleRate).rounded()))
        delayLine = Array(repeating: 0, count: delaySamples + 1)
    }

    @inline(__always)
    public mutating func process(_ x: Double) -> Double {
        let y = cascade.process(x * gain)
        guard delaySamples > 0 else { return y }
        delayLine[writeIndex] = y
        let readIndex = (writeIndex + 1) % delayLine.count
        writeIndex = readIndex
        return delayLine[readIndex]
    }
}
