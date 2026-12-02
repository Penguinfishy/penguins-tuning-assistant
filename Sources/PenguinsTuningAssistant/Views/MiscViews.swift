import SwiftUI
import AVKit
import UniformTypeIdentifiers
import TuningCore
import AudioIO

/// Play any test audio/video from your own files through the virtual DSPs, with a processed vs unprocessed switch.
struct MediaView: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.theme) var theme
    @State private var url: URL?
    @State private var loaded: MediaLoader.Loaded?
    @State private var channelMap: [Int: String] = [:]
    @State private var processed = true
    @State private var playing = false
    @State private var player: AVPlayer?
    @State private var status = ""
    @State private var role = "Stereo test (Sunflower)"

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(alignment: .top) {
                SectionTitle(title: "Test Media", subtitle: "Play your own songs and clips through the app's virtual DSP. Flip between processed and unprocessed to hear the difference. You supply the files.")
                Spacer()
                Button("Open file…") { open() }.buttonStyle(AccentButtonStyle())
            }
            HStack(spacing: 10) {
                ForEach(["Stereo test (Sunflower)", "Movement test (Atmos Sunflower)", "Atmos test (conductor clip)"], id: \.self) { r in
                    Button(r) { role = r }.buttonStyle(SubtleButtonStyle()).overlay(RoundedRectangle(cornerRadius: 7).stroke(role == r ? theme.accent : .clear))
                }
            }
            if let l = loaded, let u = url {
                HStack(alignment: .top, spacing: 16) {
                    VStack(alignment: .leading, spacing: 12) {
                        Text(u.lastPathComponent).font(.system(size: 15, weight: .semibold))
                        Text(String(format: "%d channels · %.0f s · resampled to %.0f Hz", l.channelCount, l.durationSeconds, l.sampleRate)).font(.system(size: 12)).foregroundStyle(theme.textDim)
                        if let p = player { VideoPlayer(player: p).frame(height: 280).clipShape(RoundedRectangle(cornerRadius: 8)) }
                        HStack(spacing: 14) {
                            Button(playing ? "Stop" : "Play") { playing ? stop() : play() }.buttonStyle(AccentButtonStyle(large: true))
                            Toggle(isOn: Binding(get: { processed }, set: { processed = $0; if playing { model.audio.replaceMedia(render()) } })) {
                                Text(processed ? "Processed (virtual DSP on)" : "Unprocessed (bypass)").font(.system(size: 13, weight: .semibold))
                            }.toggleStyle(.switch)
                        }
                        Text(status).font(.system(size: 11)).foregroundStyle(theme.textDim)
                    }
                    .frame(maxWidth: .infinity).panel()
                    VStack(alignment: .leading, spacing: 6) {
                        CardTitle(text: "File channel → speaker", icon: "arrow.triangle.branch")
                        ForEach(0..<l.channelCount, id: \.self) { ch in
                            HStack {
                                Text("Ch \(ch + 1)").font(.system(size: 12, design: .monospaced)).frame(width: 46, alignment: .leading)
                                Picker("", selection: Binding(get: { channelMap[ch] ?? "" }, set: { channelMap[ch] = $0.isEmpty ? nil : $0 })) {
                                    Text("Not used").tag("")
                                    ForEach(model.rig.layout.speakers, id: \.name) { Text($0.name).tag($0.name) }
                                }.labelsHidden()
                            }
                        }
                        Text("Defaults follow the usual WAV/SMPTE order for the channel count. Change any.").font(.system(size: 10)).foregroundStyle(theme.textFaint)
                    }
                    .frame(width: 280).panel()
                }
            } else {
                EmptyStateCard(icon: "film", title: "Open a test file", message: "WAV, AIFF, MP4, MOV, M4A and multichannel PCM play directly. MKV can't be opened by macOS itself; if ffmpeg is installed the app can convert it for you.")
            }
            UnverifiedTag(note: "whether macOS can decode Atmos objects (E-AC-3 JOC / TrueHD) for the virtual DSP. Multichannel PCM is the supported path.")
        }
        .onDisappear { stop() }
    }

    func open() {
        guard let u = model.openFile(types: [.audio, .movie, .audiovisualContent, UTType(filenameExtension: "mkv") ?? .data], message: "Pick a test song or clip.") else { return }
        var src = u
        if u.pathExtension.lowercased() == "mkv" {
            guard let converted = convertMKV(u) else { return }
            src = converted
        }
        do {
            let rate = model.demoMode || model.sampleRate == 0 ? 48_000 : model.sampleRate
            let l = try MediaLoader.load(url: src, targetRate: rate)
            loaded = l
            url = u
            channelMap = defaultMap(l.channelCount)
            let isVideo = UTType(filenameExtension: u.pathExtension)?.conforms(to: .movie) ?? false
            if isVideo || u.pathExtension.lowercased() == "mkv" {
                let p = AVPlayer(url: src); p.isMuted = true; player = p
            } else { player = nil }
            model.addLog(.info, "Test media loaded (\(role)): \(u.lastPathComponent), \(l.channelCount) ch")
        } catch {
            model.banner(.alert, "Could not open that file", error.localizedDescription)
        }
    }

    /// MKV is not supported by AVFoundation. If ffmpeg is installed, convert to multichannel WAV (+ keep video) with the user's click.
    func convertMKV(_ u: URL) -> URL? {
        let candidates = ["/opt/homebrew/bin/ffmpeg", "/usr/local/bin/ffmpeg"]
        guard let ff = candidates.first(where: { FileManager.default.isExecutableFile(atPath: $0) }) else {
            model.banner(.warning, "MKV needs converting", "macOS can't open MKV directly. Install ffmpeg (brew install ffmpeg) and open it again, or remux it to MP4/MOV.")
            return nil
        }
        let out = FileManager.default.temporaryDirectory.appendingPathComponent(u.deletingPathExtension().lastPathComponent + "-pta.mov")
        let p = Process()
        p.executableURL = URL(fileURLWithPath: ff)
        p.arguments = ["-y", "-i", u.path, "-map", "0:v:0?", "-map", "0:a:0", "-c:v", "copy", "-c:a", "pcm_s24le", out.path]
        do { try p.run(); p.waitUntilExit() } catch { model.banner(.alert, "ffmpeg failed", error.localizedDescription); return nil }
        guard p.terminationStatus == 0 else { model.banner(.alert, "ffmpeg could not convert that file", "Exit code \(p.terminationStatus). Atmos (TrueHD/E-AC-3 JOC) may not decode."); return nil }
        model.addLog(.info, "Converted MKV with ffmpeg: \(out.lastPathComponent)")
        return out
    }

    func defaultMap(_ n: Int) -> [Int: String] {
        let orders: [Int: [String]] = [
            1: ["C"], 2: ["L", "R"], 3: ["L", "R", "LFE"], 6: ["L", "R", "C", "LFE", "Ls", "Rs"],
            8: ["L", "R", "C", "LFE", "Lrs", "Rrs", "Ls", "Rs"],
            10: ["L", "R", "C", "LFE", "Lrs", "Rrs", "Ls", "Rs", "Ltm", "Rtm"],
            12: ["L", "R", "C", "LFE", "Lrs", "Rrs", "Ls", "Rs", "Ltf", "Rtf", "Ltr", "Rtr"],
        ]
        var m: [Int: String] = [:]
        for (i, s) in (orders[n] ?? []).enumerated() where model.rig.layout.speakers.contains(where: { $0.name == s }) { m[i] = s }
        if n == 2, model.rig.layout.speakers.contains(where: { $0.name == "LFE" }) == false { return m }
        return m
    }

    /// Builds one buffer per device output, each file channel through its speaker's virtual DSP (or bypassed).
    func render() -> [[Float]] {
        guard let l = loaded else { return [] }
        let nOut = max(model.outputDevice?.outputChannels ?? 2, (model.rig.speakerOutputs.values.max() ?? 1) + 1)
        let frames = l.channels.first?.count ?? 0
        var out = [[Float]](repeating: [Float](repeating: 0, count: frames), count: nOut)
        let settings = model.currentSettings
        for (ch, sp) in channelMap {
            guard ch < l.channels.count, let o = model.rig.speakerOutputs[sp], o < nOut else { continue }
            if processed, let s = settings[sp] {
                var proc = SpeakerProcessor(settings: s, sampleRate: l.sampleRate)
                let src = l.channels[ch]
                for i in 0..<frames { out[o][i] += Float(proc.process(Double(src[i]))) }
            } else {
                for i in 0..<frames { out[o][i] += l.channels[ch][i] }
            }
        }
        // Headroom: EQ boosts could clip; scale everything to stay under the ceiling.
        let peak = out.map { $0.map(abs).max() ?? 0 }.max() ?? 0
        let ceiling = Float(model.outputCeilingDBFS.dBToLinear)
        if peak > ceiling { let k = ceiling / peak; out = out.map { $0.map { $0 * k } } }
        return out
    }

    func play() {
        guard !model.demoMode else { model.banner(.info, "Demo room", "Playback needs a real interface."); return }
        status = "Rendering through the virtual DSP…"
        model.audio.playMedia(render(), loop: true)
        player?.seek(to: .zero); player?.play()
        playing = true
        status = processed ? "Playing processed" : "Playing unprocessed"
    }

    func stop() {
        model.audio.setProgram(.silence)
        player?.pause()
        playing = false
    }
}

struct SessionsView: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.theme) var theme
    @State private var newName = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(alignment: .top) {
                SectionTitle(title: "Sessions & History", subtitle: "Every tuning is saved with its score and never overwritten, so you can always go back.")
                Spacer()
                TextField("New session name", text: $newName).textFieldStyle(.roundedBorder).frame(width: 200)
                Button("New session") { model.newSession(name: newName.isEmpty ? "Session" : newName); newName = "" }.buttonStyle(SubtleButtonStyle())
                Button("Open session folder") { if let f = model.ensureStore()?.folder { NSWorkspace.shared.activateFileViewerSelecting([f]) } }.buttonStyle(SubtleButtonStyle())
                Button("Export everything") { model.exportAllToSessionFolder() }.buttonStyle(AccentButtonStyle())
            }
            if model.session.tunings.count >= 2 {
                VStack(alignment: .leading, spacing: 8) {
                    CardTitle(text: "Score over time", icon: "chart.line.uptrend.xyaxis")
                    ScoreHistory(tunings: model.session.tunings.sorted { $0.number < $1.number }).frame(height: 150)
                }.panel()
            }
            VStack(alignment: .leading, spacing: 6) {
                CardTitle(text: "Tunings", icon: "square.stack")
                if model.session.tunings.isEmpty { Text("None yet.").foregroundStyle(theme.textFaint) }
                ForEach(model.session.tunings.sorted { $0.number > $1.number }) { t in
                    HStack(spacing: 12) {
                        Text("#\(t.number)").font(.system(size: 14, weight: .bold, design: .monospaced)).frame(width: 44, alignment: .leading)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(t.label).font(.system(size: 13, weight: .semibold))
                            Text(t.createdAt.formatted(date: .abbreviated, time: .shortened) + (t.basedOn.map { " · built on #\($0)" } ?? "")).font(.system(size: 11)).foregroundStyle(theme.textDim)
                        }
                        Spacer()
                        if let s = t.score { Text(String(format: "predicted %.0f", s.overall)).font(.system(size: 12)).foregroundStyle(theme.textDim) }
                        if let s = t.measuredScore { Text(String(format: "measured %.0f", s.overall)).font(.system(size: 12, weight: .semibold)) }
                        if t.number == model.session.recommendedTuning { Pill(text: "Recommended", color: theme.accent2) }
                        if t.number == model.session.confirmedTuning { Pill(text: "Confirmed", color: theme.good) }
                        Button(model.selectedTuning == t.number ? "Selected" : "Revert to this") { model.revert(to: t.number) }
                            .buttonStyle(SubtleButtonStyle()).disabled(model.selectedTuning == t.number)
                    }
                    .padding(10)
                    .background(RoundedRectangle(cornerRadius: 8).fill(model.selectedTuning == t.number ? theme.accent.opacity(0.1) : theme.panelRaised.opacity(0.4)))
                }
            }
            .panel()
            if let st = model.store {
                InfoRow(label: "Session folder", value: st.folder.path).panel(padding: 12)
            }
        }
    }
}

struct ScoreHistory: View {
    @Environment(\.theme) var theme
    var tunings: [Tuning]
    var body: some View {
        Canvas { ctx, size in
            let vals = tunings.map { $0.bestScore ?? 0 }
            guard vals.count > 1 else { return }
            let lo = max(0, (vals.min() ?? 0) - 5), hi = min(100, (vals.max() ?? 100) + 5)
            func pt(_ i: Int, _ v: Double) -> CGPoint {
                CGPoint(x: 20 + CGFloat(i) / CGFloat(vals.count - 1) * (size.width - 40), y: size.height - 16 - CGFloat((v - lo) / max(hi - lo, 1)) * (size.height - 30))
            }
            var p = Path()
            for (i, v) in vals.enumerated() { if i == 0 { p.move(to: pt(i, v)) } else { p.addLine(to: pt(i, v)) } }
            ctx.stroke(p, with: .color(theme.accent), lineWidth: 2)
            for (i, v) in vals.enumerated() {
                let c = pt(i, v)
                ctx.fill(Path(ellipseIn: CGRect(x: c.x - 4, y: c.y - 4, width: 8, height: 8)), with: .color(theme.accent))
                ctx.draw(Text(String(format: "%.0f", v)).font(.system(size: 10)).foregroundColor(theme.textDim), at: CGPoint(x: c.x, y: c.y - 12))
                ctx.draw(Text("#\(tunings[i].number)").font(.system(size: 9)).foregroundColor(theme.textFaint), at: CGPoint(x: c.x, y: size.height - 4))
            }
        }
    }
}

struct LogView: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.theme) var theme
    @State private var filter = ""
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                SectionTitle(title: "Log", subtitle: "Every change as it happens. Also written to logs/run-log.jsonl in the session folder, so a crashed run can be recovered.")
                Spacer()
                TextField("Filter", text: $filter).textFieldStyle(.roundedBorder).frame(width: 200)
            }
            VStack(alignment: .leading, spacing: 3) {
                ForEach(model.log.reversed().filter { filter.isEmpty || $0.message.localizedCaseInsensitiveContains(filter) }.prefix(600)) { e in
                    HStack(alignment: .top, spacing: 10) {
                        Text(e.time.formatted(date: .omitted, time: .standard)).font(.system(size: 11, design: .monospaced)).foregroundStyle(theme.textFaint).frame(width: 80, alignment: .leading)
                        Text(e.kind.rawValue).font(.system(size: 10, weight: .bold)).foregroundStyle(color(e.kind)).frame(width: 64, alignment: .leading)
                        Text(e.message).font(.system(size: 12)).textSelection(.enabled)
                        Spacer()
                    }
                }
                if model.log.isEmpty { Text("Nothing yet.").foregroundStyle(theme.textFaint) }
            }
            .panel()
        }
    }
    func color(_ k: LogEntry.Kind) -> Color {
        switch k {
        case .alert, .safety, .error: return theme.bad
        case .rerun, .flag: return theme.warn
        case .change: return theme.accent2
        case .runStart, .runEnd: return theme.good
        default: return theme.textDim
        }
    }
}

struct SettingsView: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.theme) var theme
    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            SectionTitle(title: "Settings")
            HStack(alignment: .top, spacing: 16) {
                VStack(alignment: .leading, spacing: 12) {
                    CardTitle(text: "General", icon: "gearshape")
                    HStack {
                        Text("Save folder")
                        Spacer()
                        Text(model.saveFolder?.path ?? "Not set").font(.system(size: 12)).foregroundStyle(theme.textDim).lineLimit(1).truncationMode(.middle)
                        Button("Choose…") { model.chooseSaveFolder() }.buttonStyle(SubtleButtonStyle())
                    }
                    Toggle("Technical terms instead of plain words", isOn: $model.technicalTerms)
                    Toggle("Show the ear-protection warning before loud tests", isOn: $model.showSafetyWarning)
                    Toggle("Demo room (simulated measurements, no gear)", isOn: $model.demoMode)
                    Toggle("Test bench: double-click a blocked button to override it", isOn: $model.testBench)
                    Text("Skips setup steps only (logged). Safety limits (80 dB, the output limiter) can't be overridden.")
                        .font(.system(size: 11)).foregroundStyle(theme.textFaint)
                    Button("Show the welcome checklist again") { model.hasCompletedWizard = false }.buttonStyle(SubtleButtonStyle())
                }
                .frame(maxWidth: .infinity).panel()
                VStack(alignment: .leading, spacing: 12) {
                    CardTitle(text: "Thresholds (adjustable starting proposals)", icon: "slider.horizontal.below.rectangle")
                    Stepper(String(format: "Tap-to-assign margin: %.0f dB", model.tapMarginDB), value: $model.tapMarginDB, in: 3...30)
                    Stepper(String(format: "Green zone: %.0f to %.0f dBFS RMS", model.meterZones.greenLowRMS, model.meterZones.greenHighRMS), value: $model.meterZones.greenLowRMS, in: -40...(-10))
                    Stepper(String(format: "Green hold: %.0f s", model.meterZones.holdSeconds), value: $model.meterZones.holdSeconds, in: 1...10)
                    Stepper(String(format: "Mic vs meter warning: %.1f dB", model.splMismatchThresholdDB), value: $model.splMismatchThresholdDB, in: 0.5...6, step: 0.5)
                    Stepper(String(format: "Noise sentinel: %.0f dB above quiet", model.noiseSentinel.thresholdAboveBaselineDB), value: $model.noiseSentinel.thresholdAboveBaselineDB, in: 3...30)
                    Stepper("Max re-runs per noisy sweep: \(model.noiseSentinel.maxRerunsPerSweep)", value: $model.noiseSentinel.maxRerunsPerSweep, in: 1...10)
                }
                .frame(maxWidth: .infinity).panel()
            }
            VStack(alignment: .leading, spacing: 8) {
                CardTitle(text: "About", icon: "info.circle")
                HStack(spacing: 16) {
                    AppIconView(size: 64)
                    VStack(alignment: .leading, spacing: 3) {
                        Text("\(AppInfo.name) \(AppInfo.version)").font(.system(size: 15, weight: .semibold))
                        Text("Open source under the \(AppInfo.license). Source: github.com/Penguinfishy/\(AppInfo.repo)").font(.system(size: 12)).foregroundStyle(theme.textDim)
                        Text("Nothing is loaded onto or changed on your gear without your approval each time. 70 dB C-slow is the start level; 85 dB is the hard ceiling.")
                            .font(.system(size: 12)).foregroundStyle(theme.textDim)
                    }
                }
            }
            .panel()
        }
    }
}
