import Foundation

/// Normalized biquad coefficients (a0 == 1).
public struct Biquad: Codable, Equatable, Sendable {
    public var b0, b1, b2, a1, a2: Double

    public init(b0: Double, b1: Double, b2: Double, a1: Double, a2: Double) {
        self.b0 = b0; self.b1 = b1; self.b2 = b2; self.a1 = a1; self.a2 = a2
    }

    public static let identity = Biquad(b0: 1, b1: 0, b2: 0, a1: 0, a2: 0)

    /// Complex response at frequency f (Hz) for sample rate fs.
    public func response(at f: Double, sampleRate fs: Double) -> Complex {
        let w = 2 * Double.pi * f / fs
        let z1 = Complex(cos(-w), sin(-w))
        let z2 = Complex(cos(-2 * w), sin(-2 * w))
        let num = Complex(b0) + z1 * b1 + z2 * b2
        let den = Complex.one + z1 * a1 + z2 * a2
        return num / den
    }

    // MARK: RBJ cookbook designs

    /// Peaking ("bell") EQ.
    public static func peaking(f0: Double, gainDB: Double, q: Double, sampleRate fs: Double) -> Biquad {
        let A = pow(10, gainDB / 40)
        let w0 = 2 * Double.pi * min(f0, fs * 0.49) / fs
        let alpha = sin(w0) / (2 * max(q, 0.05))
        let a0 = 1 + alpha / A
        return Biquad(b0: (1 + alpha * A) / a0, b1: (-2 * cos(w0)) / a0, b2: (1 - alpha * A) / a0,
                      a1: (-2 * cos(w0)) / a0, a2: (1 - alpha / A) / a0)
    }

    public static func lowPass(f0: Double, q: Double, sampleRate fs: Double) -> Biquad {
        let w0 = 2 * Double.pi * min(f0, fs * 0.49) / fs
        let alpha = sin(w0) / (2 * q)
        let c = cos(w0)
        let a0 = 1 + alpha
        return Biquad(b0: (1 - c) / 2 / a0, b1: (1 - c) / a0, b2: (1 - c) / 2 / a0, a1: -2 * c / a0, a2: (1 - alpha) / a0)
    }

    public static func highPass(f0: Double, q: Double, sampleRate fs: Double) -> Biquad {
        let w0 = 2 * Double.pi * min(f0, fs * 0.49) / fs
        let alpha = sin(w0) / (2 * q)
        let c = cos(w0)
        let a0 = 1 + alpha
        return Biquad(b0: (1 + c) / 2 / a0, b1: -(1 + c) / a0, b2: (1 + c) / 2 / a0, a1: -2 * c / a0, a2: (1 - alpha) / a0)
    }

    /// First-order high/low pass expressed as a biquad (b2 = a2 = 0).
    public static func firstOrder(lowPass: Bool, f0: Double, sampleRate fs: Double) -> Biquad {
        let k = tan(Double.pi * min(f0, fs * 0.49) / fs)
        let a0 = k + 1
        if lowPass {
            return Biquad(b0: k / a0, b1: k / a0, b2: 0, a1: (k - 1) / a0, a2: 0)
        } else {
            return Biquad(b0: 1 / a0, b1: -1 / a0, b2: 0, a1: (k - 1) / a0, a2: 0)
        }
    }

    /// First-order all-pass: unity gain, phase goes 0 → -180° through f0 (-90° at f0).
    public static func firstOrderAllPass(f0: Double, sampleRate fs: Double) -> Biquad {
        let k = tan(Double.pi * min(f0, fs * 0.49) / fs)
        let c = (k - 1) / (k + 1)
        return Biquad(b0: c, b1: 1, b2: 0, a1: c, a2: 0)
    }
}

/// Runs a cascade of biquads over samples. Transposed direct form II.
public struct BiquadCascade: Sendable {
    public private(set) var sections: [Biquad]
    private var z1: [Double]
    private var z2: [Double]

    public init(_ sections: [Biquad]) {
        self.sections = sections
        z1 = Array(repeating: 0, count: sections.count)
        z2 = Array(repeating: 0, count: sections.count)
    }

    public mutating func reset() {
        for i in z1.indices { z1[i] = 0; z2[i] = 0 }
    }

    @inline(__always)
    public mutating func process(_ x: Double) -> Double {
        var v = x
        for i in sections.indices {
            let s = sections[i]
            let y = s.b0 * v + z1[i]
            z1[i] = s.b1 * v - s.a1 * y + z2[i]
            z2[i] = s.b2 * v - s.a2 * y
            v = y
        }
        return v
    }

    public mutating func process(_ buffer: [Double]) -> [Double] {
        buffer.map { process($0) }
    }
}

// MARK: - Conversions

public enum BandwidthMath {
    /// Bandwidth in octaves -> Q (constant-Q bell definition).
    public static func q(fromOctaves bw: Double) -> Double {
        let b = max(bw, 0.001)
        let p = pow(2, b)
        return p.squareRoot() / (p - 1)
    }

    /// Q -> bandwidth in octaves.
    public static func octaves(fromQ q: Double) -> Double {
        let qq = max(q, 0.01)
        let x = 1 / (2 * qq)
        return 2 / log(2) * asinh(x)
    }
}

public extension Double {
    var dBToLinear: Double { pow(10, self / 20) }
    var linearToDB: Double { 20 * log10(Swift.max(abs(self), 1e-12)) }
    var powerToDB: Double { 10 * log10(Swift.max(self, 1e-20)) }
    func clamped(_ lo: Double, _ hi: Double) -> Double { Swift.min(Swift.max(self, lo), hi) }
}
