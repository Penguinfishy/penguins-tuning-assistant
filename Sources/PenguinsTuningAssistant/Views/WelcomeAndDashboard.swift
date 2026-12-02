import SwiftUI
import TuningCore

/// First run: a welcome screen saying what you need, plus a checklist that ticks as gear is detected
/// (with manual check-off when detection fails). After that, the app opens on the dashboard.
struct WelcomeWizard: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.theme) var theme
    @State private var manual: Set<String> = []

    struct Item: Identifiable { var id: String; var title: String; var detail: String; var detected: Bool }

    var items: [Item] {
        let iface = model.devices.first { $0.inputChannels > 0 && $0.outputChannels > 0 && !$0.name.lowercased().contains("macbook") }
        return [
            Item(id: "iface", title: "An audio interface", detail: iface.map { "Found: \($0.name) (\($0.inputChannels) in / \($0.outputChannels) out)" } ?? "Any interface works. Plug it in and it shows up here.", detected: iface != nil),
            Item(id: "mic", title: "A measurement mic (absolutely preferred)", detail: "Like a Behringer ECM8000. If you don't have one, use an SM58 and the app adds a corrective curve (results are approximate).", detected: model.micPermission == true && (model.inputDevice?.inputChannels ?? 0) > 0),
            Item(id: "spl", title: "A sound level meter app on your phone (minimum)", detail: "Needed to set safe levels and the mic preamps. A real SPL meter is better. Phone mics are weak in the bass.", detected: false),
            Item(id: "speakers", title: "Your speakers and amps, switched on", detail: "Stereo, 2.1 or a full Atmos layout. Start with volume low.", detected: false),
            Item(id: "ears", title: "Ear protection", detail: "Loops are the recommendation. Sweeps are loud and unpleasant.", detected: false),
            Item(id: "folder", title: "A folder for your results", detail: model.saveFolder?.path ?? "Every result is saved as files you can keep.", detected: model.saveFolder != nil),
        ]
    }

    var body: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 22) {
                AppIconView(size: 120)
                Text("Welcome to\nPenguins Tuning Assistant").font(.system(size: 34, weight: .bold)).lineSpacing(2)
                Text("It measures your speakers from the listening seat, then sets level, timing, crossover and EQ so everything sounds flat and works together. Settings are only ever sent to your gear after you say yes.")
                    .font(.system(size: 15)).foregroundStyle(theme.textDim).frame(maxWidth: 420, alignment: .leading)
                Spacer()
                HStack(spacing: 10) {
                    Button("Try the demo room first") {
                        model.demoMode = true
                        model.hasCompletedWizard = true
                    }
                    .buttonStyle(SubtleButtonStyle())
                    Text("No gear needed. Simulated measurements, clearly labeled.").font(.system(size: 11)).foregroundStyle(theme.textDim)
                }
            }
            .padding(48)
            .frame(width: 520, alignment: .leading)
            .frame(maxHeight: .infinity)
            .background(LinearGradient(colors: [theme.panel, theme.background], startPoint: .top, endPoint: .bottom))

            VStack(alignment: .leading, spacing: 18) {
                Text("What you need").font(.system(size: 20, weight: .bold))
                VStack(spacing: 10) {
                    ForEach(items) { item in
                        let ok = item.detected || manual.contains(item.id)
                        HStack(alignment: .top, spacing: 14) {
                            Image(systemName: ok ? "checkmark.circle.fill" : "circle")
                                .font(.system(size: 20)).foregroundStyle(ok ? theme.good : theme.textFaint)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(item.title).font(.system(size: 14, weight: .semibold))
                                Text(item.detail).font(.system(size: 12)).foregroundStyle(theme.textDim).fixedSize(horizontal: false, vertical: true)
                            }
                            Spacer()
                            if item.id == "folder" {
                                Button("Choose…") { model.chooseSaveFolder() }.buttonStyle(SubtleButtonStyle())
                            } else if !item.detected {
                                Button(manual.contains(item.id) ? "Undo" : "I have it") {
                                    if manual.contains(item.id) { manual.remove(item.id) } else { manual.insert(item.id) }
                                }.buttonStyle(SubtleButtonStyle())
                            } else {
                                Pill(text: "Detected", color: theme.good)
                            }
                        }
                        .padding(14)
                        .background(RoundedRectangle(cornerRadius: 10).fill(theme.panel))
                    }
                }
                HStack {
                    Toggle("Use technical terms", isOn: $model.technicalTerms).toggleStyle(.switch)
                    Spacer()
                    Button("Rescan gear") { model.refreshDevices() }.buttonStyle(SubtleButtonStyle())
                    Button("Let's set up") {
                        model.hasCompletedWizard = true
                        model.page = .devices
                        model.addLog(.info, "Welcome checklist finished")
                    }
                    .buttonStyle(AccentButtonStyle(large: true))
                }
            }
            .padding(40)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
    }
}

struct DashboardView: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.theme) var theme

    struct Step: Identifiable { var id: Page; var title: String; var detail: String; var done: Bool }

    var steps: [Step] {
        [
            Step(id: .devices, title: "Pick your interface and outputs", detail: "Which output feeds which speaker", done: model.activeSpeakers.allSatisfy { model.rig.speakerOutputs[$0.name] != nil }),
            Step(id: .speakers, title: "Choose your speaker layout", detail: model.rig.layout.label, done: true),
            Step(id: .mics, title: "Assign mics and set their levels", detail: "3 taps, then green meters", done: model.micsLocked),
            Step(id: .spl, title: "SPL walk-through", detail: "Type your meter readings, once", done: model.splWalkDone),
            Step(id: .basis, title: "Basis room test", detail: "The baseline everything builds on", done: model.session.basis != nil),
            Step(id: .run, title: "Check run, then full run", detail: "Leave the room and let it work", done: !model.session.tunings.isEmpty),
            Step(id: .nexia, title: "Get settings into your DSP", detail: "Table, or push after you approve", done: model.session.confirmedTuning != nil),
        ]
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            HStack(alignment: .top) {
                SectionTitle(title: model.session.name, subtitle: "\(model.rig.layout.label) · \(model.rig.mode.rawValue) · \(model.rig.name)")
                Spacer()
                if let t = model.session.bestTuning, let s = t.bestScore {
                    ScoreRing(score: s, size: 84, label: "best")
                }
            }
            HStack(alignment: .top, spacing: 16) {
                VStack(alignment: .leading, spacing: 10) {
                    CardTitle(text: "Your path", icon: "point.topleft.down.to.point.bottomright.curvepath")
                    ForEach(Array(steps.enumerated()), id: \.element.id) { i, s in
                        Button { model.page = s.id } label: {
                            HStack(spacing: 12) {
                                ZStack {
                                    Circle().fill(s.done ? theme.good.opacity(0.2) : theme.panelRaised).frame(width: 28, height: 28)
                                    if s.done { Image(systemName: "checkmark").font(.system(size: 12, weight: .bold)).foregroundStyle(theme.good) }
                                    else { Text("\(i + 1)").font(.system(size: 12, weight: .bold)).foregroundStyle(theme.textDim) }
                                }
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(s.title).font(.system(size: 14, weight: .semibold))
                                    Text(s.detail).font(.system(size: 12)).foregroundStyle(theme.textDim)
                                }
                                Spacer()
                                Image(systemName: "chevron.right").foregroundStyle(theme.textFaint)
                            }
                            .padding(10)
                            .background(RoundedRectangle(cornerRadius: 8).fill(Color.white.opacity(0.02)))
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .frame(maxWidth: .infinity)
                .panel()

                VStack(alignment: .leading, spacing: 14) {
                    CardTitle(text: "Speakers right now", icon: "hifispeaker.2")
                    let curves = model.activeSpeakers.compactMap { sp -> GraphCurve? in
                        guard let r = (model.session.tunings.first { $0.number == (model.selectedTuning ?? model.session.latestTuning?.number) }?.predicted[sp.name]) ?? model.measurements[sp.name]?.response else { return nil }
                        return GraphCurve(id: sp.name, response: r.normalized(from: sp.isSub ? 40 : 300, to: sp.isSub ? 80 : 3000), color: theme.color(forSpeaker: sp.name), width: 1.6, label: sp.name)
                    }
                    if curves.isEmpty {
                        EmptyStateCard(icon: "waveform", title: "No measurements yet", message: "Run the basis room test or turn on the demo room to see curves here.",
                                       actionTitle: "Go to Basis Room Test") { model.page = .basis }
                    } else {
                        FRGraph(curves: curves, dBRange: -24...12).frame(height: 300)
                    }
                    if !model.pending.isEmpty {
                        Divider().overlay(theme.stroke)
                        CardTitle(text: "Waiting for you", icon: "tray.full")
                        ForEach(model.pending) { p in
                            HStack {
                                VStack(alignment: .leading) { Text(p.title).font(.system(size: 13, weight: .semibold)); Text(p.detail).font(.system(size: 12)).foregroundStyle(theme.textDim) }
                                Spacer()
                                Button("Review") { model.page = .results }.buttonStyle(SubtleButtonStyle())
                            }
                        }
                    }
                }
                .frame(maxWidth: .infinity)
                .panel()
            }
            HStack(spacing: 16) {
                StatTile(title: "Sample rate", value: model.measurementRateText, icon: "waveform")
                StatTile(title: "Full run", value: TimeEstimator.format(model.fullRunEstimateSeconds), icon: "clock")
                StatTile(title: "Tunings saved", value: "\(model.session.tunings.count)", icon: "square.stack")
                StatTile(title: "Mic calibration", value: model.micCalibration.points.isEmpty ? "None" : (model.micCalibration.isApproximate ? "Approx." : "Loaded"), icon: "mic")
            }
        }
    }
}

struct StatTile: View {
    @Environment(\.theme) var theme
    var title: String
    var value: String
    var icon: String
    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: icon).font(.system(size: 18)).foregroundStyle(theme.accent).frame(width: 34, height: 34)
                .background(RoundedRectangle(cornerRadius: 8).fill(theme.accent.opacity(0.12)))
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 11)).foregroundStyle(theme.textDim)
                Text(value).font(.system(size: 16, weight: .semibold))
            }
            Spacer()
        }
        .frame(maxWidth: .infinity)
        .panel(padding: 14)
    }
}
