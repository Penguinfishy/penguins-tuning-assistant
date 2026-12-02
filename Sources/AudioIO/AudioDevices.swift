import Foundation
import CoreAudio
import AudioToolbox

/// One Core Audio device as the Mac exposes it. Nothing here is tied to any particular interface.
public struct AudioDeviceInfo: Identifiable, Equatable, Hashable, Sendable {
    public var id: AudioDeviceID
    public var uid: String
    public var name: String
    public var manufacturer: String
    public var inputChannels: Int
    public var outputChannels: Int
    public var inputChannelNames: [String]
    public var outputChannelNames: [String]
    public var nominalSampleRate: Double
    public var availableSampleRates: [Double]
    public var transportType: UInt32

    public var isAggregate: Bool { transportType == kAudioDeviceTransportTypeAggregate }

    /// Highest supported rate, preferring 96 k, never below 48 k. nil if the device cannot reach 48 k.
    public var measurementRate: Double? {
        if availableSampleRates.contains(96_000) { return 96_000 }
        let ok = availableSampleRates.filter { $0 >= 48_000 && $0 <= 96_000 }
        if let best = ok.max() { return best }
        let any = availableSampleRates.filter { $0 >= 48_000 }
        return any.min()
    }

    public func inputLabel(_ i: Int) -> String {
        let n = i < inputChannelNames.count ? inputChannelNames[i] : ""
        return n.isEmpty ? "In \(i + 1)" : "In \(i + 1) · \(n)"
    }

    public func outputLabel(_ i: Int) -> String {
        let n = i < outputChannelNames.count ? outputChannelNames[i] : ""
        return n.isEmpty ? "Out \(i + 1)" : "Out \(i + 1) · \(n)"
    }
}

public enum AudioDevices {
    static func address(_ selector: AudioObjectPropertySelector, scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal,
                        element: AudioObjectPropertyElement = kAudioObjectPropertyElementMain) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: element)
    }

    public static func allDevices() -> [AudioDeviceInfo] {
        var addr = address(kAudioHardwarePropertyDevices)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size) == noErr else { return [] }
        let count = Int(size) / MemoryLayout<AudioDeviceID>.size
        var ids = [AudioDeviceID](repeating: 0, count: count)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &ids) == noErr else { return [] }
        return ids.compactMap(info(for:)).sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    public static func info(for id: AudioDeviceID) -> AudioDeviceInfo? {
        guard let uid = stringProperty(id, kAudioDevicePropertyDeviceUID),
              let name = stringProperty(id, kAudioObjectPropertyName) else { return nil }
        let ins = channelCount(id, scope: kAudioObjectPropertyScopeInput)
        let outs = channelCount(id, scope: kAudioObjectPropertyScopeOutput)
        return AudioDeviceInfo(
            id: id, uid: uid, name: name,
            manufacturer: stringProperty(id, kAudioObjectPropertyManufacturer) ?? "",
            inputChannels: ins, outputChannels: outs,
            inputChannelNames: (0..<ins).map { channelName(id, scope: kAudioObjectPropertyScopeInput, channel: $0 + 1) },
            outputChannelNames: (0..<outs).map { channelName(id, scope: kAudioObjectPropertyScopeOutput, channel: $0 + 1) },
            nominalSampleRate: nominalRate(id), availableSampleRates: availableRates(id),
            transportType: uint32Property(id, kAudioDevicePropertyTransportType) ?? 0)
    }

    public static func device(uid: String) -> AudioDeviceInfo? { allDevices().first { $0.uid == uid } }

    static func stringProperty(_ id: AudioObjectID, _ sel: AudioObjectPropertySelector, scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal, element: UInt32 = kAudioObjectPropertyElementMain) -> String? {
        var addr = address(sel, scope: scope, element: element)
        guard AudioObjectHasProperty(id, &addr) else { return nil }
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        let status = withUnsafeMutablePointer(to: &value) { ptr in
            AudioObjectGetPropertyData(id, &addr, 0, nil, &size, ptr)
        }
        guard status == noErr, let v = value else { return nil }
        return v.takeRetainedValue() as String
    }

    static func uint32Property(_ id: AudioObjectID, _ sel: AudioObjectPropertySelector) -> UInt32? {
        var addr = address(sel)
        var v: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        return AudioObjectGetPropertyData(id, &addr, 0, nil, &size, &v) == noErr ? v : nil
    }

    static func channelCount(_ id: AudioObjectID, scope: AudioObjectPropertyScope) -> Int {
        var addr = address(kAudioDevicePropertyStreamConfiguration, scope: scope)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(id, &addr, 0, nil, &size) == noErr, size > 0 else { return 0 }
        let raw = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: MemoryLayout<AudioBufferList>.alignment)
        defer { raw.deallocate() }
        guard AudioObjectGetPropertyData(id, &addr, 0, nil, &size, raw) == noErr else { return 0 }
        let list = UnsafeMutableAudioBufferListPointer(raw.assumingMemoryBound(to: AudioBufferList.self))
        return list.reduce(0) { $0 + Int($1.mNumberChannels) }
    }

    static func channelName(_ id: AudioObjectID, scope: AudioObjectPropertyScope, channel: Int) -> String {
        stringProperty(id, kAudioObjectPropertyElementName, scope: scope, element: UInt32(channel)) ?? ""
    }

    static func nominalRate(_ id: AudioObjectID) -> Double {
        var addr = address(kAudioDevicePropertyNominalSampleRate)
        var v: Float64 = 0
        var size = UInt32(MemoryLayout<Float64>.size)
        return AudioObjectGetPropertyData(id, &addr, 0, nil, &size, &v) == noErr ? v : 0
    }

    static func availableRates(_ id: AudioObjectID) -> [Double] {
        var addr = address(kAudioDevicePropertyAvailableNominalSampleRates)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(id, &addr, 0, nil, &size) == noErr, size > 0 else { return [] }
        let n = Int(size) / MemoryLayout<AudioValueRange>.size
        var ranges = [AudioValueRange](repeating: AudioValueRange(), count: n)
        guard AudioObjectGetPropertyData(id, &addr, 0, nil, &size, &ranges) == noErr else { return [] }
        let common: [Double] = [44_100, 48_000, 88_200, 96_000, 176_400, 192_000]
        var out = Set<Double>()
        for r in ranges {
            if r.mMinimum == r.mMaximum { out.insert(r.mMinimum) }
            else { for c in common where c >= r.mMinimum && c <= r.mMaximum { out.insert(c) } }
        }
        return out.sorted()
    }

    /// Sets the device's nominal sample rate. Returns the rate actually in effect afterwards.
    @discardableResult
    public static func setSampleRate(_ id: AudioDeviceID, _ rate: Double) -> Double {
        var addr = address(kAudioDevicePropertyNominalSampleRate)
        var v = Float64(rate)
        _ = AudioObjectSetPropertyData(id, &addr, 0, nil, UInt32(MemoryLayout<Float64>.size), &v)
        // Give the hardware a moment to switch
        for _ in 0..<20 {
            if abs(nominalRate(id) - rate) < 1 { break }
            usleep(50_000)
        }
        return nominalRate(id)
    }
}

/// Watches the device list so a disconnect stops output safely.
public final class DeviceWatcher {
    private var block: AudioObjectPropertyListenerBlock?
    private var addr = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDevices, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)

    public init(onChange: @escaping () -> Void) {
        let b: AudioObjectPropertyListenerBlock = { _, _ in DispatchQueue.main.async { onChange() } }
        block = b
        AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &addr, DispatchQueue.main, b)
    }

    deinit {
        if let b = block { AudioObjectRemovePropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &addr, DispatchQueue.main, b) }
    }
}
