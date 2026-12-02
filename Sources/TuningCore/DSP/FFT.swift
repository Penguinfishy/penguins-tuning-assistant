import Foundation

/// Minimal complex number. Kept in-house so the core has no platform dependencies.
public struct Complex: Equatable, Codable, Sendable {
    public var re: Double
    public var im: Double
    public init(_ re: Double, _ im: Double = 0) { self.re = re; self.im = im }
    public static let zero = Complex(0, 0)
    public static let one = Complex(1, 0)
    public static func + (a: Complex, b: Complex) -> Complex { Complex(a.re + b.re, a.im + b.im) }
    public static func - (a: Complex, b: Complex) -> Complex { Complex(a.re - b.re, a.im - b.im) }
    public static func * (a: Complex, b: Complex) -> Complex {
        Complex(a.re * b.re - a.im * b.im, a.re * b.im + a.im * b.re)
    }
    public static func * (a: Complex, s: Double) -> Complex { Complex(a.re * s, a.im * s) }
    public static func / (a: Complex, b: Complex) -> Complex {
        let d = b.re * b.re + b.im * b.im
        guard d > 0 else { return .zero }
        return Complex((a.re * b.re + a.im * b.im) / d, (a.im * b.re - a.re * b.im) / d)
    }
    public static prefix func - (a: Complex) -> Complex { Complex(-a.re, -a.im) }
    public var conj: Complex { Complex(re, -im) }
    public var magnitude: Double { (re * re + im * im).squareRoot() }
    public var magnitudeSquared: Double { re * re + im * im }
    public var phase: Double { atan2(im, re) }
    public var dB: Double { 20 * log10(max(magnitude, 1e-12)) }
    public static func polar(_ r: Double, _ theta: Double) -> Complex { Complex(r * cos(theta), r * sin(theta)) }
}

/// Iterative radix-2 FFT. Pure Swift so the analysis core stays portable.
public enum FFT {
    public static func nextPowerOfTwo(_ n: Int) -> Int {
        var p = 1
        while p < n { p <<= 1 }
        return p
    }

    /// In-place forward (inverse == false) or inverse FFT. Length must be a power of two.
    public static func transform(_ data: inout [Complex], inverse: Bool = false) {
        let n = data.count
        guard n > 1 else { return }
        precondition(n & (n - 1) == 0, "FFT length must be a power of two")
        // Bit reversal
        var j = 0
        for i in 1..<n {
            var bit = n >> 1
            while j & bit != 0 { j ^= bit; bit >>= 1 }
            j ^= bit
            if i < j { data.swapAt(i, j) }
        }
        var len = 2
        let sign: Double = inverse ? 1 : -1
        while len <= n {
            let ang = sign * 2 * Double.pi / Double(len)
            let wl = Complex(cos(ang), sin(ang))
            var i = 0
            while i < n {
                var w = Complex.one
                let half = len / 2
                for k in 0..<half {
                    let u = data[i + k]
                    let v = data[i + k + half] * w
                    data[i + k] = u + v
                    data[i + k + half] = u - v
                    w = w * wl
                }
                i += len
            }
            len <<= 1
        }
        if inverse {
            let s = 1.0 / Double(n)
            for i in 0..<n { data[i] = data[i] * s }
        }
    }

    /// Real signal -> complex spectrum (full length, zero padded to `size`).
    public static func forward(real: [Double], size: Int? = nil) -> [Complex] {
        let n = nextPowerOfTwo(size ?? real.count)
        var buf = [Complex](repeating: .zero, count: n)
        for i in 0..<min(real.count, n) { buf[i] = Complex(real[i]) }
        transform(&buf)
        return buf
    }

    /// Complex spectrum -> real signal.
    public static func inverseReal(_ spectrum: [Complex]) -> [Double] {
        var buf = spectrum
        transform(&buf, inverse: true)
        return buf.map { $0.re }
    }

    /// Linear convolution via FFT.
    public static func convolve(_ a: [Double], _ b: [Double]) -> [Double] {
        let outLen = a.count + b.count - 1
        let n = nextPowerOfTwo(outLen)
        let fa = forward(real: a, size: n)
        let fb = forward(real: b, size: n)
        var prod = [Complex](repeating: .zero, count: n)
        for i in 0..<n { prod[i] = fa[i] * fb[i] }
        return Array(inverseReal(prod).prefix(outLen))
    }

    /// Cross-correlation of b against a. Returns (lag in samples where b best matches a, peak value with sign).
    public static func crossCorrelationPeak(_ a: [Double], _ b: [Double], maxLag: Int) -> (lag: Int, value: Double) {
        let n = nextPowerOfTwo(a.count + b.count)
        let fa = forward(real: a, size: n)
        let fb = forward(real: b, size: n)
        var prod = [Complex](repeating: .zero, count: n)
        for i in 0..<n { prod[i] = fa[i] * fb[i].conj }
        let r = inverseReal(prod)
        var bestLag = 0
        var best = 0.0
        for lag in -maxLag...maxLag {
            let idx = lag >= 0 ? lag : n + lag
            guard idx >= 0 && idx < n else { continue }
            if abs(r[idx]) > abs(best) { best = r[idx]; bestLag = lag }
        }
        return (bestLag, best)
    }
}
