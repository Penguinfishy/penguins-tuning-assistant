import Foundation

public enum SPLWeighting: String, Codable, CaseIterable, Sendable, Identifiable {
    case c = "C", a = "A", z = "Z"
    public var id: String { rawValue }
    public var label: String { "dB(\(rawValue))" }
}

public enum SPLTimeConstant: String, Codable, CaseIterable, Sendable, Identifiable {
    case slow = "Slow", fast = "Fast"
    public var id: String { rawValue }
    /// Exponential time constant in seconds (IEC 61672: Fast 125 ms, Slow 1 s).
    public var seconds: Double { self == .slow ? 1.0 : 0.125 }
}

/// A and C weighting curves. Formulas as given on Wikipedia (citing IEC 61672-1).
/// UNVERIFIED against the paid IEC standard itself; the unit tests check them against the handout's computed table.
public enum WeightingCurves {
    private static let f1sq = 20.598997 * 20.598997
    private static let f2sq = 107.65265 * 107.65265
    private static let f3sq = 737.86223 * 737.86223
    private static let f4sq = 12194.217 * 12194.217

    public static func aWeightDB(_ f: Double) -> Double {
        let f2 = f * f
        let ra = f4sq * f2 * f2 / ((f2 + f1sq) * ((f2 + f2sq) * (f2 + f3sq)).squareRoot() * (f2 + f4sq))
        return 20 * log10(ra) + 2.00
    }

    public static func cWeightDB(_ f: Double) -> Double {
        let f2 = f * f
        let rc = f4sq * f2 / ((f2 + f1sq) * (f2 + f4sq))
        return 20 * log10(rc) + 0.06
    }

    public static func weightDB(_ w: SPLWeighting, _ f: Double) -> Double {
        switch w {
        case .a: return aWeightDB(f)
        case .c: return cWeightDB(f)
        case .z: return 0
        }
    }

    /// Level of a signal with the given power spectral shape after weighting, relative to unweighted.
    /// `spectrumDB(f)` is the per-Hz power density in dB (pink noise = -10·log10(f)).
    public static func weightedLevel(_ w: SPLWeighting, spectrumDB: (Double) -> Double, from fLo: Double = 20, to fHi: Double = 20_000) -> Double {
        var sumW = 0.0, sumZ = 0.0
        let grid = FrequencyResponse.logGrid(from: fLo, to: fHi, pointsPerOctave: 24)
        for i in 0..<(grid.count - 1) {
            let f = sqrt(grid[i] * grid[i + 1])
            let df = grid[i + 1] - grid[i]
            let p = pow(10, spectrumDB(f) / 10) * df
            sumZ += p
            sumW += p * pow(10, weightDB(w, f) / 10)
        }
        return 10 * log10(sumW / sumZ)
    }

    /// C minus A for band-limited pink noise — the offset to convert a dB(A) reading of the app's own pink noise into dB(C).
    /// This is an estimate: exact only for the app's own test signal (handout §6).
    public static func pinkNoiseCminusA(from fLo: Double = 20, to fHi: Double = 20_000) -> Double {
        let pink: (Double) -> Double = { -10 * log10($0) }
        return weightedLevel(.c, spectrumDB: pink, from: fLo, to: fHi) - weightedLevel(.a, spectrumDB: pink, from: fLo, to: fHi)
    }

    /// Converts a typed reading to the internal C reference. C is primary, A is compensated by curve (handout §6).
    public static func toC(reading: Double, weighting: SPLWeighting, signalBand: ClosedRange<Double> = 20...20_000) -> (value: Double, isEstimate: Bool) {
        switch weighting {
        case .c: return (reading, false)
        case .a: return (reading + pinkNoiseCminusA(from: signalBand.lowerBound, to: signalBand.upperBound), true)
        case .z:
            let pink: (Double) -> Double = { -10 * log10($0) }
            return (reading + weightedLevel(.c, spectrumDB: pink, from: signalBand.lowerBound, to: signalBand.upperBound), true)
        }
    }
}

/// Mic correction curve (frequency → dB to add to the measured response).
public struct MicCalibration: Codable, Equatable, Sendable {
    public var name: String
    public var sensitivityMVPerPa: Double?
    /// Points are the mic's deviation (gain relative to 1 kHz). Correction = -deviation.
    public var points: [CalPoint]
    public var isApproximate: Bool

    public struct CalPoint: Codable, Equatable, Sendable {
        public var frequency: Double
        public var gainDB: Double
        public init(frequency: Double, gainDB: Double) { self.frequency = frequency; self.gainDB = gainDB }
    }

    public init(name: String, sensitivityMVPerPa: Double? = nil, points: [CalPoint], isApproximate: Bool = false) {
        self.name = name; self.sensitivityMVPerPa = sensitivityMVPerPa; self.points = points.sorted { $0.frequency < $1.frequency }
        self.isApproximate = isApproximate
    }

    public static let flat = MicCalibration(name: "No calibration file", points: [])

    /// The mic's own deviation at f (interpolated on log f, held flat outside the data).
    public func deviationDB(at f: Double) -> Double {
        guard let first = points.first, let last = points.last else { return 0 }
        if f <= first.frequency { return first.gainDB }
        if f >= last.frequency { return last.gainDB }
        let idx = points.firstIndex { $0.frequency >= f } ?? points.count - 1
        let a = points[idx - 1], b = points[idx]
        let t = log(f / a.frequency) / log(b.frequency / a.frequency)
        return a.gainDB + t * (b.gainDB - a.gainDB)
    }

    public func correctionDB(at f: Double) -> Double { -deviationDB(at: f) }

    /// Parses REW/ARTA-style text calibration files: comment lines starting with %, *, # or ";",
    /// optional "key = value" lines, then "frequency gain [phase]" columns.
    public static func parse(text: String, fallbackName: String) -> MicCalibration {
        var name = fallbackName
        var sens: Double?
        var pts: [CalPoint] = []
        for rawLine in text.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("%") || line.hasPrefix("*") || line.hasPrefix("#") || line.hasPrefix(";") { continue }
            if line.contains("=") {
                let parts = line.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
                if parts.count == 2 {
                    if parts[0].lowercased() == "name" { name = parts[1] }
                    if parts[0].lowercased() == "sensitivity" {
                        sens = Double(parts[1].split(separator: " ").first.map(String.init) ?? "")
                    }
                }
                continue
            }
            let cols = line.split(whereSeparator: { $0 == " " || $0 == "\t" || $0 == "," }).compactMap { Double($0) }
            if cols.count >= 2, cols[0] > 0 { pts.append(CalPoint(frequency: cols[0], gainDB: cols[1])) }
        }
        return MicCalibration(name: name, sensitivityMVPerPa: sens, points: pts)
    }

    /// APPROXIMATE Shure SM58 correction. Shape is a rough reading of the published SM58 response:
    /// bass roll-off below ~100 Hz, presence lift around 4–6 kHz, roll-off above ~10 kHz.
    /// UNVERIFIED: not digitized from Shure data or measured against a measurement mic. Results are approximate.
    public static let sm58Approximate = MicCalibration(
        name: "Shure SM58 (approximate built-in curve)",
        points: [
            .init(frequency: 20, gainDB: -14), .init(frequency: 40, gainDB: -9), .init(frequency: 60, gainDB: -6),
            .init(frequency: 100, gainDB: -2.5), .init(frequency: 150, gainDB: -0.5), .init(frequency: 300, gainDB: 0),
            .init(frequency: 1000, gainDB: 0), .init(frequency: 2000, gainDB: 1), .init(frequency: 3000, gainDB: 3),
            .init(frequency: 4500, gainDB: 5), .init(frequency: 6000, gainDB: 4.5), .init(frequency: 8000, gainDB: 2),
            .init(frequency: 10_000, gainDB: 0), .init(frequency: 12_000, gainDB: -3), .init(frequency: 15_000, gainDB: -8),
            .init(frequency: 20_000, gainDB: -15),
        ],
        isApproximate: true)
}

/// Digital A/C weighting filters for the live SPL meter (bilinear designs of the IEC pole positions, normalized to 0 dB at 1 kHz).
public enum WeightingFilter {
    public static func sections(_ w: SPLWeighting, sampleRate fs: Double) -> [Biquad] {
        guard w != .z else { return [] }
        var s: [Biquad] = [
            .highPass(f0: 20.598997, q: 0.5, sampleRate: fs),   // double pole at 20.6 Hz
            .lowPass(f0: min(12_194.217, fs * 0.45), q: 0.5, sampleRate: fs), // double pole at 12.2 kHz
        ]
        if w == .a {
            s.append(.firstOrder(lowPass: false, f0: 107.65265, sampleRate: fs))
            s.append(.firstOrder(lowPass: false, f0: 737.86223, sampleRate: fs))
        }
        // Normalize to 0 dB at 1 kHz
        var h = Complex.one
        for b in s { h = h * b.response(at: 1000, sampleRate: fs) }
        let g = 1 / max(h.magnitude, 1e-9)
        s[0].b0 *= g; s[0].b1 *= g; s[0].b2 *= g
        return s
    }
}
