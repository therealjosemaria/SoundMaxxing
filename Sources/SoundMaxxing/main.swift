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

SoundMaxxingApp.main()
