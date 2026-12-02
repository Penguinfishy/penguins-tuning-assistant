import SwiftUI
import AppKit
import UniformTypeIdentifiers
import TuningCore

extension AppModel {
    // MARK: Files in/out

    func chooseSaveFolder() {
        let p = NSOpenPanel()
        p.canChooseDirectories = true; p.canChooseFiles = false; p.canCreateDirectories = true
        p.prompt = "Use this folder"
        p.message = "Pick where sessions, measurements and reports are saved. Nothing is synced anywhere else."
        if p.runModal() == .OK, let u = p.url {
            saveFolder = u
            store = nil
            banner(.success, "Save folder set", u.path)
            checkForInterruptedRuns()
        }
    }

    func openFile(types: [UTType], message: String) -> URL? {
        let p = NSOpenPanel()
        p.allowedContentTypes = types
        p.allowsMultipleSelection = false
        p.message = message
        return p.runModal() == .OK ? p.url : nil
    }

    func saveFile(name: String, types: [UTType], data: Data) -> URL? {
        let p = NSSavePanel()
        p.nameFieldStringValue = name
        p.allowedContentTypes = types
        p.directoryURL = store?.folder ?? saveFolder
        guard p.runModal() == .OK, let u = p.url else { return nil }
        do { try data.write(to: u); return u } catch { banner(.alert, "Could not save", error.localizedDescription); return nil }
    }

    // MARK: Positions

    func importPositions() {
        guard let url = openFile(types: [.json, .commaSeparatedText, .plainText], message: "Speaker positions as CSV or JSON (Penguins Room Mapper files work too).") else { return }
        do {
            let known = rig.layout.speakers.map(\.name)
            let p = url.pathExtension.lowercased() == "csv"
                ? try PositionImport.parseCSV(String(contentsOf: url, encoding: .utf8), knownSpeakers: known)
                : try PositionImport.parseJSON(Data(contentsOf: url), knownSpeakers: known)
            positions = p
            if demoMode { virtualRoom = VirtualRoom(layout: rig.layout, positions: p) }
            addLog(.change, "Imported \(p.speakers.count) speaker positions from \(url.lastPathComponent)")
            if !p.unmatched.isEmpty {
                banner(.warning, "Some rows didn't match a speaker", "Not in your layout: \(p.unmatched.joined(separator: ", ")). Match is by speaker name.")
            } else { banner(.success, "Positions imported", "\(p.speakers.count) speakers on the room map.") }
        } catch { banner(.alert, "Could not import positions", error.localizedDescription) }
    }

    func exportExample(_ kind: String) {
        switch kind {
        case "csv": _ = saveFile(name: "example-speaker-positions.csv", types: [.commaSeparatedText], data: Data(PositionImport.exampleCSV.utf8))
        case "json": _ = saveFile(name: "example-speaker-positions.json", types: [.json], data: Data(PositionImport.exampleJSON.utf8))
        default: if let d = try? DSPLayout.example.jsonData() { _ = saveFile(name: "example-dsp-layout.json", types: [.json], data: d) }
        }
    }

    // MARK: DSP layout

    func importDSPLayout() {
        guard let url = openFile(types: [.json], message: "A room-tuner-dsp-layout JSON file.") else { return }
        do {
            let l = try DSPLayout.load(Data(contentsOf: url))
            dspLayout = l
            let problems = l.validate()
            addLog(.change, "Imported DSP layout \(url.lastPathComponent): \(l.devices.count) devices, \(l.blocks.count) blocks")
            if problems.isEmpty { banner(.success, "DSP layout imported", "\(l.devices.count) devices, \(l.blocks.count) blocks") }
            else { banner(.warning, "Layout imported with problems", problems.prefix(3).joined(separator: " ")) }
        } catch { banner(.alert, "Not a valid layout file", error.localizedDescription) }
    }

    /// Same format as the import, now with computed settings and output assignments. Re-importable.
    func exportDSPLayout(withSettings: Bool) {
        let l = withSettings ? dspLayout.withSettings(currentSettings, assignments: rig.outputAssignmentTable) : dspLayout
        guard let d = try? l.jsonData() else { return }
        if let u = saveFile(name: withSettings ? "dsp-layout-with-settings.json" : "dsp-layout.json", types: [.json], data: d) {
            addLog(.info, "Exported DSP layout to \(u.lastPathComponent)")
        }
    }

    // MARK: Settings table

    var settingsTableRows: [SettingsTable.Row] {
        SettingsTable.rows(settings: currentSettings, layout: rig.layout, assignments: rig.outputAssignmentTable)
    }

    func exportSettingsCSV() {
        _ = saveFile(name: "nexia-settings-table.csv", types: [.commaSeparatedText], data: Data(SettingsTable.csv(settingsTableRows).utf8))
    }

    func exportInstructionText() {
        let title = "tuning \(selectedTuning ?? session.latestTuning?.number ?? 0)"
        let text = activeSpeakers.compactMap { sp -> String? in
            guard let s = currentSettings[sp.name] else { return nil }
            return SettingsTable.instructionText(speaker: sp, settings: s, output: rig.outputLabel(for: sp.name), title: title)
        }.joined(separator: "\n\n")
        _ = saveFile(name: "nexia-instructions.txt", types: [.plainText], data: Data(text.utf8))
    }

    // MARK: Nexia push (always asks first)

    var nexiaCommands: [AdapterCommand] {
        var out: [AdapterCommand] = []
        let adapter = NexiaTextAdapter(deviceNumber: nexiaDeviceNumber)
        for dev in dspLayout.devices where dev.adapter == NexiaTextAdapter.id {
            for sp in activeSpeakers {
                if let s = currentSettings[sp.name] { out += adapter.commands(for: sp.name, settings: s, layout: dspLayout, device: dev) }
            }
        }
        return out
    }

    /// Sends the given commands. Only called from the confirmation dialog the user approved for this push.
    func pushToNexia(commands: [AdapterCommand], host: String) async -> [String] {
        var results: [String] = []
        addLog(.change, "Nexia push approved by you: \(commands.count) commands to \(host)")
        let t = NexiaTelnet(host: host)
        do {
            try await t.connect()
            for c in commands where c.problem == nil {
                let r = try await t.command(c.text)
                results.append("\(c.text) → \(r.isEmpty ? "(no reply)" : r)")
                addLog(.change, "Nexia: \(c.text) → \(r)")
            }
            t.close()
            banner(.success, "Sent to the DSP", "\(results.count) commands. Use Compare to check the real result.")
        } catch {
            t.close()
            results.append("Error: \(error.localizedDescription)")
            banner(.alert, "Push failed", error.localizedDescription)
            addLog(.error, "Nexia push failed: \(error.localizedDescription)")
        }
        return results
    }

    // MARK: PDF reports

    func exportTuningReport(auto: Bool) {
        let doc = ReportBuilder.tuningReport(model: self)
        if auto {
            guard let st = store else { return }
            let url = st.folder.appendingPathComponent("reports/tuning-report-\(Int(Date().timeIntervalSince1970)).pdf")
            do { try doc.write(to: url); addLog(.info, "Report saved: \(url.lastPathComponent)") } catch { addLog(.error, "Report failed: \(error.localizedDescription)") }
        } else {
            _ = saveFile(name: "tuning-report.pdf", types: [.pdf], data: doc)
        }
    }

    func exportWiringPDF() {
        let doc = ReportBuilder.wiringReport(model: self)
        _ = saveFile(name: "what-goes-where.pdf", types: [.pdf], data: doc)
    }

    /// Everything for the session in one folder: PDF report plus raw measurement files.
    func exportAllToSessionFolder() {
        guard let st = ensureStore() else { return }
        for (_, m) in measurements { _ = try? st.saveMeasurement(m, tag: "export") }
        exportTuningReport(auto: true)
        try? Data(SettingsTable.csv(settingsTableRows).utf8).write(to: st.folder.appendingPathComponent("reports/settings-table.csv"))
        if let d = try? dspLayout.withSettings(currentSettings, assignments: rig.outputAssignmentTable).jsonData() {
            try? d.write(to: st.folder.appendingPathComponent("reports/dsp-layout-with-settings.json"))
        }
        try? Data(ReportBuilder.wiringReport(model: self)).write(to: st.folder.appendingPathComponent("reports/what-goes-where.pdf"))
        saveSession()
        NSWorkspace.shared.activateFileViewerSelecting([st.folder])
        banner(.success, "Exported", "Report, settings table, layout and raw measurements are in the session folder.")
    }
}
