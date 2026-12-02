import Foundation

public enum SpeakerRole: String, Codable, CaseIterable, Sendable {
    case main, center, sub, surround, rear, height, extra
}

/// What a sub is for. The rear sub is a rear-speaker-only extender, not an LFE sub (handout §3).
public enum SubPurpose: String, Codable, CaseIterable, Sendable {
    case lfe, rearExtender
}

/// A speaker in the layout. All tuning data is stored by `name`, never by channel number.
public struct Speaker: Codable, Equatable, Hashable, Identifiable, Sendable {
    public var id: String { name }
    public var name: String
    public var displayName: String
    public var role: SpeakerRole
    public var subPurpose: SubPurpose?
    /// For a rear-extender sub: the speakers it fills out.
    public var supports: [String]
    public var isAdditional: Bool

    public init(name: String, displayName: String, role: SpeakerRole, subPurpose: SubPurpose? = nil,
                supports: [String] = [], isAdditional: Bool = false) {
        self.name = name; self.displayName = displayName; self.role = role
        self.subPurpose = subPurpose; self.supports = supports; self.isAdditional = isAdditional
    }

    public var isSub: Bool { role == .sub }
    /// Mains (L, R, Sub) are primary in scoring; everything else is secondary.
    public var isPrimary: Bool { name == "L" || name == "R" || (role == .sub && subPurpose != .rearExtender) }
    public var defaultBellCount: Int { (name == "L" || name == "R") ? 32 : 10 }
}

public enum StandardLayout: String, Codable, CaseIterable, Sendable, Identifiable {
    case stereo = "2.0", s21 = "2.1", s51 = "5.1", s71 = "7.1", s512 = "5.1.2", s712 = "7.1.2", s514 = "5.1.4", s714 = "7.1.4", s914 = "9.1.4", s916 = "9.1.6"
    public var id: String { rawValue }

    public var speakers: [Speaker] {
        func sp(_ n: String, _ d: String, _ r: SpeakerRole) -> Speaker { Speaker(name: n, displayName: d, role: r) }
        let L = sp("L", "Left", .main), R = sp("R", "Right", .main), C = sp("C", "Center", .center)
        let LFE = Speaker(name: "LFE", displayName: "Sub", role: .sub, subPurpose: .lfe)
        let Ls = sp("Ls", "Side Left", .surround), Rs = sp("Rs", "Side Right", .surround)
        let Lrs = sp("Lrs", "Rear Left", .rear), Rrs = sp("Rrs", "Rear Right", .rear)
        let Ltf = sp("Ltf", "Top Front Left", .height), Rtf = sp("Rtf", "Top Front Right", .height)
        let Ltm = sp("Ltm", "Top Middle Left", .height), Rtm = sp("Rtm", "Top Middle Right", .height)
        let Ltr = sp("Ltr", "Top Rear Left", .height), Rtr = sp("Rtr", "Top Rear Right", .height)
        let Lw = sp("Lw", "Wide Left", .surround), Rw = sp("Rw", "Wide Right", .surround)
        switch self {
        case .stereo: return [L, R]
        case .s21: return [L, R, LFE]
        case .s51: return [L, R, C, LFE, Ls, Rs]
        case .s71: return [L, R, C, LFE, Ls, Rs, Lrs, Rrs]
        case .s512: return [L, R, C, LFE, Ls, Rs, Ltm, Rtm]
        case .s712: return [L, R, C, LFE, Ls, Rs, Lrs, Rrs, Ltm, Rtm]
        case .s514: return [L, R, C, LFE, Ls, Rs, Ltf, Rtf, Ltr, Rtr]
        case .s714: return [L, R, C, LFE, Ls, Rs, Lrs, Rrs, Ltf, Rtf, Ltr, Rtr]
        case .s914: return [L, R, C, LFE, Lw, Rw, Ls, Rs, Lrs, Rrs, Ltf, Rtf, Ltr, Rtr]
        case .s916: return [L, R, C, LFE, Lw, Rw, Ls, Rs, Lrs, Rrs, Ltf, Rtf, Ltm, Rtm, Ltr, Rtr]
        }
    }
}

public enum WorkingMode: String, Codable, CaseIterable, Sendable, Identifiable {
    case mainsLRS = "Mains L R S"
    case atmos = "Atmos"
    public var id: String { rawValue }
}

/// The speaker layout: a standard preset plus "additional speakers" (e.g. a second rear sub).
public struct SpeakerLayout: Codable, Equatable, Sendable {
    public var preset: StandardLayout
    public var additional: [Speaker]
    /// Marked by the user on the "Which speaker is the farthest" page. Ordered: first is the lead reference.
    public var farthestOrder: [String]

    public init(preset: StandardLayout, additional: [Speaker] = [], farthestOrder: [String] = []) {
        self.preset = preset; self.additional = additional; self.farthestOrder = farthestOrder
    }

    public var speakers: [Speaker] { preset.speakers + additional }
    public var subs: [Speaker] { speakers.filter(\.isSub) }

    public func speakers(for mode: WorkingMode) -> [Speaker] {
        switch mode {
        case .mainsLRS: return speakers.filter { $0.name == "L" || $0.name == "R" || ($0.isSub && $0.subPurpose != .rearExtender) }
        case .atmos: return speakers
        }
    }

    /// His 7.2.4 is 7.1.4 + one added rear sub that only extends the rear speakers.
    public static let michaelsRig = SpeakerLayout(
        preset: .s714,
        additional: [Speaker(name: "RearSub", displayName: "Rear Sub", role: .sub, subPurpose: .rearExtender,
                             supports: ["Ls", "Rs", "Lrs", "Rrs"], isAdditional: true)],
        farthestOrder: ["Lrs", "RearSub", "Rrs"])

    public var label: String {
        let extraSubs = additional.filter(\.isSub).count
        let parts = preset.rawValue.split(separator: ".").compactMap { Int($0) }
        if extraSubs > 0, parts.count >= 2 {
            var p = parts; p[1] += extraSubs
            return p.map(String.init).joined(separator: ".") + " (" + preset.rawValue + " + \(extraSubs) added sub)"
        }
        return preset.rawValue + (additional.isEmpty ? "" : " + \(additional.count) added")
    }

    /// Neighbor relationships for pairwise tests: neighbors, the subs, and the speaker directly across the room (option B).
    public func testPairs() -> [SpeakerPair] {
        let names = Set(speakers.map(\.name))
        var pairs: [SpeakerPair] = []
        func add(_ a: String, _ b: String, _ kind: SpeakerPair.Kind) {
            guard names.contains(a), names.contains(b), a != b else { return }
            let p = SpeakerPair(a: a, b: b, kind: kind)
            if !pairs.contains(where: { ($0.a == a && $0.b == b) || ($0.a == b && $0.b == a) }) { pairs.append(p) }
        }
        // Neighbors around the bed ring and the height ring
        let ring = ["L", "C", "R", "Rw", "Rs", "Rrs", "Lrs", "Ls", "Lw"].filter(names.contains)
        for i in ring.indices { add(ring[i], ring[(i + 1) % ring.count], .neighbor) }
        let heights = ["Ltf", "Rtf", "Rtm", "Rtr", "Ltr", "Ltm"].filter(names.contains)
        if heights.count > 1 { for i in heights.indices { add(heights[i], heights[(i + 1) % heights.count], .neighbor) } }
        // Across the room
        for (a, b) in [("L", "R"), ("Ls", "Rs"), ("Lrs", "Rrs"), ("Lw", "Rw"), ("Ltf", "Rtf"), ("Ltm", "Rtm"), ("Ltr", "Rtr"), ("L", "Rrs"), ("R", "Lrs")] {
            add(a, b, .across)
        }
        // Subs with what they serve
        for sub in subs {
            let served: [String] = sub.subPurpose == .rearExtender ? sub.supports : ["L", "R", "C"]
            for s in served { add(sub.name, s, .subToSpeaker) }
        }
        // Sub to sub
        for i in subs.indices { for j in subs.indices where j > i { add(subs[i].name, subs[j].name, .subToSub) } }
        return pairs
    }
}

public struct SpeakerPair: Codable, Equatable, Hashable, Sendable, Identifiable {
    public enum Kind: String, Codable, Sendable { case neighbor, across, subToSpeaker, subToSub }
    public var id: String { a + "+" + b }
    public var a: String
    public var b: String
    public var kind: Kind
}

// MARK: - Rig profile

/// A saved rig: device, channel roles, speaker→output map, mic→input map. Nothing is hardcoded to any interface.
public struct RigProfile: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID
    public var name: String
    public var inputDeviceUID: String?
    public var outputDeviceUID: String?
    public var inputDeviceName: String?
    public var outputDeviceName: String?
    /// Speaker name → output channel index (0-based) on the output device.
    public var speakerOutputs: [String: Int]
    /// Mic slots, each mapped to an input channel.
    public var mics: [MicSlot]
    /// Input channel for the outdoor noise sentinel (DJI receiver), if any.
    public var sentinelInput: Int?
    /// Extra digital headroom per speaker, chosen consciously by the user to push a weak amp/speaker harder (dB).
    public var outputBoostDB: [String: Double]?
    public var sampleRate: Double
    public var layout: SpeakerLayout
    public var mode: WorkingMode
    /// Channel display names captured from Core Audio (index → name), for reports.
    public var outputChannelNames: [Int: String]
    public var inputChannelNames: [Int: String]

    public init(id: UUID = UUID(), name: String, layout: SpeakerLayout = SpeakerLayout(preset: .s21), mode: WorkingMode = .mainsLRS) {
        self.id = id; self.name = name; self.layout = layout; self.mode = mode
        speakerOutputs = [:]; mics = MicSlot.defaults; sampleRate = SafetyLimits.preferredSampleRate
        outputChannelNames = [:]; inputChannelNames = [:]
    }

    public func outputLabel(for speaker: String) -> String {
        guard let ch = speakerOutputs[speaker] else { return "Not assigned" }
        let dev = outputDeviceName ?? "Interface"
        return "\(dev) out \(ch + 1)" + (outputChannelNames[ch].map { " (\($0))" } ?? "")
    }

    /// Output assignments by speaker name, as included in every report and export.
    public var outputAssignmentTable: [String: String] {
        Dictionary(uniqueKeysWithValues: layout.speakers.map { ($0.name, outputLabel(for: $0.name)) })
    }
}

public struct MicSlot: Codable, Equatable, Identifiable, Hashable, Sendable {
    public var id: UUID
    public var name: String
    public var colorHex: String
    public var inputChannel: Int?
    /// Position in the 12–16 inch bubble, inches from the seat center (x right, y forward, z up).
    public var offsetInches: [Double]
    /// Weight in the spatial average. The seat mic weighs most.
    public var weight: Double
    public var lockedLevelDBFS: Double?
    /// dBFS (RMS) → dB SPL for this mic, set when it is locked against pink noise at 70 dB. Lets every mic in the
    /// cluster read the same SPL even if their preamps sit at different gains.
    public var splOffsetDB: Double?
    public var calibrationName: String?

    public init(id: UUID = UUID(), name: String, colorHex: String, inputChannel: Int? = nil, offsetInches: [Double] = [0, 0, 0], weight: Double = 1) {
        self.id = id; self.name = name; self.colorHex = colorHex; self.inputChannel = inputChannel
        self.offsetInches = offsetInches; self.weight = weight
    }

    public static var defaults: [MicSlot] {
        [MicSlot(name: "Seat", colorHex: "#E07A5F", offsetInches: [0, 0, 0], weight: 2),
         MicSlot(name: "Left 7in", colorHex: "#81B29A", offsetInches: [-7, 0, 0], weight: 1),
         MicSlot(name: "Right 7in", colorHex: "#F2CC8F", offsetInches: [7, 0, 0], weight: 1),
         MicSlot(name: "Front 7in", colorHex: "#7AA5E0", offsetInches: [0, 7, 0], weight: 1)]
    }
}
