import SwiftUI
import TuningCore

/// Renders report pages (SwiftUI views) into a multi-page PDF. Light theme for print.
@MainActor
enum ReportBuilder {
    static let pageSize = CGSize(width: 612, height: 792) // US Letter

    static func pdf(pages: [AnyView]) -> Data {
        let data = NSMutableData()
        var box = CGRect(origin: .zero, size: pageSize)
        guard let consumer = CGDataConsumer(data: data as CFMutableData),
              let ctx = CGContext(consumer: consumer, mediaBox: &box, nil) else { return Data() }
        for page in pages {
            let r = ImageRenderer(content: page.frame(width: pageSize.width, height: pageSize.height, alignment: .top).clipped().environment(\.colorScheme, .light))
            r.proposedSize = ProposedViewSize(pageSize)
            ctx.beginPDFPage(nil)
            r.render { _, render in render(ctx) }
            ctx.endPDFPage()
        }
        ctx.closePDF()
        return data as Data
    }

    // MARK: Tuning report (graphs and score)

    static func tuningReport(model m: AppModel) -> Data {
        let tuning = m.session.tunings.first { $0.number == (m.selectedTuning ?? m.session.latestTuning?.number) }
        let speakers = m.activeSpeakers
        var pages: [AnyView] = [AnyView(ReportCover(model: m, tuning: tuning))]
        let withGraphs = speakers.filter { m.rawMeasurements[$0.name] != nil || m.session.basis?.measurements[$0.name] != nil }
        for chunk in stride(from: 0, to: withGraphs.count, by: 3) {
            pages.append(AnyView(ReportGraphsPage(model: m, tuning: tuning, speakers: Array(withGraphs[chunk..<min(chunk + 3, withGraphs.count)]))))
        }
        let rows = m.settingsTableRows
        for chunk in stride(from: 0, to: rows.count, by: 44) {
            pages.append(AnyView(ReportTablePage(title: "Settings table", subtitle: "Type these into the DSP, or push them after you approve.",
                                                 rows: Array(rows[chunk..<min(chunk + 44, rows.count)]))))
        }
        return pdf(pages: pages)
    }

    // MARK: Plain-words "what goes where"

    static func wiringReport(model m: AppModel) -> Data {
        pdf(pages: [AnyView(WiringPage(model: m))])
    }
}

private struct PrintHeader: View {
    var title: String
    var subtitle: String
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(AppInfo.name).font(.system(size: 10, weight: .semibold)).foregroundStyle(.secondary)
                Spacer()
                Text(Date.now.formatted(date: .abbreviated, time: .shortened)).font(.system(size: 10)).foregroundStyle(.secondary)
            }
            Text(title).font(.system(size: 22, weight: .bold))
            Text(subtitle).font(.system(size: 11)).foregroundStyle(.secondary)
            Divider().padding(.top, 4)
        }
    }
}

private struct ReportCover: View {
    @ObservedObject var model: AppModel
    var tuning: Tuning?
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            PrintHeader(title: "Tuning report", subtitle: "\(model.session.name) · \(model.rig.layout.label) · \(model.rig.mode.rawValue)" + (model.demoMode ? " · SIMULATED DEMO DATA" : ""))
            HStack(alignment: .top, spacing: 24) {
                if let s = tuning?.measuredScore ?? tuning?.score {
                    VStack(spacing: 6) {
                        Text(String(format: "%.0f", s.overall)).font(.system(size: 44, weight: .bold, design: .rounded))
                        Text(tuning?.measuredScore != nil ? "measured score" : "predicted score").font(.system(size: 10)).foregroundStyle(.secondary)
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        Text(String(format: "Flatness at the seat  %.0f", s.flatness))
                        Text(String(format: "L / R / sub match  %.0f", s.matching))
                        Text(String(format: "Consistency in the bubble  %.0f", s.consistency))
                        Text(String(format: "Weights (set by the app): flatness %.0f%%, match %.0f%%, consistency %.0f%%; mains ×%.0f",
                                    s.weights.flatness * 100, s.weights.matching * 100, s.weights.consistency * 100, s.weights.primarySpeakerWeight))
                            .font(.system(size: 9)).foregroundStyle(.secondary)
                    }.font(.system(size: 12))
                }
                Spacer()
            }
            Group {
                Text("Measurement").font(.system(size: 13, weight: .semibold))
                Text(String(format: "Sample rate %@ · Level %.0f dB C-weighted slow · Mic calibration: %@ · SPL meter: %@",
                            model.measurementRateText, SafetyLimits.baseSPL, model.micCalibration.name, model.session.splWalk?.meterDescription ?? "not recorded"))
                    .font(.system(size: 10)).fixedSize(horizontal: false, vertical: true)
            }
            Text("Output assignments").font(.system(size: 13, weight: .semibold))
            LazyVGrid(columns: [GridItem(.flexible(), alignment: .leading), GridItem(.flexible(), alignment: .leading)], alignment: .leading, spacing: 2) {
                ForEach(model.rig.layout.speakers, id: \.name) { sp in
                    HStack { Text("\(sp.displayName) (\(sp.name))").frame(width: 130, alignment: .leading); Text(model.rig.outputLabel(for: sp.name)).lineLimit(1) }
                        .font(.system(size: 9.5))
                }
            }
            if let t = tuning {
                Text("What changed (tuning \(t.number))").font(.system(size: 13, weight: .semibold))
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(Array(t.summary.prefix(14).enumerated()), id: \.offset) { _, line in Text("• " + line).font(.system(size: 10)).lineLimit(1) }
                    if t.summary.count > 14 { Text("… and \(t.summary.count - 14) more in the session log.").font(.system(size: 9)).foregroundStyle(.secondary) }
                }
                if let s = t.measuredScore ?? t.score {
                    Text("Per-speaker scores").font(.system(size: 13, weight: .semibold))
                    Text(s.perSpeaker.map { String(format: "%@ %.0f", $0.speaker, $0.total) }.joined(separator: "   ")).font(.system(size: 10.5))
                }
            }
            Spacer()
            Text("Generated by \(AppInfo.name) \(AppInfo.version) (GPLv3). Settings are applied to real gear only after you approve each push.")
                .font(.system(size: 9)).foregroundStyle(.secondary)
        }
        .padding(40)
        .background(Color.white)
        .foregroundStyle(Color.black)
    }
}

private struct ReportGraphsPage: View {
    @ObservedObject var model: AppModel
    var tuning: Tuning?
    var speakers: [Speaker]
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            PrintHeader(title: "Before and after", subtitle: "Dotted = before, solid = after. 1/12-octave smoothing.")
            ForEach(speakers, id: \.name) { sp in
                VStack(alignment: .leading, spacing: 4) {
                    Text("\(sp.displayName) (\(sp.name))").font(.system(size: 12, weight: .semibold))
                    FRGraph(curves: curves(sp), dBRange: sp.isSub ? -30...10 : -24...9, showLegend: false)
                        .environment(\.theme, printTheme)
                        .frame(height: 175)
                }
            }
            Spacer()
        }
        .padding(40)
        .background(Color.white)
        .foregroundStyle(Color.black)
    }

    var printTheme: Theme {
        var t = Theme.standard
        t.graphGrid = Color.black.opacity(0.08)
        t.graphLabel = Color.black.opacity(0.6)
        t.panelRaised = Color.white
        t.plotBackground = Color.black.opacity(0.035)
        return t
    }

    func curves(_ sp: Speaker) -> [GraphCurve] {
        var c: [GraphCurve] = []
        let before = model.rawMeasurements[sp.name]?.response ?? model.session.basis?.measurements[sp.name]?.response
        let after = tuning?.predicted[sp.name]
        let ref = before?.averageLevel(from: sp.isSub ? 40 : 300, to: sp.isSub ? 80 : 3000) ?? 0
        if let b = before { c.append(GraphCurve(id: "b", response: b.offset(by: -ref), color: .gray, dashed: true, width: 1.4, label: "Before")) }
        if let a = after { c.append(GraphCurve(id: "a", response: a.offset(by: -ref), color: Theme.standard.color(forSpeaker: sp.name), label: "After")) }
        return c
    }
}

private struct ReportTablePage: View {
    var title: String
    var subtitle: String
    var rows: [SettingsTable.Row]
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            PrintHeader(title: title, subtitle: subtitle)
            ForEach(rows) { r in
                HStack(spacing: 8) {
                    Text(r.speaker).frame(width: 52, alignment: .leading).fontWeight(.semibold)
                    Text(r.output).frame(width: 150, alignment: .leading).foregroundStyle(.secondary)
                    Text(r.item).frame(width: 90, alignment: .leading)
                    Text(r.value)
                }
                .font(.system(size: 9.5, design: .monospaced))
            }
            Spacer()
        }
        .padding(40)
        .background(Color.white)
        .foregroundStyle(Color.black)
    }
}

/// Plain words for normal people: which part goes to what. No audio knowledge needed.
private struct WiringPage: View {
    @ObservedObject var model: AppModel
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            PrintHeader(title: "What plugs into what", subtitle: "A simple map of your speakers, cables and mics.")
            Text("Speakers").font(.system(size: 14, weight: .semibold))
            ForEach(model.rig.layout.speakers, id: \.name) { sp in
                let dsp = model.session.dspAssignments[sp.name].flatMap { id in model.dspLayout.devices.first { $0.id == id } }
                let blocks = model.dspLayout.blocks(for: sp.name).map(\.label)
                HStack(alignment: .top, spacing: 10) {
                    Circle().fill(Theme.standard.color(forSpeaker: sp.name)).frame(width: 10, height: 10).padding(.top, 3)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("The \(sp.displayName.lowercased()) speaker").font(.system(size: 12, weight: .semibold))
                        Text("gets its sound from \(model.rig.outputLabel(for: sp.name))" + (dsp.map { ", through the \($0.vendor) \($0.model) box (\($0.id))" } ?? "") + ".")
                            .font(.system(size: 11))
                        if !blocks.isEmpty { Text("Settings live in: " + blocks.joined(separator: ", ")).font(.system(size: 10)).foregroundStyle(.secondary) }
                        if sp.subPurpose == .rearExtender { Text("This sub only helps the rear speakers (\(sp.supports.joined(separator: ", "))) with their bass.").font(.system(size: 10)) }
                    }
                }
            }
            Text("Microphones").font(.system(size: 14, weight: .semibold)).padding(.top, 6)
            ForEach(model.rig.mics) { mic in
                Text("• \(mic.name) mic plugs into " + (mic.inputChannel.map { "input \($0 + 1) on \(model.rig.inputDeviceName ?? "the interface")" } ?? "nothing yet") + ".")
                    .font(.system(size: 11))
            }
            if let s = model.rig.sentinelInput {
                Text("• The outdoor noise mic's receiver plugs into input \(s + 1).").font(.system(size: 11))
            }
            Spacer()
        }
        .padding(40)
        .background(Color.white)
        .foregroundStyle(Color.black)
    }
}
