import Foundation
import TuningCore

/// Meter ballistics so readings are steady enough to read and act on:
/// RMS is averaged in the energy domain (~300 ms), peaks hold and fall back at 12 dB per second.
struct MeterBallistics {
    var rmsTau = 0.3
    var peakFallDBPerSecond = 12.0
    private var meanSquare: [Double] = []
    private var peak: [Double] = []

    mutating func update(_ raw: [LevelReading], dt: Double) -> [LevelReading] {
        if meanSquare.count != raw.count {
            meanSquare = raw.map { pow(10, $0.rmsDBFS / 10) }
            peak = raw.map(\.peakDBFS)
        }
        let a = 1 - exp(-dt / rmsTau)
        var out: [LevelReading] = []
        for i in raw.indices {
            let ms = pow(10, raw[i].rmsDBFS / 10)
            meanSquare[i] += a * (ms - meanSquare[i])
            peak[i] = max(raw[i].peakDBFS, peak[i] - peakFallDBPerSecond * dt)
            out.append(LevelReading(rmsDBFS: meanSquare[i].powerToDB, peakDBFS: peak[i]))
        }
        return out
    }
}
