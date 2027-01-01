import CoreAudio
import Foundation

/// Remembered choices, shared by the menu bar app and the command line.
enum Settings {
    private static var store: UserDefaults { .standard }

    /// UIDs of the ticked Mac speakers.
    static var selected: [String] {
        get { store.stringArray(forKey: "selectedSpeakers") ?? [] }
        set { store.set(newValue, forKey: "selectedSpeakers") }
    }
    static var wantsActive: Bool {
        get { store.bool(forKey: "multiSpeakerActive") }
        set { store.set(newValue, forKey: "multiSpeakerActive") }
    }
    /// Timing corrections in ms: measured with the microphone, or set by hand (`soundmaxxing shift`). A Mac
    /// speaker's replaces the automatic extra delay (see `Timing`); an iPhone's or iPad's is added to the
    /// output delay its browser reports.
    static var hiddenMs: [String: Double] {
        get { store.dictionary(forKey: "hiddenLatencyMs") as? [String: Double] ?? [:] }
        set { store.set(newValue, forKey: "hiddenLatencyMs") }
    }
    /// Speakers, iPhones and iPads muted in the panel: they keep playing in time, silently, so they're
    /// back at once.
    static var muted: Set<String> {
        get { Set(store.stringArray(forKey: "mutedDevices") ?? []) }
        set { store.set(newValue.sorted(), forKey: "mutedDevices") }
    }
    /// Volume of each speaker, iPhone and iPad within Multi-Speaker (0...1).
    static var levels: [String: Double] {
        get { store.dictionary(forKey: "deviceLevels") as? [String: Double] ?? [:] }
        set { store.set(newValue, forKey: "deviceLevels") }
    }
    /// Hardware volumes of speakers SoundMaxxing turned all the way up while Multi-Speaker is on (it then sets
    /// their loudness itself, so the volume keys can scale every speaker the same way). Restored when it stops.
    static var savedHardwareVolumes: [String: Double] {
        get { store.dictionary(forKey: "savedHardwareVolumes") as? [String: Double] ?? [:] }
        set { store.set(newValue, forKey: "savedHardwareVolumes") }
    }
    /// IDs of the ticked iPhones and iPads (each browser keeps its own ID).
    static var tickedPages: [String] {
        get { store.stringArray(forKey: "tickedPages") ?? [] }
        set { store.set(newValue, forKey: "tickedPages") }
    }
    /// Each network's limit on iPhones and iPads playing at once (see `WiFiGuard`), by `NetworkIdentity`.
    static var networkLimits: [String: Int] {
        get { store.dictionary(forKey: "networkLimits") as? [String: Int] ?? [:] }
        set { store.set(newValue, forKey: "networkLimits") }
    }
    /// The Mac's Wi‑Fi signal (dBm) when each network was measured; 0 on Ethernet.
    static var networkSignals: [String: Int] {
        get { store.dictionary(forKey: "networkSignals") as? [String: Int] ?? [:] }
        set { store.set(newValue, forKey: "networkSignals") }
    }
    /// Ask before each use of the microphone (Options). Off after choosing Always Allow.
    static var askBeforeMicrophone: Bool {
        get { store.object(forKey: "askBeforeMicrophone") as? Bool ?? true }
        set { store.set(newValue, forKey: "askBeforeMicrophone") }
    }
    /// Names given to Mac speakers in the panel, by UID. macOS keeps its own name for each.
    static var speakerNames: [String: String] {
        get { store.dictionary(forKey: "speakerNames") as? [String: String] ?? [:] }
        set { store.set(newValue, forKey: "speakerNames") }
    }
    /// What SoundMaxxing calls a Mac speaker: the name given in the panel, or macOS's (`macOSName`).
    static func speakerName(_ uid: String, or macOSName: String) -> String { speakerNames[uid] ?? macOSName }
    /// Each iPhone's and iPad's name: "iPad 1", "iPhone 2" until it's renamed on the Mac.
    static var pageNames: [String: String] {
        get { store.dictionary(forKey: "pageNames") as? [String: String] ?? [:] }
        set { store.set(newValue, forKey: "pageNames") }
    }
    /// Lip sync for video, on a Mac with the lip-sync output (see `LipSyncOutput`). On unless turned off
    /// from the command line.
    static var lipSyncEnabled: Bool {
        get { store.object(forKey: "lipSyncEnabled") as? Bool ?? true }
        set { store.set(newValue, forKey: "lipSyncEnabled") }
    }
    /// The volume keys' dB while the lip-sync output is the Mac's output. Kept until Multi-Speaker stops,
    /// so it comes back at that volume if macOS's sound service restarts (macOS then resets volumes).
    static var lipSyncMasterDb: Double? {
        get { store.object(forKey: "lipSyncMasterDb") as? Double }
        set { store.set(newValue, forKey: "lipSyncMasterDb") }
    }
    /// The output the Mac used before the lip-sync output took over, to go back to.
    static var outputBeforeLipSync: String? {
        get { store.string(forKey: "outputBeforeLipSync") }
        set { store.set(newValue, forKey: "outputBeforeLipSync") }
    }
    /// Bluetooth speakers' delays measured with the microphone, with the connection each was measured on
    /// (macOS gives a speaker a new device number each time it connects).
    static var bluetoothTiming: [String: (device: AudioObjectID, ms: Double)] {
        get {
            let raw = store.dictionary(forKey: "bluetoothTiming") as? [String: [Double]] ?? [:]
            return raw.compactMapValues { $0.count == 2 ? (device: AudioObjectID($0[0]), ms: $0[1]) : nil }
        }
        set { store.set(newValue.mapValues { [Double($0.device), $0.ms] }, forKey: "bluetoothTiming") }
    }
}

/// Earlier versions used a macOS Multi-Output Device; it's removed on launch.
enum LegacyDevice {
    static func removeIfPresent() {
        guard let id = Audio.device(uid: "speakersync.multi-speaker"), Audio.isAggregate(id) else { return }
        if Audio.defaultOutput == id, let builtIn = Audio.device(uid: "BuiltInSpeakerDevice") { Audio.setDefaultOutput(builtIn) }
        AudioHardwareDestroyAggregateDevice(id)
    }
}

/// Everything the panel, the Control Center switch and the command line can do.
///
/// Timing is automatic and never uses a microphone. Every couple of seconds `maintain()` reads again what
/// each speaker, iPhone and iPad reports about its own delay, and follows any change: a Bluetooth speaker
/// reconnecting, a sample rate change, an iPad switching to Bluetooth headphones, Wi‑Fi getting slower.
///
/// Nothing runs on a timer unless it plays. Off, it waits for a click, a device or the network. On, it checks
/// timing every 2 seconds and other apps every 10 (`maintain`); volume changes arrive as notifications. When no app has
/// played for a minute it rests (`rest`): speakers and capture stop, so macOS's sound service idles and
/// the Mac can sleep, and it starts again the moment an app plays.
///
/// It all runs on its own queue (`queue`), never the main one: macOS's sound service can take a moment to
/// answer (starting a capture, a speaker connecting, macOS asking for a permission), and the panel must
/// never wait for it. Call everything here on that queue (`async`, or `onQueue` from a background
/// thread). The callbacks run on the main queue.
final class MultiSpeaker {
    static let shared = MultiSpeaker()

    private static let queueKey = DispatchSpecificKey<Bool>()
    let queue: DispatchQueue = {
        let queue = DispatchQueue(label: "soundmaxxing.engine", qos: .userInitiated)
        queue.setSpecific(key: MultiSpeaker.queueKey, value: true)
        return queue
    }()

    /// Runs `work` on the queue.
    func async(_ work: @escaping () -> Void) { queue.async(execute: work) }

    /// Runs `body` on the queue and returns what it returns (straight away if already on it). Not from the
    /// main queue, except when the app quits.
    func onQueue<T>(_ body: () throws -> T) rethrows -> T {
        if DispatchQueue.getSpecific(key: Self.queueKey) == true { return try body() }
        return try queue.sync(execute: body)
    }
    /// Extra time for Wi‑Fi hiccups, on top of what an iPhone or iPad reports it needs.
    static let wifiMarginMs = 70.0
    /// The most an iPhone's or iPad's report of the time its sound takes to arrive counts for. One that
    /// needs more is struggling (it normally needs well under 100 ms): it isn't waited for, it breaks up, and
    /// `WiFiGuard` pauses it until it can keep up again. Before, it could hold every device a second late.
    static let maxPageNeedMs = 250.0

    let server = StreamServer.shared
    let engine = PlaybackEngine()
    /// Sound converted for iPhones and iPads, one feed per sample rate they play at.
    let feeds = PageFeeds()
    /// How many iPhones and iPads can play at once on this network, and what happens when it's busy.
    let wifi = WiFiGuard()
    private(set) var problem: String?
    /// When Sync All Speakers last ran.
    private(set) var lastSync: Date?
    /// Called on the main queue after an iPhone or iPad connects, disconnects or renames itself.
    var onPagesChanged: (() -> Void)?
    /// Called on the main queue after Multi-Speaker was turned on or off from outside the panel.
    var onStateChanged: (() -> Void)?
    /// A new iPhone or iPad has paired with this code (its window can close). Called on the main queue.
    var onPaired: ((String) -> Void)?
    /// Shows a problem to the person at the Mac. Called on the main queue.
    var onProblem: ((String) -> Void)?
    /// A speaker, iPhone or iPad has just started playing (ticked on the Mac or Play on its page), so it
    /// can be lined up. Called on the main queue.
    var onDeviceStarted: ((String) -> Void)?
    /// Opens the panel as if the menu bar icon was clicked, then reports its window (for screenshots).
    /// Called on the queue; it goes to the main queue itself.
    var panelOpener: ((@escaping ([String: Any]) -> Void) -> Void)?

    private func pagesDidChange() { DispatchQueue.main.async { self.onPagesChanged?() } }
    private func stateDidChange() { DispatchQueue.main.async { self.onStateChanged?() } }
    private func show(problem: String) { DispatchQueue.main.async { self.onProblem?(problem) } }
    private func deviceDidStart(_ id: String) { DispatchQueue.main.async { self.onDeviceStarted?(id) } }

    private let lock = NSLock()
    private var masterGain: Float = 1
    private var sentPageConfig = ""
    /// Every 2 seconds while it plays (`maintain`).
    private var maintenanceTimer: DispatchSourceTimer?
    /// Waits for another app to play while it rests (see `OtherApps`).
    private lazy var otherApps = OtherApps(queue: queue)
    /// Resting: on, but with speakers and capture stopped because no app plays (see `rest`).
    private(set) var resting = false
    /// When another app was last seen playing (host ms), and when that was last checked.
    private var otherAppPlayedMs = 0.0
    private var otherAppsCheckedMs = 0.0
    /// How long nothing has to play before it rests.
    static let restAfterSeconds = 60.0
    /// The own volume of each speaker whose slider is its own volume, watched while it plays.
    private var ownVolumeWatchers: [String: Audio.VolumeObservation] = [:]
    /// What each iPhone or iPad last reported of its own output delay (ms), from its browser.
    private var reportedOutputMs: [String: Double] = [:]
    /// Devices that asked to play while the Wi‑Fi was full.
    private var waitingForRoom = Set<String>()
    /// Bluetooth speakers' delays measured with the microphone. Kept only for that connection: a
    /// Bluetooth speaker's own delay changes each time it connects. Saved, so restarting SoundMaxxing
    /// keeps them while the speaker stays connected.
    private var sessionHidden: [String: (device: AudioObjectID, ms: Double)] =
        Settings.bluetoothTiming.filter { Audio.device(uid: $0.key) == $0.value.device } {
        didSet { Settings.bluetoothTiming = sessionHidden }
    }
    /// The microphone is on (a sync or Surround is listening).
    var isListening = false
    /// Called on the main queue when the microphone turns on or off.
    var onListeningChanged: ((Bool) -> Void)?
    private var feedRates = Set<Double>()
    private let namesLock = NSLock()
    /// Each speaker's own volume scale, by UID, for the device it was read from.
    private var curves: [String: (device: AudioObjectID, curve: Audio.VolumeCurve?)] = [:]
    /// The own volume (scalar) SoundMaxxing last set on each speaker, and when.
    private var hardwareSet: [String: (scalar: Float, at: Double)] = [:]

    /// On, as the person sees it: playing, or resting until an app plays.
    var isActive: Bool { Settings.wantsActive && (engine.isRunning || resting) }
    /// Capturing and playing right now.
    var isPlaying: Bool { Settings.wantsActive && engine.isRunning }

    /// The lip-sync output, on a Mac with its driver.
    let lipSync = LipSyncOutput()
    /// Whether the lip-sync output existed at the last check (to notice it coming back).
    private var lipSyncWasPresent = false
    /// The capture couldn't run on the lip-sync output's clock: use a speaker's until Multi-Speaker
    /// starts again.
    private var lipSyncClockFailed = false
    /// When `maintain` may try starting again after a failed start (host ms).
    private var retryStartAtMs = 0.0
    /// When a Bluetooth speaker SoundMaxxing plays last shared the Mac's Bluetooth with another one that
    /// played (host ms; see `maintain`).
    private var bluetoothSharedAtMs: Double?

    // MARK: - On and off

    /// Starts serving pages and restores the last state. Call once, from the app.
    func startServing() {
        LegacyDevice.removeIfPresent()
        Self.migrateLevels()
        Self.dropStuckPageCorrections()
        UserDefaults.standard.removeObject(forKey: "hardwareTracked")  // from an earlier build
        // Devices allowed by 1.0.5 or earlier pair again with the code: their IDs went over the network in
        // the clear, so an ID alone proves nothing (see `Pairing`).
        UserDefaults.standard.removeObject(forKey: "allowedPages")
        feeds.attach(engine)
        feeds.onChunk = { chunk in StreamServer.shared.broadcast(chunk) }
        server.callbackQueue = queue
        server.nameForPage = { [weak self] id, kind in self?.assignName(id, kind: kind) ?? kind }
        server.onChange = { [weak self] in self?.pagesChanged() }
        server.onJoinRequest = { [weak self] id, name, explicit in self?.handleJoin(id, name, explicit: explicit) }
        server.onLeave = { [weak self] id in
            _ = self?.setPageTicked(id, false)
            self?.stateDidChange()
        }
        server.onPaired = { [weak self] _, _, code in
            self?.pagesDidChange()
            DispatchQueue.main.async { self?.onPaired?(code) }
        }
        server.apiHandler = { [weak self] path, query, reply in self?.handleAPI(path, query, reply) }
        server.start()
        if Settings.wantsActive {
            _ = startEngine()
            startWatching()
        } else {
            restoreHardwareVolumes()
        }
        pushPageSettings()
    }

    /// Returns an error message, or nil on success. `askAgain`: the person switched it on themselves, so after
    /// "Don't Allow" to System Audio Recording macOS asks again (see `AudioCapturePermission.askAgain`).
    func activate(askAgain: Bool = false) -> String? {
        guard !connectedSpeakers().isEmpty || !Settings.tickedPages.isEmpty else { return "Tick at least one speaker first." }
        if askAgain, AudioCapturePermission.status == .denied {
            Log.note(AudioCapturePermission.askAgain() ? "System Audio Recording was declined before: asking again"
                     : "System Audio Recording was declined before, and macOS wouldn't ask again")
        }
        Settings.wantsActive = true
        lipSyncClockFailed = false
        resting = false
        otherApps.stop()
        let error = startEngine()
        if error != nil { Settings.wantsActive = false } else { startWatching() }
        Log.note(error.map { "Multi-Speaker didn't turn on: \($0)" }
                 ?? "Multi-Speaker on: \(LogName.speakers(connectedSpeakers())); \(Settings.tickedPages.count) devices in a browser")
        pushPageSettings()
        return error
    }

    func deactivate() {
        Log.note("Multi-Speaker off")
        Settings.wantsActive = false
        stopWatching()
        releaseOutput()
        Settings.lipSyncMasterDb = nil
        lock.lock()
        engine.stop()
        lock.unlock()
        lipSync.turnOff()
        restoreHardwareVolumes()
        pushPageSettings()
    }

    /// The app is quitting: stop playing and give speakers their volume back; Multi-Speaker comes back on
    /// at the next launch if it was on.
    func prepareForQuit() {
        stopWatching()
        releaseOutput()
        Settings.lipSyncMasterDb = nil
        lock.lock()
        engine.stop()
        lock.unlock()
        lipSync.turnOff()
        restoreHardwareVolumes()
    }

    private func startEngine() -> String? {
        bluetoothSharedAtMs = nil  // speakers start afresh anyway
        // macOS's System Audio Recording permission: asked first, and the capture starts once it's
        // answered, instead of macOS's own question at the start freezing the panel meanwhile.
        switch AudioCapturePermission.status {
        case .denied:
            return EngineError.capture.localizedDescription
        case .unknown:
            problem = "Allow System Audio Recording to start."
            DispatchQueue.main.async {
                guard !AudioCapturePermission.isAsking else { return }
                AudioCapturePermission.request { [weak self] granted in
                    self?.async {
                        guard let self, Settings.wantsActive else { return }
                        self.problem = granted ? self.startEngine() : EngineError.capture.localizedDescription
                        self.stateDidChange()
                    }
                }
            }
            return nil
        case .allowed:
            break
        }
        assignStartingLevels()
        let hidden = speakerHiddenMs()
        lock.lock()
        defer { lock.unlock() }
        let outputBefore = Audio.defaultOutput
        let movedForVolume = chooseVolumeDevice()
        let lipSyncOutput = showLipSyncOutput()
        do {
            guard let clock = captureClockUID() else { throw EngineError.noClock }
            let speakers = connectedSpeakers()
            func start(_ clock: String) throws {
                if engine.isRunning {
                    // Replacing a running capture (macOS changed its sample rate, or it stalled): keep the
                    // apps' sound from coming out of the Mac undelayed meanwhile.
                    try hushed { try engine.start(speakers: speakers, hiddenMs: hidden, clockUID: clock) }
                } else {
                    try engine.start(speakers: speakers, hiddenMs: hidden, clockUID: clock)
                }
            }
            do {
                try start(clock)
            } catch where clock == LipSyncOutput.deviceUID {
                lipSyncClockFailed = true
                guard let fallback = captureClockUID() else { throw error }
                try start(fallback)
            }
            // The capture runs: only now does the Mac's output move to the lip-sync output, which plays
            // nothing itself.
            if let lipSyncOutput { switchToLipSync(lipSyncOutput) }
            manageHardwareVolumes(playing: connectedSpeakers())
            watchOwnVolumes()
            problem = nil
        } catch {
            // Leave the Mac as it was, playing through its own output: nothing captures its sound now.
            engine.stop()
            releaseOutput()
            Settings.lipSyncMasterDb = nil
            lipSync.turnOff()
            if movedForVolume, Audio.defaultOutput != outputBefore { Audio.setDefaultOutput(outputBefore) }
            restoreHardwareVolumes()
            problem = error.localizedDescription
            Log.note("start failed: \(error.localizedDescription)")
            return problem
        }
        updateDelayLocked()
        lipSync.setLatency(ms: lipSyncLatencyMs)
        Log.note("sound started: \(Int(engine.capture.rate)) Hz, shared delay \(Int(engine.delayMs.rounded())) ms, on \(LogName.speakers(engine.outputs.keys))")
        loggedDelayMs = engine.delayMs
        return nil
    }

    // MARK: - Lip sync

    /// While Multi-Speaker plays, the lip-sync output (if this Mac has it) becomes the Mac's output, at the
    /// volume the Mac had: its volume scale is the Mac's own speakers', so the volume stays put. First it's
    /// only shown, so the capture can run on its clock; `startEngine` makes it the Mac's output once the
    /// capture runs.
    private func showLipSyncOutput() -> AudioObjectID? {
        guard Settings.lipSyncEnabled, LipSyncOutput.isInstalled else { return nil }
        let current = Audio.defaultOutput
        // Already the Mac's output (SoundMaxxing restarted within seconds): it's kept.
        if Audio.uid(of: current) != LipSyncOutput.deviceUID, let uid = Audio.uid(of: current), !Audio.isAggregate(current) {
            Settings.outputBeforeLipSync = uid
        }
        guard let output = lipSync.turnOn() else { return nil }
        lipSyncWasPresent = true
        return output
    }

    /// Makes the lip-sync output the Mac's output, at the volume (and mute) the Mac's output had, or
    /// after a restart of macOS's sound service, at the volume it had itself.
    private func switchToLipSync(_ output: AudioObjectID) {
        let current = Audio.defaultOutput
        guard current != output else { return }
        if let db = Settings.lipSyncMasterDb {
            Audio.setMute(output, false)
            Audio.setDecibels(output, db)
        } else if let db = Audio.currentDecibels(of: current) {
            Audio.setMute(output, !db.isFinite)
            if db.isFinite { Audio.setDecibels(output, db) }
        }
        Audio.setDefaultOutput(output)
    }

    /// Gives the Mac its output back (the one it had, at the lip-sync output's volume when it's the Mac's
    /// own speakers, whose scale is the same). The lip-sync output itself goes once the capture stops.
    private func releaseOutput() {
        guard lipSync.wanted, let output = LipSyncOutput.device, Audio.defaultOutput == output else { return }
        let back = Settings.outputBeforeLipSync.flatMap(Audio.device(uid:)) ?? Audio.device(uid: "BuiltInSpeakerDevice")
        guard let back else { return }
        if Audio.value(back, kAudioDevicePropertyTransportType, or: UInt32(0)) == kAudioDeviceTransportTypeBuiltIn,
           let db = Audio.currentDecibels(of: output) {
            Audio.setMute(back, !db.isFinite)
            if db.isFinite { Audio.setDecibels(back, db) }
        }
        Audio.setDefaultOutput(back)
    }

    /// Turns lip sync on or off (command line only; it's on by default where the driver is installed).
    func setLipSync(_ on: Bool) {
        Settings.lipSyncEnabled = on
        wakeIfResting()
        guard isPlaying else { return on ? () : lipSync.turnOff() }
        if on {
            _ = startEngine()
        } else {
            // Hand the output back, move the capture to a real speaker's clock, then remove the output.
            releaseOutput()
            Settings.lipSyncMasterDb = nil
            _ = startEngine()
            lipSync.turnOff()
        }
        applyGains()
    }

    /// What apps are told: they hand over sound that's heard one shared delay after it's captured.
    var lipSyncLatencyMs: Double { engine.delayMs + LipSyncOutput.captureOffsetMs }

    /// Every couple of seconds: bring the lip-sync output back as the Mac's output if macOS's sound
    /// service restarted (it comes back on its own), and keep its latency current.
    private func maintainLipSync() {
        guard lipSync.wanted else { return }
        let output = LipSyncOutput.device
        if let output, !lipSyncWasPresent {
            lipSync.forgetSentLatency()
            switchToLipSync(output)
        }
        lipSyncWasPresent = output != nil
        lipSync.setLatency(ms: lipSyncLatencyMs)
    }

    /// The speaker whose own volume carries the volume keys: the default output, or while the lip-sync
    /// output is the default, the Mac's own speakers (they take its volume exactly: the same scale).
    private func keysSpeaker(_ masterUID: String?) -> String? {
        guard masterUID == LipSyncOutput.deviceUID else { return masterUID }
        return engine.outputs.first { _, output in
            Audio.value(output.device, kAudioDevicePropertyTransportType, or: UInt32(0)) == kAudioDeviceTransportTypeBuiltIn
                && curve(for: output.uid, output.device) != nil
        }?.key
    }

    /// The volume keys' dB applied in a speaker's own volume (the Mac's own speakers, while the lip-sync
    /// output is the default); muted below its range.
    private func follow(_ uid: String, _ device: AudioObjectID, db: Double) {
        guard let curve = curve(for: uid, device) else { return }
        let mute = !db.isFinite || db < curve.minDb
        if mute != Audio.isMuted(device) { Audio.setMute(device, mute) }
        guard !mute, let current = Audio.currentDecibels(of: device), current.isFinite else { return }
        let wanted = min(curve.maxDb, db)
        if abs(current - wanted) > 0.05 { Audio.setDecibels(device, wanted) }
    }

    /// The volume keys change the default output's volume, and SoundMaxxing applies that to every speaker.
    /// So the default output must have a volume control (not an HDMI display, not a combined device).
    /// Returns whether it moved the Mac's output.
    @discardableResult
    private func chooseVolumeDevice() -> Bool {
        let current = Audio.defaultOutput
        guard Audio.isAggregate(current) || Audio.volume(of: current) == nil else { return false }
        let candidates = ["BuiltInSpeakerDevice"] + Settings.selected + Audio.outputDevices().map(\.uid)
        if let pick = candidates.compactMap(Audio.device(uid:)).first(where: { !Audio.isAggregate($0) && Audio.volume(of: $0) != nil }) {
            return Audio.setDefaultOutput(pick)
        }
        return false
    }

    /// A steady output to pace the capture (its clock only paces it; timing comes from the host clock).
    /// It must have no inputs, or the capture would start its microphone.
    private func captureClockUID() -> String? {
        // The lip-sync output, while it's the Mac's output: the apps, the capture and its clock are then
        // all one clock, so nothing converts their sound before SoundMaxxing does.
        if Settings.lipSyncEnabled, lipSync.wanted, !lipSyncClockFailed, LipSyncOutput.device != nil { return LipSyncOutput.deviceUID }
        let devices = Audio.outputDevices().filter(\.isOutputOnly)
        return devices.first { $0.uid == "BuiltInSpeakerDevice" }?.uid
            ?? devices.first { $0.transport == kAudioDeviceTransportTypeBuiltIn }?.uid
            ?? devices.first?.uid
    }

    private func connectedSpeakers() -> [String] { Settings.selected.filter { Audio.device(uid: $0) != nil } }

    /// While SoundMaxxing plays a speaker other than the one the volume keys control, it sets that
    /// speaker's loudness itself, so every speaker follows the volume keys by the same number of dB. It
    /// remembers the speaker's own volume first and gives it back when the speaker stops playing.
    ///
    /// A speaker whose own volume macOS can set and read in dB (a Bluetooth speaker like the JBL) uses it
    /// for its slider: its slider is its own volume, so the panel and the speaker's own buttons stay in step,
    /// its full range is there (all the way right is its normal maximum), and the balance between speakers
    /// is set in the speaker itself, at full digital level. The volume keys then turn every speaker down by
    /// the same number of dB in software, so the balance holds at any volume. A speaker without its own
    /// volume (most monitors) gets full volume, and software does both.
    ///
    /// (An earlier build set such a speaker's own volume to follow the keys too, from macOS's model of its
    /// volume scale. Speakers don't follow that model closely: the JBL went silent with its slider only a
    /// quarter of the way down, couldn't reach its normal maximum, and undid its own buttons.)
    private func manageHardwareVolumes(playing: [String]) {
        var saved = Settings.savedHardwareVolumes
        let masterUID = Audio.uid(of: Audio.defaultOutput)
        let keysUID = keysSpeaker(masterUID)
        let keep = Set(playing.filter { $0 != masterUID && $0 != keysUID })
        for (uid, volume) in saved where !keep.contains(uid) {
            if let device = Audio.device(uid: uid) { Audio.setVolume(of: device, to: Float(volume)) }
            saved[uid] = nil
            hardwareSet[uid] = nil
        }
        for uid in keep where saved[uid] == nil {
            guard let device = Audio.device(uid: uid), let volume = Audio.volume(of: device) else { continue }
            saved[uid] = Double(volume)
            if curve(for: uid, device) == nil { Audio.setVolume(of: device, to: 1) }
        }
        Settings.savedHardwareVolumes = saved
    }

    private func curve(for uid: String, _ device: AudioObjectID) -> Audio.VolumeCurve? {
        if let cached = curves[uid], cached.device == device { return cached.curve }
        let curve = Audio.volumeCurve(of: device)
        curves[uid] = (device, curve)
        return curve
    }

    /// For a speaker whose slider is its own volume (see `manageHardwareVolumes`): sets its own volume
    /// from its slider, or, when its own buttons were pressed, moves the slider to match. Returns false
    /// for other speakers.
    private func sliderIsOwnVolume(_ uid: String, _ device: AudioObjectID, level: inout Double) -> Bool {
        guard Settings.savedHardwareVolumes[uid] != nil, curve(for: uid, device) != nil, let current = Audio.volume(of: device) else { return false }
        let now = HostClock.nowMs
        if let set = hardwareSet[uid] {
            if abs(current - set.scalar) > 0.02, now - set.at > 1500 {
                // Its own buttons were pressed: the slider follows them.
                level = Double(current)
                storeLevel(uid, level)
                hardwareSet[uid] = (current, now)
                return true
            }
        } else {
            hardwareSet[uid] = (current, 0)
        }
        let wanted: Float = level <= 0.001 ? 0 : max(1 / 127, min(1, Float(level)))
        if abs(wanted - hardwareSet[uid]!.scalar) > 0.006 {
            Audio.setVolume(of: device, to: wanted)
            hardwareSet[uid] = (wanted, now)
        }
        return true
    }

    /// Whether a speaker's slider is its own volume.
    private func usesOwnVolume(_ id: String) -> Bool {
        guard Settings.savedHardwareVolumes[id] != nil, let output = engine.outputs[id] else { return false }
        return curve(for: id, output.device) != nil
    }

    /// A device's loudness from its slider, in dB before the volume keys (for Surround).
    func musicDb(of id: String) -> Double {
        let value = level(of: id)
        guard value > 0.001 else { return -.infinity }
        if usesOwnVolume(id), let output = engine.outputs[id], let curve = curve(for: id, output.device) {
            return curve.db(forScalar: Float(value)) ?? 0
        }
        return Self.db(forLevel: value)
    }

    /// Sets a device's slider for a loudness in dB before the volume keys (for Surround). Stored only;
    /// call `applyGainsNow` after.
    func setMusicDb(_ id: String, _ db: Double) {
        if usesOwnVolume(id), let output = engine.outputs[id], let curve = curve(for: id, output.device) {
            storeLevel(id, Double(max(1 / 127, curve.scalar(forDb: min(curve.maxDb, db)) ?? 1)))
        } else {
            storeLevel(id, Self.level(forDb: min(0, db)))
        }
    }

    private func storeLevel(_ id: String, _ value: Double) {
        var levels = Settings.levels
        levels[id] = max(0, min(1, value))
        Settings.levels = levels
    }

    /// What a speaker's own volume does now, in dB (0 when software does it all). For test sounds, which
    /// skip the software volume.
    func ownVolumeDb(of id: String) -> Double {
        let (masterDb, masterUID) = master
        if id == keysSpeaker(masterUID) { return masterDb.isFinite ? masterDb : -60 }
        guard usesOwnVolume(id), let set = hardwareSet[id], let output = engine.outputs[id], let curve = curve(for: id, output.device) else { return 0 }
        return curve.db(forScalar: set.scalar) ?? 0
    }

    /// Gives every speaker its own volume back (when Multi-Speaker stops or the app quits).
    func restoreHardwareVolumes() { manageHardwareVolumes(playing: []) }

    // MARK: - Choosing speakers

    /// Ticks exactly these Mac speakers. Returns an error message, or nil on success.
    func setSelection(_ uids: [String]) -> String? {
        Settings.selected = uids
        refreshSpeakers()
        return nil
    }

    func setSelected(_ uid: String, _ on: Bool) -> String? {
        var uids = Settings.selected.filter { $0 != uid }
        if on { uids.append(uid) }
        let error = setSelection(uids)
        if on, error == nil, isPlaying { deviceDidStart(uid) }
        return error
    }

    /// Ticks or unticks an iPhone or iPad. When the Wi‑Fi has no room for another one, it waits instead
    /// (its button shows it) and starts on its own once there's room.
    func setPageTicked(_ id: String, _ on: Bool) -> String? {
        if on, !Settings.tickedPages.contains(id), isActive, !hasRoomForAnotherPage() {
            waitingForRoom.insert(id)
            sentPageConfig = ""
            pushPageSettings()
            return nil
        }
        waitingForRoom.remove(id)
        var ids = Settings.tickedPages.filter { $0 != id }
        if on { ids.append(id) }
        Settings.tickedPages = ids
        updateDelay()
        pushPageSettings()
        return nil
    }

    /// Wants to play but the Wi‑Fi has no room yet.
    func isWaitingForRoom(_ id: String) -> Bool { waitingForRoom.contains(id) }

    private func refreshSpeakers() {
        assignStartingLevels()
        guard isPlaying else { return }
        let hidden = speakerHiddenMs()
        lock.lock()
        engine.setSpeakers(connectedSpeakers(), hiddenMs: hidden)
        updateDelayLocked()
        lock.unlock()
        manageHardwareVolumes(playing: connectedSpeakers())
        watchOwnVolumes()
        applyGains()
    }

    // MARK: - Volume

    /// A slider's range in dB. 48 dB, enough to bring a loud Bluetooth speaker down to a monitor's small
    /// speakers (earlier versions had 36; `migrateLevels` keeps every speaker exactly as loud).
    static let trimRangeDb = 48.0
    /// A slider (0...1) as a trim in dB; all the way down is silence.
    static func db(forLevel level: Double) -> Double { level <= 0.001 ? -.infinity : (min(level, 1) - 1) * trimRangeDb }
    static func level(forDb db: Double) -> Double { db.isFinite ? max(0.002, min(1, 1 + db / trimRangeDb)) : 0 }

    /// Converts sliders saved with an earlier range to this one, keeping each speaker's loudness.
    static func migrateLevels() {
        let store = UserDefaults.standard
        let saved = store.double(forKey: "levelsRangeDb")
        let old = saved > 0 ? saved : 36
        guard old != trimRangeDb else { return }
        Settings.levels = Settings.levels.mapValues { value in
            value <= 0.001 ? 0 : level(forDb: (min(value, 1) - 1) * old)
        }
        store.set(trimRangeDb, forKey: "levelsRangeDb")
    }
    static func gain(db: Double) -> Float { db.isFinite ? Float(pow(10, db / 20)) : 0 }
    static func gain(forLevel level: Double) -> Float { gain(db: db(forLevel: level)) }

    func level(of id: String) -> Double { Settings.levels[id] ?? 1 }

    func setLevel(_ id: String, _ value: Double) {
        var levels = Settings.levels
        levels[id] = max(0, min(1, value))
        Settings.levels = levels
        applyGains()
        pushPageSettings()
    }

    /// A speaker's first volume within Multi-Speaker. Without a microphone, SoundMaxxing can't hear how
    /// loud each speaker is, so it starts from what's typical: a Bluetooth or AirPlay speaker turned all
    /// the way up is usually much louder than a Mac's own speakers, so it starts 6 dB lower. After that
    /// the speaker keeps whatever its slider is set to.
    private func assignStartingLevels() {
        var levels = Settings.levels
        let selected = Set(Settings.selected)
        let new = Audio.outputDevices().filter { selected.contains($0.uid) && levels[$0.uid] == nil }
        guard !new.isEmpty else { return }
        for device in new {
            let loud = device.isBluetooth || device.transport == kAudioDeviceTransportTypeAirPlay
            levels[device.uid] = loud ? Self.level(forDb: -6) : 1
        }
        Settings.levels = levels
    }

    /// The volume keys: the device they control, and its volume in dB on its own curve (-inf when muted).
    var master: (db: Double, uid: String?) {
        let device = Audio.defaultOutput
        let db = Audio.currentDecibels(of: device)
            ?? Self.db(forLevel: Double(Audio.volume(of: device) ?? 1))
        return (db, Audio.uid(of: device))
    }

    /// Every speaker plays at its trim plus the volume keys' dB, so they keep their balance at any volume
    /// and reach silence together. The speaker the volume keys control gets their dB in hardware already.
    private func applyGains() {
        guard isPlaying else { return }
        let (masterDb, masterUID) = master
        let keysUID = keysSpeaker(masterUID)
        masterGain = Self.gain(db: masterDb)
        if masterUID == LipSyncOutput.deviceUID, masterDb.isFinite, abs((Settings.lipSyncMasterDb ?? -999) - masterDb) > 0.05 {
            Settings.lipSyncMasterDb = masterDb
        }
        let muted = Settings.muted
        for (uid, output) in engine.outputs {
            var value = level(of: uid)
            if uid == keysUID {
                if uid != masterUID { follow(uid, output.device, db: masterDb) }
                output.gain = TestOptions.muted ? 0 : Self.gain(db: Self.db(forLevel: value))
            } else if sliderIsOwnVolume(uid, output.device, level: &value) {
                output.gain = TestOptions.muted || value <= 0.001 ? 0 : Self.gain(db: masterDb)
            } else {
                output.gain = TestOptions.muted ? 0 : Self.gain(db: Self.db(forLevel: value) + masterDb)
            }
            if muted.contains(uid) { output.gain = 0 }
        }
        pushPageSettings()
    }

    // MARK: - Timing (automatic, never by listening)

    /// Each ticked speaker's delay beyond what macOS reports: what the speaker states or what's typical
    /// for it, unless it was fine-tuned by hand.
    private func speakerHiddenMs() -> [String: Double] {
        let stored = Settings.hiddenMs
        var result: [String: Double] = [:]
        for uid in connectedSpeakers() {
            if let session = sessionHidden[uid], session.device == Audio.device(uid: uid) {
                result[uid] = session.ms
            } else if let value = stored[uid] {
                result[uid] = value
            } else if let device = Audio.device(uid: uid) {
                result[uid] = Timing.typicalHiddenMs(device, uid: uid).ms
            }
        }
        return result
    }

    /// An iPhone's or iPad's delay beyond its timestamps: what its browser reports of its own output delay
    /// (Safari 18.4 and later; much more with Bluetooth headphones), or a typical delay if the browser
    /// doesn't report it, plus its correction (measured by Sync, or set by hand). The total can be below
    /// zero: the device then plays later than its timestamps say. (Until 1.0.13 it stopped at zero, so a
    /// Sync couldn't move a device whose correction had gone below its report, in either direction.)
    private func pageHiddenMs(_ id: String) -> Double {
        (Settings.hiddenMs[id] ?? 0) + (reportedOutputMs[id] ?? Timing.pageMs)
    }

    /// Until 1.0.13 an iPhone's or iPad's delay stopped at zero (see `pageHiddenMs`), so a Sync that heard
    /// one early lowered its correction without moving it, and later Syncs added to that without moving it
    /// either (an iPhone had -108 ms stored, which cancelled its own 21 ms report and then some). Those
    /// negative corrections can't be trusted: they're dropped, once, and the device goes by its own
    /// report until the next Sync measures it.
    static func dropStuckPageCorrections() {
        let store = UserDefaults.standard
        guard !store.bool(forKey: "stuckPageCorrectionsDropped") else { return }
        let pages = Set(Settings.pageNames.keys).union(PairedPages.ids).union(Settings.tickedPages)
        let stored = Settings.hiddenMs
        let kept = stored.filter { !(pages.contains($0.key) && $0.value < 0) }
        if kept.count != stored.count { Settings.hiddenMs = kept }
        store.set(true, forKey: "stuckPageCorrectionsDropped")
    }

    /// Reads what each playing iPhone and iPad reports of its own output delay.
    private func adoptPageReports() {
        for page in server.speakers where (page.stats["soundRunning"] ?? 0) > 0 {
            guard let reported = page.stats["outputMs"], reported.isFinite, reported >= 0, reported < 1000 else { continue }
            reportedOutputMs[page.id] = reported
        }
    }

    /// The shared delay must cover the slowest speaker and what iPhones and iPads need over Wi‑Fi.
    private func updateDelay() {
        lock.lock()
        updateDelayLocked()
        lock.unlock()
    }

    private func updateDelayLocked(fromScratch: Bool = false) {
        // A page plays at (shared delay - its hidden delay), and needs that to be more than the time its
        // chunks take to arrive (which it reports) plus a margin for Wi‑Fi hiccups. A paused one needs nothing.
        let pagesNeed = playingPages().map { page in
            Self.pageNeedMs(page.stats) + Self.wifiMarginMs + pageHiddenMs(page.id)
        }.max()
        engine.updateDelay(pagesNeedMs: pagesNeed ?? 0, fromScratch: fromScratch)
    }

    /// What an iPhone or iPad needs for its sound to arrive, from its latest report (ms). Capped (see
    /// `maxPageNeedMs`): a struggling device mustn't hold everyone else back. A device that hasn't reported yet,
    /// isn't playing or has stopped reporting (Safari slows the timers of a page that isn't on screen)
    /// counts as needing a typical 130 ms: its last report could be from a bad moment, and following it
    /// held every device a second late until that device reported again.
    static func pageNeedMs(_ stats: [String: Double]) -> Double {
        let current = (stats["ageMs"] ?? .infinity) < staleReportMs && (stats["soundRunning"] ?? 0) > 0
        guard current, let need = stats["needMs"], need.isFinite else { return 130 }
        return min(max(need, 0), maxPageNeedMs)
    }

    /// An iPhone's or iPad's report older than this is out of date: it reports every 2 seconds while it plays.
    static let staleReportMs = 6000.0

    // MARK: - Sync All Speakers (one click, never by listening)

    /// Re-times every speaker, iPhone and iPad from scratch, without listening and without test sounds:
    /// reads again what each one reports about its own delay (and what displays state in their EDID),
    /// starts every speaker's stream afresh, picks the shortest shared delay that covers everyone, and has
    /// every iPhone and iPad lock onto the Mac's clock again. The sound pauses for a moment. Corrections
    /// made by hand (`soundmaxxing shift`) are kept. Returns one line per device.
    func syncAll() throws -> [String] {
        wakeIfResting()
        guard isPlaying else { throw SyncError.notOn }
        adoptPageReports()
        Timing.forgetDisplays()
        server.resyncPages()
        if engine.capture.isStalled || engine.capture.rateChanged, let error = startEngine() { throw SyncError.failed(error) }
        assignStartingLevels()
        let hidden = speakerHiddenMs()
        lock.lock()
        engine.restartSpeakers(connectedSpeakers(), hiddenMs: hidden)
        updateDelayLocked(fromScratch: true)
        lock.unlock()
        manageHardwareVolumes(playing: connectedSpeakers())
        sentPageConfig = ""
        applyGains()
        lastSync = Date()
        return syncSummary()
    }

    /// Each playing device, how long it takes to play what it's given, and where that comes from.
    private func syncSummary() -> [String] {
        let stored = Settings.hiddenMs
        var lines = engine.outputs.map { uid, output -> String in
            let source = stored[uid] != nil ? "fine-tuned by hand" : Timing.typicalHiddenMs(output.device, uid: uid).source
            return String(format: "%@ · %.0f ms · %@", speakerName(output), output.latencyTicks / HostTicks.perMs, source)
        }.sorted()
        let ticked = Set(Settings.tickedPages)
        for page in server.speakers where ticked.contains(page.id) {
            let source = reportedOutputMs[page.id] != nil ? "its own report" : "typical"
            lines.append(String(format: "%@ · %.0f ms · %@", page.name, pageHiddenMs(page.id), source))
        }
        return lines
    }

    /// Every playing device's hidden delay right now (speakers and pages).
    func currentHiddenMs() -> [String: Double] {
        var result = speakerHiddenMs()
        for page in server.speakers { result[page.id] = pageHiddenMs(page.id) }
        return result
    }

    /// Applies what the microphone measured: each device was heard `late` ms after the reference.
    func applyMeasured(_ late: [String: Double]) {
        let speakers = speakerHiddenMs()
        var stored = Settings.hiddenMs
        for (id, ms) in late {
            if let current = speakers[id], let device = Audio.device(uid: id) {
                let isBluetooth = Audio.outputDevices().first { $0.uid == id }?.isBluetooth == true
                if isBluetooth { sessionHidden[id] = (device, current + ms) } else { stored[id] = current + ms }
            } else {
                stored[id] = (stored[id] ?? 0) + ms
            }
        }
        Settings.hiddenMs = stored
        refreshSpeakers()
        sentPageConfig = ""
        pushPageSettings()
    }

    /// Whether this device is worth timing with the microphone when it starts: a Bluetooth speaker
    /// (its delay isn't reported and changes with each connection), or a TV or monitor that doesn't state
    /// its delay and hasn't been measured. Everything else reports its delay well enough.
    func needsListening(_ id: String) -> Bool {
        guard let device = Audio.outputDevices().first(where: { $0.uid == id }) else { return false }
        if device.isBluetooth { return !(sessionHidden[id].map { $0.device == device.id } ?? false) }
        if device.transport == kAudioDeviceTransportTypeHDMI || device.transport == kAudioDeviceTransportTypeDisplayPort {
            return Settings.hiddenMs[id] == nil && Timing.displayAudioLatencyMs(uid: id) == nil
        }
        return false
    }

    func captureClockForListening() -> String? { captureClockUID() }
    func applyGainsNow() { applyGains() }

    /// The correction in use for a device now: its own, or for a Mac speaker the automatic one.
    private func correction(of id: String) -> Double {
        if let session = sessionHidden[id], session.device == Audio.device(uid: id) { return session.ms }
        if let value = Settings.hiddenMs[id] { return value }
        if let device = Audio.device(uid: id) { return Timing.typicalHiddenMs(device, uid: id).ms }
        return 0
    }

    /// Moves one device later (positive) or earlier (negative). Works for speakers, iPhones and iPads.
    func shift(_ id: String, byMs amount: Double) {
        var hidden = Settings.hiddenMs
        hidden[id] = correction(of: id) - amount  // more hidden delay = fed earlier = heard earlier
        Settings.hiddenMs = hidden
        refreshSpeakers()
        pushPageSettings()
    }

    /// Forgets every correction made by hand: all devices use automatic timing.
    func resetTiming() {
        Settings.hiddenMs = [:]
        sessionHidden = [:]
        refreshSpeakers()
        pushPageSettings()
    }

    // MARK: - iPhones and iPads

    /// Name of a page, even when it isn't connected right now.
    func pageName(_ id: String) -> String { Settings.pageNames[id] ?? "Device" }

    /// A short name for a new iPhone or iPad: its kind and the first free number ("iPad 1", "iPad 2").
    /// Kept until it's renamed. Thread-safe (the server calls it on its own queue).
    func assignName(_ id: String, kind: String) -> String {
        namesLock.lock()
        defer { namesLock.unlock() }
        var names = Settings.pageNames
        if let name = names[id], !Self.oldDefaultNames.contains(name) { return name }
        let taken = Set(names.filter { $0.key != id }.map(\.value))
        var number = 1
        while taken.contains("\(kind) \(number)") { number += 1 }
        names[id] = "\(kind) \(number)"
        Settings.pageNames = names
        return names[id]!
    }

    /// Names earlier versions used (typed on the page); they're replaced by numbered ones.
    private static let oldDefaultNames: Set<String> = ["iPad", "iPhone", "Android", "Browser", "iPhone or iPad", "Device"]

    /// Renames a Mac speaker within SoundMaxxing (in the panel, Sync's results and the command line); macOS
    /// keeps its own name. An empty name goes back to macOS's.
    func renameSpeaker(_ uid: String, to newName: String) {
        let name = String(newName.trimmingCharacters(in: .whitespacesAndNewlines).prefix(32))
        var names = Settings.speakerNames
        names[uid] = name.isEmpty ? nil : name
        Settings.speakerNames = names
    }

    /// What SoundMaxxing calls a playing speaker.
    func speakerName(_ output: DeviceOutput) -> String { Settings.speakerName(output.uid, or: Audio.name(of: output.device) ?? output.uid) }

    /// Renames an iPhone or iPad on the Mac; it shows the new name too. An empty name changes nothing.
    func renamePage(_ id: String, to newName: String) {
        let name = String(newName.trimmingCharacters(in: .whitespacesAndNewlines).prefix(32))
        guard !name.isEmpty else { return }
        namesLock.lock()
        var names = Settings.pageNames
        names[id] = name
        Settings.pageNames = names
        namesLock.unlock()
        server.setName(id, name)
        pagesDidChange()
    }

    private func pagesChanged() {
        updateDelay()
        pushPageSettings()
        pagesDidChange()
    }

    /// The iPhones and iPads that play now: ticked, connected and not paused for the Wi‑Fi.
    private func playingPages() -> [WebSpeaker] {
        let ticked = Set(Settings.tickedPages)
        return server.speakers.filter { ticked.contains($0.id) && !wifi.isPaused($0.id) }
    }

    /// How late a page plays after capture (ms).
    private func pageDelayMs(_ id: String) -> Double { max(60, engine.delayMs - pageHiddenMs(id)) }

    /// Whether another iPhone or iPad can join without hurting the ones already playing: under this
    /// network's limit, no Wi‑Fi test running, nothing paused, and no playing page's Wi‑Fi showing strain.
    private func hasRoomForAnotherPage() -> Bool {
        let playing = playingPages()
        guard !wifi.probing, wifi.paused.isEmpty, playing.count < wifi.limit else { return false }
        return !playing.contains { WiFiGuard.strained($0, pageDelayMs: pageDelayMs($0.id)) }
    }

    /// This network's limit on iPhones and iPads playing at once.
    var pageLimit: Int { wifi.limit }

    /// Tells each page what to do: play (and how late, and how loud), wait, or nothing.
    func pushPageSettings() {
        let active = isActive
        let ticked = Set(Settings.tickedPages)
        let known = PairedPages.ids.union(ticked).union(server.speakers.map(\.id))
        let masterDb = master.db
        let muted = Settings.muted
        var configs: [String: StreamServer.PageConfig] = [:]
        for id in known {
            let (state, reason) = Self.pageState(ticked: ticked.contains(id), pause: wifi.pauseReason(id),
                                                 waiting: waitingForRoom.contains(id), active: active)
            let delay = max(60, engine.delayMs - pageHiddenMs(id))
            let trim = Self.db(forLevel: level(of: id))
            let volume = isListening || TestOptions.muted || muted.contains(id) ? 0 : Double(Self.gain(db: trim + masterDb))
            // Resting: it shows as on, but gets no sound (and its page goes quiet on the Wi‑Fi).
            configs[id] = StreamServer.PageConfig(delayMs: delay, enabled: state == "on" && isPlaying, state: state,
                                                  volume: volume.isFinite ? volume : 0, reason: reason, muted: muted.contains(id))
        }
        // Feeds for the sample rates of the pages that play.
        let rates = isPlaying ? Set(server.speakers.filter { configs[$0.id]?.enabled == true }.map(\.rate)) : []
        if rates != feedRates {
            feedRates = rates
            feeds.setRates(rates)
        }
        let signature = configs.sorted { $0.key < $1.key }
            .map { String(format: "%@:%@:%@:%.0f:%.3f:%d", $0.key, $0.value.state, $0.value.reason, $0.value.delayMs, $0.value.volume,
                          $0.value.muted ? 1 : 0) }.joined(separator: ",")
        guard signature != sentPageConfig else { return }
        sentPageConfig = signature
        server.update(configs: configs, fallback: StreamServer.PageConfig(delayMs: engine.delayMs, enabled: false, state: "off"))
    }

    /// What a page is told: "on", "off", "paused" (Multi-Speaker is off), or "full" when it can't play now,
    /// with why, so the Mac and the device can say what would help: "room" (it waits for room on the Wi‑Fi)
    /// or why `WiFiGuard` paused it ("background", "wifi", "slow").
    static func pageState(ticked: Bool, pause: WiFiGuard.PauseReason?, waiting: Bool, active: Bool) -> (state: String, reason: String) {
        if ticked, let pause { return active ? ("full", pause.rawValue) : ("paused", "") }
        if ticked { return (active ? "on" : "paused", "") }
        if waiting { return ("full", "room") }
        return ("off", "")
    }

    /// Mutes or unmutes a speaker, iPhone or iPad. A muted device keeps playing in time, silently, so it's
    /// back the moment it's unmuted; Sync and Surround leave it out (it stays silent).
    func setMuted(_ id: String, _ on: Bool) {
        var muted = Settings.muted
        if on { muted.insert(id) } else { muted.remove(id) }
        Settings.muted = muted
        applyGains()
        pushPageSettings()
    }

    func isMuted(_ id: String) -> Bool { Settings.muted.contains(id) }

    /// The Bluetooth speakers SoundMaxxing plays while another one plays too (for it or anything else): they
    /// share the Mac's Bluetooth, and macOS then keeps slowing one's sound (see `maintain`), which can make it
    /// crackle and drift out of time.
    func bluetoothSharing() -> Set<String> {
        let running = runningBluetooth()
        return running.count > 1 ? running.intersection(engine.outputs.keys) : []
    }

    /// The Bluetooth speakers playing on this Mac now, for SoundMaxxing or anything else.
    private func runningBluetooth() -> Set<String> {
        Set(Audio.outputDevices().filter { device in
            device.isBluetooth && Audio.value(device.id, kAudioDevicePropertyDeviceIsRunningSomewhere, or: UInt32(0)) != 0
        }.map(\.uid))
    }

    /// A paired iPhone or iPad pressed Play (explicit) or has just been started: it starts playing, turning
    /// Multi-Speaker on if needed. (Only paired devices get this far; see `StreamServer` and `Pairing`.)
    private func handleJoin(_ id: String, _ name: String, explicit: Bool) {
        if !isActive, let error = activate() { show(problem: "\(name) can't play yet: \(error)") }
        if !Settings.tickedPages.contains(id) { _ = setPageTicked(id, true) }
        pushPageSettings()
        stateDidChange()
        if Settings.tickedPages.contains(id) { deviceDidStart(id) }
    }

    /// Forgets one iPhone or iPad and disconnects it; it has to scan the Mac's code again. Its name and
    /// volume are kept, in case it does.
    func forgetPage(_ id: String) {
        PairedPages.forget(id)
        Settings.tickedPages = Settings.tickedPages.filter { $0 != id }
        Settings.muted.remove(id)
        waitingForRoom.remove(id)
        server.dropUnpaired()
        updateDelay()
        sentPageConfig = ""
        pushPageSettings()
        pagesDidChange()
    }

    /// Forgets every paired iPhone and iPad and disconnects them; each has to scan the Mac's code again.
    func forgetPages() {
        PairedPages.forgetAll()
        Settings.tickedPages = []
        server.dropUnpaired()
        sentPageConfig = ""
        pushPageSettings()
    }

    // MARK: - Resting and upkeep

    /// Multi-Speaker is on: check timing (and whether other apps play) every 2 seconds while it plays.
    private func startWatching() {
        otherAppPlayedMs = HostClock.nowMs
        startMaintenance()
    }

    /// Multi-Speaker is off: nothing runs any more.
    private func stopWatching() {
        stopMaintenance()
        otherApps.stop()
        resting = false
        ownVolumeWatchers = [:]
    }

    private func startMaintenance() {
        guard maintenanceTimer == nil else { return }
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + 2, repeating: 2, leeway: .milliseconds(200))
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            let before = self.isActive
            self.maintain()
            if self.isActive != before { self.stateDidChange() }
        }
        timer.resume()
        maintenanceTimer = timer
    }

    private func stopMaintenance() {
        maintenanceTimer?.cancel()
        maintenanceTimer = nil
    }

    /// No app has played for a while: stop the speakers and the capture, so macOS's sound service idles
    /// and the Mac can sleep. Multi-Speaker stays on: the lip-sync output (if any) stays the Mac's output,
    /// so apps that start playing go nowhere until it wakes, and iPhones and iPads stay connected.
    private func rest() {
        guard isPlaying, !isListening else { return }
        lock.lock()
        engine.stop()
        lock.unlock()
        ownVolumeWatchers = [:]
        stopMaintenance()
        resting = true
        Log.note("resting: no app played for a minute")
        otherApps.watch { [weak self] in self?.wakeIfResting() }
        sentPageConfig = ""
        pushPageSettings()
        stateDidChange()
    }

    /// An app plays (or something needs the speakers): start again. The Mac's own output is muted for the
    /// moment it takes, so nothing comes out of it undelayed; the first quarter second or so is silent.
    func wakeIfResting() {
        guard resting, Settings.wantsActive else { return }
        Log.note("waking: an app plays")
        resting = false
        otherApps.stop()
        otherAppPlayedMs = HostClock.nowMs
        let error = hushed { startEngine() }
        if let error { problem = error }
        startMaintenance()
        sentPageConfig = ""
        applyGains()
        pushPageSettings()
        stateDidChange()
    }

    /// The speakers whose slider is their own volume (a Bluetooth speaker like the JBL): their own buttons
    /// move their slider. macOS says when their volume changes; nothing is checked on a timer.
    private func watchOwnVolumes() {
        var keep: [String: Audio.VolumeObservation] = [:]
        for (uid, output) in engine.outputs where usesOwnVolume(uid) {
            if let watcher = ownVolumeWatchers[uid], watcher.device == output.device {
                keep[uid] = watcher
            } else {
                keep[uid] = Audio.VolumeObservation(device: output.device, queue: queue) { [weak self] in self?.applyGains() }
            }
        }
        ownVolumeWatchers = keep
    }

    // MARK: - Upkeep

    /// Every couple of seconds, so everything stays in time on its own: restart the capture if macOS's
    /// audio restarted or changed its sample rate, follow speakers that connected, disconnected or now
    /// report a different delay, follow what iPhones and iPads report, and give everyone more time if a
    /// speaker ran short.
    /// What the log last said about the shared delay and about paused devices, so it only notes changes.
    private var loggedDelayMs = 0.0
    private var loggedPauses: [String: String] = [:]
    private var lastRestartNote = (text: "", atMs: 0.0)

    func maintain() {
        guard Settings.wantsActive, !resting, !isListening else { return }
        adoptPageReports()
        let lipSyncArrived = Settings.lipSyncEnabled && LipSyncOutput.isInstalled
            && (!lipSync.wanted || (!lipSyncClockFailed && LipSyncOutput.device != nil && engine.clockUID != LipSyncOutput.deviceUID))
        if !engine.isRunning || engine.capture.isStalled || engine.capture.rateChanged || lipSyncArrived {
            // Once per reason a minute: waiting for a permission, this runs every 2 seconds.
            let why = "capture restarting: " + (!engine.isRunning ? "not running" : engine.capture.isStalled ? "stalled"
                : engine.capture.rateChanged ? "sample rate changed" : "lip-sync output appeared")
            if why != lastRestartNote.text || HostClock.nowMs - lastRestartNote.atMs > 60_000 {
                Log.note(why)
                lastRestartNote = (why, HostClock.nowMs)
            }
            // After a failed start, try again every 10 seconds rather than at every check.
            if HostClock.nowMs >= retryStartAtMs, let error = startEngine() {
                problem = error
                retryStartAtMs = HostClock.nowMs + 10_000
            }
        } else {
            let hidden = speakerHiddenMs()
            // Two Bluetooth speakers playing at once: their packets queue up on the Mac's one radio, and macOS
            // slows the sound it delivers to one of them to let its queue drain, over and over (a JBL's, up to
            // 190 times a minute next to AirPods). It can stay that way after the other stops, hissing over
            // the music, until its stream starts afresh, as turning it off and on does. So that happens by
            // itself, 15 seconds after the other one stops (macOS took 14 to let go of AirPods).
            let ours = Set(engine.outputs.keys).intersection(Audio.outputDevices().filter(\.isBluetooth).map(\.uid))
            var restart: Set<String> = []
            if !ours.isEmpty && runningBluetooth().count > 1 {
                bluetoothSharedAtMs = HostClock.nowMs
            } else if let shared = bluetoothSharedAtMs, HostClock.nowMs - shared >= 15_000 {
                bluetoothSharedAtMs = nil
                restart = ours
            }
            if !restart.isEmpty { Log.note("Bluetooth no longer shared: \(restart.count) speaker started afresh") }
            lock.lock()
            let before = Set(engine.outputs.keys)
            if !restart.isEmpty { engine.restart(restart, speakers: connectedSpeakers(), hiddenMs: hidden) }
            let started = engine.setSpeakers(connectedSpeakers(), hiddenMs: hidden)
            _ = engine.checkUnderruns()
            updateDelayLocked()
            let after = Set(engine.outputs.keys), delay = engine.delayMs
            lock.unlock()
            if after != before { Log.note("playing on: \(LogName.speakers(after))") }
            if abs(delay - loggedDelayMs) >= 1 {
                Log.note("shared delay: \(Int(loggedDelayMs.rounded())) → \(Int(delay.rounded())) ms")
                loggedDelayMs = delay
            }
            manageHardwareVolumes(playing: connectedSpeakers())
            watchOwnVolumes()
            // A Bluetooth speaker that just (re)connected has a new delay: line it up again.
            for uid in started where Audio.outputDevices().first(where: { $0.uid == uid })?.isBluetooth == true {
                deviceDidStart(uid)
            }
        }
        maintainLipSync()
        applyGains()
        guardWiFi()
        // No other app has played for a minute: rest. Asked every 10 seconds (it reads every sound process,
        // and only decides when to rest).
        let now = HostClock.nowMs
        guard now - otherAppsCheckedMs >= 9_500 else { return }
        otherAppsCheckedMs = now
        if OtherApps.anyPlaying() {
            otherAppPlayedMs = now
        } else if now - otherAppPlayedMs > Self.restAfterSeconds * 1000 {
            rest()
        }
    }

    /// The device limit, the Wi‑Fi test, pausing a device that keeps breaking up, and letting waiting
    /// devices in when there's room (see `WiFiGuard`).
    private func guardWiFi() {
        guard isPlaying, !server.bulkTestRunning else { return }
        let playing = playingPages()
        let ticked = Set(Settings.tickedPages)
        let pausedPages = server.speakers.filter { ticked.contains($0.id) && wifi.isPaused($0.id) }
        let actions = wifi.update(playing: playing, pausedPages: pausedPages, waiting: waitingForRoom.count, pageDelayMs: pageDelayMs)
        var pauses: [String: String] = [:]
        for page in server.speakers { if let reason = wifi.pauseReason(page.id) { pauses[page.id] = "\(reason)" } }
        if pauses != loggedPauses {
            for page in server.speakers where pauses[page.id] != loggedPauses[page.id] {
                Log.note("\(LogName.of(page.id, page.kind)) " + (pauses[page.id].map { "paused: \($0)" } ?? "playing again"))
            }
            loggedPauses = pauses
        }
        if actions.changed {
            sentPageConfig = ""
            pushPageSettings()
            pagesDidChange()
        }
        if let id = actions.probe {
            wifi.runProbe(on: id, server: server, playingCount: playing.count, queue: queue) { [weak self] in
                self?.sentPageConfig = ""
                self?.pushPageSettings()
                self?.pagesDidChange()
            }
        }
        // One waiting device at a time, so the network can settle.
        let connected = Set(server.speakers.map(\.id))
        if let id = waitingForRoom.sorted().first(where: connected.contains), hasRoomForAnotherPage() {
            waitingForRoom.remove(id)
            Settings.tickedPages = Settings.tickedPages.filter { $0 != id } + [id]
            updateDelay()
            sentPageConfig = ""
            pushPageSettings()
            pagesDidChange()
            deviceDidStart(id)
        }
    }

    // MARK: - Local API (for the command line and the Control Center switch; only this Mac can call it)

    private func handleAPI(_ path: String, _ query: [String: String], _ reply: @escaping (Int, String) -> Void) {
        func json(_ object: Any) -> String {
            (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
        }
        func page(_ query: [String: String]) -> WebSpeaker? {
            guard let key = query["page"], !key.isEmpty else { return nil }
            return server.speakers.first { $0.id == key || $0.name.localizedCaseInsensitiveContains(key) }
        }
        switch path {
        case "/api/status":
            let ticked = Set(Settings.tickedPages)
            let stored = Settings.hiddenMs
            let pages = server.speakers.map { page -> [String: Any] in
                ["id": page.id, "name": page.name, "kind": page.kind, "address": page.address, "ticked": ticked.contains(page.id),
                 "hiddenMs": pageHiddenMs(page.id), "reportedMs": reportedOutputMs[page.id] ?? -1, "rate": page.rate, "bits": page.bits,
                 "level": level(of: page.id), "stats": page.stats]
            }
            let speakers = engine.outputs.map { uid, output -> [String: Any] in
                let typical = Timing.typicalHiddenMs(output.device, uid: uid)
                let session = sessionHidden[uid].flatMap { $0.device == output.device ? $0.ms : nil }
                return ["uid": uid, "name": speakerName(output), "rate": output.rate, "ownVolumeDb": ownVolumeDb(of: uid),
                        "ownVolume": Audio.volume(of: output.device) ?? -1, "level": level(of: uid),
                        "latencyMs": output.latencyTicks / HostTicks.perMs, "reportedMs": Audio.reportedLatencyMs(output.device),
                        "hiddenMs": session ?? stored[uid] ?? typical.ms,
                        "timing": session != nil ? "measured" : stored[uid] != nil ? "measured or fine-tuned" : typical.source,
                        "gain": output.gain, "underruns": output.underruns, "callbacks": output.callbacks]
            }
            let socket = server.socketState
            let network: [String: Any] = ["limit": wifi.limit, "measured": wifi.measured, "probing": wifi.probing,
                                          "listening": socket.ipv4, "listenProblems": socket.problems,
                                          "paused": Array(wifi.paused.keys), "waiting": Array(waitingForRoom), "lastTest": wifi.lastProbe,
                                          "known": wifi.networkKey != nil]
            reply(200, json(["active": isActive, "streaming": engine.isRunning, "resting": resting, "otherAppsPlaying": OtherApps.anyPlaying(), "delayMs": engine.delayMs, "masterDb": master.db.isFinite ? master.db : -999,
                             "network": network,
                             "levels": Settings.levels, "captureRate": engine.capture.rate,
                             "masterGain": masterGain, "masterVolume": Audio.volume(of: Audio.defaultOutput) ?? -1,
                             "masterDevice": Audio.uid(of: Audio.defaultOutput).map { Settings.speakerName($0, or: Audio.name(of: Audio.defaultOutput) ?? "?") } ?? "?",
                             "streamError": problem ?? "", "speakers": speakers,
                             "pages": pages, "url": StreamServer.pageURL,
                             "lipSync": ["installed": LipSyncOutput.isInstalled, "enabled": Settings.lipSyncEnabled,
                                         "on": lipSync.wanted && LipSyncOutput.device != nil && Audio.defaultOutput == LipSyncOutput.device,
                                         "latencyMs": lipSyncLatencyMs, "clock": engine.clockUID ?? ""]]))
        case "/api/on":
            let error = activate(askAgain: true)
            stateDidChange()
            reply(error == nil ? 200 : 409, json(["ok": error == nil, "active": isActive, "error": error ?? ""]))
        case "/api/off":
            deactivate()
            stateDidChange()
            reply(200, json(["ok": true, "active": isActive]))
        case "/api/reload":
            refreshSpeakers()
            reply(200, json(["ok": true]))
        case "/api/tick":
            guard let target = page(query) else { return reply(404, json(["error": "no such page"])) }
            let error = setPageTicked(target.id, query["on"] != "0")
            reply(error == nil ? 200 : 409, json(["ok": error == nil, "error": error ?? "", "name": target.name]))
        case "/api/volume":
            guard let key = query["name"], let value = query["value"].flatMap(Double.init), value.isFinite, (0...100).contains(value)
            else { return reply(400, json(["error": "usage: a name and a volume from 0 to 100"])) }
            if let device = Audio.outputDevices().first(where: { $0.matches(key) }) {
                setLevel(device.uid, value / 100)
                reply(200, json(["ok": true, "name": device.displayName]))
            } else if let target = server.speakers.first(where: { $0.id == key || $0.name.localizedCaseInsensitiveContains(key) }) {
                setLevel(target.id, value / 100)
                reply(200, json(["ok": true, "name": target.name]))
            } else {
                reply(404, json(["error": "no speaker, iPhone or iPad matches"]))
            }
        case "/api/mute":
            // From the command line: mute (on=1) or unmute (on=0) one speaker, iPhone or iPad.
            guard let key = query["name"], !key.isEmpty else { return reply(400, json(["error": "usage: a name"])) }
            let on = query["on"] != "0"
            if let device = Audio.outputDevices().first(where: { $0.matches(key) }) {
                setMuted(device.uid, on)
                reply(200, json(["ok": true, "name": device.displayName, "muted": on]))
            } else if let target = server.speakers.first(where: { $0.id == key || $0.name.localizedCaseInsensitiveContains(key) }) {
                setMuted(target.id, on)
                reply(200, json(["ok": true, "name": target.name, "muted": on]))
            } else {
                reply(404, json(["error": "no speaker, iPhone or iPad matches"]))
            }
        case "/api/shift":
            // From the command line: one device later (+) or earlier (−), in ms.
            guard let key = query["name"], let ms = query["ms"].flatMap(Double.init), ms.isFinite, abs(ms) <= 1000
            else { return reply(400, json(["error": "usage: a name and up to ±1000 ms"])) }
            let id = Audio.outputDevices().first { $0.matches(key) }?.uid
                ?? server.speakers.first { $0.id == key || $0.name.localizedCaseInsensitiveContains(key) }?.id
            guard let id else { return reply(404, json(["error": "no speaker, iPhone or iPad matches"])) }
            shift(id, byMs: ms)
            reply(200, json(["ok": true]))
        case "/api/reset":
            resetTiming()
            reply(200, json(["ok": true]))
        case "/api/bulk":
            // The priority test: the page downloads filler from this Mac while it plays.
            guard let target = page(query) else { return reply(404, json(["error": "no such page"])) }
            let seconds = Double(query["seconds"] ?? "").flatMap { $0.isFinite ? $0 : nil } ?? 30
            server.startBulkTest(page: target.id, bytes: max(0, min(Int(query["bytes"] ?? "") ?? 200_000_000, 8_000_000_000)),
                                 streams: max(1, min(Int(query["streams"] ?? "") ?? 2, 4)), seconds: max(1, min(seconds, 300)))
            reply(200, json(["ok": true, "name": target.name]))
        case "/api/bulkstop":
            server.stopBulkTest()
            reply(200, json(["ok": true]))
        case "/api/priority":
            // For measuring what the priority mark does on a network: dscp=0 or service=0 turns that half off
            // until it's turned on again or the app restarts.
            let dscp = query["dscp"] != "0", service = query["service"] != "0"
            server.setPriority(dscp: dscp, service: service)
            reply(200, json(["ok": true, "dscp": dscp, "service": service]))
        case "/api/rename":
            // page=<iPhone or iPad> or device=<Mac speaker>, and the new name (empty: a speaker's macOS name).
            let name = query["name"] ?? ""  // an empty value arrives as none
            if let target = page(query) {
                renamePage(target.id, to: name)
                reply(200, json(["ok": true, "name": Settings.pageNames[target.id] ?? name]))
            } else if let key = query["device"], !key.isEmpty, let device = Audio.outputDevices().first(where: { $0.matches(key) }) {
                renameSpeaker(device.uid, to: name)
                reply(200, json(["ok": true, "name": Settings.speakerName(device.uid, or: device.name)]))
            } else {
                reply(404, json(["error": "no speaker, iPhone or iPad matches"]))
            }
        case "/api/showpanel":
            // Opens the panel (for screenshots of it): its window number and frame.
            guard let opener = panelOpener else { return reply(404, json(["ok": false])) }
            opener { info in reply(200, json(info)) }
        case "/api/lipsync":
            setLipSync(query["on"] != "0")
            reply(200, json(["ok": true, "enabled": Settings.lipSyncEnabled, "installed": LipSyncOutput.isInstalled]))
        case "/api/capturefind":
            // Where a test chirp is in the last moments of captured sound (host ms). For tests.
            guard let recent = engine.capture.recent(ms: Double(query["ms"] ?? "").flatMap { $0.isFinite ? $0 : nil } ?? 1500),
                  let hit = ChirpFinder.find(in: recent.samples, rate: engine.capture.rate)
            else { return reply(404, json(["ok": false])) }
            reply(200, json(["ok": true, "atMs": recent.startMs + hit.ms, "clarity": hit.clarity, "rate": engine.capture.rate]))
        case "/api/pairlink":
            // For the command line: a link that pairs one iPhone or iPad within 10 minutes.
            let code = server.startPairing(seconds: 600)
            reply(200, json(["ok": true, "url": StreamServer.pageURL + "/#pair=" + code]))
        case "/api/sync":
            do {
                let lines = try syncAll()
                stateDidChange()
                reply(200, json(["ok": true, "summary": lines.joined(separator: "\n"), "delayMs": engine.delayMs]))
            } catch {
                reply(409, json(["ok": false, "error": error.localizedDescription]))
            }
        default:
            reply(404, json(["error": "unknown"]))
        }
    }
}

enum SyncError: LocalizedError {
    case notOn
    case failed(String)

    var errorDescription: String? {
        switch self {
        case .notOn: return "Turn on Multi-Speaker first."
        case .failed(let message): return message
        }
    }
}
