import SwiftUI
import TuningCore

/// Generic, vendor-neutral DSP layout page: drag blocks around, link them to speakers, import/export JSON.
struct DSPLayoutView: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.theme) var theme
    @State private var selectedBlock: String?
    @State private var connectFrom: String?
    @State private var dragOffsets: [String: CGSize] = [:]

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(alignment: .top) {
                SectionTitle(title: "DSP Layout", subtitle: "Lay out your DSP units as blocks so the app knows which delays, EQs, crossovers and levels it can set. Works with any DSP; Nexia is the first adapter. The app only offers settings that exist as blocks here.")
                Spacer()
                Button("Import JSON…") { model.importDSPLayout() }.buttonStyle(SubtleButtonStyle())
                Menu("Export") {
                    Button("Layout only…") { model.exportDSPLayout(withSettings: false) }
                    Button("Layout with computed settings…") { model.exportDSPLayout(withSettings: true) }
                    Button("Example file for other tools…") { model.exportExample("layout") }
                    Divider()
                    Button("\"What goes where\" PDF…") { model.exportWiringPDF() }
                }.frame(width: 100)
            }
            HStack(alignment: .top, spacing: 16) {
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        CardTitle(text: "Canvas", icon: "rectangle.connected.to.line.below")
                        Spacer()
                        if let c = connectFrom { Text("Click a block to connect from \(c)…").font(.system(size: 11)).foregroundStyle(theme.warn) }
                        Menu("Add block") {
                            ForEach(DSPBlock.BlockType.allCases, id: \.self) { t in Button(t.label) { addBlock(t) } }
                        }.frame(width: 110)
                    }
                    LayoutCanvas(selected: $selectedBlock, connectFrom: $connectFrom)
                        .frame(height: 520)
                    let problems = model.dspLayout.validate()
                    if !problems.isEmpty { ForEach(problems, id: \.self) { Text("• " + $0).font(.system(size: 11)).foregroundStyle(theme.warn) } }
                }
                .frame(maxWidth: .infinity).panel()

                VStack(alignment: .leading, spacing: 12) {
                    DevicesList()
                    Divider().overlay(theme.stroke)
                    if let id = selectedBlock, let idx = model.dspLayout.blocks.firstIndex(where: { $0.id == id }) {
                        BlockInspector(block: $model.dspLayout.blocks[idx], connectFrom: $connectFrom, onDelete: {
                            model.dspLayout.blocks.remove(at: idx)
                            model.dspLayout.connections.removeAll { $0.from == id || $0.to == id }
                            model.dspLayout.canvas[id] = nil
                            selectedBlock = nil
                        })
                    } else {
                        Text("Select a block to edit it. Drag blocks to arrange them.").font(.system(size: 12)).foregroundStyle(theme.textFaint)
                    }
                }
                .frame(width: 330).panel()
            }
        }
    }

    func addBlock(_ t: DSPBlock.BlockType) {
        var n = 1
        while model.dspLayout.blocks.contains(where: { $0.id == "\(t.rawValue)\(n)" }) { n += 1 }
        let id = "\(t.rawValue)\(n)"
        var b = DSPBlock(id: id, device: model.dspLayout.devices.first?.id ?? "dsp1", type: t, label: "\(t.label) \(n)")
        if t == .peq { b.bands = 10; b.params = ["freq_hz": .init(min: 20, max: 20_000), "gain_db": .init(min: -30, max: 15), "bandwidth_oct": .init(min: 0.01, max: 4)] }
        if t == .delay { b.params = ["delay_ms": .init(min: 0, max: 20)] }
        model.dspLayout.blocks.append(b)
        model.dspLayout.canvas[id] = [60 + Double(n * 20), 60 + Double(model.dspLayout.blocks.count % 8) * 50]
        selectedBlock = id
    }
}

struct LayoutCanvas: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.theme) var theme
    @Binding var selected: String?
    @Binding var connectFrom: String?
    @State private var drag: (id: String, offset: CGSize)?

    func pos(_ id: String) -> CGPoint {
        let p = model.dspLayout.canvas[id] ?? [40, 40]
        var pt = CGPoint(x: p[0], y: p.count > 1 ? p[1] : 40)
        if let d = drag, d.id == id { pt.x += d.offset.width; pt.y += d.offset.height }
        return pt
    }

    var body: some View {
        ZStack(alignment: .topLeading) {
            Canvas { ctx, size in
                var gx: CGFloat = 0
                while gx < size.width { ctx.fill(Path(CGRect(x: gx, y: 0, width: 1, height: size.height)), with: .color(theme.graphGrid)); gx += 20 }
                var gy: CGFloat = 0
                while gy < size.height { ctx.fill(Path(CGRect(x: 0, y: gy, width: size.width, height: 1)), with: .color(theme.graphGrid)); gy += 20 }
                for c in model.dspLayout.connections {
                    let a = pos(c.from), b = pos(c.to)
                    let s = CGPoint(x: a.x + 130, y: a.y + 24), e = CGPoint(x: b.x, y: b.y + 24)
                    var p = Path(); p.move(to: s)
                    p.addCurve(to: e, control1: CGPoint(x: s.x + 50, y: s.y), control2: CGPoint(x: e.x - 50, y: e.y))
                    ctx.stroke(p, with: .color(theme.accent.opacity(0.7)), lineWidth: 2)
                    ctx.fill(Path(ellipseIn: CGRect(x: e.x - 4, y: e.y - 4, width: 8, height: 8)), with: .color(theme.accent))
                }
            }
            ForEach(model.dspLayout.blocks) { b in
                BlockNode(block: b, selected: selected == b.id)
                    .position(x: pos(b.id).x + 65, y: pos(b.id).y + 24)
                    .gesture(DragGesture()
                        .onChanged { v in drag = (b.id, v.translation) }
                        .onEnded { v in
                            let p = model.dspLayout.canvas[b.id] ?? [40, 40]
                            model.dspLayout.canvas[b.id] = [max(0, (p[0] + v.translation.width).rounded()), max(0, ((p.count > 1 ? p[1] : 40) + v.translation.height).rounded())]
                            drag = nil
                        })
                    .onTapGesture {
                        if let from = connectFrom, from != b.id {
                            model.dspLayout.connections.append(DSPConnection(from: from, to: b.id))
                            connectFrom = nil
                        } else { selected = b.id }
                    }
            }
        }
        .frame(width: canvasSize.width, height: canvasSize.height, alignment: .topLeading)
        .background(Color.black.opacity(0.2))
        .wrappedInScroll()
    }

    /// Big enough for every block (plus room to drag), so nothing is cut off.
    var canvasSize: CGSize {
        let xs = model.dspLayout.canvas.values.map { $0.first ?? 0 }
        let ys = model.dspLayout.canvas.values.map { $0.count > 1 ? $0[1] : 0 }
        return CGSize(width: max(900, (xs.max() ?? 0) + 260), height: max(520, (ys.max() ?? 0) + 160))
    }
}

private extension View {
    func wrappedInScroll() -> some View {
        ScrollView([.horizontal, .vertical]) { self }
            .clipShape(RoundedRectangle(cornerRadius: 8))
            .background(RoundedRectangle(cornerRadius: 8).fill(Color.black.opacity(0.1)))
    }
}

struct BlockNode: View {
    @Environment(\.theme) var theme
    var block: DSPBlock
    var selected: Bool
    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 5) {
                Image(systemName: icon).font(.system(size: 10))
                Text(block.type.label.uppercased()).font(.system(size: 9, weight: .bold))
                Spacer()
                Text(block.device).font(.system(size: 9)).foregroundStyle(theme.textDim)
            }.foregroundStyle(color)
            Text(block.label).font(.system(size: 12, weight: .semibold)).lineLimit(1)
            if let s = block.speaker { Text("→ \(s)").font(.system(size: 10)).foregroundStyle(theme.color(forSpeaker: s)) }
        }
        .padding(7)
        .frame(width: 130, height: 48, alignment: .topLeading)
        .background(RoundedRectangle(cornerRadius: 8).fill(theme.panelRaised))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(selected ? theme.accent : color.opacity(0.5), lineWidth: selected ? 2 : 1))
    }
    var color: Color {
        switch block.type {
        case .peq: return theme.accent2
        case .delay: return theme.accent
        case .crossover: return Color(hex: 0xB18CFF)
        case .input, .output: return theme.good
        case .level, .gain: return theme.warn
        default: return theme.textDim
        }
    }
    var icon: String {
        switch block.type {
        case .peq: return "slider.vertical.3"; case .delay: return "timer"; case .crossover: return "arrow.triangle.branch"
        case .input: return "arrow.right.to.line"; case .output: return "arrow.right.circle"; case .level, .gain: return "speaker.wave.2"
        case .polarity: return "arrow.up.arrow.down"; case .allpass, .phase: return "waveform.path"; default: return "square"
        }
    }
}

struct DevicesList: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.theme) var theme
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                CardTitle(text: "DSP units", icon: "cpu")
                Spacer()
                Menu("Add") {
                    Button("Biamp Nexia (text protocol)") { add(vendor: "biamp", model: "Nexia TC", adapter: NexiaTextAdapter.id) }
                    Button("Generic DSP (table only)") { add(vendor: "generic", model: "any DSP", adapter: "none") }
                }.frame(width: 70)
            }
            ForEach($model.dspLayout.devices) { $d in
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text(d.id).font(.system(size: 12, weight: .bold))
                        TextField("Model", text: $d.model).textFieldStyle(.roundedBorder)
                    }
                    HStack {
                        TextField("Role", text: $d.role).textFieldStyle(.roundedBorder)
                        TextField("IP address", text: Binding(get: { d.address ?? "" }, set: { d.address = $0.isEmpty ? nil : $0 })).textFieldStyle(.roundedBorder).frame(width: 120)
                    }
                    Text(d.adapter == NexiaTextAdapter.id ? NexiaTextAdapter.displayName : "No adapter: settings table only").font(.system(size: 10)).foregroundStyle(theme.textDim)
                }
                .padding(8).background(RoundedRectangle(cornerRadius: 7).fill(theme.panelRaised.opacity(0.5)))
            }
            Text("His rig reads as four Nexia TC and one Nexia VC (UNVERIFIED). What each unit does is assigned here, not hardcoded.")
                .font(.system(size: 10)).foregroundStyle(theme.textFaint).fixedSize(horizontal: false, vertical: true)
        }
    }
    func add(vendor: String, model m: String, adapter: String) {
        var n = model.dspLayout.devices.count + 1
        while model.dspLayout.devices.contains(where: { $0.id == "dsp\(n)" }) { n += 1 }
        model.dspLayout.devices.append(DSPDevice(id: "dsp\(n)", vendor: vendor, model: m, role: "", address: nil, adapter: adapter))
    }
}

struct BlockInspector: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.theme) var theme
    @Binding var block: DSPBlock
    @Binding var connectFrom: String?
    var onDelete: () -> Void
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            CardTitle(text: "Block \(block.id)", icon: "square.and.pencil")
            TextField("Label", text: $block.label).textFieldStyle(.roundedBorder)
            Picker("Type", selection: $block.type) { ForEach(DSPBlock.BlockType.allCases, id: \.self) { Text($0.label).tag($0) } }
            Picker("Device", selection: $block.device) { ForEach(model.dspLayout.devices) { Text($0.id).tag($0.id) } }
            Picker("Speaker", selection: Binding(get: { block.speaker ?? "" }, set: { block.speaker = $0.isEmpty ? nil : $0 })) {
                Text("None").tag("")
                ForEach(model.rig.layout.speakers, id: \.name) { Text($0.name).tag($0.name) }
            }
            TextField("Vendor object ID (Composer instance ID)", text: Binding(get: { block.vendorObjectID ?? "" }, set: { block.vendorObjectID = $0.isEmpty ? nil : $0 }))
                .textFieldStyle(.roundedBorder)
            if block.type == .peq {
                Stepper("Bands: \(block.bands ?? 0)", value: Binding(get: { block.bands ?? 10 }, set: { block.bands = $0 }), in: 1...32)
            }
            ForEach(block.params.keys.sorted(), id: \.self) { k in
                HStack {
                    Text(k).font(.system(size: 11, design: .monospaced)).frame(width: 100, alignment: .leading)
                    TextField("min", value: Binding(get: { block.params[k]?.min ?? 0 }, set: { block.params[k]?.min = $0 }), format: .number).textFieldStyle(.roundedBorder)
                    TextField("max", value: Binding(get: { block.params[k]?.max ?? 0 }, set: { block.params[k]?.max = $0 }), format: .number).textFieldStyle(.roundedBorder)
                }
            }
            HStack {
                Button("Connect to…") { connectFrom = block.id }.buttonStyle(SubtleButtonStyle())
                Button("Clear links") { model.dspLayout.connections.removeAll { $0.from == block.id || $0.to == block.id } }.buttonStyle(SubtleButtonStyle())
                Spacer()
                Button(role: .destructive, action: onDelete) { Image(systemName: "trash") }.buttonStyle(SubtleButtonStyle())
            }
            if !block.extras.isEmpty {
                Text("Extra fields kept from import: \(block.extras.keys.sorted().joined(separator: ", "))").font(.system(size: 10)).foregroundStyle(theme.textFaint)
            }
        }
    }
}

/// "Multiple DSPs timing": each DSP's whole-device processing delay is a typed text field (no presets). 20 ms default max.
struct DSPTimingView: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.theme) var theme

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            SectionTitle(title: "Multiple DSPs timing", subtitle: "Every DSP adds its own input-to-output delay, depending on how much it processes. Type each one in; the timing math adds it to every speaker that DSP feeds. 20 ms is the normal maximum; you can allow more.")
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    CardTitle(text: "Processing delay per DSP", icon: "clock.arrow.2.circlepath")
                    Spacer()
                    Button("Add from DSP layout") { syncFromLayout() }.buttonStyle(SubtleButtonStyle())
                    Button("Add DSP") { model.session.dspTimings.append(DSPTiming(id: "dsp\(model.session.dspTimings.count + 1)", name: "DSP \(model.session.dspTimings.count + 1)")) }
                        .buttonStyle(SubtleButtonStyle())
                }
                ForEach($model.session.dspTimings) { $t in
                    HStack(spacing: 12) {
                        TextField("Name", text: $t.name).textFieldStyle(.roundedBorder).frame(width: 200)
                        TextField("ms", value: $t.processingDelayMs, format: .number.precision(.fractionLength(0...3))).textFieldStyle(.roundedBorder).frame(width: 90)
                        Text("ms").foregroundStyle(theme.textDim)
                        Toggle("Allow more than 20 ms", isOn: $t.allowAboveDefaultMax).toggleStyle(.checkbox).font(.system(size: 12))
                        if t.processingDelayMs > DSPTiming.defaultMaxMs && !t.allowAboveDefaultMax {
                            Text("capped at 20 ms").font(.system(size: 11)).foregroundStyle(theme.warn)
                        }
                        Spacer()
                        Button { model.session.dspTimings.removeAll { $0.id == t.id } } label: { Image(systemName: "trash") }.buttonStyle(SubtleButtonStyle())
                    }
                }
                if model.session.dspTimings.isEmpty { Text("No DSPs yet.").foregroundStyle(theme.textFaint) }
            }
            .panel()
            VStack(alignment: .leading, spacing: 8) {
                CardTitle(text: "Which DSP feeds each speaker", icon: "arrow.triangle.branch")
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 260), spacing: 10)], spacing: 8) {
                    ForEach(model.rig.layout.speakers, id: \.name) { sp in
                        HStack {
                            Circle().fill(theme.color(forSpeaker: sp.name)).frame(width: 8, height: 8)
                            Text(sp.name).frame(width: 70, alignment: .leading)
                            Picker("", selection: Binding(get: { model.session.dspAssignments[sp.name] ?? "" }, set: { model.session.dspAssignments[sp.name] = $0.isEmpty ? nil : $0 })) {
                                Text("None").tag("")
                                ForEach(model.session.dspTimings) { Text($0.name).tag($0.id) }
                            }.labelsHidden()
                            if let id = model.session.dspAssignments[sp.name], let t = model.session.dspTimings.first(where: { $0.id == id }) {
                                Text(String(format: "+%.2f ms", t.effectiveDelayMs)).font(.system(size: 11, design: .monospaced)).foregroundStyle(theme.textDim)
                            }
                        }
                        .padding(8).background(RoundedRectangle(cornerRadius: 7).fill(theme.panelRaised.opacity(0.5)))
                    }
                }
            }
            .panel()
        }
    }

    func syncFromLayout() {
        for d in model.dspLayout.devices where !model.session.dspTimings.contains(where: { $0.id == d.id }) {
            model.session.dspTimings.append(DSPTiming(id: d.id, name: "\(d.vendor) \(d.model) (\(d.id))"))
        }
        for b in model.dspLayout.blocks { if let sp = b.speaker, model.session.dspAssignments[sp] == nil { model.session.dspAssignments[sp] = b.device } }
    }
}

/// The full settings table (always available), an optional LAN push that always asks first, and the compare function.
struct NexiaView: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.theme) var theme
    @State private var confirmPush = false
    @State private var pushHost = ""
    @State private var pushResults: [String] = []
    @State private var compareSpeaker = "L"

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(alignment: .top) {
                SectionTitle(title: "Send to DSP", subtitle: "Every setting in one table you can type straight into your DSP. A direct network push is optional, and the app asks you every single time. Nothing is changed on your gear without your yes.")
                Spacer()
                Menu("Export") {
                    Button("Settings table (CSV)…") { model.exportSettingsCSV() }
                    Button("Instructions (text, per speaker)…") { model.exportInstructionText() }
                    Button("Layout with settings (JSON)…") { model.exportDSPLayout(withSettings: true) }
                    Button("Tuning report (PDF)…") { model.exportTuningReport(auto: false) }
                    Button("\"What goes where\" (PDF)…") { model.exportWiringPDF() }
                }.frame(width: 100)
            }
            HStack {
                Text("Tuning:").foregroundStyle(theme.textDim)
                Text(model.selectedTuning.map { "Tuning \($0)" } ?? (model.session.latestTuning.map { "Tuning \($0.number) (latest)" } ?? "none"))
                    .font(.system(size: 13, weight: .semibold))
                if let c = model.session.confirmedTuning { Pill(text: "Tuning \(c) confirmed", color: theme.good) } else { Pill(text: "Not confirmed yet", color: theme.warn) }
            }

            VStack(alignment: .leading, spacing: 6) {
                CardTitle(text: "Settings table", icon: "tablecells")
                let rows = model.settingsTableRows
                if rows.isEmpty { Text("No tuning yet.").foregroundStyle(theme.textFaint) }
                ForEach(model.activeSpeakers, id: \.name) { sp in
                    let r = rows.filter { $0.speaker == sp.name }
                    if !r.isEmpty {
                        DisclosureGroup {
                            VStack(alignment: .leading, spacing: 2) {
                                ForEach(r) { row in
                                    HStack {
                                        Text(row.item).frame(width: 130, alignment: .leading).foregroundStyle(theme.textDim)
                                        Text(row.value).font(.system(size: 12, design: .monospaced)).textSelection(.enabled)
                                        Spacer()
                                    }.font(.system(size: 12))
                                }
                            }.padding(.leading, 18)
                        } label: {
                            HStack {
                                Circle().fill(theme.color(forSpeaker: sp.name)).frame(width: 8, height: 8)
                                Text("\(sp.displayName) (\(sp.name))").font(.system(size: 13, weight: .semibold))
                                Text(model.rig.outputLabel(for: sp.name)).font(.system(size: 12)).foregroundStyle(theme.textDim)
                            }
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .panel()

            HStack(alignment: .top, spacing: 16) {
                VStack(alignment: .leading, spacing: 10) {
                    CardTitle(text: "Push over the network (optional)", icon: "network")
                    let cmds = model.nexiaCommands
                    if model.dspLayout.devices.contains(where: { $0.adapter == NexiaTextAdapter.id }) {
                        HStack {
                            TextField("Nexia IP address", text: $pushHost).textFieldStyle(.roundedBorder).frame(width: 180)
                            Stepper("Device # \(model.nexiaDeviceNumber)", value: $model.nexiaDeviceNumber, in: 1...99)
                        }
                        Text("\(cmds.count) commands ready, \(cmds.filter { $0.problem != nil }.count) blocked by a problem.")
                            .font(.system(size: 12)).foregroundStyle(theme.textDim)
                        ScrollView {
                            VStack(alignment: .leading, spacing: 2) {
                                ForEach(cmds.prefix(200)) { c in
                                    HStack(alignment: .top) {
                                        Text(c.text).font(.system(size: 11, design: .monospaced)).foregroundStyle(c.problem == nil ? theme.text : theme.textFaint)
                                        if let p = c.problem { Text(p).font(.system(size: 10)).foregroundStyle(theme.warn) }
                                    }
                                }
                            }
                        }.frame(height: 160)
                        Button("Send to DSP…") { pushHost = pushHost.isEmpty ? (model.dspLayout.devices.first { $0.adapter == NexiaTextAdapter.id }?.address ?? "") : pushHost; confirmPush = true }
                            .buttonStyle(AccentButtonStyle()).disabled(cmds.allSatisfy { $0.problem != nil } || model.demoMode)
                        if model.demoMode { Text("Disabled in the demo room.").font(.system(size: 11)).foregroundStyle(theme.textFaint) }
                        UnverifiedTag(note: "Nexia text-protocol syntax, the delay attribute code, Telnet reachability, and whether bandwidth is in octaves. Check on the real unit before trusting a push.")
                        ForEach(pushResults, id: \.self) { Text($0).font(.system(size: 10, design: .monospaced)).foregroundStyle(theme.textDim) }
                    } else {
                        Text("Add a Nexia unit on the DSP Layout page to enable pushing. The table above always works.").font(.system(size: 12)).foregroundStyle(theme.textFaint)
                    }
                }
                .frame(maxWidth: .infinity).panel()

                VStack(alignment: .leading, spacing: 10) {
                    CardTitle(text: "Compare: real DSP vs virtual EQ", icon: "arrow.left.arrow.right")
                    Text("After the settings are in your DSP, measure a speaker with the app's own EQ switched off. The app compares what the real DSP does with what its virtual EQ predicted, and flags anything over 1 dB.")
                        .font(.system(size: 12)).foregroundStyle(theme.textDim).fixedSize(horizontal: false, vertical: true)
                    HStack {
                        Picker("Speaker", selection: $compareSpeaker) { ForEach(model.activeSpeakers, id: \.name) { Text($0.name).tag($0.name) } }.frame(width: 160)
                        Button("Measure and compare") { if let sp = model.speaker(compareSpeaker) { model.withSafetyWarning { model.runCompare(speaker: sp) } } }
                            .buttonStyle(SubtleButtonStyle())
                    }
                    if let r = model.compareResults[compareSpeaker] {
                        FRGraph(curves: [
                            GraphCurve(id: "v", response: r.virtualCurve, color: theme.accent2, dashed: true, label: "Virtual EQ"),
                            GraphCurve(id: "r", response: r.realCurve, color: theme.accent, label: "Real DSP"),
                        ], dBRange: -15...10, smoothing: 0).frame(height: 200)
                        Text(String(format: "Largest difference: %.1f dB", r.maxDeviationDB)).font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(r.maxDeviationDB > 1 ? theme.warn : theme.good)
                    }
                }
                .frame(width: 420).panel()
            }
        }
        .alert("Send these settings to your DSP?", isPresented: $confirmPush) {
            TextField("IP address", text: $pushHost)
            Button("Cancel", role: .cancel) {}
            Button("Send now") {
                let cmds = model.nexiaCommands.filter { $0.problem == nil }
                let host = pushHost
                Task { pushResults = await model.pushToNexia(commands: cmds, host: host) }
            }
        } message: {
            Text("\(model.nexiaCommands.filter { $0.problem == nil }.count) commands will be sent to \(pushHost.isEmpty ? "the address you type" : pushHost), changing EQ and delay on your real DSP. Only this push is approved; the app will ask again next time.")
        }
    }
}
