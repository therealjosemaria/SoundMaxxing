import AppKit

// With a command (`SoundMaxxing list`, `SoundMaxxing status`, ...) run the command-line interface.
// Without one, start the menu bar app.
let arguments = CommandLine.arguments.dropFirst().filter { !$0.hasPrefix("-psn_") }
if !arguments.isEmpty {
    exit(CLI.run(Array(arguments)))
}

// Settings saved under the app's earlier name (Speaker Sync) carry over, once.
let currentDomain = Bundle.main.bundleIdentifier ?? ""
if UserDefaults.standard.persistentDomain(forName: currentDomain) == nil,
   let earlier = UserDefaults.standard.persistentDomain(forName: "local.speakersync.SpeakerSync"), !earlier.isEmpty {
    UserDefaults.standard.setPersistentDomain(earlier, forName: currentDomain)
}

// When the menu bar is full (a MacBook's notch leaves little room), macOS hides the icons that don't fit,
// starting with the leftmost, and a newly started app's icon goes leftmost. So unless it was moved by hand
// (⌘-drag), SoundMaxxing's icon starts right next to Control Center's, where it's the last to be hidden.
// The position is how far from the screen's right edge, as macOS stores it when an icon is ⌘-dragged.
let iconPositionKey = "NSStatusItem Preferred Position Item-0"
if UserDefaults.standard.persistentDomain(forName: Bundle.main.bundleIdentifier ?? "")?[iconPositionKey] == nil {
    UserDefaults.standard.set(195, forKey: iconPositionKey)
}

SoundMaxxingApp.main()
