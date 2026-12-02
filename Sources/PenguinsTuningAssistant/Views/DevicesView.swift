import SwiftUI
import TuningCore
import AudioIO

struct DevicesView: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.theme) var theme

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            SectionTitle(title: "Devices & Routing",
                         subtitle: "Any interface works. Pick which output feeds each speaker and which inputs your mics are on. Use the test buttons to confirm each one before measuring.")
            RigPicker().panel(padding: 10)
            if model.demoMode {
                Label("Demo room: the interface is not used. Measurements are simulated and nothing is played.", systemImage: "theatermasks")
                    .font(.system(size: 12)).foregroundStyle(theme.accent2)
            }

            HStack(alignment: .top, spacing: 16) {
                VStack(alignment: .leading, spacing: 12) {
                    CardTitle(text: "Interface", icon: "cable.connector")
                    DevicePicker(title: "Outputs (speakers)", selection: Binding(get: { model.rig.outputDeviceUID }, set: { uid in
                        model.rig.outputDeviceUID = uid; model.rig.outputDeviceName = model.devices.first { $0.uid == uid }?.name
                        if model.rig.inputDeviceUID == nil { model.rig.inputDeviceUID = uid; model.rig.inputDeviceName = model.rig.outputDeviceName }
                        model.refreshDevices(); model.startAudio(); model.saveRigProfiles()
                    }), filter: { $0.outputChannels > 0 })
                    DevicePicker(title: "Inputs (mics)", selection: Binding(get: { model.rig.inputDeviceUID }, set: { uid in
                        model.rig.inputDeviceUID = uid; model.rig.inputDeviceName = model.devices.first { $0.uid == uid }?.name
                        model.refreshDevices(); model.startAudio(); model.saveRigProfiles()
                    }), filter: { $0.inputChannels > 0 })
                    HStack {
                        if let d = model.outputDevice {
                            Text("\(d.outputChannels) outs · \(model.inputDevice?.inputChannels ?? 0) ins at \(model.measurementRateText)")
                                .font(.system(size: 12, design: .monospaced)).foregroundStyle(theme.textDim)
                        }
                        Spacer()
                        Button("Rescan") { model.refreshDevices() }.buttonStyle(SubtleButtonStyle())
                        Button("Restart audio") { model.startAudio() }.buttonStyle(SubtleButtonStyle())
                    }
                    if let e = model.audioError {
                        Label(e, systemImage: "exclamationmark.triangle.fill").font(.system(size: 12)).foregroundStyle(theme.bad)
                    }
                    Text("Channel counts are read from Core Audio at the active sample rate. At 88.2/96 kHz, ADAT ports usually carry fewer channels (S/MUX), so the lists may be shorter than at 48 kHz.")
                        .font(.system(size: 11)).foregroundStyle(theme.textFaint).fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity).panel()

                VStack(alignment: .leading, spacing: 12) {
                    CardTitle(text: "Output safety", icon: "shield.lefthalf.filled")
                    HStack {
                        Text("Output ceiling")
                        Slider(value: $model.outputCeilingDBFS, in: -40...SafetyLimits.absoluteOutputCeilingDBFS, step: 1)
                        Text(String(format: "%.0f dBFS", model.outputCeilingDBFS)).font(.system(size: 12, design: .monospaced)).frame(width: 70)
                    }
                    Text("A hard limiter. The app never plays above this on its own, and never above \(Int(SafetyLimits.absoluteOutputCeilingDBFS)) dBFS at all. Levels start low and ramp up.")
                        .font(.system(size: 12)).foregroundStyle(theme.textDim).fixedSize(horizontal: false, vertical: true)
                    Divider().overlay(theme.stroke)
                    CardTitle(text: "Noise sentinel (outdoor mic)", icon: "airplane")
                    Picker("Input", selection: Binding(get: { model.rig.sentinelInput ?? -1 }, set: { model.rig.sentinelInput = $0 < 0 ? nil : $0; model.saveRigProfiles() })) {
                        Text("None").tag(-1)
                        ForEach(0..<(model.inputDevice?.inputChannels ?? 0), id: \.self) { ch in Text(model.inputDevice?.inputLabel(ch) ?? "In \(ch + 1)").tag(ch) }
                    }
                    Text("Plug the DJI receiver into an input. Sweeps that overlap a loud outside event (plane, loud car) are thrown out and re-run, at most \(model.noiseSentinel.maxRerunsPerSweep) times.")
                        .font(.system(size: 12)).foregroundStyle(theme.textDim).fixedSize(horizontal: false, vertical: true)
                    UnverifiedTag(note: "how the outdoor Mic Mini receiver reaches the Mac, and the detection threshold.")
                }
                .frame(width: 380).panel()
            }

            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    CardTitle(text: "Speaker outputs", icon: "hifispeaker.2")
                    Spacer()
                    Button("Auto-assign in order") { autoAssign() }.buttonStyle(SubtleButtonStyle())
                }
                Text("Automatic by default (outputs in layout order); change any of them by hand. Tuning data is always stored by speaker name, never by channel number.")
                    .font(.system(size: 12)).foregroundStyle(theme.textDim)
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)], spacing: 8) {
                    ForEach(model.rig.layout.speakers, id: \.name) { sp in OutputRow(speaker: sp) }
                }
            }
            .panel()

            VStack(alignment: .leading, spacing: 10) {
                CardTitle(text: "Mic inputs", icon: "mic")
                Text("Easiest: Mic Setup → tap to assign. Or pick them here. The test shows the input responding live.")
                    .font(.system(size: 12)).foregroundStyle(theme.textDim)
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)], spacing: 8) {
                    ForEach($model.rig.mics) { $mic in InputRow(mic: $mic) }
                }
            }
            .panel()

            VStack(alignment: .leading, spacing: 10) {
                CardTitle(text: "All channels (live)", icon: "chart.bar")
                HStack(alignment: .top, spacing: 30) {
                    ChannelMeterList(title: "Inputs", count: model.inputDevice?.inputChannels ?? 0, label: { model.inputDevice?.inputLabel($0) ?? "In \($0 + 1)" }, level: { model.level(input: $0) })
                    ChannelMeterList(title: "Outputs", count: model.outputDevice?.outputChannels ?? 0, label: { model.outputDevice?.outputLabel($0) ?? "Out \($0 + 1)" }, level: { model.level(output: $0) })
                }
            }
            .panel()
        }
    }

    func autoAssign() {
        for (i, sp) in model.rig.layout.speakers.enumerated() where i < max(model.outputDevice?.outputChannels ?? 0, model.demoMode ? 99 : 0) {
            model.rig.speakerOutputs[sp.name] = i
        }
        model.saveRigProfiles()
        model.addLog(.change, "Speaker outputs auto-assigned in layout order")
    }
}

struct RigPicker: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.theme) var theme
    var body: some View {
        HStack(spacing: 8) {
            Text("Saved rig").foregroundStyle(theme.textDim)
            Picker("", selection: Binding(get: { model.rig.id }, set: { model.switchRig($0) })) {
                ForEach(model.rigProfiles) { r in Text(r.name).tag(r.id) }
            }
            .labelsHidden().frame(width: 160)
            TextField("Name", text: $model.rig.name, onCommit: { model.saveRigProfiles() }).frame(width: 120).textFieldStyle(.roundedBorder)
            Button("Save") { model.saveRigProfiles(); model.banner(.success, "Rig saved", model.rig.name) }.buttonStyle(SubtleButtonStyle())
            Button("Duplicate") { model.duplicateRig() }.buttonStyle(SubtleButtonStyle())
            Spacer()
            Text("A rig = device, channel roles, speaker → output map and mic → input map.").font(.system(size: 11)).foregroundStyle(theme.textFaint)
        }
    }
}

struct DevicePicker: View {
    @EnvironmentObject var model: AppModel
    var title: String
    var selection: Binding<String?>
    var filter: (AudioDeviceInfo) -> Bool
    var body: some View {
        Picker(title, selection: selection) {
            Text("None").tag(String?.none)
            ForEach(model.devices.filter(filter)) { d in
                Text("\(d.name)  (\(d.inputChannels) in / \(d.outputChannels) out)").tag(String?.some(d.uid))
            }
        }
    }
}

struct OutputRow: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.theme) var theme
    var speaker: Speaker
    var body: some View {
        let ch = model.rig.speakerOutputs[speaker.name]
        HStack(spacing: 10) {
            Circle().fill(theme.color(forSpeaker: speaker.name)).frame(width: 8, height: 8)
            VStack(alignment: .leading, spacing: 0) {
                Text(speaker.name).font(.system(size: 13, weight: .semibold))
                Text(speaker.displayName).font(.system(size: 10)).foregroundStyle(theme.textDim)
            }.frame(width: 100, alignment: .leading)
            Picker("", selection: Binding(get: { ch ?? -1 }, set: { model.rig.speakerOutputs[speaker.name] = $0 < 0 ? nil : $0; model.saveRigProfiles() })) {
                Text("Not assigned").tag(-1)
                ForEach(0..<max(model.outputDevice?.outputChannels ?? 0, model.demoMode ? 16 : 0), id: \.self) { i in
                    Text(model.outputDevice?.outputLabel(i) ?? "Out \(i + 1)").tag(i)
                }
            }
            .labelsHidden()
            LevelMeter(level: model.level(output: ch), width: 60)
            Button {
                if let c = ch { model.toggleTestTone(output: c) }
            } label: {
                Image(systemName: model.testingOutput == ch && ch != nil ? "speaker.wave.3.fill" : "speaker.wave.2")
            }
            .buttonStyle(SubtleButtonStyle())
            .disabled(ch == nil)
            .help("Plays a quiet 1 kHz test tone (\(Int(SafetyLimits.testToneDBFS)) dBFS) on this output for 3 seconds")
        }
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 8).fill(theme.panelRaised.opacity(0.5)))
    }
}

struct InputRow: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.theme) var theme
    @Binding var mic: MicSlot
    var body: some View {
        HStack(spacing: 10) {
            Circle().fill(Color(hexString: mic.colorHex)).frame(width: 10, height: 10)
            TextField("", text: $mic.name).textFieldStyle(.plain).font(.system(size: 13, weight: .semibold)).frame(width: 90)
            Picker("", selection: Binding(get: { mic.inputChannel ?? -1 }, set: { mic.inputChannel = $0 < 0 ? nil : $0; model.configureSPLProbe(); model.saveRigProfiles() })) {
                Text("Not assigned").tag(-1)
                ForEach(0..<max(model.inputDevice?.inputChannels ?? 0, model.demoMode ? 8 : 0), id: \.self) { i in
                    Text(model.inputDevice?.inputLabel(i) ?? "In \(i + 1)").tag(i)
                }
            }
            .labelsHidden()
            LevelMeter(level: model.level(input: mic.inputChannel), width: 80)
            Text("w \(String(format: "%.0f", mic.weight))").font(.system(size: 10, design: .monospaced)).foregroundStyle(theme.textDim)
                .help("Weight in the seat average; the seat mic counts most")
        }
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 8).fill(theme.panelRaised.opacity(0.5)))
    }
}

struct ChannelMeterList: View {
    @Environment(\.theme) var theme
    var title: String
    var count: Int
    var label: (Int) -> String
    var level: (Int) -> LevelReading
    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title).font(.system(size: 12, weight: .semibold)).foregroundStyle(theme.textDim)
            if count == 0 { Text("None").font(.system(size: 12)).foregroundStyle(theme.textFaint) }
            ForEach(0..<count, id: \.self) { i in
                HStack(spacing: 8) {
                    Text(label(i)).font(.system(size: 11, design: .monospaced)).lineLimit(1).frame(width: 170, alignment: .leading)
                    LevelMeter(level: level(i), width: 140, height: 6)
                    Text(level(i).peakDBFS > -100 ? String(format: "%.0f", level(i).peakDBFS) : "–").font(.system(size: 10, design: .monospaced)).foregroundStyle(theme.textDim).frame(width: 30)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
