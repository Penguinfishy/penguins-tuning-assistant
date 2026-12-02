import Foundation

/// A device adapter turns computed settings into vendor commands. Nexia is the first adapter.
/// Adapters only BUILD commands. Sending is done by the app, and only after the user approves each push.
public protocol DSPAdapter {
    static var id: String { get }
    static var displayName: String { get }
    /// Builds the command list for one speaker's settings against the layout's blocks for that speaker.
    func commands(for speaker: String, settings: SpeakerSettings, layout: DSPLayout, device: DSPDevice) -> [AdapterCommand]
}

public struct AdapterCommand: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID = UUID()
    public var speaker: String
    public var blockID: String
    public var description: String
    public var text: String
    public var problem: String?
}

/// Nexia Text Protocol adapter (Telnet / RS-232 command strings).
///
/// UNVERIFIED: Biamp's Telnet page says Telnet uses the same strings as RS-232 control but does not list them.
/// The syntax used here, `SET <device#> <ATTRIBUTE> <instanceID> <index> <value>` with LF, and the attribute codes
/// PEQFCBND / PEQLVLBND / PEQBWBND (from Biamp's Equalizer Blocks page) must be checked against the RS-232 docs and the real unit
/// before any push. Instance IDs come from Composer and go into each block's vendor_object_id.
public struct NexiaTextAdapter: DSPAdapter {
    public static let id = "nexia-text"
    public static let displayName = "Biamp Nexia (text protocol over Telnet)"
    public static let telnetPort: UInt16 = 23

    public var deviceNumber: Int
    public var limits: PEQLimits

    public init(deviceNumber: Int = 1, limits: PEQLimits = .nexia) {
        self.deviceNumber = deviceNumber; self.limits = limits
    }

    public func commands(for speaker: String, settings: SpeakerSettings, layout: DSPLayout, device: DSPDevice) -> [AdapterCommand] {
        var out: [AdapterCommand] = []
        for b in layout.blocks(for: speaker) where b.device == device.id {
            let problem: String? = b.vendorObjectID == nil ? "Block \(b.id) has no vendor_object_id (Composer instance ID). Add it on the layout page." : nil
            let inst = b.vendorObjectID ?? "?"
            switch b.type {
            case .peq:
                let maxBands = b.bands ?? settings.peq.count
                for (i, band) in settings.peq.prefix(maxBands).enumerated() {
                    let c = limits.clamp(band)
                    let idx = i + 1
                    out.append(AdapterCommand(speaker: speaker, blockID: b.id, description: "\(speaker) PEQ band \(idx) frequency",
                                              text: "SET \(deviceNumber) PEQFCBND \(inst) \(idx) \(fmt(c.frequencyHz, 1))", problem: problem))
                    out.append(AdapterCommand(speaker: speaker, blockID: b.id, description: "\(speaker) PEQ band \(idx) level",
                                              text: "SET \(deviceNumber) PEQLVLBND \(inst) \(idx) \(fmt(c.gainDB, 1))", problem: problem))
                    out.append(AdapterCommand(speaker: speaker, blockID: b.id, description: "\(speaker) PEQ band \(idx) bandwidth",
                                              text: "SET \(deviceNumber) PEQBWBND \(inst) \(idx) \(fmt(c.bandwidthOct, 3))", problem: problem))
                }
            case .delay:
                // UNVERIFIED attribute name for Nexia delay blocks; placeholder that the compare step must confirm.
                out.append(AdapterCommand(speaker: speaker, blockID: b.id, description: "\(speaker) delay",
                                          text: "SET \(deviceNumber) DLY \(inst) 1 \(fmt(settings.delayMs, 2))",
                                          problem: problem ?? "Delay attribute code is UNVERIFIED. Check the Nexia RS-232 command list first."))
                if let mx = b.params["delay_ms"]?.max, settings.delayMs > mx {
                    out[out.count - 1].problem = String(format: "Needs %.2f ms but block \"%@\" maxes at %.1f ms. Resize the delay block in Composer first.", settings.delayMs, b.label, mx)
                }
            default:
                continue
            }
        }
        return out
    }

    private func fmt(_ v: Double, _ d: Int) -> String { String(format: "%.\(d)f", v) }
}

/// The plain settings table: what to type into the DSP by hand. Always available, even without a network push.
public enum SettingsTable {
    public struct Row: Codable, Equatable, Sendable, Identifiable {
        public var id: String { speaker + "/" + item }
        public var speaker: String
        public var output: String
        public var item: String
        public var value: String
    }

    public static func rows(settings: [String: SpeakerSettings], layout: SpeakerLayout, assignments: [String: String]) -> [Row] {
        var out: [Row] = []
        for sp in layout.speakers {
            guard let s = settings[sp.name] else { continue }
            let o = assignments[sp.name] ?? "Not assigned"
            out.append(Row(speaker: sp.name, output: o, item: "Level", value: String(format: "%+.1f dB", s.gainDB)))
            out.append(Row(speaker: sp.name, output: o, item: "Delay", value: String(format: "%.2f ms", s.delayMs)))
            out.append(Row(speaker: sp.name, output: o, item: "Polarity", value: s.polarityInverted ? "Inverted" : "Normal"))
            if s.phaseDeg > 0.5 {
                out.append(Row(speaker: sp.name, output: o, item: "Phase (all-pass)",
                               value: String(format: "%.0f° at %.0f Hz (1st-order all-pass at %.0f Hz)", s.phaseDeg, s.phaseReferenceHz, s.allPassCornerHz ?? 0)))
            }
            if let hp = s.highPass { out.append(Row(speaker: sp.name, output: o, item: "High-pass", value: String(format: "%.0f Hz, %@", hp.frequencyHz, hp.slope.label))) }
            if let lp = s.lowPass { out.append(Row(speaker: sp.name, output: o, item: "Low-pass", value: String(format: "%.0f Hz, %@", lp.frequencyHz, lp.slope.label))) }
            for (i, b) in s.peq.enumerated() {
                out.append(Row(speaker: sp.name, output: o, item: "Bell \(i + 1)",
                               value: String(format: "%.0f Hz  %+.1f dB  BW %.3f oct  (Q %.3f)", b.frequencyHz, b.gainDB, b.bandwidthOct, b.q)))
            }
        }
        return out
    }

    public static func csv(_ rows: [Row]) -> String {
        func q(_ s: String) -> String { "\"" + s.replacingOccurrences(of: "\"", with: "\"\"") + "\"" }
        return "speaker,output,setting,value\n" + rows.map { [q($0.speaker), q($0.output), q($0.item), q($0.value)].joined(separator: ",") }.joined(separator: "\n") + "\n"
    }

    /// Text in the same style as his existing Nexia instruction files.
    public static func instructionText(speaker: Speaker, settings s: SpeakerSettings, output: String, title: String) -> String {
        var t = "Nexia EQ: \(speaker.displayName) (\(speaker.name)), \(title)\n"
        t += "Output: \(output)\n"
        if let hp = s.highPass { t += String(format: "Crossover: %.0f Hz high-pass (%@)\n", hp.frequencyHz, hp.slope.label) }
        if let lp = s.lowPass { t += String(format: "Crossover: %.0f Hz low-pass (%@)\n", lp.frequencyHz, lp.slope.label) }
        t += String(format: "Level %+.1f dB · Delay %.2f ms · Polarity %@\n\n", s.gainDB, s.delayMs, s.polarityInverted ? "INVERTED" : "normal")
        t += "\(speaker.name.uppercased()) · \(s.peq.count) BELLS\n"
        for (i, b) in s.peq.enumerated() {
            t += String(format: "  Bell %2d  %7.0f Hz  %+5.1f dB  BW %.3f oct  (Q %.3f)\n", i + 1, b.frequencyHz, b.gainDB, b.bandwidthOct, b.q)
        }
        return t
    }
}
