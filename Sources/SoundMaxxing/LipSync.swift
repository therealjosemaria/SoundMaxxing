import CoreAudio
import Foundation

/// Lip sync for video, on a Mac that has SoundMaxxing's lip-sync output (a local audio driver, not part
/// of this app). While Multi-Speaker plays, that output is the Mac's output: apps play to
/// it, it plays nothing itself, and SoundMaxxing captures their sound as always. It tells apps the shared
/// delay as its latency, the way Bluetooth headphones report theirs, so video players hold the picture
/// back to match the speakers. Without the driver nothing here does anything.
///
/// The output exists only while SoundMaxxing keeps it: a heartbeat every second. If SoundMaxxing quits
/// or crashes, it goes away within five seconds and macOS falls back to another output.
final class LipSyncOutput {
    static let bundleID = "local.speakersync.SpeakerSyncDevice"
    static let deviceUID = "SpeakerSync_Device"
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
