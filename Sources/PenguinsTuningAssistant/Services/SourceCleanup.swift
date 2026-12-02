import Foundation
import AppKit

/// After a friend builds the app with "Create to Install.command", the first successful launch removes the local
/// build source folder (his decision). Safety rules (handout §3 suggestions):
///  - only if the app was built by that script (it writes build-origin.json into the app bundle),
///  - only the exact folder the build used, and only if it still holds the matching marker file,
///  - never if the running app lives inside that folder,
///  - moved to the Trash (recoverable), never touching the app, user data or sessions,
///  - shown to the user and written to the log.
/// The source stays on GitHub, so GPL source availability is kept.
enum SourceCleanup {
    struct Origin: Codable { var sourceFolder: String; var marker: String; var builtAt: String? }

    static func pendingFolder() -> (URL, Origin)? {
        guard let url = Bundle.main.url(forResource: "build-origin", withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let origin = try? JSONDecoder().decode(Origin.self, from: data) else { return nil }
        let key = "sourceCleanupDone-\(origin.marker)"
        if UserDefaults.standard.bool(forKey: key) { return nil }
        let folder = URL(fileURLWithPath: origin.sourceFolder).standardizedFileURL
        let appPath = Bundle.main.bundleURL.standardizedFileURL.path
        guard !appPath.hasPrefix(folder.path + "/") else { return nil }
        let markerURL = folder.appendingPathComponent(".penguins-source-root")
        guard let m = try? String(contentsOf: markerURL, encoding: .utf8), m.trimmingCharacters(in: .whitespacesAndNewlines) == origin.marker else {
            UserDefaults.standard.set(true, forKey: key)
            return nil
        }
        // The folder must look like this project (Package.swift + Sources) before anything is moved.
        let fm = FileManager.default
        // Never offer to trash a git checkout: that is a developer's working copy, not a one-time download.
        if fm.fileExists(atPath: folder.appendingPathComponent(".git").path) {
            UserDefaults.standard.set(true, forKey: key)
            return nil
        }
        guard fm.fileExists(atPath: folder.appendingPathComponent("Package.swift").path),
              fm.fileExists(atPath: folder.appendingPathComponent("Sources/TuningCore").path) else { return nil }
        return (folder, origin)
    }

    /// Moves the source folder to the Trash. Returns a message for the banner and log.
    static func moveToTrash(_ folder: URL, origin: Origin) -> String {
        UserDefaults.standard.set(true, forKey: "sourceCleanupDone-\(origin.marker)")
        do {
            var out: NSURL?
            try FileManager.default.trashItem(at: folder, resultingItemURL: &out)
            return "Moved the build source folder to the Trash: \(folder.path). The source is still on GitHub."
        } catch {
            return "Could not move the source folder (\(error.localizedDescription)). You can delete it yourself: \(folder.path)"
        }
    }

    static func keep(origin: Origin) {
        UserDefaults.standard.set(true, forKey: "sourceCleanupDone-\(origin.marker)")
    }
}
