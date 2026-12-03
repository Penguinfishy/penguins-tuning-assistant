import SwiftUI
import TuningCore

struct RootView: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.theme) var theme

    var body: some View {
        ZStack {
            theme.background.ignoresSafeArea()
            if !model.hasCompletedWizard {
                WelcomeWizard()
                    .transition(.opacity)
            } else {
                HStack(spacing: 0) {
                    Sidebar()
                        .frame(width: 224)
                        .background(theme.sidebar)
                    Divider().overlay(theme.stroke)
                    VStack(spacing: 0) {
                        TopBar()
                        Divider().overlay(theme.stroke)
                        ScrollView {
                            PageView(page: model.page)
                                .padding(24)
                                .frame(maxWidth: .infinity, alignment: .topLeading)
                        }
                    }
                }
            }
        }
        .overlay { if model.ampPhase == .adjusting { AmpAdjustScreen().transition(.opacity) } }
        .foregroundStyle(theme.text)
        .animation(.easeInOut(duration: 0.25), value: model.hasCompletedWizard)
        .sheet(isPresented: Binding(get: { model.safetyWarningPending != nil }, set: { if !$0 { model.safetyWarningPending = nil } })) {
            SafetyWarningSheet()
        }
        .sheet(isPresented: Binding(get: { model.interruptedRun != nil }, set: { _ in })) {
            RecoverySheet()
        }
        .alert("Boost the signal into this amp?", isPresented: Binding(get: { model.pendingBoost != nil }, set: { if !$0 { model.pendingBoost = nil } })) {
            Button("Cancel", role: .cancel) { model.pendingBoost = nil }
            Button(String(format: "Boost %@ +%.0f dB", model.pendingBoost?.0 ?? "", model.pendingBoost?.1 ?? 0)) { model.confirmBoost() }
        } message: {
            Text(String(format: "%@ will be allowed to play up to %.0f dB hotter into its amp than the normal limit. That can make the amp's input clip or the speaker distort sooner. The app still never passes 80 dB and the speaker's own distortion ceiling still applies. This is your call; it's saved with your rig and you can undo it.", model.pendingBoost?.0 ?? "", model.pendingBoost?.1 ?? 0))
        }
        .alert("Install finished", isPresented: Binding(get: { model.pendingSourceCleanup != nil }, set: { _ in })) {
            Button("Move source to Trash") {
                if let (f, o) = model.pendingSourceCleanup {
                    let msg = SourceCleanup.moveToTrash(f, origin: o)
                    model.banner(.info, "Source folder", msg)
                }
                model.pendingSourceCleanup = nil
            }
            Button("Keep it", role: .cancel) {
                if let (_, o) = model.pendingSourceCleanup { SourceCleanup.keep(origin: o); model.addLog(.info, "Kept the build source folder") }
                model.pendingSourceCleanup = nil
            }
        } message: {
            Text("The app built and opened fine, so the build source folder is no longer needed:\n\(model.pendingSourceCleanup?.0.path ?? "")\n\nIt goes to the Trash (you can still get it back). The source code is always on GitHub. Your app, sessions and settings are not touched.")
        }
    }
}

struct PageView: View {
    var page: Page
    var body: some View {
        switch page {
        case .home: DashboardView()
        case .fastTune: FastTuneView()
        case .devices: DevicesView()
        case .speakers: SpeakersView()
        case .farthest: FarthestView()
        case .roomMap: RoomMapView()
        case .mics: MicSetupView()
        case .spl: SPLPage()
        case .basis: BasisView()
        case .run: RunView()
        case .results: ResultsView()
        case .alignment: AlignmentView()
        case .eq: EQView()
        case .levels: LevelSweepView()
        case .dspLayout: DSPLayoutView()
        case .dspTiming: DSPTimingView()
        case .nexia: NexiaView()
        case .media: MediaView()
        case .sessions: SessionsView()
        case .log: LogView()
        case .settings: SettingsView()
        }
    }
}

struct Sidebar: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.theme) var theme

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                AppIconView(size: 34)
                VStack(alignment: .leading, spacing: 0) {
                    Text("Penguins").font(.system(size: 14, weight: .bold))
                    Text("Tuning Assistant").font(.system(size: 11)).foregroundStyle(theme.textDim)
                }
            }
            .padding(.horizontal, 16).padding(.top, 30).padding(.bottom, 6)
            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(Page.groups, id: \.0) { group in
                        if !group.0.isEmpty {
                            Text(group.0.uppercased()).font(.system(size: 10, weight: .bold)).tracking(0.8)
                                .foregroundStyle(theme.textFaint).padding(.horizontal, 16).padding(.top, 9).padding(.bottom, 2)
                        }
                        ForEach(group.1) { p in SidebarItem(page: p) }
                    }
                }
                .padding(.bottom, 12)
            }
            Spacer(minLength: 0)
            VStack(alignment: .leading, spacing: 6) {
                Toggle(isOn: $model.technicalTerms) { Text("Technical terms").font(.system(size: 12)) }
                    .toggleStyle(.switch).controlSize(.mini)
                HStack(spacing: 6) {
                    if model.demoMode { Pill(text: "Demo room", color: theme.accent2) }
                    Text(model.measurementRateText).font(.system(size: 11, design: .monospaced)).foregroundStyle(theme.textDim)
                }
            }
            .padding(.horizontal, 16).padding(.vertical, 10)
        }
    }
}

struct SidebarItem: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.theme) var theme
    var page: Page
    @State private var hover = false

    var body: some View {
        let selected = model.page == page
        Button { model.page = page } label: {
            HStack(spacing: 10) {
                Image(systemName: page.icon).frame(width: 18).foregroundStyle(selected ? theme.accent : theme.textDim)
                Text(page.title).font(.system(size: 13, weight: selected ? .semibold : .regular))
                Spacer()
                if let badge = badge { Pill(text: badge.0, color: badge.1) }
            }
            .padding(.horizontal, 10).padding(.vertical, 5)
            .background(RoundedRectangle(cornerRadius: 7).fill(selected ? theme.accent.opacity(0.14) : (hover ? Color.white.opacity(0.04) : .clear)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 8)
        .onHover { hover = $0 }
    }

    var badge: (String, Color)? {
        switch page {
        case .results where !model.pending.isEmpty: return ("\(model.pending.count)", theme.accent2)
        case .run:
            if case .running = model.runPhase { return ("live", theme.good) }
            if case .countdown = model.runPhase { return ("…", theme.warn) }
            return nil
        case .spl where model.splWalkDone: return ("✓", theme.good)
        case .mics where model.micsLocked: return ("✓", theme.good)
        default: return nil
        }
    }
}

/// Fixed top bar: live SPL meter (always visible), alerts banner, the "testing with previous settings" indicator, stop.
struct TopBar: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.theme) var theme

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 18) {
                SPLMeterView().fixedSize()
                Spacer(minLength: 8)
                RunStatusChip()
                if isRunActive {
                    Button { model.toggleNoisePause() } label: {
                        Label(model.noisePaused ? "Resume" : "Noise pause", systemImage: model.noisePaused ? "play.fill" : "airplane")
                    }
                    .buttonStyle(AccentButtonStyle(color: model.noisePaused ? theme.good : theme.warn))
                    .help("Plane or loud noise outside? Pause: the current sweep is thrown away and rerun after Resume.")
                }
                Button {
                    model.stopAllOutput(); model.cancelRun()
                } label: {
                    Label("Stop sound", systemImage: "stop.fill")
                }
                .buttonStyle(AccentButtonStyle(color: theme.bad))
                .help("Stops all output immediately (⌘.)")
            }
            .padding(.horizontal, 20).padding(.top, 26).padding(.bottom, 10)
            if model.testingWithPreviousSettings {
                // Indicator only (not a switch): each test builds on the previous test's settings.
                HStack(spacing: 10) {
                    Circle().fill(theme.accent2).frame(width: 10, height: 10).shadow(color: theme.accent2, radius: 5)
                    Text("Testing with previous settings in the DSPs").font(.system(size: 15, weight: .bold))
                    Spacer()
                    Text("Tuning \(model.session.latestTuning?.number ?? 0) is loaded in the app's virtual DSP").font(.system(size: 12)).foregroundStyle(theme.textDim)
                }
                .padding(.horizontal, 20).padding(.vertical, 9)
                .background(theme.accent2.opacity(0.16))
                .overlay(alignment: .bottom) { Rectangle().fill(theme.accent2.opacity(0.6)).frame(height: 1) }
            }
            ForEach(model.banners.prefix(2)) { b in BannerView(banner: b) }
            if model.banners.count > 2 {
                HStack {
                    Text("+\(model.banners.count - 2) more alerts").font(.system(size: 11, weight: .semibold)).foregroundStyle(theme.textDim)
                    Button("Show in log") { model.page = .log }.buttonStyle(.plain).font(.system(size: 11)).foregroundStyle(theme.accent)
                    Spacer()
                    Button("Clear all") { model.banners.removeAll() }.buttonStyle(.plain).font(.system(size: 11)).foregroundStyle(theme.textDim)
                }
                .padding(.horizontal, 20).padding(.vertical, 4)
            }
        }
        .background(theme.background)
    }
}

extension TopBar {
    var isRunActive: Bool {
        switch model.runPhase { case .running, .checkRun: return true; default: return false }
    }
}

struct SPLMeterView: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.theme) var theme
    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    Text(model.liveSPL.map { String(format: "%.1f", $0) } ?? String(format: "%.0f", model.liveSPLdBFS))
                        .font(.system(size: 26, weight: .bold, design: .monospaced))
                        .foregroundStyle(splColor)
                        .contentTransition(.numericText())
                    Text(model.liveSPL != nil ? "dB(\(model.splWeighting.rawValue))" : "dBFS").font(.system(size: 12, weight: .semibold)).foregroundStyle(theme.textDim)
                }
                HStack(spacing: 6) {
                    Text(model.seatMic.map { "\($0.name) mic" } ?? "No mic").font(.system(size: 10))
                    Text("·")
                    Text(model.splTimeConstant.rawValue).font(.system(size: 10))
                    Text("·")
                    Text(model.splOffsetDB != nil ? "calibrated" : "not calibrated").font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(model.splOffsetDB != nil ? theme.good : theme.warn)
                }
                .foregroundStyle(theme.textDim)
            }
            Picker("", selection: $model.splWeighting) { ForEach(SPLWeighting.allCases) { Text($0.label).tag($0) } }
                .labelsHidden().frame(width: 78).controlSize(.small)
            Picker("", selection: $model.splTimeConstant) { ForEach(SPLTimeConstant.allCases) { Text($0.rawValue).tag($0) } }
                .labelsHidden().frame(width: 70).controlSize(.small)
        }
        .padding(.horizontal, 12).padding(.vertical, 6)
        .background(RoundedRectangle(cornerRadius: 10).fill(theme.panel))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(theme.stroke))
        .help("Live SPL from the seat mic. Compare it with your real meter; it is only as accurate as the calibration.")
    }
    var splColor: Color {
        guard let s = model.liveSPL else { return theme.textDim }
        return s >= SafetyLimits.hardCeilingSPL ? theme.bad : (s >= 80 ? theme.warn : theme.text)
    }
}

struct RunStatusChip: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.theme) var theme
    var body: some View {
        switch model.runPhase {
        case .running(let p, let step, let rem):
            HStack(spacing: 8) {
                ProgressView(value: p).frame(width: 90)
                VStack(alignment: .leading, spacing: 0) {
                    Text(step).font(.system(size: 11, weight: .semibold)).lineLimit(1)
                    Text("\(TimeEstimator.format(rem)) left").font(.system(size: 10)).foregroundStyle(theme.textDim)
                }.frame(width: 200, alignment: .leading)
            }
        case .checkRun(let p, let step):
            HStack(spacing: 8) { ProgressView(value: p).frame(width: 90); Text(step).font(.system(size: 11)).lineLimit(1).frame(width: 200, alignment: .leading) }
        case .countdown(let n):
            Text("Starting in \(n)…  leave the room").font(.system(size: 13, weight: .bold)).foregroundStyle(theme.warn)
        default: EmptyView()
        }
    }
}

struct BannerView: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.theme) var theme
    var banner: Banner
    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: icon).foregroundStyle(color)
            VStack(alignment: .leading, spacing: 1) {
                Text(banner.title).font(.system(size: 13, weight: .semibold))
                if !banner.message.isEmpty { Text(banner.message).font(.system(size: 12)).foregroundStyle(theme.textDim).lineLimit(2) }
            }
            Spacer()
            Text(banner.time.formatted(date: .omitted, time: .shortened)).font(.system(size: 10)).foregroundStyle(theme.textFaint)
            Button { model.dismissBanner(banner) } label: { Image(systemName: "xmark").font(.system(size: 10, weight: .bold)) }
                .buttonStyle(.plain).foregroundStyle(theme.textDim)
        }
        .padding(.horizontal, 20).padding(.vertical, 8)
        .background(color.opacity(0.12))
        .overlay(alignment: .leading) { Rectangle().fill(color).frame(width: 3) }
    }
    var color: Color {
        switch banner.kind { case .info: return theme.accent; case .success: return theme.good; case .warning: return theme.warn; case .alert: return theme.bad }
    }
    var icon: String {
        switch banner.kind { case .info: return "info.circle.fill"; case .success: return "checkmark.circle.fill"; case .warning: return "exclamationmark.triangle.fill"; case .alert: return "bell.badge.fill" }
    }
}

/// Warning and recommendation screen shown before the SPL walk and any loud sweeps. Wording is his.
struct SafetyWarningSheet: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.theme) var theme
    @State private var dontShowAgain = false
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 12) {
                Image(systemName: "ear.trianglebadge.exclamationmark").font(.system(size: 34)).foregroundStyle(theme.warn)
                Text("Before the loud part").font(.system(size: 22, weight: .bold))
            }
            VStack(alignment: .leading, spacing: 10) {
                Text("Airpods may not help too much with noise canceling during these tests.")
                Text("Recommended you wear ear protection because this will be a lot of unfavorable but important sonic information.")
                Text("Loops are my recommendation.")
            }
            .font(.system(size: 15))
            .fixedSize(horizontal: false, vertical: true)
            Text("The app still keeps its own output ceiling and never goes above 85 dB SPL on its own.")
                .font(.system(size: 12)).foregroundStyle(theme.textDim)
            Divider()
            Text("Can damage hearing and equipment if you do not follow the SPL walk.")
                .font(.system(size: 12, weight: .semibold)).foregroundStyle(theme.bad)
            HStack {
                Toggle("Don't display again", isOn: $dontShowAgain).toggleStyle(.checkbox)
                Text("(turn it back on in Settings)").font(.system(size: 11)).foregroundStyle(theme.textDim)
                Spacer()
                Button("Cancel") { model.safetyWarningPending = nil }.buttonStyle(SubtleButtonStyle())
                Button("I understand, continue") {
                    if dontShowAgain { model.showSafetyWarning = false }
                    let go = model.safetyWarningPending
                    model.safetyWarningPending = nil
                    model.addLog(.info, "Safety warning acknowledged")
                    go?()
                }
                .buttonStyle(AccentButtonStyle(large: true))
                .fixedSize()
            }
        }
        .padding(28)
        .frame(width: 640)
        .background(theme.panel)
    }
}

extension AppModel {
    /// Runs `action` after the warning screen (if it is switched on).
    func withSafetyWarning(_ action: @escaping () -> Void) {
        // Nothing loud plays in the demo room, so the warning is only shown for real measurements.
        if showSafetyWarning && !demoMode { safetyWarningPending = action } else { action() }
    }
}

struct RecoverySheet: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.theme) var theme
    var body: some View {
        let st = model.interruptedRun?.state
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                Image(systemName: "bolt.horizontal.circle").font(.system(size: 30)).foregroundStyle(theme.warn)
                Text("A run was interrupted").font(.system(size: 20, weight: .bold))
            }
            Text("The app or the Mac stopped in the middle of a run (a crash or sleep). Nothing resumes on its own. Pick what to do.")
                .font(.system(size: 13)).foregroundStyle(theme.textDim)
            if let st {
                KeyValueGrid(rows: [
                    ("Run", st.kind),
                    ("Started", st.startedAt.formatted(date: .abbreviated, time: .shortened)),
                    ("Last activity", st.lastHeartbeat.formatted(date: .omitted, time: .standard)),
                    ("Finished steps", "\(st.completedSteps.count) of \(st.plannedSteps.count)"),
                ])
                .panel(padding: 12)
                ScrollView {
                    VStack(alignment: .leading, spacing: 2) {
                        ForEach(st.plannedSteps, id: \.self) { s in
                            HStack {
                                Image(systemName: st.completedSteps.contains(s) ? "checkmark.circle.fill" : "circle").foregroundStyle(st.completedSteps.contains(s) ? theme.good : theme.textFaint)
                                Text(s).font(.system(size: 11, design: .monospaced))
                            }
                        }
                    }
                }.frame(height: 140)
            }
            HStack {
                Button("Discard") { model.discardInterrupted() }.buttonStyle(SubtleButtonStyle())
                Spacer()
                Button("Restart the run") { model.restartInterrupted() }.buttonStyle(SubtleButtonStyle())
                Button("Resume from the log") { model.resumeInterrupted() }.buttonStyle(AccentButtonStyle(large: true))
            }
        }
        .padding(26).frame(width: 560).background(theme.panel)
    }
}
