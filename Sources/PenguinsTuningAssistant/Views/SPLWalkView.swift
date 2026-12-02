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
                    Text("Starts quiet. The app learns each speaker from the lower steps and predicts the next one so it never overshoots \(Int(SafetyLimits.hardCeilingSPL)) dB. Tick \"distortion\" if you hear it and that speaker stops there.")
                        .font(.system(size: 13)).foregroundStyle(theme.textDim).multilineTextAlignment(.center).frame(maxWidth: 520)
                    Button(model.session.splWalk == nil ? "Start the walk-through" : "Continue the walk-through") {
                        model.withSafetyWarning { model.startSPLWalk(); started = true; focused = true }
                    }
                    .buttonStyle(AccentButtonStyle(large: true))
                    .disabled(!(model.demoMode || model.micsLocked) || !model.canMeasure)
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
        let doneCount = w.readings.filter { $0.typed != nil }.count
        return VStack(spacing: 20) {
            // Progress strip
            HStack(spacing: 3) {
                ForEach(Array(w.readings.enumerated()), id: \.offset) { i, x in
                    RoundedRectangle(cornerRadius: 2)
                        .fill(i == model.splWalkIndex ? theme.accent : (x.typed != nil ? theme.good.opacity(0.7) : (w.isAllowed(speaker: x.speaker, target: x.targetSPL) ? theme.panelRaised : theme.bad.opacity(0.3))))
                        .frame(height: 6)
                }
            }
            HStack(alignment: .firstTextBaseline, spacing: 30) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("SPEAKER").font(.system(size: 11, weight: .bold)).foregroundStyle(theme.textDim)
                    HStack(spacing: 10) {
                        Circle().fill(theme.color(forSpeaker: r.speaker)).frame(width: 16, height: 16)
                        Text(sp?.displayName ?? r.speaker).font(.system(size: 44, weight: .bold))
                    }
                }
                Spacer()
                VStack(alignment: .trailing, spacing: 4) {
                    Text(r.stepIndex == 0 ? "QUIET START" : "AIMING FOR").font(.system(size: 11, weight: .bold)).foregroundStyle(theme.textDim)
                    Text(r.stepIndex == 0 ? "Probe" : "\(Int(r.targetSPL)) dB").font(.system(size: 44, weight: .bold, design: .rounded)).foregroundStyle(r.targetSPL >= 85 ? theme.warn : theme.text)
                }
            }
            HStack(spacing: 14) {
                TextField("Type your meter reading, press Enter", text: $text)
                    .font(.system(size: 28, weight: .semibold, design: .monospaced))
                    .textFieldStyle(.plain)
                    .padding(14)
                    .background(RoundedRectangle(cornerRadius: 10).fill(Color.black.opacity(0.3)))
                    .overlay(RoundedRectangle(cornerRadius: 10).stroke(theme.accent, lineWidth: 2))
                    .focused($focused)
                    .onSubmit { submit() }
                Picker("", selection: $weighting) { Text("dB(C)").tag(SPLWeighting.c); Text("dB(A)").tag(SPLWeighting.a) }
                    .pickerStyle(.segmented).labelsHidden().frame(width: 140)
            }
            HStack {
                Toggle("I hear distortion", isOn: $distortion).toggleStyle(.checkbox)
                if let s = model.liveSPL { Text(String(format: "Mic reads %.1f dB(%@)", s, model.splWeighting.rawValue)).font(.system(size: 12)).foregroundStyle(theme.textDim) }
                if let d = model.demoSuggestedReading() {
                    Button(String(format: "Demo: use %.1f", d)) { text = String(d) }.buttonStyle(SubtleButtonStyle())
                }
                Spacer()
                Text(String(format: "Output %.1f dBFS", r.outputDBFS)).font(.system(size: 11, design: .monospaced)).foregroundStyle(theme.textFaint)
            }
            HStack {
                Button { model.walkBack(); focused = true } label: { Label("Back", systemImage: "chevron.left") }.buttonStyle(SubtleButtonStyle())
                Spacer()
                Text("\(doneCount) of \(w.readings.count)").font(.system(size: 12)).foregroundStyle(theme.textDim)
                Spacer()
                Button { model.walkForward(); focused = true } label: { Label("Forward", systemImage: "chevron.right") }.buttonStyle(SubtleButtonStyle())
            }
        }
        .padding(28)
        .panel(padding: 0)
        .onAppear { focused = true }
    }

    func submit() {
        guard let v = Double(text.replacingOccurrences(of: ",", with: ".")) else {
            model.banner(.warning, "That isn't a number", "Type just the dB reading, like 70.5")
            return
        }
        model.submitWalkReading(v, weighting: weighting, distortion: distortion)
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
