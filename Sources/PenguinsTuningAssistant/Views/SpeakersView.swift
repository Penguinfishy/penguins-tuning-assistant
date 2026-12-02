import SwiftUI
import TuningCore

struct SpeakersView: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.theme) var theme
    @State private var newName = ""
    @State private var newDisplay = ""
    @State private var newRole: SpeakerRole = .sub
    @State private var newRearExtender = true

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            SectionTitle(title: "Speakers & Layout",
                         subtitle: "Pick a standard layout, then add anything extra (like a second rear sub). This is the app's own speaker table. It does not follow Logic Pro's channel order.")

            HStack(alignment: .top, spacing: 16) {
                VStack(alignment: .leading, spacing: 14) {
                    CardTitle(text: "Layout", icon: "square.grid.3x3")
                    Text("Standard layout").font(.system(size: 12)).foregroundStyle(theme.textDim)
                    Picker("", selection: Binding(get: { model.rig.layout.preset }, set: { model.rig.layout.preset = $0; model.saveRigProfiles() })) {
                        ForEach(StandardLayout.allCases) { Text($0.rawValue).tag($0) }
                    }
                    .pickerStyle(.segmented).labelsHidden()
                    Text("Working mode").font(.system(size: 12)).foregroundStyle(theme.textDim)
                    Picker("", selection: Binding(get: { model.rig.mode }, set: { model.rig.mode = $0; model.saveRigProfiles() })) {
                        ForEach(WorkingMode.allCases) { Text($0.rawValue).tag($0) }
                    }
                    .pickerStyle(.segmented).labelsHidden().frame(width: 260)
                    Text(model.rig.mode == .mainsLRS ? "Mains L R S: left, right and sub only. Priority for mixing." : "Atmos: every speaker in the layout.")
                        .font(.system(size: 12)).foregroundStyle(theme.textDim)
                    HStack {
                        Text("Your layout").foregroundStyle(theme.textDim)
                        Spacer()
                        Text(model.rig.layout.label).font(.system(size: 15, weight: .semibold))
                    }
                    Button("Use Michael's 7.2.4 (7.1.4 + rear sub)") {
                        model.rig.layout = .michaelsRig; model.rig.mode = .atmos; model.saveRigProfiles()
                    }.buttonStyle(SubtleButtonStyle())
                }
                .frame(maxWidth: .infinity).panel()

                VStack(alignment: .leading, spacing: 12) {
                    CardTitle(text: "Additional speakers", icon: "plus.circle")
                    ForEach(model.rig.layout.additional, id: \.name) { sp in
                        HStack {
                            Circle().fill(theme.color(forSpeaker: sp.name)).frame(width: 8, height: 8)
                            Text("\(sp.name)").font(.system(size: 13, weight: .semibold))
                            Text(sp.displayName).foregroundStyle(theme.textDim)
                            if sp.subPurpose == .rearExtender { Pill(text: "rear extender: \(sp.supports.joined(separator: ", "))", color: theme.accent2) }
                            Spacer()
                            Button { model.rig.layout.additional.removeAll { $0.name == sp.name }; model.saveRigProfiles() } label: { Image(systemName: "trash") }
                                .buttonStyle(SubtleButtonStyle())
                        }
                    }
                    HStack {
                        TextField("Short name (e.g. RearSub)", text: $newName).textFieldStyle(.roundedBorder)
                        TextField("Display name", text: $newDisplay).textFieldStyle(.roundedBorder)
                    }
                    HStack {
                        Picker("Kind", selection: $newRole) { ForEach(SpeakerRole.allCases, id: \.self) { Text($0.rawValue.capitalized).tag($0) } }.frame(width: 180)
                        if newRole == .sub { Toggle("Only extends the rear speakers", isOn: $newRearExtender) }
                        Spacer()
                        Button("Add") { add() }.buttonStyle(AccentButtonStyle()).disabled(newName.isEmpty || model.rig.layout.speakers.contains { $0.name == newName })
                    }
                    Text("A rear-extender sub only fills out the surrounds and rears (never the heights) and is lined up with each of them. It is not an LFE sub.")
                        .font(.system(size: 11)).foregroundStyle(theme.textFaint).fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity).panel()
            }

            VStack(alignment: .leading, spacing: 8) {
                CardTitle(text: "Speaker table", icon: "tablecells")
                HStack {
                    Text("Name").frame(width: 80, alignment: .leading)
                    Text("Display name").frame(width: 170, alignment: .leading)
                    Text("Role").frame(width: 90, alignment: .leading)
                    Text("Output").frame(width: 220, alignment: .leading)
                    Text(model.w("EQ bells", "PEQ bands")).frame(width: 90, alignment: .leading)
                    Text("Scoring").frame(width: 90, alignment: .leading)
                    Spacer()
                }
                .font(.system(size: 11, weight: .bold)).foregroundStyle(theme.textDim)
                ForEach(model.rig.layout.speakers, id: \.name) { sp in
                    HStack {
                        HStack(spacing: 6) { Circle().fill(theme.color(forSpeaker: sp.name)).frame(width: 8, height: 8); Text(sp.name).fontWeight(.semibold) }.frame(width: 80, alignment: .leading)
                        Text(sp.displayName).frame(width: 170, alignment: .leading)
                        Text(sp.role.rawValue).foregroundStyle(theme.textDim).frame(width: 90, alignment: .leading)
                        Text(model.rig.outputLabel(for: sp.name)).foregroundStyle(model.rig.speakerOutputs[sp.name] == nil ? theme.warn : theme.text).frame(width: 220, alignment: .leading).lineLimit(1)
                        Stepper(value: Binding(get: { model.bellCount(for: sp) }, set: { model.bellCounts[sp.name] = $0 }), in: 0...32) {
                            Text("\(model.bellCount(for: sp))").font(.system(size: 12, design: .monospaced))
                        }.frame(width: 90, alignment: .leading)
                        Pill(text: sp.isPrimary ? "Primary" : "Secondary", color: sp.isPrimary ? theme.accent : theme.textDim).frame(width: 90, alignment: .leading)
                        Spacer()
                    }
                    .font(.system(size: 13))
                    .padding(.vertical, 4)
                    Divider().overlay(theme.stroke)
                }
                Text("L and R get 32 bells, everything else 10. Change any count.").font(.system(size: 11)).foregroundStyle(theme.textFaint)
            }
            .panel()
        }
    }

    func add() {
        let sp = Speaker(name: newName, displayName: newDisplay.isEmpty ? newName : newDisplay, role: newRole,
                         subPurpose: newRole == .sub ? (newRearExtender ? .rearExtender : .lfe) : nil,
                         supports: newRole == .sub && newRearExtender ? ["Ls", "Rs", "Lrs", "Rrs"].filter { n in model.rig.layout.preset.speakers.contains { $0.name == n } } : [],
                         isAdditional: true)
        model.rig.layout.additional.append(sp)
        model.saveRigProfiles()
        model.addLog(.change, "Added speaker \(sp.name)")
        newName = ""; newDisplay = ""
    }
}

/// "Which speaker is the farthest": mark it, the app finds base timings for each speaker and sets the farthest as the basis.
struct FarthestView: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.theme) var theme

    var plan: TimingPlan? {
        let ms = model.session.basis?.measurements.values.map { $0 } ?? Array(model.rawMeasurements.values)
        guard !ms.isEmpty else { return nil }
        return AlignmentEngine.baseTimings(measurements: ms, farthest: model.rig.layout.farthestOrder.first,
                                           dspFor: model.session.dspAssignments, dspTimings: model.session.dspTimings,
                                           excludeFromBasis: Set(model.rig.layout.subs.map(\.name)))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            SectionTitle(title: "Which speaker is the farthest",
                         subtitle: "Mark the farthest speaker. The app finds a base timing for every speaker automatically and uses the farthest one as the basis; every other speaker is delayed to line up with it.")
            HStack(alignment: .top, spacing: 16) {
                VStack(alignment: .leading, spacing: 10) {
                    CardTitle(text: "Order of reference", icon: "list.number")
                    ForEach(Array(model.rig.layout.farthestOrder.enumerated()), id: \.offset) { i, name in
                        HStack {
                            Text("\(i + 1)").font(.system(size: 14, weight: .bold, design: .rounded)).frame(width: 26, height: 26)
                                .background(Circle().fill(i == 0 ? theme.accent2 : theme.panelRaised))
                            Text(model.speaker(name)?.displayName ?? name).font(.system(size: 14, weight: .semibold))
                            Text(i == 0 ? "lead reference (basis)" : "").font(.system(size: 11)).foregroundStyle(theme.textDim)
                            Spacer()
                            Button { model.rig.layout.farthestOrder.remove(at: i); model.saveRigProfiles() } label: { Image(systemName: "xmark") }.buttonStyle(SubtleButtonStyle())
                        }
                    }
                    Menu("Add speaker to the order") {
                        ForEach(model.rig.layout.speakers.filter { !model.rig.layout.farthestOrder.contains($0.name) }, id: \.name) { sp in
                            Button(sp.displayName) { model.rig.layout.farthestOrder.append(sp.name); model.saveRigProfiles() }
                        }
                    }
                    .frame(width: 240)
                    if let p = model.positions, let far = p.byDistance().first {
                        Text(String(format: "From the room map, the farthest is %@ (%.0f in from the seat).", far.0, far.1))
                            .font(.system(size: 12)).foregroundStyle(theme.textDim)
                    }
                }
                .frame(width: 380).panel()

                VStack(alignment: .leading, spacing: 10) {
                    CardTitle(text: "Base timings found", icon: "timer")
                    if let plan {
                        Text("Basis: \(plan.basisSpeaker)").font(.system(size: 14, weight: .semibold))
                        ForEach(plan.notes, id: \.self) { Text($0).font(.system(size: 12)).foregroundStyle(theme.warn) }
                        ForEach(plan.delays.sorted { $0.value < $1.value }, id: \.key) { k, v in
                            HStack {
                                Circle().fill(theme.color(forSpeaker: k)).frame(width: 8, height: 8)
                                Text(k).frame(width: 70, alignment: .leading)
                                Text(String(format: "arrives %.2f ms", plan.arrivals[k] ?? 0)).foregroundStyle(theme.textDim).frame(width: 130, alignment: .leading)
                                GeometryReader { g in
                                    RoundedRectangle(cornerRadius: 3).fill(theme.color(forSpeaker: k).opacity(0.7))
                                        .frame(width: max(2, g.size.width * CGFloat(v / max(plan.delays.values.max() ?? 1, 0.01))))
                                }.frame(height: 10)
                                Text(String(format: "+%.2f ms", v)).font(.system(size: 12, design: .monospaced)).frame(width: 80, alignment: .trailing)
                            }
                            .font(.system(size: 13))
                        }
                        Text("Subs are timed by the crossover and phase search, not by their impulse peak, which is smeared by the low-pass.")
                            .font(.system(size: 11)).foregroundStyle(theme.textFaint)
                    } else {
                        EmptyStateCard(icon: "timer", title: "Measure to find timings", message: "Base timings come from the basis room test.",
                                       actionTitle: "Go to Basis Room Test") { model.page = .basis }
                    }
                }
                .frame(maxWidth: .infinity).panel()
            }
        }
    }
}
