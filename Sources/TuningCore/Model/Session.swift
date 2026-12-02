import Foundation

/// A saved tuning attempt. Never overwritten; revert picks an older one.
public struct Tuning: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID
    public var number: Int
    public var createdAt: Date
    public var label: String
    public var settings: [String: SpeakerSettings]
    public var score: TuningScore?
    /// Score from an actual measurement taken with this tuning loaded in the virtual DSP.
    public var measuredScore: TuningScore?
    public var predicted: [String: FrequencyResponse]
    public var summary: [String]
    public var basedOn: Int?

    public init(id: UUID = UUID(), number: Int, createdAt: Date = Date(), label: String, settings: [String: SpeakerSettings],
                score: TuningScore? = nil, predicted: [String: FrequencyResponse] = [:], summary: [String] = [], basedOn: Int? = nil) {
        self.id = id; self.number = number; self.createdAt = createdAt; self.label = label; self.settings = settings
        self.score = score; self.predicted = predicted; self.summary = summary; self.basedOn = basedOn
    }
}

public extension Tuning {
    /// Measured score when available, otherwise predicted.
    var bestScore: Double? { measuredScore?.overall ?? score?.overall }
}

/// The primary basis room test: baseline graphs and room data every later test builds on.
public struct BasisRoomTest: Codable, Equatable, Sendable {
    public var createdAt: Date
    public var sampleRate: Double
    public var measurements: [String: SpeakerMeasurement]
    public var startingLevelsSPL: [String: Double]
    public var timing: TimingPlan?
    public var farthestSpeaker: String?
    public var micPositions: [String: [Double]]
    public var dspTimings: [DSPTiming]
    public var weighting: SPLWeighting
    public var timeConstant: SPLTimeConstant
    public var polarityFindings: [String: Bool]
    public var pairResults: [String: Double]
    public var notes: [String]

    public init(createdAt: Date = Date(), sampleRate: Double, measurements: [String: SpeakerMeasurement] = [:],
                startingLevelsSPL: [String: Double] = [:], timing: TimingPlan? = nil, farthestSpeaker: String? = nil,
                micPositions: [String: [Double]] = [:], dspTimings: [DSPTiming] = [], weighting: SPLWeighting = .c,
                timeConstant: SPLTimeConstant = .slow, polarityFindings: [String: Bool] = [:], pairResults: [String: Double] = [:], notes: [String] = []) {
        self.createdAt = createdAt; self.sampleRate = sampleRate; self.measurements = measurements
        self.startingLevelsSPL = startingLevelsSPL; self.timing = timing; self.farthestSpeaker = farthestSpeaker
        self.micPositions = micPositions; self.dspTimings = dspTimings; self.weighting = weighting
        self.timeConstant = timeConstant; self.polarityFindings = polarityFindings; self.pairResults = pairResults; self.notes = notes
    }
}

/// A level-dependence curve set (60 → 85 dB in ~10 steps) for one speaker.
public struct LevelSweepSet: Codable, Equatable, Sendable {
    public var speaker: String
    public var steps: [Step]
    public struct Step: Codable, Equatable, Sendable {
        public var targetSPL: Double
        public var outputDBFS: Double
        public var response: FrequencyResponse
        public var clipped: Bool
        public var snrDB: Double
        public var thdPercent: Double?
        public init(targetSPL: Double, outputDBFS: Double, response: FrequencyResponse, clipped: Bool, snrDB: Double, thdPercent: Double?) {
            self.targetSPL = targetSPL; self.outputDBFS = outputDBFS; self.response = response
            self.clipped = clipped; self.snrDB = snrDB; self.thdPercent = thdPercent
        }
    }
    public init(speaker: String, steps: [Step]) { self.speaker = speaker; self.steps = steps }
    public static func targets(count: Int = 10, from lo: Double = 60, to hi: Double = SafetyLimits.hardCeilingSPL) -> [Double] {
        (0..<count).map { lo + (hi - lo) * Double($0) / Double(max(count - 1, 1)) }
    }
}

public struct SessionDocument: Codable, Equatable, Sendable {
    public var id: UUID
    public var name: String
    public var createdAt: Date
    public var appVersion: String
    public var rig: RigProfile
    public var sampleRate: Double
    public var splWalk: SPLWalkPlan?
    public var basis: BasisRoomTest?
    public var tunings: [Tuning]
    public var levelSweeps: [String: LevelSweepSet]
    public var dspTimings: [DSPTiming]
    public var dspAssignments: [String: String]
    public var micCalibrationName: String
    public var splCalibrationOffsetDB: Double?
    public var recommendedTuning: Int?
    public var confirmedTuning: Int?

    public init(name: String, rig: RigProfile) {
        id = UUID(); self.name = name; createdAt = Date(); appVersion = AppInfo.version; self.rig = rig
        sampleRate = rig.sampleRate; tunings = []; levelSweeps = [:]; dspTimings = []; dspAssignments = [:]
        micCalibrationName = MicCalibration.flat.name
    }

    public var latestTuning: Tuning? { tunings.max { $0.number < $1.number } }
    public var bestTuning: Tuning? { tunings.max { ($0.bestScore ?? -1) < ($1.bestScore ?? -1) } }
    public var nextTuningNumber: Int { (tunings.map(\.number).max() ?? 0) + 1 }
}

// MARK: - Run log (crash backup)

public struct LogEntry: Codable, Equatable, Sendable, Identifiable {
    public enum Kind: String, Codable, Sendable { case info, step, sweep, flag, alert, error, rerun, change, safety, runStart, runEnd }
    public var id: UUID
    public var time: Date
    public var kind: Kind
    public var message: String
    /// Stable key of a finished unit of work (e.g. "sweep:L:pass1"), used to resume without repeating it.
    public var stepKey: String?
    public var data: [String: String]?

    public init(kind: Kind, message: String, stepKey: String? = nil, data: [String: String]? = nil, time: Date = Date()) {
        id = UUID(); self.time = time; self.kind = kind; self.message = message; self.stepKey = stepKey; self.data = data
    }
}

public struct RunState: Codable, Equatable, Sendable {
    public enum Status: String, Codable, Sendable { case running, finished, cancelled, stoppedForSafety }
    public var runID: UUID
    public var kind: String
    public var status: Status
    public var startedAt: Date
    public var lastHeartbeat: Date
    public var plannedSteps: [String]
    public var completedSteps: [String]

    public var remainingSteps: [String] { plannedSteps.filter { !completedSteps.contains($0) } }

    public init(runID: UUID = UUID(), kind: String, status: Status = .running, startedAt: Date = Date(), lastHeartbeat: Date = Date(),
                plannedSteps: [String], completedSteps: [String] = []) {
        self.runID = runID; self.kind = kind; self.status = status; self.startedAt = startedAt
        self.lastHeartbeat = lastHeartbeat; self.plannedSteps = plannedSteps; self.completedSteps = completedSteps
    }
}

/// Writes everything to disk as it happens: one folder per session in the folder the user picked.
public final class SessionStore: @unchecked Sendable {
    public let root: URL
    public let folder: URL
    private let encoder: JSONEncoder
    private let decoder: JSONDecoder
    private let queue = DispatchQueue(label: "SessionStore")

    public init(root: URL, sessionFolderName: String) throws {
        self.root = root
        folder = root.appendingPathComponent(sessionFolderName, isDirectory: true)
        encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        for sub in ["", "tunings", "measurements", "reports", "logs", "level-sweeps"] {
            try FileManager.default.createDirectory(at: folder.appendingPathComponent(sub), withIntermediateDirectories: true)
        }
    }

    public static func folderName(for date: Date = Date(), name: String) -> String {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH-mm"
        let safe = name.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
        return "\(f.string(from: date)) \(safe)"
    }

    public func save(_ doc: SessionDocument) throws {
        try write(doc, to: folder.appendingPathComponent("session.json"))
    }

    public func loadSession() throws -> SessionDocument {
        try decoder.decode(SessionDocument.self, from: Data(contentsOf: folder.appendingPathComponent("session.json")))
    }

    /// Tunings are written once, under a new numbered file name. Never overwritten.
    @discardableResult
    public func saveTuning(_ t: Tuning) throws -> URL {
        let url = folder.appendingPathComponent("tunings/tuning-\(String(format: "%03d", t.number)).json")
        if FileManager.default.fileExists(atPath: url.path) {
            throw NSError(domain: "SessionStore", code: 1, userInfo: [NSLocalizedDescriptionKey: "Tuning \(t.number) already exists; earlier tunings are never overwritten."])
        }
        try write(t, to: url)
        return url
    }

    /// Raw measurement export: JSON plus a REW-compatible text file (freq, SPL, phase).
    @discardableResult
    public func saveMeasurement(_ m: SpeakerMeasurement, tag: String) throws -> [URL] {
        let base = folder.appendingPathComponent("measurements/\(m.speaker)-\(tag)")
        let json = base.appendingPathExtension("json")
        try write(m, to: json)
        let txt = base.appendingPathExtension("txt")
        try REWText.export(m.response, title: "\(m.speaker) \(tag)").write(to: txt, atomically: true, encoding: .utf8)
        var urls = [json, txt]
        for (mic, r) in m.perMic {
            let u = folder.appendingPathComponent("measurements/\(m.speaker)-\(tag)-mic-\(mic).txt")
            try REWText.export(r, title: "\(m.speaker) \(tag) mic \(mic)").write(to: u, atomically: true, encoding: .utf8)
            urls.append(u)
        }
        return urls
    }

    public func saveLevelSweep(_ s: LevelSweepSet) throws {
        try write(s, to: folder.appendingPathComponent("level-sweeps/\(s.speaker).json"))
    }

    // Run log: append-only JSON lines, synced to disk after every line.
    public var logURL: URL { folder.appendingPathComponent("logs/run-log.jsonl") }
    public var runStateURL: URL { folder.appendingPathComponent("logs/run-state.json") }

    public func append(_ entry: LogEntry) {
        queue.sync {
            guard var data = try? encoder.encode(entry) else { return }
            // JSON lines must be single-line
            if let s = String(data: data, encoding: .utf8) {
                data = Data(s.replacingOccurrences(of: "\n", with: " ").utf8)
            }
            data.append(0x0A)
            if !FileManager.default.fileExists(atPath: logURL.path) {
                FileManager.default.createFile(atPath: logURL.path, contents: nil)
            }
            if let h = try? FileHandle(forWritingTo: logURL) {
                h.seekToEndOfFile()
                h.write(data)
                try? h.synchronize()
                try? h.close()
            }
        }
    }

    public func readLog() -> [LogEntry] {
        guard let text = try? String(contentsOf: logURL, encoding: .utf8) else { return [] }
        return text.split(separator: "\n").compactMap { try? decoder.decode(LogEntry.self, from: Data($0.utf8)) }
    }

    public func writeRunState(_ s: RunState) {
        try? write(s, to: runStateURL)
    }

    public func readRunState() -> RunState? {
        guard let d = try? Data(contentsOf: runStateURL) else { return nil }
        return try? decoder.decode(RunState.self, from: d)
    }

    /// A run that was still "running" when the app last stopped means a crash or sleep. Never resumed automatically.
    public func interruptedRun() -> RunState? {
        guard let s = readRunState(), s.status == .running else { return nil }
        return s
    }

    public func write<T: Encodable>(_ value: T, to url: URL) throws {
        let data = try encoder.encode(value)
        try data.write(to: url, options: .atomic)
    }

    public func read<T: Decodable>(_ type: T.Type, from url: URL) throws -> T {
        try decoder.decode(type, from: Data(contentsOf: url))
    }

    public func listTunings() -> [Tuning] {
        let dir = folder.appendingPathComponent("tunings")
        let files = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
        return files.filter { $0.pathExtension == "json" }.compactMap { try? read(Tuning.self, from: $0) }.sorted { $0.number < $1.number }
    }

    /// Finds sessions under a root that have an interrupted run.
    public static func findInterruptedSessions(root: URL) -> [URL] {
        let fm = FileManager.default
        let dirs = (try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
        let dec = JSONDecoder(); dec.dateDecodingStrategy = .iso8601
        return dirs.filter { dir in
            guard let d = try? Data(contentsOf: dir.appendingPathComponent("logs/run-state.json")),
                  let s = try? dec.decode(RunState.self, from: d) else { return false }
            return s.status == .running
        }
    }
}

/// REW-compatible text import/export ("freq SPL phase" columns with * comment lines).
public enum REWText {
    public static func export(_ r: FrequencyResponse, title: String) -> String {
        var s = "* \(AppInfo.name) \(AppInfo.version) measurement export\n* \(title)\n* Freq(Hz) SPL(dB) Phase(degrees)\n"
        for (i, f) in r.frequencies.enumerated() {
            let ph = r.phaseDeg.map { (($0[i] + 180).truncatingRemainder(dividingBy: 360) + 360).truncatingRemainder(dividingBy: 360) - 180 } ?? 0
            s += String(format: "%.3f %.3f %.3f\n", f, r.magnitudeDB[i], ph)
        }
        return s
    }

    /// Parses REW "Export measurement as text" files and similar (freq, SPL[, phase]).
    public static func parse(_ text: String) -> FrequencyResponse? {
        var f: [Double] = [], m: [Double] = [], p: [Double] = []
        var hasPhase = true
        for line in text.components(separatedBy: .newlines) {
            let t = line.trimmingCharacters(in: .whitespaces)
            if t.isEmpty || t.hasPrefix("*") || t.hasPrefix("#") || t.hasPrefix("%") || t.hasPrefix(";") { continue }
            let cols = t.split(whereSeparator: { $0 == " " || $0 == "\t" || $0 == "," }).compactMap { Double($0) }
            guard cols.count >= 2, cols[0] > 0 else { continue }
            f.append(cols[0]); m.append(cols[1])
            if cols.count >= 3 { p.append(cols[2]) } else { hasPhase = false }
        }
        guard f.count > 10 else { return nil }
        let phase: [Double]? = hasPhase && p.count == f.count ? unwrapPhaseDegrees(p.map { $0 * Double.pi / 180 }) : nil
        return FrequencyResponse(frequencies: f, magnitudeDB: m, phaseDeg: phase)
    }
}
