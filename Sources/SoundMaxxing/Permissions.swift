import Foundation

/// macOS's System Audio Recording permission, which the capture needs. macOS has no public way to check
/// or ask for it: it asks when a capture starts, and until the question is answered its sound service
/// waits, so every call SoundMaxxing made to it waited too and the panel froze. So SoundMaxxing checks
/// and asks first, through the TCC framework (the way other capture apps do), and starts the capture once
/// it's allowed. Where those functions aren't available, it behaves as before (macOS asks at the start).
enum AudioCapturePermission {
    enum Status { case allowed, denied, unknown }

    private static let tcc = dlopen("/System/Library/PrivateFrameworks/TCC.framework/Versions/A/TCC", RTLD_NOW)
    private static let service = "kTCCServiceAudioCapture" as CFString
    private typealias Preflight = @convention(c) (CFString, CFDictionary?) -> Int
    private typealias Request = @convention(c) (CFString, CFDictionary?, @convention(block) @escaping (Bool) -> Void) -> Void

    static var status: Status {
        guard let tcc, let symbol = dlsym(tcc, "TCCAccessPreflight") else { return .allowed }
        switch unsafeBitCast(symbol, to: Preflight.self)(service, nil) {
        case 0: return .allowed
        case 1: return .denied
        default: return .unknown
        }
    }

    /// Screen & System Audio Recording, in System Settings.
    static let settings = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AudioCapture")!

    /// After "Don't Allow": clears SoundMaxxing's own answer with macOS's `tccutil` (no password needed), so
    /// macOS asks again the next time. Only when the person switches Multi-Speaker on themselves, so it never
    /// nags. Whether it's no longer declined.
    static func askAgain() -> Bool {
        guard status == .denied, let id = Bundle.main.bundleIdentifier else { return status != .denied }
        let reset = Process()
        reset.executableURL = URL(fileURLWithPath: "/usr/bin/tccutil")
        reset.arguments = ["reset", "AudioCapture", id]
        reset.standardOutput = FileHandle.nullDevice
        reset.standardError = FileHandle.nullDevice
        do {
            try reset.run()
            reset.waitUntilExit()
        } catch {
            return false
        }
        return status != .denied
    }

    /// Whether macOS is asking right now.
    private(set) static var isAsking = false
    private static var waiting: [(Bool) -> Void] = []

    /// Asks (macOS shows its prompt) without waiting for the answer. Calls back on the main queue.
    static func request(_ done: @escaping (Bool) -> Void) {
        guard let tcc, let symbol = dlsym(tcc, "TCCAccessRequest") else { return done(true) }
        waiting.append(done)
        guard !isAsking else { return }
        isAsking = true
        unsafeBitCast(symbol, to: Request.self)(service, nil) { granted in
            DispatchQueue.main.async {
                isAsking = false
                let callbacks = waiting
                waiting = []
                callbacks.forEach { $0(granted) }
            }
        }
    }
}
