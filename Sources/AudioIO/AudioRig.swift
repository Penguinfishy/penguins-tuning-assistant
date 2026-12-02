import Foundation
import AVFoundation
import CoreAudio
import IOKit.pwr_mgt
import TuningCore
import os

/// What the output is currently playing. Everything goes through one hard limiter.
public enum OutputProgram: Equatable {
    case silence
    case tone(channel: Int, frequency: Double, levelDBFS: Double)
    case pink(channel: Int, levelDBFS: Double)
    /// One-shot buffers (sweeps), one or more output channels at once (pair and combined tests).
    case oneShot(id: UUID)
    /// Multichannel media: one buffer per output channel.
    case media(id: UUID)
}

/// Render-thread state. Guarded by an unfair lock; every critical section is tiny.
final class RenderState: @unchecked Sendable {
    var lock = os_unfair_lock()
    var program: OutputProgram = .silence
    var phase = 0.0
    var sampleRate = 48_000.0
    var channelCount = 2
    // Gain ramp + limiter
    var currentGain: Float = 0
    var targetGain: Float = 0
    var rampPerSample: Float = 1.0 / 9600
    var ceilingLinear: Float = Float(SafetyLimits.absoluteOutputCeilingDBFS.dBToLinear)
    // Pink noise state
    var pinkGen = PinkNoiseGenerator(seed: 7)
    var pinkScale = 1.0
    var pinkTarget = 1.0
    // One-shot buffer
    var oneShot: [(channel: Int, samples: [Float])] = []
    var oneShotLength = 0
    var oneShotIndex = 0
    var oneShotStartSampleTime: Double = -1
    var oneShotDone = false
    // Media
    var media: [[Float]] = []
    var mediaIndex = 0
    var mediaLoop = false
    // Output meters
    var outPeak: [Float] = []
    var outSumSq: [Float] = []
    var outCount = 0
    var limiterHits = 0
}

/// Owns one AVAudioEngine: inputs from one device, outputs to one device.
/// For timing work, input and output should be the same device (or an aggregate), so both share a sample clock.
public final class AudioRig: @unchecked Sendable {
    public private(set) var engine = AVAudioEngine()
    public private(set) var inputDevice: AudioDeviceInfo?
    public private(set) var outputDevice: AudioDeviceInfo?
    public private(set) var sampleRate: Double = 48_000
    public private(set) var isRunning = false
    public var sharesClock: Bool { inputDevice?.uid == outputDevice?.uid && inputDevice != nil }

    private var source: AVAudioSourceNode?
    private let state = RenderState()

    // Input side
    private var inLock = os_unfair_lock()
    private var inPeak: [Float] = []
    private var inSumSq: [Float] = []
    private var inCount = 0
    private var recording: [[Float]]? = nil
    private var recordingChannels: [Int] = []
    private var recordingFirstSampleTime: Double = -1
    private var blockPeakLog: [[Float]] = []
    private var sleepAssertion: IOPMAssertionID = 0
    // Live SPL probe on the seat mic: weighted mean-square accumulator
    private var splChannel: Int?
    private var splCascade = BiquadCascade([])
    private var splSumSq = 0.0
    private var splCount = 0

    public init() {}

    // MARK: Permissions

    public static func requestMicrophoneAccess() async -> Bool {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: return true
        case .notDetermined: return await AVCaptureDevice.requestAccess(for: .audio)
        default: return false
        }
    }

    // MARK: Start / stop

    /// Configures devices and the measurement sample rate (96 k preferred, highest available ≥ 48 k otherwise).
    public func start(input: AudioDeviceInfo?, output: AudioDeviceInfo?, preferredRate: Double = SafetyLimits.preferredSampleRate) throws {
        stop()
        engine = AVAudioEngine()
        inputDevice = input
        outputDevice = output

        // Pick and set the rate on the device(s)
        let dev = output ?? input
        if let d = dev {
            guard let rate = d.measurementRate else {
                throw AudioRigError.sampleRateTooLow(device: d.name, best: d.availableSampleRates.max() ?? d.nominalSampleRate)
            }
            let r = d.availableSampleRates.contains(preferredRate) ? preferredRate : rate
            sampleRate = AudioDevices.setSampleRate(d.id, r)
            if let i = input, i.uid != d.uid { AudioDevices.setSampleRate(i.id, sampleRate) }
            if sampleRate < SafetyLimits.minimumSampleRate {
                throw AudioRigError.sampleRateTooLow(device: d.name, best: sampleRate)
            }
        }

        if let o = output {
            try engine.outputNode.auAudioUnit.setDeviceID(o.id)
        }
        if let i = input {
            try engine.inputNode.auAudioUnit.setDeviceID(i.id)
        }

        // Output graph: source node → output node, one discrete channel per device output.
        let outChannels = max(1, output?.outputChannels ?? 2)
        state.sampleRate = sampleRate
        state.channelCount = outChannels
        state.outPeak = Array(repeating: 0, count: outChannels)
        state.outSumSq = Array(repeating: 0, count: outChannels)
        state.rampPerSample = Float(1.0 / (0.25 * sampleRate)) // 250 ms ramps
        let layout = AVAudioChannelLayout(layoutTag: kAudioChannelLayoutTag_DiscreteInOrder | UInt32(outChannels))!
        let fmt = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channelLayout: layout)
        let st = state
        let src = AVAudioSourceNode(format: fmt) { _, timestamp, frameCount, abl -> OSStatus in
            AudioRig.render(st, timestamp: timestamp, frames: Int(frameCount), abl: abl)
            return noErr
        }
        source = src
        engine.attach(src)
        if output != nil {
            engine.connect(src, to: engine.outputNode, format: fmt)
        }

        // Input taps
        if let i = input, i.inputChannels > 0 {
            let inFmt = engine.inputNode.inputFormat(forBus: 0)
            let n = Int(inFmt.channelCount)
            os_unfair_lock_lock(&inLock)
            inPeak = Array(repeating: 0, count: n); inSumSq = Array(repeating: 0, count: n); inCount = 0
            os_unfair_lock_unlock(&inLock)
            engine.inputNode.installTap(onBus: 0, bufferSize: 2048, format: inFmt) { [weak self] buffer, when in
                self?.handleInput(buffer, when: when)
            }
        }
        engine.prepare()
        try engine.start()
        isRunning = true
    }

    public func stop() {
        setProgram(.silence, immediate: true)
        if isRunning {
            engine.inputNode.removeTap(onBus: 0)
            engine.stop()
        }
        isRunning = false
        allowSleep()
    }

    // MARK: Render

    private static func render(_ s: RenderState, timestamp: UnsafePointer<AudioTimeStamp>, frames: Int, abl: UnsafeMutablePointer<AudioBufferList>) {
        let buffers = UnsafeMutableAudioBufferListPointer(abl)
        for b in buffers { if let d = b.mData { memset(d, 0, Int(b.mDataByteSize)) } }
        os_unfair_lock_lock(&s.lock)
        defer { os_unfair_lock_unlock(&s.lock) }
        let nCh = min(buffers.count, s.channelCount)
        func out(_ ch: Int) -> UnsafeMutablePointer<Float>? {
            guard ch >= 0 && ch < nCh else { return nil }
            return buffers[ch].mData?.assumingMemoryBound(to: Float.self)
        }
        let ceiling = s.ceilingLinear
        for i in 0..<frames {
            // Smooth gain ramp (start low, ramp up; ramp down before stopping)
            if s.currentGain < s.targetGain { s.currentGain = min(s.targetGain, s.currentGain + s.rampPerSample) }
            else if s.currentGain > s.targetGain { s.currentGain = max(s.targetGain, s.currentGain - s.rampPerSample) }
            let g = s.currentGain
            switch s.program {
            case .silence:
                break
            case .tone(let ch, let f, let lvl):
                let v = Float(sin(s.phase) * lvl.dBToLinear)
                s.phase += 2 * Double.pi * f / s.sampleRate
                if s.phase > 2 * Double.pi { s.phase -= 2 * Double.pi }
                if let p = out(ch) { p[i] = limit(v * g, ceiling, s) }
            case .pink(let ch, _):
                let pink = s.pinkGen.next() // unit RMS
                s.pinkScale += (s.pinkTarget - s.pinkScale) * 0.0005 // ~20 ms glide at 48–96 kHz
                if let p = out(ch) { p[i] = limit(Float(pink * s.pinkScale) * g, ceiling, s) }
            case .oneShot:
                if s.oneShotIndex < s.oneShotLength {
                    if s.oneShotIndex == 0 { s.oneShotStartSampleTime = timestamp.pointee.mSampleTime + Double(i) }
                    for b in s.oneShot where s.oneShotIndex < b.samples.count {
                        if let p = out(b.channel) { p[i] = limit(b.samples[s.oneShotIndex], ceiling, s) } // level baked in; no ramp
                    }
                    s.oneShotIndex += 1
                } else { s.oneShotDone = true }
            case .media:
                if s.mediaIndex >= (s.media.first?.count ?? 0) {
                    if s.mediaLoop { s.mediaIndex = 0 } else { s.oneShotDone = true; continue }
                }
                for (ch, buf) in s.media.enumerated() where ch < nCh && s.mediaIndex < buf.count {
                    out(ch)?[i] = limit(buf[s.mediaIndex] * g, ceiling, s)
                }
                s.mediaIndex += 1
            }
        }
        // Output meters
        for ch in 0..<nCh {
            guard let p = out(ch) else { continue }
            var pk: Float = 0, sq: Float = 0
            for i in 0..<frames { let v = p[i]; pk = max(pk, abs(v)); sq += v * v }
            if ch < s.outPeak.count { s.outPeak[ch] = max(s.outPeak[ch], pk); s.outSumSq[ch] += sq }
        }
        s.outCount += frames
    }

    @inline(__always)
    /// Soft-knee limiter: below 70 % of the ceiling the signal is untouched; above it, it bends smoothly toward
    /// the ceiling instead of clipping flat (hard clipping is what makes clicks and pops). Never exceeds the ceiling.
    private static func limit(_ v: Float, _ c: Float, _ s: RenderState) -> Float {
        let a = abs(v)
        let knee = c * 0.7
        if a <= knee { return v }
        if a > c { s.limiterHits += 1 }
        let over = (a - knee) / (c - knee)
        let shaped = knee + (c - knee) * tanhf(over)
        return v < 0 ? -shaped : shaped
    }

    // MARK: Program control

    /// Output ceiling in dBFS that the app never exceeds on its own (hard limiter). Clamped to the absolute ceiling.
    public func setCeiling(dBFS: Double) {
        os_unfair_lock_lock(&state.lock)
        state.ceilingLinear = Float(min(dBFS, absolutePeakDBFS).dBToLinear)
        os_unfair_lock_unlock(&state.lock)
    }

    /// The absolute peak limit. Normally the safety ceiling; raised only while a speaker the user consciously
    /// boosted is playing (never above -0.5 dBFS).
    public private(set) var absolutePeakDBFS = SafetyLimits.absoluteOutputCeilingDBFS
    public func setBoostedPeak(_ dBFS: Double?) {
        absolutePeakDBFS = min(dBFS ?? SafetyLimits.absoluteOutputCeilingDBFS, SafetyLimits.boostedPeakLimitDBFS)
    }

    public func setProgram(_ p: OutputProgram, immediate: Bool = false) {
        os_unfair_lock_lock(&state.lock)
        switch p {
        case .silence:
            state.targetGain = 0
            if immediate { state.currentGain = 0; state.program = .silence }
        case .tone(_, _, _):
            state.program = p; state.targetGain = 1
        case .pink(_, let lvl):
            // The generator is unit RMS, so the scale is exactly the requested RMS level.
            state.pinkScale = lvl.dBToLinear
            state.pinkTarget = lvl.dBToLinear
            state.program = p; state.targetGain = 1
        case .oneShot, .media:
            state.program = p; state.targetGain = 1
        }
        os_unfair_lock_unlock(&state.lock)
        if case .silence = p, !immediate {
            // After the ramp-down, really go silent.
            DispatchQueue.global().asyncAfter(deadline: .now() + 0.3) { [state] in
                os_unfair_lock_lock(&state.lock)
                if state.targetGain == 0 { state.program = .silence }
                os_unfair_lock_unlock(&state.lock)
            }
        }
    }

    public var currentProgram: OutputProgram {
        os_unfair_lock_lock(&state.lock); defer { os_unfair_lock_unlock(&state.lock) }
        return state.program
    }

    public func playTestTone(channel: Int) { setProgram(.tone(channel: channel, frequency: 1000, levelDBFS: SafetyLimits.testToneDBFS)) }
    /// Pink noise at an RMS level. Capped so its peaks (≈14 dB above RMS) stay under the absolute ceiling.
    public func playPink(channel: Int, levelDBFS: Double) {
        let cap = absolutePeakDBFS - PinkNoiseGenerator.crestFactorDB
        setProgram(.pink(channel: channel, levelDBFS: min(levelDBFS, cap)))
    }

    /// Changes the level of the pink noise already playing, smoothly (no restart, no jump).
    public func setPinkLevel(_ levelDBFS: Double) {
        let cap = absolutePeakDBFS - PinkNoiseGenerator.crestFactorDB
        os_unfair_lock_lock(&state.lock)
        if case .pink(let ch, _) = state.program {
            let lv = min(levelDBFS, cap)
            state.program = .pink(channel: ch, levelDBFS: lv)
            state.pinkTarget = lv.dBToLinear
        }
        os_unfair_lock_unlock(&state.lock)
    }

    /// Plays multichannel media (already processed through the virtual DSP) on the device outputs.
    public func playMedia(_ channels: [[Float]], loop: Bool) {
        os_unfair_lock_lock(&state.lock)
        state.media = channels; state.mediaIndex = 0; state.mediaLoop = loop; state.oneShotDone = false
        os_unfair_lock_unlock(&state.lock)
        setProgram(.media(id: UUID()))
    }

    public var mediaPositionSeconds: Double {
        os_unfair_lock_lock(&state.lock); defer { os_unfair_lock_unlock(&state.lock) }
        return Double(state.mediaIndex) / state.sampleRate
    }

    public func seekMedia(seconds: Double) {
        os_unfair_lock_lock(&state.lock)
        state.mediaIndex = max(0, min(Int(seconds * state.sampleRate), (state.media.first?.count ?? 1) - 1))
        os_unfair_lock_unlock(&state.lock)
    }

    /// Swaps media buffers without restarting (processed ↔ unprocessed), keeping the playhead.
    public func replaceMedia(_ channels: [[Float]]) {
        os_unfair_lock_lock(&state.lock)
        state.media = channels
        os_unfair_lock_unlock(&state.lock)
    }

    // MARK: Meters

    /// Per-channel input levels since the last call (then reset).
    public func takeInputLevels() -> [LevelReading] {
        os_unfair_lock_lock(&inLock); defer { os_unfair_lock_unlock(&inLock) }
        let n = max(inCount, 1)
        let out = zip(inPeak, inSumSq).map { pk, sq in
            LevelReading(rmsDBFS: Double((sq / Float(n)).squareRoot()).linearToDB, peakDBFS: Double(pk).linearToDB)
        }
        for i in inPeak.indices { inPeak[i] = 0; inSumSq[i] = 0 }
        inCount = 0
        return out
    }

    public func takeOutputLevels() -> (levels: [LevelReading], limiterHits: Int) {
        os_unfair_lock_lock(&state.lock); defer { os_unfair_lock_unlock(&state.lock) }
        let n = max(state.outCount, 1)
        let out = zip(state.outPeak, state.outSumSq).map { pk, sq in
            LevelReading(rmsDBFS: Double((sq / Float(n)).squareRoot()).linearToDB, peakDBFS: Double(pk).linearToDB)
        }
        for i in state.outPeak.indices { state.outPeak[i] = 0; state.outSumSq[i] = 0 }
        state.outCount = 0
        let hits = state.limiterHits
        state.limiterHits = 0
        return (out, hits)
    }

    private func handleInput(_ buffer: AVAudioPCMBuffer, when: AVAudioTime) {
        guard let data = buffer.floatChannelData else { return }
        let frames = Int(buffer.frameLength)
        let nCh = Int(buffer.format.channelCount)
        os_unfair_lock_lock(&inLock)
        defer { os_unfair_lock_unlock(&inLock) }
        if inPeak.count != nCh { inPeak = Array(repeating: 0, count: nCh); inSumSq = Array(repeating: 0, count: nCh) }
        var blockPeaks = [Float](repeating: 0, count: nCh)
        for ch in 0..<nCh {
            let p = data[ch]
            var pk: Float = 0, sq: Float = 0
            for i in 0..<frames { let v = p[i]; pk = max(pk, abs(v)); sq += v * v }
            inPeak[ch] = max(inPeak[ch], pk); inSumSq[ch] += sq
            blockPeaks[ch] = pk
        }
        inCount += frames
        if let sc = splChannel, sc < nCh {
            let p = data[sc]
            for i in 0..<frames { let y = splCascade.process(Double(p[i])); splSumSq += y * y }
            splCount += frames
        }
        if recording != nil {
            if recordingFirstSampleTime < 0 { recordingFirstSampleTime = Double(when.sampleTime) }
            for (k, ch) in recordingChannels.enumerated() where ch < nCh {
                recording![k].append(contentsOf: UnsafeBufferPointer(start: data[ch], count: frames))
            }
            blockPeakLog.append(blockPeaks)
        }
    }

    // MARK: Live SPL

    /// Sets the mic channel and weighting for the always-visible SPL meter.
    public func configureSPLProbe(channel: Int?, weighting: SPLWeighting) {
        os_unfair_lock_lock(&inLock)
        splChannel = channel
        splCascade = BiquadCascade(WeightingFilter.sections(weighting, sampleRate: sampleRate))
        splSumSq = 0; splCount = 0
        os_unfair_lock_unlock(&inLock)
    }

    /// Weighted mean-square (full-scale units) since the last call, or nil if nothing came in.
    public func takeSPLMeanSquare() -> (meanSquare: Double, seconds: Double)? {
        os_unfair_lock_lock(&inLock); defer { os_unfair_lock_unlock(&inLock) }
        guard splCount > 0 else { return nil }
        let r = (splSumSq / Double(splCount), Double(splCount) / sampleRate)
        splSumSq = 0; splCount = 0
        return r
    }

    // MARK: Recording

    public func startRecording(channels: [Int]) {
        os_unfair_lock_lock(&inLock)
        recordingChannels = channels
        recording = Array(repeating: [], count: channels.count)
        recordingFirstSampleTime = -1
        blockPeakLog = []
        os_unfair_lock_unlock(&inLock)
    }

    /// Stops recording. Returns per-channel samples, the engine sample time of the first sample, and per-block peaks.
    public func stopRecording() -> (samples: [[Float]], firstSampleTime: Double, blockPeaks: [[Float]]) {
        os_unfair_lock_lock(&inLock); defer { os_unfair_lock_unlock(&inLock) }
        let r = recording ?? []
        recording = nil
        return (r, recordingFirstSampleTime, blockPeakLog)
    }

    /// Plays a sweep on one output channel while recording the given inputs. Returns each input's recording
    /// trimmed to start at the sweep's first sample (constant interface latency remains and cancels between speakers).
    public func playAndRecord(outputs: [Int: [Double]], inputs: [Int], tailSeconds: Double,
                              cancel: @escaping () -> Bool = { false }) async throws -> (recordings: [[Double]], blockPeaks: [[Float]]) {
        guard isRunning else { throw AudioRigError.notRunning }
        startRecording(channels: inputs)
        try await Task.sleep(nanoseconds: 200_000_000) // let recording start first
        withState { st in
            st.oneShot = outputs.map { (channel: $0.key, samples: $0.value.map { Float($0) }) }
            st.oneShotLength = outputs.values.map(\.count).max() ?? 0
            st.oneShotIndex = 0
            st.oneShotDone = false
            st.oneShotStartSampleTime = -1
        }
        setProgram(.oneShot(id: UUID()))
        let total = Double(outputs.values.map(\.count).max() ?? 0) / sampleRate + tailSeconds + 0.3
        let deadline = Date().addingTimeInterval(total + 5)
        while true {
            try await Task.sleep(nanoseconds: 50_000_000)
            if cancel() { setProgram(.silence, immediate: true); _ = stopRecording(); throw AudioRigError.cancelled }
            let done = withState { $0.oneShotDone }
            if done { break }
            if Date() > deadline { break }
            if !isRunning { throw AudioRigError.deviceLost }
        }
        try await Task.sleep(nanoseconds: UInt64(tailSeconds * 1_000_000_000))
        setProgram(.silence, immediate: true)
        let sweepStart = withState { $0.oneShotStartSampleTime }
        let rec = stopRecording()
        // Align: drop input samples recorded before the sweep's first output sample (same clock when same device).
        var offset = 0
        if sweepStart >= 0 && rec.firstSampleTime >= 0 && sharesClock {
            offset = max(0, Int(sweepStart - rec.firstSampleTime))
        }
        let trimmed = rec.samples.map { ch -> [Double] in
            guard offset < ch.count else { return [] }
            return ch[offset...].map { Double($0) }
        }
        return (trimmed, rec.blockPeaks)
    }

    /// Synchronous locked access to render state (safe to call from async code).
    private func withState<T>(_ body: (RenderState) -> T) -> T {
        os_unfair_lock_lock(&state.lock); defer { os_unfair_lock_unlock(&state.lock) }
        return body(state)
    }

    // MARK: Keep awake

    public func preventSleep(reason: String) {
        guard sleepAssertion == 0 else { return }
        IOPMAssertionCreateWithName(kIOPMAssertionTypePreventUserIdleSystemSleep as CFString,
                                    IOPMAssertionLevel(kIOPMAssertionLevelOn), reason as CFString, &sleepAssertion)
    }

    public func allowSleep() {
        if sleepAssertion != 0 { IOPMAssertionRelease(sleepAssertion); sleepAssertion = 0 }
    }
}

public enum AudioRigError: LocalizedError {
    case sampleRateTooLow(device: String, best: Double)
    case notRunning, cancelled, deviceLost

    public var errorDescription: String? {
        switch self {
        case .sampleRateTooLow(let d, let b):
            return String(format: "%@ can only run at %.0f Hz. Measurements need at least 48 kHz, so the app will not measure with it.", d, b)
        case .notRunning: return "Audio is not running. Pick your interface on the Devices page."
        case .cancelled: return "Stopped."
        case .deviceLost: return "The audio interface disappeared. Output was stopped safely."
        }
    }
}

/// Loads audio from media files into per-channel float buffers at a target rate (multichannel PCM first).
public enum MediaLoader {
    public struct Loaded {
        public var channels: [[Float]]
        public var sampleRate: Double
        public var channelCount: Int
        public var durationSeconds: Double
        public var layoutDescription: String
    }

    public static func load(url: URL, targetRate: Double, maxSeconds: Double = 600) throws -> Loaded {
        let file = try AVAudioFile(forReading: url)
        let inFmt = file.processingFormat
        let n = Int(inFmt.channelCount)
        let frames = AVAudioFrameCount(min(Double(file.length), maxSeconds * inFmt.sampleRate))
        guard let buf = AVAudioPCMBuffer(pcmFormat: inFmt, frameCapacity: frames) else { throw AudioRigError.notRunning }
        try file.read(into: buf, frameCount: frames)
        var chans: [[Float]] = (0..<n).map { ch in Array(UnsafeBufferPointer(start: buf.floatChannelData![ch], count: Int(buf.frameLength))) }
        if abs(inFmt.sampleRate - targetRate) > 1 {
            chans = chans.map { resample($0, from: inFmt.sampleRate, to: targetRate) }
        }
        let layout = inFmt.channelLayout.map { "layout tag \($0.layoutTag)" } ?? "\(n) channels"
        return Loaded(channels: chans, sampleRate: targetRate, channelCount: n,
                      durationSeconds: Double(chans.first?.count ?? 0) / targetRate, layoutDescription: layout)
    }

    /// Linear-interpolation resampler (adequate for listening tests, not for measurement).
    static func resample(_ x: [Float], from a: Double, to b: Double) -> [Float] {
        let ratio = a / b
        let n = Int(Double(x.count) / ratio)
        var out = [Float](repeating: 0, count: n)
        for i in 0..<n {
            let p = Double(i) * ratio
            let j = Int(p), t = Float(p - Double(j))
            out[i] = j + 1 < x.count ? x[j] * (1 - t) + x[j + 1] * t : (j < x.count ? x[j] : 0)
        }
        return out
    }
}
