import SwiftUI
import TuningCore

/// Minimal screen: current speaker and level large, one focused input box, a small progress strip, Back and Forward.
/// Type the meter reading and press Enter; the app moves on by itself.
struct SPLWalkView: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.theme) var theme
    @State private var text = ""
    @State private var weighting: SPLWeighting = .c
    @State private var distortion = false
    @FocusState private var focused: Bool
    @State private var started = false

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            SectionTitle(title: "SPL Walk-through", subtitle: "Once, up front, with you in the room. One speaker at a time, pink noise at each level in turn. It sets each speaker's starting level, the baseline every later tuning is compared to.")
            if !model.micsLocked && !model.demoMode {
                Label("Lock your mic levels first (Mic Setup, step 2). Every SPL number depends on the mic gain.", systemImage: "lock.open")
                    .foregroundStyle(theme.warn).panel(padding: 12)
            }
            if model.splOffsetDB == nil && !model.demoMode {
                Label("You need some SPL reference: at least a phone SPL app. Calibrate it on the Mic Setup page.", systemImage: "iphone.gen3.radiowaves.left.and.right")
                    .foregroundStyle(theme.warn).panel(padding: 12)
            }

            if !started || model.session.splWalk == nil {
                VStack(spacing: 16) {
                    Image(systemName: "gauge.with.dots.needle.67percent").font(.system(size: 48)).foregroundStyle(theme.accent)
                    Text("\(model.activeSpeakers.count) speakers × a quiet start, then \(SPLWalkPlan.defaultTargets.dropFirst().map { "\(Int($0))" }.joined(separator: ", ")) dB")
                        .font(.system(size: 15, weight: .semibold))
                    Text("Each step starts quiet and you turn it up until your meter reads the target. The app learns each speaker from the earlier steps and won't let a step go more than 3 dB past its prediction, so it never overshoots \(Int(SafetyLimits.hardCeilingSPL)) dB. Tick \"distortion\" if you hear it and that speaker stops there.")
                        .font(.system(size: 13)).foregroundStyle(theme.textDim).multilineTextAlignment(.center).frame(maxWidth: 520)
                    GatedButton(title: model.session.splWalk == nil ? "Start the walk-through" : "Continue the walk-through",
                                blockedReason: !model.canMeasure ? nil : ((model.demoMode || model.micsLocked) ? nil : "lock your mic levels first (Mic Setup, step 3)"),
                                style: AccentButtonStyle(large: true)) {
                        model.withSafetyWarning { model.startSPLWalk(); started = true; focused = true }
                    }
                    .disabled(!model.canMeasure)
                }
                .frame(maxWidth: .infinity).padding(40).panel()
            } else if let r = model.currentWalkReading {
                walkCard(r)
            } else {
                EmptyStateCard(icon: "checkmark.seal", title: "Walk-through finished", message: "Each speaker's starting level is saved. Next: the basis room test.",
                               actionTitle: "Go to Basis Room Test") { model.page = .basis }
            }

            if let w = model.session.splWalk { ReadingsTable(plan: w) }
        }
        .onDisappear { model.stopWalk() }
    }

    func walkCard(_ r: SPLReading) -> some View {
        let sp = model.speaker(r.speaker)
        let w = model.session.splWalk!
        let kind = w.kind(of: r)
        let doneCount = w.readings.filter { w.value(of: $0) != nil }.count
        let needsMeter = kind == .manualQuiet || kind == .rampAndConfirm || kind == .autoTopCheck || model.walkMicReading == nil
        return VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 3) {
                ForEach(Array(w.readings.enumerated()), id: \.offset) { i, x in
                    RoundedRectangle(cornerRadius: 2)
                        .fill(i == model.splWalkIndex ? theme.accent : (w.value(of: x) != nil ? theme.good.opacity(0.7) : (w.isAllowed(speaker: x.speaker, target: x.targetSPL) ? theme.panelRaised : theme.bad.opacity(0.3))))
                        .frame(height: 6)
                }
            }
            HStack(alignment: .firstTextBaseline, spacing: 30) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("SPEAKER").font(.system(size: 11, weight: .bold)).foregroundStyle(theme.textDim)
                    HStack(spacing: 10) {
                        Circle().fill(theme.color(forSpeaker: r.speaker)).frame(width: 16, height: 16)
                        Text(sp?.displayName ?? r.speaker).font(.system(size: 40, weight: .bold))
                    }
                }
                Spacer()
                VStack(alignment: .trailing, spacing: 4) {
                    Text("TARGET AT THE SEAT").font(.system(size: 11, weight: .bold)).foregroundStyle(theme.textDim)
                    Text(String(format: "%g dB(%@)", r.targetSPL, weighting.rawValue)).font(.system(size: 40, weight: .bold, design: .rounded))
                        .foregroundStyle(r.targetSPL >= 79 ? theme.warn : theme.text)
                }
            }
            Text(instruction(kind, r)).font(.system(size: 14)).fixedSize(horizontal: false, vertical: true)
            PinkLevelControl(weighting: weighting)
            HStack(spacing: 12) {
                if let m = model.walkMicCorrected {
                    Label(String(format: "Mic reads %.1f dB", m), systemImage: "mic.fill").font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(abs(m - r.targetSPL) <= 0.7 ? theme.good : theme.text)
                }
                if kind == .rampAndConfirm || kind == .auto || kind == .autoTopCheck {
                    if model.walkRamping {
                        ProgressView().controlSize(.small)
                        Text("Ramping up slowly…").font(.system(size: 12)).foregroundStyle(theme.textDim)
                        Button("Stop ramp") { model.stopWalkRamp() }.buttonStyle(AccentButtonStyle(color: theme.bad))
                    } else if model.walkMicReading != nil {
                        Button(String(format: "Auto ramp to %g dB", r.targetSPL)) { model.startWalkRamp(autoRecord: kind == .auto) }
                            .buttonStyle(AccentButtonStyle())
                    }
                }
                Spacer()
            }
            HStack(spacing: 14) {
                TextField(needsMeter ? "Type your meter reading, press Enter" : "Optional: your meter reading. Enter accepts the mic", text: $text)
                    .font(.system(size: 24, weight: .semibold, design: .monospaced))
                    .textFieldStyle(.plain)
                    .padding(12)
                    .background(RoundedRectangle(cornerRadius: 10).fill(Color.black.opacity(0.3)))
                    .overlay(RoundedRectangle(cornerRadius: 10).stroke(theme.accent, lineWidth: 2))
                    .focused($focused)
                    .onSubmit { submit(needsMeter: needsMeter) }
                Picker("", selection: $weighting) { Text("dB(C)").tag(SPLWeighting.c); Text("dB(A)").tag(SPLWeighting.a) }
                    .pickerStyle(.segmented).labelsHidden().frame(width: 130)
            }
            HStack {
                Button { model.submitWalkReading(Double(text), weighting: weighting, distortion: true); text = "" } label: {
                    Label("I hear distortion: stop this speaker", systemImage: "waveform.badge.exclamationmark")
                }.buttonStyle(SubtleButtonStyle())
                if let d = model.demoSuggestedReading() {
                    Button(String(format: "Demo meter: %.1f", d)) { text = String(d) }.buttonStyle(SubtleButtonStyle())
                }
                Spacer()
                Button { model.walkBack(); focused = true } label: { Label("Back", systemImage: "chevron.left") }.buttonStyle(SubtleButtonStyle())
                Text("\(doneCount) of \(w.readings.count)").font(.system(size: 12)).foregroundStyle(theme.textDim)
                Button { model.walkForward(); focused = true } label: { Label("Skip", systemImage: "chevron.right") }.buttonStyle(SubtleButtonStyle())
            }
        }
        .padding(24)
        .panel(padding: 0)
        .onAppear { focused = true }
    }

    func instruction(_ k: SPLWalkPlan.StepKind, _ r: SPLReading) -> String {
        switch k {
        case .manualQuiet: return "It starts quiet. Turn it up (buttons or ⌘↑) until your meter reads \(Int(r.targetSPL)). Type what your meter says and press Enter. The mic's reading is shown next to it for comparison."
        case .confirm: return "The app now plays what it predicts is \(Int(r.targetSPL)) dB. Does your meter agree? Type your meter reading and press Enter (or press Enter to accept the mic)."
        case .rampAndConfirm: return "Press Auto ramp: the app brings it up slowly until the mic reads 70. Then check your meter, type the reading, and press Enter. After this the app keeps going on its own."
        case .auto: return String(format: "Automatic: ramping to %g dB and reading the mic. Steps get smaller as it gets louder. Press Stop ramp or the distortion button any time.", r.targetSPL)
        case .autoTopCheck: return String(format: "Top of the walk (%g dB, the hard ceiling). Once it stops, check your real meter and type the reading. That loud-end check corrects the mic for the levels in between.", r.targetSPL)
        }
    }

    func submit(needsMeter: Bool) {
        let t = text.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: ".")
        if t.isEmpty && !needsMeter {
            model.submitWalkReading(nil, weighting: weighting, distortion: false)
        } else if let v = Double(t) {
            model.submitWalkReading(v, weighting: weighting, distortion: false)
        } else {
            model.banner(.warning, "That isn't a number", "Type just the dB reading, like 70.5"); return
        }
        text = ""; distortion = false
        focused = true
    }
}

struct ReadingsTable: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.theme) var theme
    var plan: SPLWalkPlan
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            CardTitle(text: "Readings", icon: "tablecells")
            ScrollView(.horizontal) {
                HStack(alignment: .top, spacing: 14) {
                    ForEach(plan.speakers, id: \.self) { s in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(s).font(.system(size: 12, weight: .bold)).foregroundStyle(theme.color(forSpeaker: s))
                            ForEach(plan.readings(for: s)) { r in
                                HStack(spacing: 4) {
                                    Text(r.stepIndex == 0 ? "q" : "\(Int(r.targetSPL))").foregroundStyle(theme.textDim).frame(width: 22, alignment: .leading)
                                    Text(r.typed.map { String(format: "%.1f%@", $0, r.weighting == .a ? "A" : "") } ?? "–").frame(width: 46, alignment: .leading)
                                    if r.distortionHeard { Image(systemName: "waveform.badge.exclamationmark").foregroundStyle(theme.bad) }
                                    if r.flag != nil { Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(theme.warn).help(r.flag!) }
                                }
                                .font(.system(size: 11, design: .monospaced))
                            }
                            if let f = plan.fit(for: s) { Text(String(format: "slope %.2f", f.slope)).font(.system(size: 10)).foregroundStyle(theme.textFaint) }
                            if let c = plan.compressionPoint(for: s) { Text(String(format: "compresses ~%.0f dB", c)).font(.system(size: 10)).foregroundStyle(theme.warn) }
                        }
                        .frame(width: 92, alignment: .leading)
                    }
                }
            }
        }
        .panel()
    }
}
