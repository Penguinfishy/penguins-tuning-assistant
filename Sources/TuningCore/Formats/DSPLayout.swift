import Foundation

/// Vendor-neutral DSP layout file ("room-tuner-dsp-layout"). JSON is decided; the field layout is version 0.2-proposal.
/// Unknown fields are preserved on import and written back on export so other tools can add information.
public struct DSPLayout: Codable, Equatable, Sendable {
    public static let formatName = "room-tuner-dsp-layout"
    public static let currentVersion = "0.2-proposal"

    public var format: String = DSPLayout.formatName
    public var version: String = DSPLayout.currentVersion
    public var devices: [DSPDevice] = []
    public var blocks: [DSPBlock] = []
    public var connections: [DSPConnection] = []
    /// Drag-and-drop canvas positions in points, so the visual layout round-trips.
    public var canvas: [String: [Double]] = [:]
    /// Computed settings per block id (present on export).
    public var settings: [String: JSONValue] = [:]
    /// Speaker → interface output label. Included in every export.
    public var outputAssignments: [String: String] = [:]
    public var extras: [String: JSONValue] = [:]

    public init() {}

    enum K: String, CaseIterable { case format, version, devices, blocks, connections, canvas, settings, output_assignments }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: AnyKey.self)
        format = try c.decodeIfPresent(String.self, forKey: AnyKey("format")) ?? DSPLayout.formatName
        guard format == DSPLayout.formatName else {
            throw DecodingError.dataCorrupted(.init(codingPath: [], debugDescription: "Not a \(DSPLayout.formatName) file (format is \"\(format)\")."))
        }
        version = try c.decodeIfPresent(String.self, forKey: AnyKey("version")) ?? DSPLayout.currentVersion
        devices = try c.decodeIfPresent([DSPDevice].self, forKey: AnyKey("devices")) ?? []
        blocks = try c.decodeIfPresent([DSPBlock].self, forKey: AnyKey("blocks")) ?? []
        connections = try c.decodeIfPresent([DSPConnection].self, forKey: AnyKey("connections")) ?? []
        canvas = try c.decodeIfPresent([String: [Double]].self, forKey: AnyKey("canvas")) ?? [:]
        settings = try c.decodeIfPresent([String: JSONValue].self, forKey: AnyKey("settings")) ?? [:]
        outputAssignments = try c.decodeIfPresent([String: String].self, forKey: AnyKey("output_assignments")) ?? [:]
        extras = try c.extras(excluding: Set(K.allCases.map(\.rawValue)))
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: AnyKey.self)
        try c.encode(format, forKey: AnyKey("format"))
        try c.encode(version, forKey: AnyKey("version"))
        try c.encode(devices, forKey: AnyKey("devices"))
        try c.encode(blocks, forKey: AnyKey("blocks"))
        try c.encode(connections, forKey: AnyKey("connections"))
        try c.encode(canvas, forKey: AnyKey("canvas"))
        try c.encode(settings, forKey: AnyKey("settings"))
        try c.encode(outputAssignments, forKey: AnyKey("output_assignments"))
        try c.encodeExtras(extras)
    }

    // MARK: Validation

    public func validate() -> [String] {
        var problems: [String] = []
        var seen = Set<String>()
        for b in blocks {
            if !seen.insert(b.id).inserted { problems.append("Block id \"\(b.id)\" is used twice.") }
            if !devices.contains(where: { $0.id == b.device }) { problems.append("Block \"\(b.id)\" names device \"\(b.device)\", which is not in the device list.") }
        }
        for c in connections {
            if !seen.contains(c.from) { problems.append("Connection starts at unknown block \"\(c.from)\".") }
            if !seen.contains(c.to) { problems.append("Connection ends at unknown block \"\(c.to)\".") }
        }
        return problems
    }

    public func blocks(for speaker: String) -> [DSPBlock] { blocks.filter { $0.speaker == speaker } }
    public func block(_ id: String) -> DSPBlock? { blocks.first { $0.id == id } }

    /// What the app may set for a speaker: only parameters that exist as blocks in the layout.
    public func capabilities(for speaker: String) -> Set<DSPBlock.BlockType> { Set(blocks(for: speaker).map(\.type)) }

    // MARK: Export with computed settings

    /// Same format as the import, now carrying computed settings and the speaker→output assignments. Re-importable.
    public func withSettings(_ settings: [String: SpeakerSettings], assignments: [String: String], limits: PEQLimits = .nexia) -> DSPLayout {
        var out = self
        out.outputAssignments = assignments
        for b in blocks {
            guard let sp = b.speaker, let s = settings[sp] else { continue }
            switch b.type {
            case .peq:
                let maxBands = b.bands ?? s.peq.count
                let bands = s.peq.prefix(maxBands).map { band -> JSONValue in
                    let c = limits.clamp(band)
                    return .object(["freq_hz": .number((c.frequencyHz * 10).rounded() / 10),
                                    "gain_db": .number((c.gainDB * 10).rounded() / 10),
                                    "bandwidth_oct": .number((c.bandwidthOct * 1000).rounded() / 1000),
                                    "q": .number((c.q * 1000).rounded() / 1000)])
                }
                out.settings[b.id] = .object(["bands": .array(Array(bands))])
            case .delay:
                out.settings[b.id] = .object(["delay_ms": .number((s.delayMs * 100).rounded() / 100)])
            case .crossover:
                var o: [String: JSONValue] = [:]
                if let hp = s.highPass { o["high_pass"] = .object(["freq_hz": .number(hp.frequencyHz), "slope": .string(String(hp.slope.rawValue))]) }
                if let lp = s.lowPass { o["low_pass"] = .object(["freq_hz": .number(lp.frequencyHz), "slope": .string(String(lp.slope.rawValue))]) }
                out.settings[b.id] = .object(o)
            case .level, .gain:
                out.settings[b.id] = .object(["gain_db": .number((s.gainDB * 10).rounded() / 10)])
            case .polarity:
                out.settings[b.id] = .object(["inverted": .bool(s.polarityInverted)])
            case .allpass, .phase:
                out.settings[b.id] = .object(["phase_deg": .number(s.phaseDeg), "reference_hz": .number(s.phaseReferenceHz),
                                              "allpass_corner_hz": .number(s.allPassCornerHz ?? 0)])
            default: break
            }
        }
        return out
    }

    // MARK: Example

    public static var example: DSPLayout {
        var l = DSPLayout()
        l.devices = [
            DSPDevice(id: "dsp1", vendor: "biamp", model: "TO CONFIRM", role: "assign on the layout page", address: "192.168.0.50", adapter: "nexia-text"),
            DSPDevice(id: "dsp2", vendor: "generic", model: "any DSP", role: "assign on the layout page", address: nil, adapter: "none"),
        ]
        l.blocks = [
            DSPBlock(id: "in1", device: "dsp1", type: .input, label: "Source L"),
            DSPBlock(id: "dly_L", device: "dsp1", type: .delay, label: "Delay L", speaker: "L", params: ["delay_ms": .init(min: 0, max: 10)]),
            DSPBlock(id: "peq_L", device: "dsp1", type: .peq, label: "PEQ L", speaker: "L", bands: 32,
                     params: ["freq_hz": .init(min: 20, max: 20_000), "gain_db": .init(min: -15, max: 15), "bandwidth_oct": .init(min: 0.05, max: 5)]),
            DSPBlock(id: "xo_sub", device: "dsp2", type: .crossover, label: "Sub LP", speaker: "Sub",
                     params: ["freq_hz": .init(min: 20, max: 200)], slopes: ["12", "24", "48"]),
            DSPBlock(id: "out1", device: "dsp1", type: .output, label: "Out 1", speaker: "L"),
        ]
        l.connections = [DSPConnection(from: "in1", to: "dly_L"), DSPConnection(from: "dly_L", to: "peq_L"), DSPConnection(from: "peq_L", to: "out1")]
        l.canvas = ["in1": [40, 60], "dly_L": [200, 60], "peq_L": [360, 60], "out1": [520, 60], "xo_sub": [200, 200]]
        l.settings = ["peq_L": .object(["bands": .array([.object(["freq_hz": .number(90), "gain_db": .number(-3), "bandwidth_oct": .number(0.5)])])])]
        l.outputAssignments = ["L": "Interface out 1", "R": "Interface out 2", "Sub": "Interface out 3"]
        return l
    }

    public func jsonData() throws -> Data {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try e.encode(self)
    }

    public static func load(_ data: Data) throws -> DSPLayout { try JSONDecoder().decode(DSPLayout.self, from: data) }
}

public struct DSPDevice: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var vendor: String
    public var model: String
    public var role: String
    public var address: String?
    public var adapter: String
    public var extras: [String: JSONValue] = [:]

    public init(id: String, vendor: String, model: String, role: String, address: String?, adapter: String) {
        self.id = id; self.vendor = vendor; self.model = model; self.role = role; self.address = address; self.adapter = adapter
    }

    static let known: Set<String> = ["id", "vendor", "model", "role", "address", "adapter"]
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: AnyKey.self)
        id = try c.decode(String.self, forKey: AnyKey("id"))
        vendor = try c.decodeIfPresent(String.self, forKey: AnyKey("vendor")) ?? "generic"
        model = try c.decodeIfPresent(String.self, forKey: AnyKey("model")) ?? ""
        role = try c.decodeIfPresent(String.self, forKey: AnyKey("role")) ?? ""
        address = try c.decodeIfPresent(String.self, forKey: AnyKey("address"))
        adapter = try c.decodeIfPresent(String.self, forKey: AnyKey("adapter")) ?? "none"
        extras = try c.extras(excluding: Self.known)
    }
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: AnyKey.self)
        try c.encode(id, forKey: AnyKey("id")); try c.encode(vendor, forKey: AnyKey("vendor"))
        try c.encode(model, forKey: AnyKey("model")); try c.encode(role, forKey: AnyKey("role"))
        if let a = address { try c.encode(a, forKey: AnyKey("address")) } else { try c.encodeNil(forKey: AnyKey("address")) }
        try c.encode(adapter, forKey: AnyKey("adapter"))
        try c.encodeExtras(extras)
    }
}

public struct ParamRange: Codable, Equatable, Hashable, Sendable {
    public var min: Double
    public var max: Double
    public init(min: Double, max: Double) { self.min = min; self.max = max }
}

public struct DSPBlock: Codable, Equatable, Identifiable, Sendable {
    public enum BlockType: String, Codable, CaseIterable, Sendable {
        case input, output, delay, peq, crossover, level, gain, polarity, allpass, phase, router, mixer, other
        public var label: String {
            switch self {
            case .peq: return "PEQ"
            case .allpass: return "All-pass"
            default: return rawValue.capitalized
            }
        }
    }

    public var id: String
    public var device: String
    public var type: BlockType
    public var label: String
    public var speaker: String?
    public var vendorObjectID: String?
    public var bands: Int?
    public var params: [String: ParamRange]
    public var slopes: [String]?
    public var extras: [String: JSONValue] = [:]

    public init(id: String, device: String, type: BlockType, label: String, speaker: String? = nil,
                vendorObjectID: String? = nil, bands: Int? = nil, params: [String: ParamRange] = [:], slopes: [String]? = nil) {
        self.id = id; self.device = device; self.type = type; self.label = label; self.speaker = speaker
        self.vendorObjectID = vendorObjectID; self.bands = bands; self.params = params; self.slopes = slopes
    }

    static let known: Set<String> = ["id", "device", "type", "label", "speaker", "vendor_object_id", "bands", "params"]

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: AnyKey.self)
        id = try c.decode(String.self, forKey: AnyKey("id"))
        device = try c.decodeIfPresent(String.self, forKey: AnyKey("device")) ?? ""
        let t = try c.decodeIfPresent(String.self, forKey: AnyKey("type")) ?? "other"
        type = BlockType(rawValue: t.lowercased()) ?? .other
        label = try c.decodeIfPresent(String.self, forKey: AnyKey("label")) ?? id
        speaker = try c.decodeIfPresent(String.self, forKey: AnyKey("speaker"))
        if let v = try c.decodeIfPresent(JSONValue.self, forKey: AnyKey("vendor_object_id")) { vendorObjectID = v.string } else { vendorObjectID = nil }
        bands = try c.decodeIfPresent(Int.self, forKey: AnyKey("bands"))
        // params: either {min,max} ranges or lists like "slope": ["12","24"]
        var ranges: [String: ParamRange] = [:]
        var slopeList: [String]?
        if let raw = try c.decodeIfPresent([String: JSONValue].self, forKey: AnyKey("params")) {
            for (k, v) in raw {
                if case .object(let o) = v, let lo = o["min"]?.double, let hi = o["max"]?.double { ranges[k] = ParamRange(min: lo, max: hi) }
                if case .array(let a) = v, k == "slope" { slopeList = a.compactMap(\.string) }
            }
        }
        params = ranges
        slopes = slopeList
        var ex = try c.extras(excluding: Self.known)
        if type == .other { ex["type"] = .string(t) }
        extras = ex
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: AnyKey.self)
        try c.encode(id, forKey: AnyKey("id")); try c.encode(device, forKey: AnyKey("device"))
        var ex = extras
        let typeString = (type == .other ? ex.removeValue(forKey: "type")?.string : nil) ?? type.rawValue
        try c.encode(typeString, forKey: AnyKey("type"))
        try c.encode(label, forKey: AnyKey("label"))
        try c.encodeIfPresent(speaker, forKey: AnyKey("speaker"))
        if let v = vendorObjectID { try c.encode(v, forKey: AnyKey("vendor_object_id")) } else if type == .input { try c.encodeNil(forKey: AnyKey("vendor_object_id")) }
        try c.encodeIfPresent(bands, forKey: AnyKey("bands"))
        var p: [String: JSONValue] = params.mapValues { .object(["min": .number($0.min), "max": .number($0.max)]) }
        if let s = slopes { p["slope"] = .array(s.map { .string($0) }) }
        if !p.isEmpty { try c.encode(p, forKey: AnyKey("params")) }
        try c.encodeExtras(ex)
    }
}

public struct DSPConnection: Codable, Equatable, Hashable, Sendable {
    public var from: String
    public var to: String
    public init(from: String, to: String) { self.from = from; self.to = to }
}
