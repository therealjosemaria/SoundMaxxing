import CoreAudio
import Foundation

/// Lip sync for video, with SoundMaxxing's lip-sync output (the small audio driver in `Driver/`, carried
/// inside the app and installed when lip sync is turned on). While Multi-Speaker plays, that output is the
/// Mac's output: apps play to it, it plays nothing itself, and SoundMaxxing captures their sound as always.
/// It tells apps the shared delay as its latency, the way Bluetooth headphones report theirs, so video
/// players hold the picture back to match the speakers. Without the driver nothing here does anything.
///
/// The output exists only while SoundMaxxing keeps it: a heartbeat every second. If SoundMaxxing quits
/// or crashes, it goes away within five seconds and macOS falls back to another output.
final class LipSyncOutput {
    static let bundleID = "io.github.therealjosemaria.SoundMaxxing.Driver"
    static let deviceUID = "SoundMaxxing_Device"
    /// Where macOS loads it from, and the copy inside the app.
    static let installedPath = "/Library/Audio/Plug-Ins/HAL/SoundMaxxing.driver"
    static var bundledDriver: URL { Bundle.main.bundleURL.appendingPathComponent("Contents/Library/LipSync/SoundMaxxing.driver") }
    /// The first version (named Speaker Sync), on the Mac it was made on: replaced when installing.
    private static let earlierPath = "/Library/Audio/Plug-Ins/HAL/SpeakerSync.driver"
    /// From when an app's sound is due at this output to when the capture has it: measured 23.3 ms, the
    /// same every time (with the capture on this output's clock; 24.8 ms on the Mac's speakers' clock).
    static let captureOffsetMs = 23.3
    private static let presentSelector: AudioObjectPropertySelector = 0x7373_6163  // 'ssac'
    private static let latencySelector: AudioObjectPropertySelector = 0x7373_6c74  // 'sslt'

    private let queue = DispatchQueue(label: "soundmaxxing.lipsync", qos: .userInitiated)
    private var heartbeat: DispatchSourceTimer?
    private var sentLatencyMs = -1.0
    /// Wanted: Multi-Speaker is on (and lip sync isn't turned off).
    private(set) var wanted = false

    /// The driver's plug-in, if the driver is installed.
    static var plugIn: AudioObjectID? {
        var addr = Audio.address(kAudioHardwarePropertyTranslateBundleIDToPlugIn)
        var bundle = bundleID as CFString
        var id = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        let status = withUnsafeMutablePointer(to: &bundle) {
            AudioObjectGetPropertyData(Audio.system, &addr, UInt32(MemoryLayout<CFString>.size), $0, &size, &id)
        }
        return status == noErr && id != kAudioObjectUnknown ? id : nil
    }

    static var isInstalled: Bool { plugIn != nil }

    /// Whether the driver file is in place (macOS may not have loaded it yet).
    static var isOnDisk: Bool { FileManager.default.fileExists(atPath: installedPath) }

    /// Installs the driver from inside the app, with macOS's own password prompt, then restarts the Mac's
    /// sound service so it loads (the sound stops for a few seconds). Returns false if cancelled or it
    /// failed. Blocks while the prompt is up: call it off the main thread.
    static func install() -> Bool {
        guard FileManager.default.fileExists(atPath: bundledDriver.path) else { return false }
        let hal = (installedPath as NSString).deletingLastPathComponent
        let earlier = "[ \"$(/usr/bin/defaults read \(quote(earlierPath))/Contents/Info CFBundleIdentifier 2>/dev/null)\" = local.speakersync.SpeakerSyncDevice ] && rm -rf \(quote(earlierPath))"
        return runAsAdmin([
            "mkdir -p \(quote(hal))",
            "{ \(earlier); true; }",
            "rm -rf \(quote(installedPath))",
            "cp -RX \(quote(bundledDriver.path)) \(quote(installedPath))",  // -X: no "downloaded" mark on it
            "chown -R root:wheel \(quote(installedPath))",
            "killall coreaudiod",
        ], prompt: "SoundMaxxing wants to add its lip-sync output, so video waits for your speakers.")
    }

    /// Removes the driver (macOS's password prompt), then restarts the Mac's sound service.
    static func uninstall() -> Bool {
        guard isOnDisk else { return true }
        return runAsAdmin(["rm -rf \(quote(installedPath))", "killall coreaudiod"],
                          prompt: "SoundMaxxing wants to remove its lip-sync output.")
    }

    private static func quote(_ path: String) -> String { "'" + path.replacingOccurrences(of: "'", with: "'\\''") + "'" }

    private static func runAsAdmin(_ commands: [String], prompt: String) -> Bool {
        let shell = commands.joined(separator: " && ")
        let escaped = { (text: String) in text.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") }
        let source = "do shell script \"\(escaped(shell))\" with prompt \"\(escaped(prompt))\" with administrator privileges"
        var error: NSDictionary?
        NSAppleScript(source: source)?.executeAndReturnError(&error)
        return error == nil
    }

    /// The output, while it exists.
    static var device: AudioObjectID? { Audio.device(uid: deviceUID) }

    /// Shows the output and keeps it; waits up to a second for macOS to add it. Returns it, or nil.
    @discardableResult
    func turnOn() -> AudioObjectID? {
        guard let plugIn = Self.plugIn else { return nil }
        wanted = true
        Self.setNumber(plugIn, Self.presentSelector, 1)
        if heartbeat == nil {
            let timer = DispatchSource.makeTimerSource(queue: queue)
            timer.schedule(deadline: .now() + 1, repeating: 1, leeway: .milliseconds(100))
            timer.setEventHandler {
                if let plugIn = Self.plugIn { Self.setNumber(plugIn, Self.presentSelector, 1) }
            }
            timer.resume()
            heartbeat = timer
        }
        for _ in 0..<50 {
            if let device = Self.device { return device }
            Thread.sleep(forTimeInterval: 0.02)
        }
        return Self.device
    }

    /// Removes the output.
    func turnOff() {
        wanted = false
        heartbeat?.cancel()
        heartbeat = nil
        sentLatencyMs = -1
        if let plugIn = Self.plugIn { Self.setNumber(plugIn, Self.presentSelector, 0) }
    }

    /// The latency apps are told: how long after an app hands over its sound it's heard, in ms.
    func setLatency(ms: Double) {
        guard wanted, let device = Self.device else { return }
        let value = (ms * 10).rounded() / 10
        guard value != sentLatencyMs else { return }
        Self.setNumber(device, Self.latencySelector, value)
        sentLatencyMs = value
    }

    /// The output appeared again (macOS's sound service restarted): send the latency again.
    func forgetSentLatency() { sentLatencyMs = -1 }

    private static func setNumber(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector, _ value: Double) {
        var addr = Audio.address(selector)
        var number: CFTypeRef = NSNumber(value: value)
        _ = withUnsafeMutablePointer(to: &number) {
            AudioObjectSetPropertyData(object, &addr, 0, nil, UInt32(MemoryLayout<CFTypeRef>.size), $0)
        }
    }
}
