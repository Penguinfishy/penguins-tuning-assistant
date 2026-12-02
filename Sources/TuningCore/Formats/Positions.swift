import Foundation

/// Speaker positions for the room map. Inches: x across the room, y front to back, z up from the floor.
public struct SpeakerPosition: Codable, Equatable, Identifiable, Sendable {
    public var id: String { speaker }
    public var speaker: String
    public var x: Double
    public var y: Double
    public var z: Double
    public var yawDeg: Double
    public var pitchDeg: Double
    public init(speaker: String, x: Double, y: Double, z: Double, yawDeg: Double = 0, pitchDeg: Double = 0) {
        self.speaker = speaker; self.x = x; self.y = y; self.z = z; self.yawDeg = yawDeg; self.pitchDeg = pitchDeg
    }
    enum CodingKeys: String, CodingKey { case speaker, x = "x_in", y = "y_in", z = "z_in", yawDeg = "yaw_deg", pitchDeg = "pitch_deg" }

    public func distance(to p: [Double]) -> Double {
        let dx = x - (p.count > 0 ? p[0] : 0), dy = y - (p.count > 1 ? p[1] : 0), dz = z - (p.count > 2 ? p[2] : 0)
        return (dx * dx + dy * dy + dz * dz).squareRoot()
    }
}

public struct RoomPositions: Codable, Equatable, Sendable {
    public var speakers: [SpeakerPosition]
    public var roomWidthIn: Double?
    public var roomDepthIn: Double?
    public var roomHeightIn: Double?
    /// Optional floor outline (x, y pairs) when the source program provides it.
    public var floor: [[Double]]?
    public var mics: [MicPosition]
    public var seat: [Double]?
    public var unmatched: [String]

    public struct MicPosition: Codable, Equatable, Sendable, Identifiable {
        public var id: String { label }
        public var label: String
        public var position: [Double]
    }

    public init(speakers: [SpeakerPosition] = [], roomWidthIn: Double? = nil, roomDepthIn: Double? = nil, roomHeightIn: Double? = nil,
                floor: [[Double]]? = nil, mics: [MicPosition] = [], seat: [Double]? = nil, unmatched: [String] = []) {
        self.speakers = speakers; self.roomWidthIn = roomWidthIn; self.roomDepthIn = roomDepthIn; self.roomHeightIn = roomHeightIn
        self.floor = floor; self.mics = mics; self.seat = seat; self.unmatched = unmatched
    }

    enum CodingKeys: String, CodingKey {
        case speakers, roomWidthIn = "room_width_in", roomDepthIn = "room_depth_in", roomHeightIn = "room_height_in", floor, mics, seat, unmatched
    }

    /// Speakers sorted by distance from the seat, farthest first.
    public func byDistance() -> [(String, Double)] {
        let s = seat ?? [0, 0, 46]
        return speakers.map { ($0.speaker, $0.distance(to: s)) }.sorted { $0.1 > $1.1 }
    }
}

public enum PositionImport {
    /// Aliases from other programs to this app's speaker names (e.g. Penguins Room Mapper ids).
    public static let aliases: [String: String] = [
        "SL": "Ls", "SR": "Rs", "LS": "Ls", "RS": "Rs", "RL": "Lrs", "RR": "Rrs", "LRS": "Lrs", "RRS": "Rrs",
        "SBL": "Lrs", "SBR": "Rrs", "BL": "Lrs", "BR": "Rrs",
        "TFL": "Ltf", "TFR": "Rtf", "TML": "Ltm", "TMR": "Rtm", "TRL": "Ltr", "TRR": "Rtr", "TBL": "Ltr", "TBR": "Rtr",
        "LTF": "Ltf", "RTF": "Rtf", "LTM": "Ltm", "RTM": "Rtm", "LTR": "Ltr", "RTR": "Rtr",
        "SUB": "LFE", "LFE": "LFE", "SUB1": "LFE", "SUB2": "RearSub", "REARSUB": "RearSub", "REAR SUB": "RearSub",
        "L": "L", "R": "R", "C": "C", "LW": "Lw", "RW": "Rw",
    ]

    public static func canonicalName(_ raw: String, known: [String]) -> String? {
        let t = raw.trimmingCharacters(in: .whitespaces)
        if let exact = known.first(where: { $0 == t }) { return exact }
        if let ci = known.first(where: { $0.lowercased() == t.lowercased() }) { return ci }
        if let a = aliases[t.uppercased()], known.contains(a) { return a }
        return nil
    }

    public static func parseCSV(_ text: String, knownSpeakers: [String]) throws -> RoomPositions {
        var lines = text.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty && !$0.hasPrefix("#") }
        guard !lines.isEmpty else { throw err("The CSV file is empty.") }
        let header = lines.removeFirst().split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
        func col(_ n: String) -> Int? { header.firstIndex(of: n) }
        guard let si = col("speaker"), let xi = col("x_in"), let yi = col("y_in"), let zi = col("z_in") else {
            throw err("The CSV needs the columns speaker, x_in, y_in, z_in (yaw_deg and pitch_deg are optional).")
        }
        var out = RoomPositions()
        for line in lines {
            let c = line.split(separator: ",", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) }
            guard c.count > max(si, xi, yi, zi), let x = Double(c[xi]), let y = Double(c[yi]), let z = Double(c[zi]) else { continue }
            let yaw = col("yaw_deg").flatMap { $0 < c.count ? Double(c[$0]) : nil } ?? 0
            let pitch = col("pitch_deg").flatMap { $0 < c.count ? Double(c[$0]) : nil } ?? 0
            if let name = canonicalName(c[si], known: knownSpeakers) {
                out.speakers.append(SpeakerPosition(speaker: name, x: x, y: y, z: z, yawDeg: yaw, pitchDeg: pitch))
            } else { out.unmatched.append(c[si]) }
        }
        return out
    }

    /// Accepts the handout JSON ({speakers:[{speaker,x_in,...}], room_width_in…}) or Penguins Room Mapper's "penguins-room-v1".
    public static func parseJSON(_ data: Data, knownSpeakers: [String]) throws -> RoomPositions {
        let obj = try JSONDecoder().decode(JSONValue.self, from: data)
        guard case .object(let root) = obj else { throw err("The JSON file must be an object.") }
        if root["format"]?.string == "penguins-room-v1" { return try parseRoomMapper(root, knownSpeakers: knownSpeakers) }
        var out = RoomPositions()
        out.roomWidthIn = root["room_width_in"]?.double ?? root["room_width"]?.double
        out.roomDepthIn = root["room_depth_in"]?.double ?? root["room_depth"]?.double
        out.roomHeightIn = root["room_height_in"]?.double ?? root["room_height"]?.double
        guard case .array(let list)? = root["speakers"] else { throw err("The JSON needs a \"speakers\" list.") }
        for item in list {
            guard case .object(let o) = item, let raw = o["speaker"]?.string,
                  let x = o["x_in"]?.double, let y = o["y_in"]?.double, let z = o["z_in"]?.double else { continue }
            if let name = canonicalName(raw, known: knownSpeakers) {
                out.speakers.append(SpeakerPosition(speaker: name, x: x, y: y, z: z, yawDeg: o["yaw_deg"]?.double ?? 0, pitchDeg: o["pitch_deg"]?.double ?? 0))
            } else { out.unmatched.append(raw) }
        }
        if case .array(let mics)? = root["mics"] {
            for m in mics {
                if case .object(let o) = m, let label = o["label"]?.string ?? o["name"]?.string,
                   let x = o["x_in"]?.double, let y = o["y_in"]?.double {
                    out.mics.append(.init(label: label, position: [x, y, o["z_in"]?.double ?? 46]))
                }
            }
        }
        return out
    }

    /// Penguins Room Mapper: origin = MLP on the floor, +x right, +y forward (toward center), +z up.
    /// Converted to this app's room frame: x across from the left wall, y from the front wall back.
    static func parseRoomMapper(_ root: [String: JSONValue], knownSpeakers: [String]) throws -> RoomPositions {
        var out = RoomPositions()
        var floor: [[Double]] = []
        if case .object(let room)? = root["room"] {
            out.roomHeightIn = room["height"]?.double
            if case .array(let pts)? = room["floor"] {
                for p in pts { if case .array(let xy) = p, xy.count >= 2, let x = xy[0].double, let y = xy[1].double { floor.append([x, y]) } }
            }
        }
        let minX = floor.map { $0[0] }.min() ?? -80, maxX = floor.map { $0[0] }.max() ?? 80
        let minY = floor.map { $0[1] }.min() ?? -120, maxY = floor.map { $0[1] }.max() ?? 60
        out.roomWidthIn = maxX - minX
        out.roomDepthIn = maxY - minY
        // App frame: x = mapperX - minX ; y = maxY - mapperY (front wall at 0)
        func conv(_ p: [Double]) -> [Double] { [p[0] - minX, maxY - p[1], p.count > 2 ? p[2] : 0] }
        out.floor = floor.map { conv($0 + [0]).prefix(2).map { $0 } }
        let listen = root["listeningHeight"]?.double ?? 46
        out.seat = conv([0, 0, listen])
        if case .array(let list)? = root["speakers"] {
            for item in list {
                guard case .object(let o) = item, let raw = o["id"]?.string ?? o["name"]?.string,
                      case .array(let pos)? = o["position"], pos.count >= 3,
                      let x = pos[0].double, let y = pos[1].double, let z = pos[2].double else { continue }
                let c = conv([x, y, z])
                var yaw = 0.0, pitch = 0.0
                if case .array(let aim)? = o["aim"], aim.count >= 3, let ax = aim[0].double, let ay = aim[1].double, let az = aim[2].double {
                    yaw = atan2(ax, -ay) * 180 / Double.pi
                    pitch = atan2(az, (ax * ax + ay * ay).squareRoot()) * 180 / Double.pi
                }
                if let name = canonicalName(raw, known: knownSpeakers) {
                    out.speakers.append(SpeakerPosition(speaker: name, x: c[0], y: c[1], z: c[2], yawDeg: yaw, pitchDeg: pitch))
                } else { out.unmatched.append(raw) }
            }
        }
        if case .array(let mics)? = root["mics"] {
            for m in mics {
                if case .object(let o) = m, let label = o["label"]?.string, case .array(let pos)? = o["position"], pos.count >= 3,
                   let x = pos[0].double, let y = pos[1].double, let z = pos[2].double {
                    out.mics.append(.init(label: label, position: conv([x, y, z])))
                }
            }
        }
        return out
    }

    public static let exampleCSV = """
    speaker,x_in,y_in,z_in,yaw_deg,pitch_deg
    L,48,20,40,25,0
    R,96,20,40,-25,0
    C,72,14,36,0,0
    LFE,60,18,8,0,0
    Ls,6,96,48,80,0
    Rs,138,96,48,-80,0
    Lrs,6,172,54,140,0
    Rrs,130,140,52,-140,0
    Ltf,50,60,100,20,-45
    Rtf,94,60,100,-20,-45
    Ltr,50,130,96,160,-45
    Rtr,94,130,96,-160,-45
    RearSub,72,166,8,180,0

    """

    public static let exampleJSON = """
    {
      "room_width_in": 144,
      "room_depth_in": 176,
      "room_height_in": 102,
      "speakers": [
        { "speaker": "L",   "x_in": 48,  "y_in": 20,  "z_in": 40, "yaw_deg": 25,   "pitch_deg": 0 },
        { "speaker": "R",   "x_in": 96,  "y_in": 20,  "z_in": 40, "yaw_deg": -25,  "pitch_deg": 0 },
        { "speaker": "C",   "x_in": 72,  "y_in": 14,  "z_in": 36, "yaw_deg": 0,    "pitch_deg": 0 },
        { "speaker": "LFE", "x_in": 60,  "y_in": 18,  "z_in": 8,  "yaw_deg": 0,    "pitch_deg": 0 },
        { "speaker": "Ls",  "x_in": 6,   "y_in": 96,  "z_in": 48, "yaw_deg": 80,   "pitch_deg": 0 },
        { "speaker": "Rs",  "x_in": 138, "y_in": 96,  "z_in": 48, "yaw_deg": -80,  "pitch_deg": 0 },
        { "speaker": "Lrs", "x_in": 6,   "y_in": 172, "z_in": 54, "yaw_deg": 140,  "pitch_deg": 0 },
        { "speaker": "Rrs", "x_in": 130, "y_in": 140, "z_in": 52, "yaw_deg": -140, "pitch_deg": 0 },
        { "speaker": "Ltf", "x_in": 50,  "y_in": 60,  "z_in": 100, "yaw_deg": 20,  "pitch_deg": -45 },
        { "speaker": "Rtf", "x_in": 94,  "y_in": 60,  "z_in": 100, "yaw_deg": -20, "pitch_deg": -45 },
        { "speaker": "Ltr", "x_in": 50,  "y_in": 130, "z_in": 96, "yaw_deg": 160,  "pitch_deg": -45 },
        { "speaker": "Rtr", "x_in": 94,  "y_in": 130, "z_in": 96, "yaw_deg": -160, "pitch_deg": -45 },
        { "speaker": "RearSub", "x_in": 72, "y_in": 166, "z_in": 8, "yaw_deg": 180, "pitch_deg": 0 }
      ]
    }

    """

    static func err(_ s: String) -> NSError { NSError(domain: "PositionImport", code: 1, userInfo: [NSLocalizedDescriptionKey: s]) }
}
