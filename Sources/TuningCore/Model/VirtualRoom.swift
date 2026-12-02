import Foundation

/// A simulated room for Demo mode and tests. It produces believable speaker responses (roll-offs, room modes,
/// boundary reflections, per-mic variation) and arrival times from distances, so every screen can be tried with no gear connected.
/// Demo data is always labeled as simulated in the UI and reports.
public struct VirtualRoom: Sendable {
    public var layout: SpeakerLayout
    public var positions: RoomPositions
    public var seed: UInt64
    /// Speakers that are wired upside down in the simulation (for testing auto-flip).
    public var invertedSpeakers: Set<String>

    public init(layout: SpeakerLayout = .michaelsRig, positions: RoomPositions? = nil, seed: UInt64 = 42, invertedSpeakers: Set<String> = ["RearSub"]) {
        self.layout = layout
        self.seed = seed
        self.invertedSpeakers = invertedSpeakers
        if let p = positions { self.positions = p } else {
            let parsed = (try? PositionImport.parseJSON(Data(PositionImport.exampleJSON.utf8), knownSpeakers: layout.speakers.map(\.name))) ?? RoomPositions()
            var p = parsed
            p.seat = [72, 100, 46]
            self.positions = p
        }
    }

    static let speedOfSoundInPerMs = 13.504 // inches per millisecond

    public func distanceInches(_ speaker: String, mic offset: [Double] = [0, 0, 0]) -> Double {
        let seat = positions.seat ?? [72, 100, 46]
        let m = [seat[0] + offset[0], seat[1] - offset[1], seat[2] + offset[2]]
        return positions.speakers.first { $0.speaker == speaker }?.distance(to: m) ?? 100
    }

    /// Simulated per-mic measurement and spatial average for a speaker, with the given settings already in the chain
    /// (so later passes "test with previous settings in the DSPs").
    public func measure(_ sp: Speaker, mics: [MicSlot], settings: SpeakerSettings? = nil, pass: Int = 0, noiseDB: Double = 0.4) -> SpeakerMeasurement {
        var rng = SplitMix64(seed: seed &+ sp.name.unicodeScalars.reduce(UInt64(7)) { $0 &* 131 &+ UInt64($1.value) } &+ UInt64(pass) &* 7919)
        let grid = FrequencyResponse.logGrid(from: 20, to: 20_000, pointsPerOctave: 48)
        var perMic: [String: FrequencyResponse] = [:]
        var weights: [Double] = []
        var responses: [FrequencyResponse] = []
        let baseDist = distanceInches(sp.name)
        let arrival = baseDist / Self.speedOfSoundInPerMs
        // Stable per-speaker character (independent of pass)
        var charRng = SplitMix64(seed: seed &+ UInt64(sp.name.unicodeScalars.reduce(0) { $0 &* 31 &+ UInt64($1.value) }))
        let modes: [(f: Double, q: Double, g: Double)] = sp.isSub || sp.isPrimary
            ? [(39, 6, -7), (52, 8, 7), (90, 9, -11), (120, 5, 4), (266, 4, 4), (525, 5, 3.5), (659, 6, 3)]
            : (0..<5).map { _ in (40 + charRng.nextDouble() * 400, 3 + charRng.nextDouble() * 6, (charRng.nextDouble() - 0.5) * 12) }
        let lowCorner = sp.isSub ? 22.0 : (sp.role == .height ? 90 : 55)
        let highCorner = sp.isSub ? 140.0 : 14_000
        let tilt = (charRng.nextDouble() - 0.5) * 2
        for mic in mics {
            let micDist = distanceInches(sp.name, mic: mic.offsetInches)
            let reflectDelayMs = 2.2 + charRng.nextDouble() * 2 + (micDist - baseDist) / Self.speedOfSoundInPerMs * 3
            var mags: [Double] = [], phs: [Double] = []
            for f in grid {
                var h = Complex.one
                // Speaker band limits (2nd-order high-pass, low-pass)
                let hp = Biquad.highPass(f0: lowCorner, q: 0.8, sampleRate: 96_000).response(at: f, sampleRate: 96_000)
                let lp = sp.isSub ? Biquad.lowPass(f0: highCorner, q: 0.7, sampleRate: 96_000).response(at: f, sampleRate: 96_000)
                                  : Biquad.lowPass(f0: highCorner, q: 0.6, sampleRate: 96_000).response(at: f, sampleRate: 96_000)
                h = h * hp * lp
                for md in modes {
                    let shifted = md.f * (1 + (mic.offsetInches[0] / 400))
                    h = h * Biquad.peaking(f0: shifted, gainDB: md.g, q: md.q, sampleRate: 96_000).response(at: f, sampleRate: 96_000)
                }
                // One strong early reflection → comb filtering above ~300 Hz, softened
                let refl = Complex.polar(0.35 * min(1, 400 / f + 0.2), -2 * Double.pi * f * reflectDelayMs / 1000)
                h = h * (Complex.one + refl)
                let tiltDB = tilt * log2(f / 1000) * 0.5
                let noise = (rng.nextDouble() - 0.5) * 2 * noiseDB
                let polarity = invertedSpeakers.contains(sp.name) ? -1.0 : 1.0
                var c = h * Complex(polarity * (tiltDB + noise).dBToLinear)
                if let s = settings { c = c * s.response(at: f, includeDelay: false) }
                mags.append(c.dB + 75)
                phs.append(c.phase)
            }
            let r = FrequencyResponse(frequencies: grid, magnitudeDB: mags, phaseDeg: unwrapPhaseDegrees(phs))
            perMic[mic.name] = r
            responses.append(r)
            weights.append(mic.weight)
        }
        var avg = FrequencyResponse.spatialAverage(responses, weights: weights, grid: grid)
        avg.phaseDeg = responses.first?.phaseDeg
        // Polarity as measured: peak sign follows the wiring and any flip in the chain
        let chainFlip = settings?.polarityInverted ?? false
        let negative = invertedSpeakers.contains(sp.name) != chainFlip
        return SpeakerMeasurement(speaker: sp.name, response: avg, arrivalMs: arrival + (settings?.delayMs ?? 0),
                                  peakIsNegative: negative, perMic: perMic, thdPercent: 0.3 + rng.nextDouble() * 0.5, snrDB: 55 + rng.nextDouble() * 10)
    }

    /// Simulated SPL meter reading for an output level (for Demo mode's SPL walk).
    public func splFor(speaker: String, outputDBFS: Double) -> Double {
        let sens = 104.0 - 20 * log10(distanceInches(speaker) / 39.37)
        var v = sens + outputDBFS
        if v > 82 { v = 82 + (v - 82) * 0.6 } // compression near the top
        return v
    }

    /// Builds a recording of the sweep through a simple impulse (delay, polarity, gain) for analyzer tests.
    public static func syntheticRecording(sweep: LogSweep, delayMs: Double, inverted: Bool, gainDB: Double = -6) -> [Double] {
        let s = sweep.samples()
        let d = Int(delayMs / 1000 * sweep.sampleRate)
        var out = [Double](repeating: 0, count: s.count + d)
        let g = gainDB.dBToLinear * (inverted ? -1 : 1)
        for i in s.indices { out[i + d] += s[i] * g }
        return out
    }
}
