import SwiftUI
import AppKit
import TuningCore

@main
enum Launcher {
    static func main() {
        let args = CommandLine.arguments
        if let i = args.firstIndex(of: "--render-icon"), i + 1 < args.count {
            do { try IconArt.renderIconset(to: URL(fileURLWithPath: args[i + 1])); exit(0) } catch { print(error); exit(1) }
        }
        PenguinsTuningAssistantApp.main()
    }
}

struct PenguinsTuningAssistantApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate
    @StateObject private var model = AppModel()

    var body: some Scene {
        WindowGroup(AppInfo.name) {
            RootView()
                .environmentObject(model)
                .environment(\.theme, .standard)
                .preferredColorScheme(.dark)
                .frame(minWidth: 1180, minHeight: 760)
                .onAppear { model.onLaunch() }
        }
        .windowStyle(.hiddenTitleBar)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("New Session") { model.newSession(name: "Session") }.keyboardShortcut("n")
            }
            CommandMenu("Tuning") {
                Button("Stop All Sound") { model.stopAllOutput(); model.cancelRun() }.keyboardShortcut(".", modifiers: [.command])
                Divider()
                Button("Export Report…") { model.exportTuningReport(auto: false) }.keyboardShortcut("e")
                Button("Export Everything to Session Folder") { model.exportAllToSessionFolder() }
                Divider()
                Toggle("Technical Terms", isOn: $model.technicalTerms).keyboardShortcut("t", modifiers: [.command, .option])
                Toggle("Demo Room (no gear)", isOn: $model.demoMode)
            }
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        if let icon = Bundle.main.image(forResource: "AppIcon") { NSApp.applicationIconImage = icon }
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}

extension AppModel {
    func onLaunch() {
        guard meterTimer == nil else { return }
        bootAudio()
        if let s = session.splCalibrationOffsetDB { splOffsetDB = s }
        checkForInterruptedRuns()
        if demoMode { loadDemoRig() }
        // Warn if a saved mic input shows no signal.
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { [weak self] in
            guard let self, !self.demoMode, self.audio.isRunning else { return }
            for m in self.rig.mics {
                if let ch = m.inputChannel, self.level(input: ch).rmsDBFS < -110 {
                    self.banner(.warning, "\(m.name) mic is silent", "Saved on input \(ch + 1), but no signal. Check phantom power, the cable and the gain.")
                }
            }
        }
        if let (folder, origin) = SourceCleanup.pendingFolder() {
            pendingSourceCleanup = (folder, origin)
        }
    }
}
