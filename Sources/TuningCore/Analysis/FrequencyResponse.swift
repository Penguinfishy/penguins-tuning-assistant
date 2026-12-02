import Foundation

/// A magnitude (and optional phase) response on an arbitrary frequency grid.
public struct FrequencyResponse: Codable, Equatable, Sendable {
    public var frequencies: [Double]
    public var magnitudeDB: [Double]
    /// Unwrapped phase in degrees, if known.
    public var phaseDeg: [Double]?

    public init(frequencies: [Double], magnitudeDB: [Double], phaseDeg: [Double]? = nil) {
        precondition(frequencies.count == magnitudeDB.count)
        self.frequencies = frequencies
        self.magnitudeDB = magnitudeDB
        self.phaseDeg = phaseDeg
    }

    public var isEmpty: Bool { frequencies.isEmpty }

    /// Standard log-spaced grid, `pointsPerOctave` from fMin to fMax.
    public static func logGrid(from fMin: Double = 20, to fMax: Double = 20_000, pointsPerOctave: Int = 48) -> [Double] {
        let octaves = log2(fMax / fMin)
        let n = Int((octaves * Double(pointsPerOctave)).rounded()) + 1
        return (0..<n).map { fMin * pow(2, Double($0) / Double(pointsPerOctave)) }
    }

    /// Log-frequency linear interpolation of magnitude at f.
    public func magnitude(at f: Double) -> Double {
        guard let first = frequencies.first, let last = frequencies.last else { return 0 }
        if f <= first { return magnitudeDB[0] }
        if f >= last { return magnitudeDB[magnitudeDB.count - 1] }
        var lo = 0, hi = frequencies.count - 1
        while hi - lo > 1 {
            let mid = (lo + hi) / 2
            if frequencies[mid] <= f { lo = mid } else { hi = mid }
        }
        let t = log(f / frequencies[lo]) / log(frequencies[hi] / frequencies[lo])
        return magnitudeDB[lo] + t * (magnitudeDB[hi] - magnitudeDB[lo])
    }

    public func phase(at f: Double) -> Double? {
        guard let ph = phaseDeg, let first = frequencies.first, let last = frequencies.last else { return nil }
        if f <= first { return ph[0] }
        if f >= last { return ph[ph.count - 1] }
        var lo = 0, hi = frequencies.count - 1
        while hi - lo > 1 {
            let mid = (lo + hi) / 2
            if frequencies[mid] <= f { lo = mid } else { hi = mid }
        }
        let t = log(f / frequencies[lo]) / log(frequencies[hi] / frequencies[lo])
        return ph[lo] + t * (ph[hi] - ph[lo])
    }

    public func resampled(to grid: [Double]) -> FrequencyResponse {
        FrequencyResponse(frequencies: grid, magnitudeDB: grid.map { magnitude(at: $0) },
                          phaseDeg: phaseDeg == nil ? nil : grid.map { phase(at: $0) ?? 0 })
    }

    /// Fractional-octave smoothing (power average in a ±1/(2N) octave window).
    public func smoothed(fraction: Double) -> FrequencyResponse {
        guard fraction > 0, frequencies.count > 2 else { return self }
        let half = 1 / (2 * fraction)
        var out = [Double](repeating: 0, count: frequencies.count)
        let power = magnitudeDB.map { pow(10, $0 / 10) }
        var lo = 0, hi = 0
        var sum = 0.0
        for i in frequencies.indices {
            let fLo = frequencies[i] * pow(2, -half)
            let fHi = frequencies[i] * pow(2, half)
            while hi < frequencies.count && frequencies[hi] <= fHi { sum += power[hi]; hi += 1 }
            while lo < hi && frequencies[lo] < fLo { sum -= power[lo]; lo += 1 }
            let count = max(hi - lo, 1)
            out[i] = (max(sum, 1e-20) / Double(count)).powerToDB
        }
        return FrequencyResponse(frequencies: frequencies, magnitudeDB: out, phaseDeg: phaseDeg)
    }

    /// Mean level between two frequencies (dB average on a log axis).
    public func averageLevel(from f1: Double, to f2: Double) -> Double {
        let vals = zip(frequencies, magnitudeDB).filter { $0.0 >= f1 && $0.0 <= f2 }.map(\.1)
        guard !vals.isEmpty else { return magnitude(at: sqrt(f1 * f2)) }
        return vals.reduce(0, +) / Double(vals.count)
    }

    public func offset(by dB: Double) -> FrequencyResponse {
        FrequencyResponse(frequencies: frequencies, magnitudeDB: magnitudeDB.map { $0 + dB }, phaseDeg: phaseDeg)
    }

    /// Adds a dB curve (e.g. an EQ or a calibration correction) point by point.
    public func adding(_ curve: (Double) -> Double) -> FrequencyResponse {
        FrequencyResponse(frequencies: frequencies, magnitudeDB: zip(frequencies, magnitudeDB).map { $1 + curve($0) }, phaseDeg: phaseDeg)
    }

    /// Normalizes so the mean in the band equals zero.
    public func normalized(from f1: Double = 300, to f2: Double = 3000) -> FrequencyResponse {
        offset(by: -averageLevel(from: f1, to: f2))
    }

    /// Weighted power average of several responses resampled onto one grid (the seat-weighted spatial average).
    public static func spatialAverage(_ responses: [FrequencyResponse], weights: [Double]? = nil, grid: [Double]? = nil) -> FrequencyResponse {
        guard let firstResponse = responses.first else { return FrequencyResponse(frequencies: [], magnitudeDB: []) }
        let g = grid ?? firstResponse.frequencies
        let w = weights ?? Array(repeating: 1, count: responses.count)
        let wSum = max(w.reduce(0, +), 1e-9)
        var out = [Double](repeating: 0, count: g.count)
        for (r, wi) in zip(responses, w) {
            for (i, f) in g.enumerated() { out[i] += wi * pow(10, r.magnitude(at: f) / 10) }
        }
        return FrequencyResponse(frequencies: g, magnitudeDB: out.map { ($0 / wSum).powerToDB })
    }

    /// Complex sum of responses that carry phase (e.g. two speakers playing together).
    public static func complexSum(_ responses: [FrequencyResponse], grid: [Double]) -> FrequencyResponse {
        var mags = [Double](), phs = [Double]()
        for f in grid {
            var s = Complex.zero
            for r in responses {
                let m = r.magnitude(at: f).dBToLinear
                let p = (r.phase(at: f) ?? 0) * Double.pi / 180
                s = s + Complex.polar(m, p)
            }
            mags.append(s.dB); phs.append(s.phase * 180 / Double.pi)
        }
        return FrequencyResponse(frequencies: grid, magnitudeDB: mags, phaseDeg: phs)
    }
}

/// Unwraps a radian phase sequence and returns degrees.
public func unwrapPhaseDegrees(_ radians: [Double]) -> [Double] {
    guard var prev = radians.first else { return [] }
    var offset = 0.0
    var out = [prev * 180 / Double.pi]
    for r in radians.dropFirst() {
        var d = r - prev
        while d > Double.pi { offset -= 2 * Double.pi; d -= 2 * Double.pi }
        while d < -Double.pi { offset += 2 * Double.pi; d += 2 * Double.pi }
        out.append((r + offset) * 180 / Double.pi)
        prev = r
    }
    return out
}
