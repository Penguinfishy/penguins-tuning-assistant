import SwiftUI
import Combine
import TuningCore
import AudioIO

enum Page: String, CaseIterable, Identifiable, Hashable {
    case home, fastTune, devices, speakers, farthest, roomMap, mics, spl, basis, run, results, alignment, eq, levels
    case dspLayout, dspTiming, nexia, media, sessions, log, settings
    var id: String { rawValue }

    var title: String {
        switch self {
        case .home: return "Dashboard"
        case .fastTune: return "Fast Tune (L R Sub)"
        case .devices: return "Devices & Routing"
        case .speakers: return "Speakers & Layout"
        case .farthest: return "Farthest Speaker"
        case .roomMap: return "Room Map"
        case .mics: return "Mic Setup"
        case .spl: return "SPL Walk-through"
        case .basis: return "Basis Room Test"
        case .run: return "Run"
        case .results: return "Results"
        case .alignment: return "Timing & Phase"
        case .eq: return "EQ Bells"
        case .levels: return "Level Sweeps"
        case .dspLayout: return "DSP Layout"
        case .dspTiming: return "Multiple DSPs Timing"
        case .nexia: return "Send to DSP"
        case .media: return "Test Media"
        case .sessions: return "Sessions & History"
        case .log: return "Log"
        case .settings: return "Settings"
        }
    }

    var icon: String {
        switch self {
        case .home: return "square.grid.2x2"
        case .fastTune: return "bolt.circle"
        case .devices: return "cable.connector"
        case .speakers: return "hifispeaker.2"
        case .farthest: return "ruler"
        case .roomMap: return "map"
        case .mics: return "mic"
        case .spl: return "gauge.with.dots.needle.33percent"
        case .basis: return "square.stack.3d.up"
        case .run: return "play.circle"
        case .results: return "chart.xyaxis.line"
        case .alignment: return "timer"
        case .eq: return "slider.vertical.3"
        case .levels: return "waveform.path.ecg"
        case .dspLayout: return "rectangle.connected.to.line.below"
        case .dspTiming: return "clock.arrow.2.circlepath"
        case .nexia: return "paperplane"
        case .media: return "film"
        case .sessions: return "clock.arrow.circlepath"
        case .log: return "list.bullet.rectangle"
        case .settings: return "gearshape"
        }
    }

    static let groups: [(String, [Page])] = [
        ("", [.home, .fastTune]),
        ("Setup", [.devices, .speakers, .farthest, .roomMap, .mics, .spl]),
        ("Measure & Tune", [.basis, .run, .results, .alignment, .eq, .levels]),
        ("DSP", [.dspLayout, .dspTiming, .nexia]),
        ("Listen & Keep", [.media, .sessions, .log, .settings]),
    ]
}

struct Banner: Identifiable, Equatable {
    enum Kind { case info, success, warning, alert }
    let id = UUID()
    var kind: Kind
    var title: String
    var message: String
    var time = Date()
}

/// Something the app needs the user to decide. Queued during unattended runs, never asked mid-run.
struct PendingDecision: Identifiable, Equatable {
    let id = UUID()
    var title: String
    var detail: String
    var kind: Kind
    enum Kind: Equatable { case confirmTuning(Int), rearSubOption, oddResult, nexiaPush }
}

enum RunPhase: Equatable {
    case idle
    case checkRun(progress: Double, step: String)
    case countdown(Int)
    case running(progress: Double, step: String, remainingSeconds: Double)
    case finished(Date)
    case stopped(String)
}

@MainActor
final class AppModel: ObservableObject {
    // MARK: Preferences (persisted)
    @Published var technicalTerms: Bool { didSet { defaults.set(technicalTerms, forKey: "technicalTerms") } }
    @Published var showSafetyWarning: Bool { didSet { defaults.set(showSafetyWarning, forKey: "showSafetyWarning") } }
    @Published var hasCompletedWizard: Bool { didSet { defaults.set(hasCompletedWizard, forKey: "hasCompletedWizard") } }
    @Published var demoMode: Bool { didSet { defaults.set(demoMode, forKey: "demoMode"); demoChanged() } }
    @Published var saveFolder: URL? { didSet { defaults.set(saveFolder?.path, forKey: "saveFolder") } }
    @Published var meterZones = MeterZones()
    @Published var tapMarginDB: Double = 10
    @Published var splMismatchThresholdDB: Double = 1
    @Published var outputCeilingDBFS: Double = -12 { didSet { audio.setCeiling(dBFS: outputCeilingDBFS) } }
    @Published var runSettings = RunPlanSettings()

    // MARK: Navigation
    @Published var page: Page = .home
    @Published var wizardStep = 0

    // MARK: Rig
    @Published var rig: RigProfile
    @Published var rigProfiles: [RigProfile] = []
    @Published var devices: [AudioDeviceInfo] = []
    @Published var audioError: String?
    @Published var sampleRate: Double = 0
    @Published var inputLevels: [LevelReading] = []
    /// Unsmoothed per-tick input levels (for tap detection).
    var rawInputLevels: [LevelReading] = []
    @Published var outputLevels: [LevelReading] = []
    @Published var testingOutput: Int?
    @Published var micPermission: Bool?

    // MARK: SPL meter
    @Published var splWeighting: SPLWeighting = .c { didSet { configureSPLProbe() } }
    @Published var splTimeConstant: SPLTimeConstant = .slow
    @Published var liveSPL: Double?
    @Published var liveSPLdBFS: Double = -120
    /// dBFS → SPL offset from the user's typed meter reading. nil = not calibrated.
    @Published var splOffsetDB: Double?
    @Published var micCalibration: MicCalibration = .flat
    @Published var micKind: MicKind = .measurement
    @Published var splMeterDescription = ""
    @Published var splMeterKind: MeterKind = .phoneApp

    enum MicKind: String, CaseIterable, Identifiable { case measurement = "Measurement mic", sm58 = "Shure SM58 (approximate)"; var id: String { rawValue } }
    enum MeterKind: String, CaseIterable, Identifiable { case phoneApp = "Phone SPL app", handheld = "Handheld SPL meter"; var id: String { rawValue } }

    // MARK: Session
    @Published var session: SessionDocument
    @Published var log: [LogEntry] = []
    @Published var banners: [Banner] = []
    @Published var pending: [PendingDecision] = []
    @Published var measurements: [String: SpeakerMeasurement] = [:]
    @Published var rawMeasurements: [String: SpeakerMeasurement] = [:]
    @Published var lastFits: [String: FitResult] = [:]
    @Published var positions: RoomPositions?
    @Published var dspLayout = DSPLayout.example
    @Published var selectedTuning: Int?
    // Fast Tune (L R Sub)
    @Published var fastPhase: FastTunePhase = .idle
    @Published var fastProgress: Double = 0
    @Published var fastBefore: [String: FrequencyResponse] = [:]
    @Published var fastAfter: [String: FrequencyResponse] = [:]
    @Published var fastTuningNumber: Int?
    @Published var runPhase: RunPhase = .idle
    @Published var checkRunResults: [String: CheckResult] = [:]
    @Published var interruptedRun: (url: URL, state: RunState)?
    @Published var testingWithPreviousSettings = false
    @Published var tuningMode: TuningMode = .fullAuto
    @Published var bellCounts: [String: Int] = [:]
    @Published var nexiaDeviceNumber = 1
    @Published var tapSession: TapSession?
    @Published var pendingSourceCleanup: (URL, SourceCleanup.Origin)?
    @Published var safetyWarningPending: (() -> Void)?
    @Published var showWelcome = false
    var realRigID: UUID?
    @Published var preampCards: [UUID: PreampCard] = [:]
    @Published var preampNoiseOutput: Int?
    /// Step 2 of Mic Setup: the pink-noise level the user confirmed reads 70 dB on their real meter.
    @Published var pinkAt70: (channel: Int, levelDBFS: Double, weighting: SPLWeighting)?
    @Published var splWalkIndex = 0
    @Published var walkRamping = false
    @Published var quickIndex = 0
    @Published var quickStage = 0
    @Published var quickHeardDistortion = false
    var quickLastUserNudge = Date.distantPast
    var quickUserAdjustedStep = false
    @Published var quickAutoConfirmAt: Date?
    @Published var distortionRows: [String: [DistortionRow]] = [:]
    @Published var cleanCeilings: [String: Double] = [:]
    @Published var quickCeilingReason = ""
    @Published var pendingBoost: (String, Double)?
    @Published var outOfPower: Set<String> = []
    @Published var compensation: [CompensationResult] = []
    @Published var compensationRunning = false
    @Published var compensationStatus = ""
    @Published var pendingCompensation: [CompensationResult]?
    // Amp check
    @Published var ampSurvey: [AmpSurveyResult] = []
    @Published var ampPhase: AmpPhase = .idle
    @Published var ampScreenIndex = 0
    @Published var ampInBandSince: Date?
    @Published var demoAmpGains: [String: Double] = [:]
    var ampTask: Task<Void, Never>?
    var savedTimeConstant: SPLTimeConstant?
    @Published var quickPhase: QuickPhase = .idle
    var quickTask: Task<Void, Never>?
    /// Demo only: the simulated amp knob (dB).
    @Published var demoAmpGainDB: Double = -12
    /// Airplane / noise pause during a run: the current sweep is thrown away and rerun after Resume.
    @Published var noisePaused = false
    var noisePauseStarted: Date?
    /// Set when a pause lasted long enough that the whole speaker's sweeps should be redone.
    var rerunSpeakerAfterPause = false
    /// Test bench: double-click a blocked button to run it anyway (logged). Off by default.
    @Published var testBench: Bool { didSet { defaults.set(testBench, forKey: "testBench") } }
    @Published var eqFitToHz: Double = 16_000
    @Published var eqMaxBoostDB: Double = 6
    @Published var eqMinWidthOct: Double = 0.12
    @Published var walkAutoContinue = false
    var walkRampTask: Task<Void, Never>?
    @Published var runLiveCurves: [String: FrequencyResponse] = [:]
    @Published var runStatusLine = ""
    @Published var compareResults: [String: CompareResult] = [:]
    @Published var pairResults: [String: PairResult] = [:]
    @Published var sentinelBaselineDB: Double = -70
    @Published var noiseSentinel = NoiseSentinel()

    struct CompareResult: Equatable {
        var realCurve: FrequencyResponse
        var virtualCurve: FrequencyResponse
        var maxDeviationDB: Double
        var date: Date
    }

    struct PairResult: Equatable {
        var pair: SpeakerPair
        var measured: FrequencyResponse
        var predicted: FrequencyResponse
        var worstDipDB: Double
        var meanDB: Double
    }

    struct CheckResult: Equatable {
        var ok: Bool
        var notes: [String]
    }

    let audio = AudioRig()
    var store: SessionStore?
    var meterTimer: Timer?
    var deviceWatcher: DeviceWatcher?
    var runTask: Task<Void, Never>?
    var cancelRequested = false
    var splSmoothed: Double = 0
    var inBallistics = MeterBallistics()
    var outBallistics = MeterBallistics()
    /// Pink-noise level control (the "turn it up until your meter reads the target" fader).
    @Published var pinkLevelDBFS: Double = SafetyLimits.firstStepDBFS
    @Published var pinkChannel: Int?
    @Published var pinkTargetSPL: Double = SafetyLimits.baseSPL
    /// Highest level the fader may reach right now (from earlier readings, plus a small margin).
    @Published var pinkMaxDBFS: Double = SafetyLimits.absoluteOutputCeilingDBFS - PinkNoiseGenerator.crestFactorDB
    var virtualRoom = VirtualRoom()
    let defaults = UserDefaults.standard

    init() {
        let d = UserDefaults.standard
        technicalTerms = d.bool(forKey: "technicalTerms")
        showSafetyWarning = d.object(forKey: "showSafetyWarning") as? Bool ?? true
        hasCompletedWizard = d.bool(forKey: "hasCompletedWizard")
        demoMode = d.object(forKey: "demoMode") as? Bool ?? false
        testBench = d.bool(forKey: "testBench")
        saveFolder = d.string(forKey: "saveFolder").map { URL(fileURLWithPath: $0) }
        var r = RigProfile(name: "My rig", layout: SpeakerLayout(preset: .s21), mode: .mainsLRS)
        if let data = d.data(forKey: "rigProfiles"), let list = try? JSONDecoder().decode([RigProfile].self, from: data), let first = list.first {
            rigProfiles = list
            let activeID = d.string(forKey: "activeRig")
            r = list.first { $0.id.uuidString == activeID } ?? first
        }
        rig = r
        session = SessionDocument(name: "Session", rig: r)
        if rigProfiles.isEmpty { rigProfiles = [r] }
    }

    // MARK: Wording

    /// Plain words by default, technical terms when switched on.
    func w(_ plain: String, _ technical: String) -> String { technicalTerms ? technical : plain }

    // MARK: Banners & log

    func banner(_ kind: Banner.Kind, _ title: String, _ message: String = "", logIt: Bool = true) {
        banners.insert(Banner(kind: kind, title: title, message: message), at: 0)
        if banners.count > 12 { banners.removeLast() }
        if logIt { addLog(kind == .alert || kind == .warning ? .alert : .info, title + (message.isEmpty ? "" : ": " + message)) }
    }

    func dismissBanner(_ b: Banner) { banners.removeAll { $0.id == b.id } }

    func addLog(_ kind: LogEntry.Kind, _ message: String, stepKey: String? = nil, data: [String: String]? = nil) {
        let e = LogEntry(kind: kind, message: message, stepKey: stepKey, data: data)
        log.append(e)
        if log.count > 5000 { log.removeFirst(log.count - 5000) }
        store?.append(e)
    }

    // MARK: Session lifecycle

    func ensureStore() -> SessionStore? {
        if let s = store { return s }
        guard let root = saveFolder else {
            banner(.warning, "Pick a save folder first", "Settings → Save folder. Every result is saved there as files.")
            return nil
        }
        do {
            let s = try SessionStore(root: root, sessionFolderName: SessionStore.folderName(name: session.name + (demoMode ? " (demo)" : "")))
            store = s
            try? s.save(session)
            addLog(.info, "Session folder: \(s.folder.path)")
            return s
        } catch {
            banner(.alert, "Could not create the session folder", error.localizedDescription)
            return nil
        }
    }

    func saveSession() {
        session.rig = rig
        session.sampleRate = sampleRate
        session.dspTimings = session.dspTimings
        try? store?.save(session)
    }

    func newSession(name: String) {
        session = SessionDocument(name: name, rig: rig)
        store = nil
        measurements = [:]; rawMeasurements = [:]; lastFits = [:]; selectedTuning = nil
        checkRunResults = [:]; runPhase = .idle
        addLog(.info, "New session \"\(name)\"")
        _ = ensureStore()
    }

    func saveRigProfiles() {
        if let i = rigProfiles.firstIndex(where: { $0.id == rig.id }) { rigProfiles[i] = rig } else { rigProfiles.append(rig) }
        if let data = try? JSONEncoder().encode(rigProfiles) { defaults.set(data, forKey: "rigProfiles") }
        defaults.set(rig.id.uuidString, forKey: "activeRig")
    }

    func switchRig(_ id: UUID) {
        saveRigProfiles()
        if let r = rigProfiles.first(where: { $0.id == id }) {
            rig = r
            session.rig = r
            startAudio()
            addLog(.change, "Switched to rig profile \"\(r.name)\"")
        }
    }

    func duplicateRig() {
        var r = rig
        r.id = UUID(); r.name = rig.name + " copy"
        rigProfiles.append(r)
        rig = r
        saveRigProfiles()
    }

    // MARK: Speakers

    var activeSpeakers: [Speaker] { rig.layout.speakers(for: rig.mode) }
    func speaker(_ name: String) -> Speaker? { rig.layout.speakers.first { $0.name == name } }

    var currentSettings: [String: SpeakerSettings] {
        if let n = selectedTuning, let t = session.tunings.first(where: { $0.number == n }) { return t.settings }
        return session.latestTuning?.settings ?? [:]
    }

    func bellCount(for sp: Speaker) -> Int { bellCounts[sp.name] ?? sp.defaultBellCount }

    // MARK: Demo

    func demoChanged() {
        if demoMode {
            realRigID = rig.id
            loadDemoRig()
            banner(.info, "Demo room is on", "Measurements come from a simulated 7.2.4 room. Nothing is played through your speakers.", logIt: true)
        } else {
            if let id = realRigID ?? rigProfiles.first(where: { $0.name != Self.demoRigName })?.id, let r = rigProfiles.first(where: { $0.id == id }) {
                rig = r
                session.rig = r
            }
            splOffsetDB = session.splCalibrationOffsetDB
            positions = nil
            measurements = [:]; rawMeasurements = [:]; runLiveCurves = [:]
            startAudio()
            banner(.info, "Demo room is off", "Back to your own rig and interface.")
        }
    }

    static let demoRigName = "Demo room (7.2.4)"

    /// The demo uses its own rig profile so the user's real rig is never changed.
    func loadDemoRig() {
        var demo = rigProfiles.first { $0.name == Self.demoRigName } ?? RigProfile(name: Self.demoRigName, layout: .michaelsRig, mode: .atmos)
        demo.layout = .michaelsRig
        demo.mode = .atmos
        for (i, sp) in demo.layout.speakers.enumerated() { demo.speakerOutputs[sp.name] = i }
        for i in demo.mics.indices { demo.mics[i].inputChannel = i; demo.mics[i].lockedLevelDBFS = -21 }
        demo.sentinelInput = 6
        demo.sampleRate = 96_000
        rig = demo
        if let i = rigProfiles.firstIndex(where: { $0.id == demo.id }) { rigProfiles[i] = demo } else { rigProfiles.append(demo) }
        session = SessionDocument(name: "Demo session", rig: demo)
        store = nil
        virtualRoom = VirtualRoom(layout: demo.layout)
        positions = virtualRoom.positions
        splOffsetDB = 120
        audio.stop()
        saveRigProfiles()
    }
}
