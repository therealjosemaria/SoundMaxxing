import Accelerate
import AVFoundation
import CoreAudio
import Foundation

// Precise timing and Surround (equal loudness) with the microphone.
//
// The microphone is used only while one of these runs, and only when the person allows it (once, or
// always; see `AppModel.withMicrophone`). It's recorded inside the capture (never started on its own:
// on macOS 26.6 that froze the audio service) and the capture goes back to having no microphone as soon
// as the listening ends.

/// Samples for a test sound, kept outside Swift arrays so the audio thread can read them freely.
final class TestSound {
    let samples: UnsafeMutablePointer<Float>
    let count: Int

    init(_ values: [Float]) {
        count = values.count
        samples = .allocate(capacity: max(count, 1))
        samples.initialize(from: values, count: count)
    }

    deinit { samples.deallocate() }

    /// A 30 ms Hann-windowed sweep from 800 Hz to 8 kHz: easy to find even when quiet.
    static func chirp(rate: Double) -> [Float] {
        let length = Int(0.030 * rate)
        return (0..<length).map { n in
            let t = Double(n) / rate, span = Double(length) / rate
            let phase = 2 * Double.pi * (800 * t + (8000 - 800) / (2 * span) * t * t)
            return Float(sin(phase) * 0.5 * (1 - cos(2 * Double.pi * Double(n) / Double(length - 1))))
        }
    }

    /// Pink noise (soft, like steady rain) with 20 ms fades, at `rmsDb` dB below full scale.
    static func pinkNoise(rate: Double, seconds: Double, rmsDb: Double) -> [Float] {
        let count = Int(seconds * rate)
        var state: UInt32 = 0x2545F491
        var b0 = 0.0, b1 = 0.0, b2 = 0.0
        var values = [Float](repeating: 0, count: count)
        for i in 0..<count {
            state = state &* 1_664_525 &+ 1_013_904_223
            let white = Double(state >> 8) / Double(1 << 24) * 2 - 1
            b0 = 0.99765 * b0 + white * 0.0990460  // Paul Kellet's economy pink filter
            b1 = 0.96300 * b1 + white * 0.2965164
            b2 = 0.57000 * b2 + white * 1.0526913
            values[i] = Float(b0 + b1 + b2 + white * 0.1848)
        }
        let rms = (values.reduce(0) { $0 + Double($1 * $1) } / Double(max(count, 1))).squareRoot()
        let scale = Float(pow(10, rmsDb / 20) / max(rms, 1e-9))
        let fade = Int(0.02 * rate)
        for i in 0..<count {
            values[i] *= scale * Float(min(1, Double(min(i, count - 1 - i)) / Double(max(fade, 1))))
        }
        return values
    }
}

/// The microphone used for listening.
enum Microphone {
    /// The built-in microphone sits at a fixed spot; otherwise the default input.
    static func uid() -> String? {
        if Audio.device(uid: "BuiltInMicrophoneDevice") != nil { return "BuiltInMicrophoneDevice" }
        let input = Audio.value(Audio.system, kAudioHardwarePropertyDefaultInputDevice, or: AudioObjectID(kAudioObjectUnknown))
        return input == kAudioObjectUnknown ? nil : Audio.uid(of: input)
    }

    /// Whether macOS lets SoundMaxxing use the microphone, asking the first time. Calls back on the main queue.
    static func requestAccess(_ completion: @escaping (Bool) -> Void) {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: completion(true)
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .audio) { granted in DispatchQueue.main.async { completion(granted) } }
        default: completion(false)
        }
    }

    static var isAuthorized: Bool { AVCaptureDevice.authorizationStatus(for: .audio) == .authorized }
}

/// Finds a test chirp in a recording with a matched filter.
enum ChirpFinder {
    /// Where the chirp starts in `samples` (ms from the first sample), and how clearly it stands out.
    static func find(in samples: [Float], rate: Double) -> (ms: Double, clarity: Double)? {
        let reference = TestSound.chirp(rate: rate)
        let window = samples.count - reference.count
        guard window > 16 else { return nil }
        var correlation = [Float](repeating: 0, count: window)
        vDSP_conv(samples, 1, reference, 1, &correlation, 1, vDSP_Length(window), vDSP_Length(reference.count))
        var magnitudes = correlation.map { abs($0) }
        var peak: Float = 0
        var index: vDSP_Length = 0
        vDSP_maxvi(&magnitudes, 1, &peak, &index, vDSP_Length(window))
        magnitudes.sort()
        let typical = max(magnitudes[window / 2], 1e-12)
        return (Double(index) / rate * 1000, Double(peak / typical))
    }
}

/// Loudness of a recording in the band people judge loudness by (300 Hz to 6 kHz), in dB.
enum Loudness {
    static func bandDb(_ samples: [Float], rate: Double, band: ClosedRange<Double> = 300...6000) -> Double {
        var n = 1
        while n < samples.count { n <<= 1 }
        guard let dft = try? vDSP.DiscreteFourierTransform(count: n, direction: .forward, transformType: .complexComplex, ofType: Float.self)
        else { return -120 }
        var re = samples
        re.append(contentsOf: repeatElement(0, count: n - samples.count))
        let im = [Float](repeating: 0, count: n)
        var outRe = [Float](repeating: 0, count: n), outIm = [Float](repeating: 0, count: n)
        dft.transform(inputReal: re, inputImaginary: im, outputReal: &outRe, outputImaginary: &outIm)
        let binHz = rate / Double(n)
        var energy = 0.0
        for k in 1..<(n / 2) where band.contains(Double(k) * binHz) {
            energy += Double(outRe[k] * outRe[k] + outIm[k] * outIm[k])
        }
        return 10 * log10(max(energy / Double(samples.count), 1e-30))
    }
}

enum ListenError: LocalizedError {
    case notOn, noMicrophone, busy, nothingToDo
    case audio(String)

    var errorDescription: String? {
        switch self {
        case .notOn: return "Turn on Multi-Speaker first."
        case .noMicrophone: return "This Mac has no microphone."
        case .busy: return "Already listening."
        case .nothingToDo: return "Play on at least two speakers first."
        case .audio(let detail): return "macOS couldn't start the microphone (\(detail))."
        }
    }
}

extension MultiSpeaker {
    /// One device being listened to: a Mac speaker or an iPhone or iPad.
    fileprivate enum Target {
        case speaker(String, DeviceOutput)
        case page(WebSpeaker)

        var id: String {
            switch self {
            case .speaker(let uid, _): return uid
            case .page(let page): return page.id
            }
        }
        var name: String {
            switch self {
            case .speaker(_, let output): return Audio.name(of: output.device) ?? output.uid
            case .page(let page): return page.name
            }
        }
    }

    /// Devices playing right now, the Mac's own speakers first (they're the steadiest reference). Muted ones
    /// stay silent: no test sounds on them.
    fileprivate func playingTargets() -> [Target] {
        let ticked = Set(Settings.tickedPages), muted = Settings.muted
        let speakers = engine.outputs.filter { !muted.contains($0.key) }
            .sorted { a, b in (a.key == "BuiltInSpeakerDevice" ? 0 : 1, a.key) < (b.key == "BuiltInSpeakerDevice" ? 0 : 1, b.key) }
            .map { Target.speaker($0.key, $0.value) }
        let pages = server.speakers.filter { ticked.contains($0.id) && !muted.contains($0.id) && !wifi.isPaused($0.id)
            && ($0.stats["soundRunning"] ?? 0) > 0 && ($0.stats["ageMs"] ?? 1e9) < 6000 }
            .map { Target.page($0) }
        return speakers + pages
    }

    /// Starts recording the microphone inside the capture and silences the music; `body` runs; then the
    /// microphone is turned off again, whatever happens. Blocks: call it on a background thread (not the
    /// main queue, and not MultiSpeaker's: its steps run there).
    fileprivate func listening<T>(_ body: (TimedRing) throws -> T) throws -> T {
        guard let micUID = Microphone.uid() else { throw ListenError.noMicrophone }
        guard beginListening() else { throw ListenError.busy }
        defer { endListening() }
        do {
            try onQueue { try self.hushed { try self.engine.restartCapture(clockUID: micUID, withMicrophone: true) } }
        } catch {
            throw ListenError.audio(error.localizedDescription)
        }
        Thread.sleep(forTimeInterval: 0.35)  // the microphone starts and the room goes quiet
        return try body(engine.capture.microphone)
    }

    /// Restarting the capture lets go of the apps' sound for a moment, and it would come out of the Mac's
    /// own output directly, undelayed. So that output is muted for the moment it takes.
    func hushed<T>(_ body: () throws -> T) rethrows -> T {
        let device = Audio.defaultOutput
        // The lip-sync output plays nothing itself: nothing can come out of it.
        if Audio.uid(of: device) == LipSyncOutput.deviceUID { return try body() }
        let wasMuted = Audio.isMuted(device)
        if !wasMuted { Audio.setMute(device, true) }
        defer {
            if !wasMuted {
                // Let the new capture take hold (its first sound) before letting sound through again.
                let deadline = Date().addingTimeInterval(0.5)
                while engine.capture.isRunning && !engine.capture.isFlowing && Date() < deadline {
                    Thread.sleep(forTimeInterval: 0.01)
                }
                Thread.sleep(forTimeInterval: 0.03)
                Audio.setMute(device, false)
            }
        }
        return try body()
    }

    private func beginListening() -> Bool {
        onQueue {
            guard !self.isListening else { return false }
            self.isListening = true
            self.engine.musicMuted = true
            self.pushPageSettings()
            DispatchQueue.main.async { self.onListeningChanged?(true) }
            return true
        }
    }

    private func endListening() {
        onQueue {
            if let clock = self.captureClockForListening() { self.hushed { try? self.engine.restartCapture(clockUID: clock, withMicrophone: false) } }
            self.engine.musicMuted = false
            self.isListening = false
            self.pushPageSettings()
            DispatchQueue.main.async { self.onListeningChanged?(false) }
        }
    }

    // MARK: Timing

    /// The earliest an iPhone's or iPad's sound can come out after the moment its browser says it hands
    /// the sound over (ms): zero, less a margin for measuring error.
    static let earliestPageMs = -20.0

    /// Whether an iPhone or iPad, timed with `hiddenMs` and heard `lateMs` after the reference, could
    /// really have played then: its whole delay after its browser's timestamps can't be below zero.
    static func possiblePageReading(hiddenMs: Double, lateMs: Double) -> Bool { hiddenMs + lateMs >= earliestPageMs }

    /// Lines up devices with the microphone: each one, and one reference, plays a quiet click 250 ms
    /// apart; the microphone hears when each arrives, and each device is corrected by how far it was from
    /// the reference. `ids` limits it to those devices (nil: everything playing). About a second.
    /// Blocks: call it on a background thread. Returns a line per device.
    func listenSync(ids: [String]? = nil) throws -> [String] {
        guard onQueue({ self.wakeIfResting(); return self.isPlaying }) else { throw ListenError.notOn }
        let all = onQueue { self.playingTargets() }
        guard all.count >= 2 else { throw ListenError.nothingToDo }
        let reference = all.first { ids == nil || !ids!.contains($0.id) } ?? all[0]
        let targets = all.filter { $0.id != reference.id && (ids == nil || ids!.contains($0.id)) }
        guard !targets.isEmpty else { throw ListenError.nothingToDo }
        let hidden = onQueue { self.currentHiddenMs() }

        let found: [String: Double] = try listening { mic in
            var results: [String: Double] = [:]
            // First tight (250 ms apart, expecting each within -80..+170 ms of plan); anything unheard gets
            // a wider, slightly louder try.
            for (spacing, before, after, level) in [(250.0, 80.0, 170.0, 0.05), (600.0, 250.0, 350.0, 0.12)] {
                let pending = ([reference] + targets).filter { results[$0.id] == nil }
                guard !pending.isEmpty, pending.contains(where: { $0.id == reference.id }) || results[reference.id] != nil else { break }
                let round = try self.clickRound(pending, mic: mic, hidden: hidden, spacing: spacing, before: before, after: after, level: level)
                for (id, ms) in round { results[id] = ms }
                if targets.allSatisfy({ results[$0.id] != nil }) && results[reference.id] != nil { break }
            }
            return results
        }

        guard let referenceMs = found[reference.id] else { return ["\(reference.name): couldn't hear it"] }
        var lines: [String] = []
        var corrections: [String: Double] = [:]
        for target in targets {
            guard let ms = found[target.id] else { lines.append("\(target.name): couldn't hear it"); continue }
            let late = ms - referenceMs  // > 0: heard late, so it needs feeding earlier
            // An iPhone or iPad can't play before its browser hands its sound over, so a reading that says it
            // did came while its clock reading was off: an iPhone that Safari held back in the background read
            // 107 ms early, twice, and in time once it had caught up. Applying that put it 107 ms ahead.
            if case .page = target, !Self.possiblePageReading(hiddenMs: hidden[target.id] ?? 0, lateMs: late) {
                lines.append("\(target.name): couldn't time it, left as it was")
                continue
            }
            corrections[target.id] = late
            lines.append(String(format: "%@: %@", target.name, abs(late) < 2 ? "in time" : String(format: "moved %.0f ms %@", abs(late), late > 0 ? "earlier" : "later")))
        }
        onQueue { self.applyMeasured(corrections) }
        return lines
    }

    /// One round of clicks, `spacing` ms apart. Returns when each was heard relative to its plan (ms).
    private func clickRound(_ targets: [Target], mic: TimedRing, hidden: [String: Double],
                            spacing: Double, before: Double, after: Double, level: Double) throws -> [String: Double] {
        let slowest = onQueue { self.engine.outputs.values.map { $0.latencyTicks / HostTicks.perMs }.max() ?? 0 }
        let start = HostClock.nowMs + max(slowest, 120) + 150
        var plan: [(Target, Double)] = []
        for (slot, target) in targets.enumerated() {
            let atMs = start + Double(slot) * spacing
            plan.append((target, atMs))
            switch target {
            case .speaker(let uid, let output):
                // Test sounds skip the software volume but not the speaker's own: make up for that, so the
                // click is equally quiet in the room at any volume setting.
                let own = onQueue { self.ownVolumeDb(of: uid) }
                let gain = min(0.5, level * pow(10, -own / 20))
                output.schedule(TestSound(TestSound.chirp(rate: output.rate)), atMs: atMs, gain: Float(gain))
            case .page(let page):
                // A page plays it when it would play music captured then: early by its own hidden delay.
                server.sendTestSound(to: page.id, kind: "chirp", atMs: atMs - (hidden[page.id] ?? 0), gain: level * 2)
            }
        }
        Thread.sleep(forTimeInterval: max(0, (plan.last!.1 + after + 80 - HostClock.nowMs) / 1000))
        guard let rate = mic.currentRate else { throw ListenError.audio("the microphone didn't record") }
        var heard: [String: Double] = [:]
        for (target, atMs) in plan {
            guard let samples = mic.read(fromMs: atMs - before, count: Int((before + after) / 1000 * rate)),
                  let hit = ChirpFinder.find(in: samples, rate: rate), hit.clarity >= 8 else { continue }
            heard[target.id] = hit.ms - before
        }
        return heard
    }

    // MARK: Surround (equal loudness)

    /// Plays soft pink noise on each playing device in turn, measures how loud each is at the Mac's
    /// microphone, and sets the sliders so they're equally loud there: it sounds like one room-filling
    /// system, with no speaker standing out. Then checks once and fine-tunes. Blocks: call it on a
    /// background thread. Returns a line per device.
    func surroundBalance() throws -> [String] {
        guard onQueue({ self.wakeIfResting(); return self.isPlaying }) else { throw ListenError.notOn }
        let targets = onQueue { self.playingTargets() }
        guard targets.count >= 2 else { throw ListenError.nothingToDo }
        let hidden = onQueue { self.currentHiddenMs() }
        let builtIn = Set(Audio.outputDevices().filter { $0.transport == kAudioDeviceTransportTypeBuiltIn }.map(\.uid))
        let before = onQueue { targets.map { self.musicDb(of: $0.id) } }

        return try listening { mic in
            // Each device's loudness with music at its slider (dB, comparable between devices).
            func measure() throws -> [String: Double] {
                guard let rate = mic.currentRate else { throw ListenError.audio("the microphone didn't record") }
                let room = mic.read(fromMs: HostClock.nowMs - 330, count: Int(0.3 * rate)).map { Loudness.bandDb($0, rate: rate) } ?? -120
                let own = onQueue { Dictionary(uniqueKeysWithValues: targets.map { ($0.id, self.ownVolumeDb(of: $0.id)) }) }
                let slowest = onQueue { self.engine.outputs.values.map { $0.latencyTicks / HostTicks.perMs }.max() ?? 0 }
                let start = HostClock.nowMs + max(slowest, 120) + 200
                var plan: [(Target, Double, Double)] = []
                for (slot, target) in targets.enumerated() {
                    let atMs = start + Double(slot) * 800
                    // Quiet: -30 dBFS noise, 10 dB lower still. The volume-keys device has its volume in
                    // hardware already, so it gets up to that back in software, to be heard as well.
                    // The speaker's own volume (the volume keys' speaker, or one whose own volume follows them)
                    // already turns it down: it gets up to that back in software, to be heard as well.
                    let ownDb = own[target.id] ?? 0
                    let digital = min(0, max(-10 - ownDb, -10))
                    plan.append((target, atMs, digital + ownDb))
                    switch target {
                    case .speaker(_, let output):
                        output.schedule(TestSound(TestSound.pinkNoise(rate: output.rate, seconds: 0.6, rmsDb: -30)), atMs: atMs, gain: Float(MultiSpeaker.gain(db: digital)))
                    case .page(let page):
                        server.sendTestSound(to: page.id, kind: "noise", atMs: atMs - (hidden[page.id] ?? 0), gain: Double(MultiSpeaker.gain(db: digital)))
                    }
                }
                Thread.sleep(forTimeInterval: max(0, (plan.last!.1 + 750 - HostClock.nowMs) / 1000))
                var heard: [String: Double] = [:]
                for (target, atMs, applied) in plan {
                    guard let samples = mic.read(fromMs: atMs + 120, count: Int(0.4 * rate)) else { continue }
                    let measured = Loudness.bandDb(samples, rate: rate)
                    guard measured > room + 8 else { continue }
                    let music = onQueue { self.musicDb(of: target.id) }
                    var loudness = 10 * log10(max(pow(10, measured / 10) - pow(10, room / 10), 1e-30))
                    loudness += -applied + (music.isFinite ? music : -MultiSpeaker.trimRangeDb)
                    // The Mac's own speakers are a hand's width from its microphone but about half a metre
                    // from you: they measure about 9 dB louder than you hear them.
                    if builtIn.contains(target.id) { loudness -= 9 }
                    heard[target.id] = loudness
                }
                return heard
            }

            var unheard: [String] = []
            var spread = Double.infinity
            for pass in 0..<2 {
                let heard = try measure()
                unheard = targets.filter { heard[$0.id] == nil }.map(\.name)
                guard heard.count >= 2 else { break }
                let values = heard.values.sorted()
                spread = values.last! - values.first!
                if pass == 1 && spread <= 1.5 { break }
                // Everyone matches the quietest device, unless it's far quieter than the rest: then it stays
                // at full and the others meet 12 dB below the middle one.
                let goal = max(values.first!, values[values.count / 2] - 12)
                onQueue {
                    for (id, loudness) in heard {
                        let music = self.musicDb(of: id)
                        self.setMusicDb(id, (music.isFinite ? music : -MultiSpeaker.trimRangeDb) + (goal - loudness))
                    }
                    self.applyGainsNow()
                }
            }
            return onQueue {
                targets.enumerated().map { index, target in
                    if unheard.contains(target.name) { return "\(target.name): couldn't hear it" }
                    let change = self.musicDb(of: target.id) - before[index]
                    let finite = change.isFinite ? change : 0
                    return abs(finite) < 0.5 ? "\(target.name): unchanged" : String(format: "%@: %@ %.0f dB", target.name, finite < 0 ? "down" : "up", abs(finite))
                }
            }
        }
    }
}

