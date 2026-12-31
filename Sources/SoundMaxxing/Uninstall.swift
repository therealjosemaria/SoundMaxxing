import AppKit
import ServiceManagement

/// Removes SoundMaxxing completely: the app (to the Trash), its lip-sync driver, its Dock icon, its login
/// item, its settings, its permissions, and the source install.sh downloaded. Used by Options > Uninstall SoundMaxxing… and
/// `soundmaxxing uninstall`; uninstall.sh does the same from Terminal.
enum Uninstaller {
    /// What it removes, for the confirmation.
    static let summary = "The app, its lip-sync driver, its Dock icon, its settings and its permissions. Your speakers go back to normal."

    static func run() {
        let bundleID = Bundle.main.bundleIdentifier ?? "io.github.therealjosemaria.SoundMaxxing"
        let appURL = Bundle.main.bundleURL
        try? SMAppService.mainApp.unregister()
        _ = LipSyncOutput.uninstall()  // macOS asks for the password if the driver is installed
        removeFromDock()
        UserDefaults.standard.removePersistentDomain(forName: bundleID)
        // Also the settings from its earlier name, which a new install would otherwise bring back.
        UserDefaults.standard.removePersistentDomain(forName: "local.speakersync.SpeakerSync")
        UserDefaults.standard.synchronize()
        if let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first {
            try? FileManager.default.removeItem(at: support.appendingPathComponent("SoundMaxxing"))
        }
        // Privacy permissions (sound recording, Bluetooth, microphone): forgotten too.
        run("/usr/bin/tccutil", ["reset", "All", bundleID])
        // The app itself goes to the Trash (it can be put back from there).
        if appURL.pathExtension == "app" { try? FileManager.default.trashItem(at: appURL, resultingItemURL: nil) }
    }

    /// Takes this copy of SoundMaxxing out of the Dock (kept and recent apps), then restarts the Dock.
    private static func removeFromDock() {
        guard let dock = UserDefaults(suiteName: "com.apple.dock") else { return }
        let me = Bundle.main.bundleURL.standardizedFileURL.path
        func path(_ stored: String) -> String {
            let url = stored.hasPrefix("file://") ? URL(string: stored) : URL(fileURLWithPath: stored)
            return url?.standardizedFileURL.path ?? stored
        }
        var changed = false
        for key in ["persistent-apps", "recent-apps"] {
            guard let apps = dock.array(forKey: key) as? [[String: Any]] else { continue }
            let kept = apps.filter { app in
                let tile = app["tile-data"] as? [String: Any]
                let file = tile?["file-data"] as? [String: Any]
                return path((file?["_CFURLString"] as? String) ?? "") != me
            }
            if kept.count != apps.count {
                dock.set(kept, forKey: key)
                changed = true
            }
        }
        if changed {
            dock.synchronize()
            run("/usr/bin/killall", ["Dock"])
        }
    }

    private static func run(_ path: String, _ arguments: [String]) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try? process.run()
        process.waitUntilExit()
    }
}
