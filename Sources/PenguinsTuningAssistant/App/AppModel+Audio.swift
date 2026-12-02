import SwiftUI
import TuningCore
import AudioIO

extension AppModel {
    var inputDevice: AudioDeviceInfo? { devices.first { $0.uid == rig.inputDeviceUID } }
    var outputDevice: AudioDeviceInfo? { devices.first { $0.uid == rig.outputDeviceUID } }

    func bootAudio() {
        refreshDevices()
        deviceWatcher = DeviceWatcher { [weak self] in
            Task { @MainActor in self?.devicesChanged() }
        }
        Task {
            let ok = await AudioRig.requestMicrophoneAccess()
            micPermission = ok
            if !ok { banner(.warning, "Microphone access is off", "Allow it in System Settings → Privacy & Security → Microphone so the app can hear your mics.") }
            startAudio()
        }
        meterTimer = Timer.scheduledTimer(withTimeInterval: 1.0 / 20, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tickMeters() }
        }
        audio.setCeiling(dBFS: outputCeilingDBFS)
    }

    func refreshDevices() {
        devices = AudioDevices.allDevices()
        // Auto-pick: an interface with both inputs and outputs, preferring one with the most channels.
        if rig.outputDeviceUID == nil || !devices.contains(where: { $0.uid == rig.outputDeviceUID }) {
            let both = devices.filter { $0.inputChannels > 0 && $0.outputChannels > 0 }.sorted { ($0.inputChannels + $0.outputChannels) > ($1.inputChannels + $1.outputChannels) }
            if let d = both.first ?? devices.first(where: { $0.outputChannels > 0 }) {
                rig.outputDeviceUID = d.uid; rig.outputDeviceName = d.name
            }
        }
        if rig.inputDeviceUID == nil || !devices.contains(where: { $0.uid == rig.inputDeviceUID }) {
            if let d = devices.first(where: { $0.uid == rig.outputDeviceUID && $0.inputChannels > 0 }) ?? devices.first(where: { $0.inputChannels > 0 }) {
                rig.inputDeviceUID = d.uid; rig.inputDeviceName = d.name
            }
        }
        if let o = outputDevice { rig.outputChannelNames = Dictionary(uniqueKeysWithValues: o.outputChannelNames.enumerated().map { ($0.offset, $0.element) }) }
        if let i = inputDevice { rig.inputChannelNames = Dictionary(uniqueKeysWithValues: i.inputChannelNames.enumerated().map { ($0.offset, $0.element) }) }
    }

    func devicesChanged() {
        let before = Set(devices.map(\.uid))
        refreshDevices()
        let after = Set(devices.map(\.uid))
        let lost = [rig.inputDeviceUID, rig.outputDeviceUID].compactMap { $0 }.filter { before.contains($0) && !after.contains($0) }
        if !lost.isEmpty {
            audio.stop()
            if case .running = runPhase { safetyStop("The audio interface disconnected. Output stopped safely.") }
            banner(.alert, "Interface disconnected", "Output was stopped safely. Plug it back in and press Restart audio.")
        }
    }

    func startAudio() {
        // The demo room never touches the real interface: no sound can reach the speakers.
        if demoMode { audio.stop(); sampleRate = 96_000; audioError = nil; return }
        do {
            try audio.start(input: inputDevice, output: outputDevice)
            sampleRate = audio.sampleRate
            audioError = nil
            rig.sampleRate = sampleRate
            if let i = inputDevice, let o = outputDevice, i.uid != o.uid {
                banner(.warning, "Inputs and outputs are on different devices",
                       "Timing between speakers needs one shared clock. Use one interface for both, or make an aggregate device in Audio MIDI Setup.")
            }
            configureSPLProbe()
            addLog(.info, String(format: "Audio started: in %@, out %@, %.0f Hz", inputDevice?.name ?? "none", outputDevice?.name ?? "none", sampleRate))
        } catch {
            audioError = error.localizedDescription
            sampleRate = 0
            banner(.alert, "Audio could not start", error.localizedDescription)
        }
    }

    var canMeasure: Bool { demoMode || (audio.isRunning && sampleRate >= SafetyLimits.minimumSampleRate) }

    var measurementRateText: String {
        if demoMode { return "96 kHz (demo)" }
        return sampleRate > 0 ? String(format: "%.1f kHz", sampleRate / 1000) : "No audio"
    }

    var seatMic: MicSlot? { rig.mics.first { $0.inputChannel != nil } }

    func configureSPLProbe() {
        audio.configureSPLProbe(channel: seatMic?.inputChannel, weighting: splWeighting)
    }

    func tickMeters() {
        if demoMode && !audio.isRunning {
            // Gentle simulated noise floor so the meters look alive in Demo mode.
            let n = max(8, inputDevice?.inputChannels ?? 8)
            inputLevels = (0..<n).map { i in
                let base = rig.mics.contains { $0.inputChannel == i } ? -52.0 : -95
                return LevelReading(rmsDBFS: base + Double.random(in: -2...2), peakDBFS: base + 8 + Double.random(in: -2...2))
            }
            liveSPLdBFS = -52 + Double.random(in: -1...1)
        } else {
            rawInputLevels = audio.takeInputLevels()
            inputLevels = inBallistics.update(rawInputLevels, dt: 1.0 / 20)
            let o = audio.takeOutputLevels()
            outputLevels = outBallistics.update(o.levels, dt: 1.0 / 20)
            if o.limiterHits > 0, case .running = runPhase {
                safetyStop("The output limiter was reached. The app never goes above its ceiling on its own.")
            }
            if let ms = audio.takeSPLMeanSquare() {
                // Exponential time weighting in the ENERGY domain, like a real SPL meter (Slow 1 s, Fast 125 ms).
                let alpha = 1 - exp(-ms.seconds / splTimeConstant.seconds)
                splSmoothed = splSmoothed == 0 ? ms.meanSquare : splSmoothed + alpha * (ms.meanSquare - splSmoothed)
                liveSPLdBFS = splSmoothed.powerToDB
            }
        }
        liveSPL = splOffsetDB.map { liveSPLdBFS + $0 + micCalibration.correctionDB(at: 1000) }
        updatePreampCards()
    }

    func level(input ch: Int?) -> LevelReading {
        guard let c = ch, c < inputLevels.count else { return .silent }
        return inputLevels[c]
    }

    func level(output ch: Int?) -> LevelReading {
        guard let c = ch, c < outputLevels.count else { return .silent }
        return outputLevels[c]
    }

    // MARK: Test buttons

    func toggleTestTone(output ch: Int) {
        if testingOutput == ch {
            audio.setProgram(.silence); testingOutput = nil
            return
        }
        guard audio.isRunning else { banner(.warning, "Audio is not running", audioError ?? "Pick your interface first."); return }
        audio.playTestTone(channel: ch)
        testingOutput = ch
        addLog(.info, "Test tone on output \(ch + 1) at \(Int(SafetyLimits.testToneDBFS)) dBFS")
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
            guard let self, self.testingOutput == ch else { return }
            self.audio.setProgram(.silence); self.testingOutput = nil
        }
    }

    func stopAllOutput() {
        audio.setProgram(.silence, immediate: true)
        testingOutput = nil
    }

    func loadMicCalibration(from url: URL) {
        guard let text = try? String(contentsOf: url, encoding: .utf8) ?? String(contentsOf: url, encoding: .isoLatin1) else {
            banner(.alert, "Could not read that file"); return
        }
        let cal = MicCalibration.parse(text: text, fallbackName: url.deletingPathExtension().lastPathComponent)
        guard !cal.points.isEmpty else { banner(.alert, "No calibration data found in that file"); return }
        micCalibration = cal
        micKind = .measurement
        session.micCalibrationName = cal.name
        banner(.success, "Mic calibration loaded", "\(cal.name), \(cal.points.count) points")
    }

    func useSM58Curve() {
        micKind = .sm58
        micCalibration = .sm58Approximate
        session.micCalibrationName = MicCalibration.sm58Approximate.name
        banner(.warning, "Using the approximate SM58 curve", "An SM58 is not a measurement mic, so results are approximate.")
    }
}
