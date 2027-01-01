import AppKit
import AVFoundation
import CoreAudio
import CoreImage
import ServiceManagement
import SwiftUI
import WidgetKit

// The menu bar app: a panel in the style of Control Center, opened from the speaker icon. Icons and
// names do the talking; words appear only where a choice needs them.

struct SoundMaxxingApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @ObservedObject private var model = AppModel.shared

    var body: some Scene {
        MenuBarExtra {
            PanelView(model: model)
        } label: {
            Image(systemName: model.listening ? "mic.fill" : model.active ? "hifispeaker.2.fill" : "hifispeaker.2")
        }
        .menuBarExtraStyle(.window)
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var terminationSignal: DispatchSourceSignal?

    func applicationDidFinishLaunching(_ notification: Notification) {
        // A plain "kill" (an update, logging out) quits properly too, handing the Mac's output back.
        signal(SIGTERM, SIG_IGN)
        let source = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
        source.setEventHandler { NSApp.terminate(nil) }
        source.resume()
        terminationSignal = source
        if let scene = TestOptions.demo { return AppModel.shared.startDemo(scene) }
        AppModel.shared.start()
        // Opened by hand (the Dock, Launchpad, Finder, the installer): show the panel at once. Not when
        // macOS opens it at login.
        if !Self.launchedAtLogin {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { AppModel.shared.showPanel() }
        }
    }

    /// Clicking the Dock icon (or opening the app again) opens the panel in the menu bar.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !AirDropSender.comingForward { AppModel.shared.showPanel() }
        return false
    }

    /// macOS opened the app at login ("Open at Login"), rather than someone opening it.
    private static var launchedAtLogin: Bool {
        guard let event = NSAppleEventManager.shared().currentAppleEvent,
              event.eventID == AEEventID(kAEOpenApplication) else { return false }
        return event.paramDescriptor(forKeyword: AEKeyword(keyAEPropData))?.enumCodeValue == OSType(keyAELaunchedAsLogInItem)
    }

    func applicationWillTerminate(_ notification: Notification) {
        guard TestOptions.demo == nil else { return }
        let engine = MultiSpeaker.shared
        engine.onQueue { engine.prepareForQuit() }
    }
}

// MARK: - Model

final class AppModel: ObservableObject {
    static let shared = AppModel()
    static let controlKind = "io.github.therealjosemaria.SoundMaxxing.multi-speaker-toggle"

    enum State { case playing, idle, paused, unavailable }

    struct DeviceRow: Identifiable {
        let id: String
        let name: String
        let symbol: String
        let ticked: Bool
        let available: Bool
        let isPage: Bool
        /// iOS paused its sound (a call, Siri): shown in orange.
        let interrupted: Bool
        let paired: PairedSpeaker?
        /// A line under it when something keeps it from playing well, saying what helps.
        var status: String? = nil
        /// Muted in the panel (it plays on in time, silently).
        var muted = false
    }

    enum Action { case sync, surround }
    enum Outcome { case done, partly(String) }

    @Published private(set) var active = false
    @Published private(set) var speakers: [DeviceRow] = []
    @Published private(set) var pages: [DeviceRow] = []
    @Published private(set) var levels: [String: Double] = [:]
    @Published private(set) var masterVolume: Double?
    /// The volume keys' output is muted (its own mute, as with the mute key).
    @Published private(set) var masterMuted = false
    @Published private(set) var problem: String?
    @Published private(set) var openAtLogin = false
    @Published private(set) var askBeforeMicrophone = Settings.askBeforeMicrophone
    /// Lip sync for video is on (and its driver installed).
    @Published private(set) var lipSyncOn = false
    /// The lip-sync driver is installed.
    @Published private(set) var lipSyncInstalled = false
    /// How many iPhones and iPads can play at once on this network.
    @Published private(set) var pageLimit = WiFiGuard.startingLimit
    @Published private(set) var connecting: String?
    /// The microphone is on.
    @Published private(set) var listening = false
    /// Sync or Surround is running.
    @Published private(set) var working: Action?
    /// How the last Sync or Surround went, shown on its button for a moment.
    @Published private(set) var outcome: (action: Action, result: Outcome)?
    /// A message shown at the top of the panel (never a blocking pop-up). Only for problems.
    @Published private(set) var banner: (title: String, message: String, action: (title: String, url: URL)?)?
    /// Multi-Speaker couldn't turn on because System Audio Recording was declined: it turns on once that's
    /// allowed in System Settings.
    private var turnOnWhenAllowed = false
    private var bannerTimer: Timer?
    private var outcomeTimer: Timer?

    /// Everything that talks to macOS's sound service runs on the engine's queue (see `MultiSpeaker`);
    /// the panel only shows what it last read (`PanelState`), so it never waits.
    let engine = MultiSpeaker.shared
    private var timer: Timer?
    private var maintenanceQueued = false
    private var maintaining = false
    private var refreshing = false
    private var refreshAgain = false
    /// The panel is open: only then is it refreshed every 2 seconds; closed, only the menu bar icon follows.
    private var panelOpen = false
    private var lastActive: Bool?
    private var volumeObservation: Audio.VolumeObservation?
    private var observedVolumeDevice = AudioObjectID(kAudioObjectUnknown)
    /// A question shown inside the panel (see `PanelQuestion`), one at a time.
    @Published private(set) var question: PanelQuestion?

    func start() {
        let version = ProcessInfo.processInfo.operatingSystemVersion
        Log.note("SoundMaxxing \(OptionsViewVersion.current) started on macOS \(version.majorVersion).\(version.minorVersion).\(version.patchVersion), \(CrashReport.model())")
        retryCrashReport()
        engine.onPagesChanged = { [weak self] in self?.refresh() }
        engine.onStateChanged = { [weak self] in self?.refresh() }
        engine.onPaired = { [weak self] code in self?.paired(code) }
        engine.onListeningChanged = { [weak self] on in self?.listening = on }
        engine.onDeviceStarted = { [weak self] id in self?.deviceStarted(id) }
        engine.panelOpener = { done in
            DispatchQueue.main.async {
                Self.clickMenuBarIcon()
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
                    let panel = NSApp.windows.first { window in
                        window.isVisible && !String(describing: type(of: window)).contains("StatusBar") && window.frame.width >= 300
                    }
                    guard let panel else { return done(["ok": false]) }
                    done(["ok": true, "window": panel.windowNumber, "x": panel.frame.minX, "y": panel.frame.minY,
                          "width": panel.frame.width, "height": panel.frame.height])
                }
            }
        }
        engine.onProblem = { [weak self] message in self?.notify("SoundMaxxing", message) }
        engine.async { self.engine.startServing() }
        Audio.observe([kAudioHardwarePropertyDevices, kAudioHardwarePropertyDefaultOutputDevice]) { [weak self] in
            self?.followVolumeDevice()
            self?.queueMaintenance()
        }
        followVolumeDevice()
        refresh()
        // Asks for Bluetooth now, off the main thread (macOS waits for the answer), then shows paired speakers.
        DispatchQueue.global(qos: .utility).async {
            _ = Bluetooth.disconnectedSpeakers()
            DispatchQueue.main.async { [weak self] in self?.refresh() }
        }
    }

    /// The demo's `options` scene: the Options popover is open.
    @Published private(set) var demoShowsOptions = false

    /// The panel with example devices, for the README's pictures (SOUNDMAXXING_DEMO;
    /// `docs/images/make-pictures.mjs` takes them all). Nothing is connected and no sound device is touched.
    /// Opens the panel on the sharpest screen and prints its windows' numbers for `screencapture -l`, as
    /// `window <number> <width>x<height> panel` (or `other`, for the Options popover). Scenes, each with
    /// `-light` or `-dark`: `panel`, `syncing`, `microphone` (its question), `add` (the + card), `trouble`
    /// (the lines under devices that can't play well, and a muted one) and `options`.
    func startDemo(_ scene: String) {
        if scene.hasSuffix("-light") { NSApp.appearance = NSAppearance(named: .aqua) }
        if scene.hasSuffix("-dark") { NSApp.appearance = NSAppearance(named: .darkAqua) }
        func row(_ id: String, _ name: String, _ symbol: String, page: Bool = false) -> DeviceRow {
            DeviceRow(id: id, name: name, symbol: symbol, ticked: true, available: true, isPage: page, interrupted: false, paired: nil)
        }
        active = true
        masterVolume = 0.56
        speakers = [row("demo.mac", "MacBook Pro Speakers", "laptopcomputer"), row("demo.jbl", "JBL Flip 6", "hifispeaker"),
                    row("demo.display", "Studio Display", "display")]
        pages = [row("demo.ipad", "iPad 1", "ipad", page: true), row("demo.iphone", "iPhone 1", "iphone", page: true)]
        levels = ["demo.mac": 0.86, "demo.jbl": 0.64, "demo.display": 0.74, "demo.ipad": 0.9, "demo.iphone": 0.95]
        pageLimit = 24
        if scene.hasPrefix("syncing") {
            working = .sync
            listening = true
        }
        if scene.hasPrefix("trouble") {
            speakers[2].muted = true
            pages = [DeviceRow(id: "demo.ipad", name: "iPad 1", symbol: "ipad", ticked: true, available: false, isPage: true,
                               interrupted: false, paired: nil, status: "Not connected. Open SoundMaxxing on it."),
                     DeviceRow(id: "demo.iphone", name: "iPhone 1", symbol: "iphone", ticked: true, available: true, isPage: true,
                               interrupted: true, paired: nil, status: Self.pausedText(.wifi))]
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
            Self.clickMenuBarIcon()
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
                if scene.hasPrefix("microphone") {
                    self.ask("Use the microphone for a moment?", buttons: ["Allow Once", "Always Allow", "Don't Allow"],
                             icon: NSImage(systemSymbolName: "mic.fill", accessibilityDescription: nil)) { _ in }
                }
                if scene.hasPrefix("add") {
                    // Its code holds this project's page, not a real pairing link.
                    self.pairingCard(code: "demo", link: "https://github.com/therealjosemaria/SoundMaxxing#iphones-and-ipads", sent: false)
                }
                // Once a card has made the panel taller (macOS puts it back under the icon then): onto the
                // sharpest screen, top right, for 2x pictures.
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
                    if let retina = NSScreen.screens.max(by: { $0.backingScaleFactor < $1.backingScaleFactor }), let panel = Self.panelWindow {
                        panel.setFrameTopLeftPoint(NSPoint(x: retina.visibleFrame.maxX - panel.frame.width - 48, y: retina.visibleFrame.maxY - 24))
                    }
                    if scene.hasPrefix("options") { self.demoShowsOptions = true }
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
                        let panel = Self.panelWindow
                        for window in NSApp.windows where window.isVisible && !String(describing: type(of: window)).contains("StatusBar") {
                            print("window \(window.windowNumber) \(Int(window.frame.width))x\(Int(window.frame.height)) \(window === panel ? "panel" : "other")")
                        }
                        fflush(stdout)
                    }
                }
            }
        }
    }

    /// The panel's volume slider moves the moment the volume keys do, and every speaker follows at once.
    private func followVolumeDevice() {
        engine.async {
            let device = Audio.defaultOutput
            let volume = Audio.volume(of: device).map(Double.init)
            DispatchQueue.main.async {
                self.masterVolume = volume
                guard device != self.observedVolumeDevice else { return }
                self.observedVolumeDevice = device
                self.volumeObservation = Audio.VolumeObservation(device: device) { [weak self] in self?.volumeChanged() }
            }
        }
    }

    private func volumeChanged() {
        engine.async {
            let volume = Audio.volume(of: Audio.defaultOutput).map(Double.init)
            let muted = Audio.isMuted(Audio.defaultOutput)
            self.engine.applyGainsNow()
            DispatchQueue.main.async {
                self.masterVolume = volume
                self.masterMuted = muted
                if let volume { Log.settled("volume") { "volume for all speakers: \(Int((volume * 100).rounded()))%" } }
            }
        }
    }

    private func queueMaintenance() {
        guard !maintenanceQueued else { return }
        maintenanceQueued = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
            self?.maintenanceQueued = false
            self?.maintain()
        }
    }

    /// After macOS's devices changed (see `MultiSpeaker.maintain`; it runs every 2 seconds by itself while
    /// it plays). Skipped while the last one is still running.
    private func maintain() {
        guard !maintaining else { return }
        maintaining = true
        engine.async {
            self.engine.maintain()
            DispatchQueue.main.async { self.maintaining = false }
        }
        refresh()
    }

    /// The panel opened: it shows everything, and stays current every 2 seconds while it's open.
    func panelOpened() {
        panelOpen = true
        if turnOnWhenAllowed, !active, AudioCapturePermission.status == .allowed {
            turnOnWhenAllowed = false
            dismissBanner()
            setActive(true)
        }
        askAboutCrash()
        refresh()
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in self?.refresh() }
        timer?.tolerance = 0.2
    }

    /// The panel closed: nothing is read on a timer any more, and an open question goes unanswered (unless
    /// it stays: the + card while AirDrop has its window open).
    func panelClosed() {
        panelOpen = false
        timer?.invalidate()
        timer = nil
        if question?.stays != true { answer(-1) }
    }

    /// Asks something inside the panel; the panel stays open around it. `handler` gets the button's
    /// index, or -1 if the panel closed first.
    func ask(_ title: String, _ message: String = "", buttons: [String], icon: NSImage? = nil, picture: NSImage? = nil,
             tag: String? = nil, stays: Bool = false, handler: @escaping (Int) -> Void) {
        answer(-1)
        question = PanelQuestion(title: title, message: message, icon: icon ?? NSApp.applicationIconImage, picture: picture,
                                 buttons: buttons, tag: tag, stays: stays, handler: handler)
    }

    func answer(_ choice: Int) {
        guard let open = question else { return }
        question = nil
        open.handler(choice)
    }

    /// What the panel shows, read on the engine's queue.
    private struct PanelState {
        var speakers: [DeviceRow] = []
        var pages: [DeviceRow] = []
        var levels: [String: Double] = [:]
        var masterVolume: Double?
        var masterMuted = false
        var active = false
        var listening = false
        var pageLimit = WiFiGuard.startingLimit
        var problem: String?
        var openAtLogin = false
        var lipSyncOn = false
        var lipSyncInstalled = false
    }

    /// Reads everything the panel shows, on the engine's queue, then shows it. Calls while one is under way
    /// make one more afterwards.
    func refresh() {
        guard TestOptions.demo == nil else { return }  // the demo shows its example devices only
        guard panelOpen else { return refreshIcon() }
        guard !refreshing else { refreshAgain = true; return }
        refreshing = true
        engine.async {
            let state = self.readState()
            DispatchQueue.main.async {
                self.show(state)
                self.refreshing = false
                if self.refreshAgain {
                    self.refreshAgain = false
                    self.refresh()
                }
            }
        }
    }

    /// With the panel closed, only what the menu bar icon and the Control Center switch show.
    private func refreshIcon() {
        engine.async {
            let active = self.engine.isActive, listening = self.engine.isListening
            DispatchQueue.main.async {
                self.active = active
                self.listening = listening
                if active != self.lastActive {
                    self.lastActive = active
                    if #available(macOS 26.0, *) { ControlCenter.shared.reloadControls(ofKind: Self.controlKind) }
                }
            }
        }
    }

    /// On the engine's queue.
    private func readState() -> PanelState {
        var state = PanelState()
        let ticked = Set(Settings.selected)
        let devices = Audio.outputDevices()
        let muted = Settings.muted
        let sharing = engine.bluetoothSharing()
        var rows = devices.map { device in
            DeviceRow(id: device.uid, name: device.displayName, symbol: Self.symbol(for: device), ticked: ticked.contains(device.uid),
                      available: true, isPage: false, interrupted: false, paired: nil,
                      status: sharing.contains(device.uid) ? Self.bluetoothSharingText : nil, muted: muted.contains(device.uid))
        }
        let connected = Set(devices.map(\.uid))
        for paired in (Bluetooth.allowed ? Bluetooth.disconnectedSpeakers() : []) where !connected.contains(paired.outputUID) {
            rows.append(DeviceRow(id: paired.outputUID, name: Settings.speakerName(paired.outputUID, or: paired.name), symbol: "hifispeaker",
                                  ticked: ticked.contains(paired.outputUID),
                                  available: false, isPage: false, interrupted: false, paired: paired))
        }
        state.speakers = rows

        let open = StreamServer.shared.speakers
        let tickedPages = Set(Settings.tickedPages)
        // A device that wants to play but has to wait for room on the Wi‑Fi, or is paused because its Wi‑Fi
        // can't keep up, shows ticked with an orange icon, like one paused by iOS.
        var pageRows = open.map { page in
            let reason = engine.wifi.pauseReason(page.id)
            let room = engine.isWaitingForRoom(page.id)
            let waiting = room || reason != nil
            // Its sound stopped on the device itself (iOS paused it for a call or Siri, or it needs a tap).
            let soundPaused = tickedPages.contains(page.id) && engine.isPlaying && page.stats["soundRunning"] == 0
                && (page.stats["ageMs"] ?? .infinity) < MultiSpeaker.staleReportMs
            let status = reason.map(Self.pausedText) ?? (room ? "Waiting for room on the Wi‑Fi." : soundPaused ? "Its sound is paused. Tap Resume on it." : nil)
            return DeviceRow(id: page.id, name: page.name, symbol: Self.pageSymbol(page.kind), ticked: tickedPages.contains(page.id) || waiting,
                             available: true, isPage: true, interrupted: page.stats["soundRunning"] == 0 || waiting, paired: nil,
                             status: status, muted: muted.contains(page.id))
        }
        for id in Settings.tickedPages where !open.contains(where: { $0.id == id }) {
            let name = engine.pageName(id)
            pageRows.append(DeviceRow(id: id, name: name, symbol: Self.pageSymbol(name), ticked: true, available: false,
                                      isPage: true, interrupted: false, paired: nil, status: "Not connected. Open SoundMaxxing on it."))
        }
        state.pages = pageRows
        state.levels = Dictionary(uniqueKeysWithValues: (rows + pageRows).map { ($0.id, engine.level(of: $0.id)) })
        state.masterVolume = Audio.volume(of: Audio.defaultOutput).map(Double.init)
        state.masterMuted = Audio.isMuted(Audio.defaultOutput)
        state.active = engine.isActive
        state.listening = engine.isListening
        state.pageLimit = engine.pageLimit
        state.problem = engine.problem ?? StreamServer.shared.startError
        state.openAtLogin = SMAppService.mainApp.status == .enabled
        state.lipSyncInstalled = LipSyncOutput.isInstalled
        state.lipSyncOn = Settings.lipSyncEnabled && state.lipSyncInstalled
        return state
    }

    private func show(_ state: PanelState) {
        speakers = state.speakers
        pages = state.pages
        levels = state.levels
        masterVolume = state.masterVolume
        masterMuted = state.masterMuted
        active = state.active
        listening = state.listening
        pageLimit = state.pageLimit
        problem = state.problem
        openAtLogin = state.openAtLogin
        lipSyncOn = state.lipSyncOn
        lipSyncInstalled = state.lipSyncInstalled
        if active != lastActive {
            lastActive = active
            if #available(macOS 26.0, *) { ControlCenter.shared.reloadControls(ofKind: Self.controlKind) }
        }
    }

    // MARK: Actions

    func setActive(_ on: Bool) {
        Log.note("panel: Multi-Speaker \(on ? "on" : "off")")
        active = on  // the switch moves at once; the rest follows when it's done
        engine.async {
            var error: String?
            if on { error = self.engine.activate(askAgain: true) } else { self.engine.deactivate() }
            DispatchQueue.main.async {
                if let error {
                    // Declined again: a button to the right place in System Settings, and Multi-Speaker turns
                    // on by itself once it's allowed there (see `panelOpened`).
                    let declined = error == EngineError.capture.localizedDescription
                    self.turnOnWhenAllowed = declined
                    self.notify("Can't turn on Multi-Speaker", error, action: declined ? ("Open Settings", AudioCapturePermission.settings) : nil)
                }
                self.refresh()
            }
        }
    }

    func toggle(_ row: DeviceRow) {
        Log.note("panel: \(row.ticked ? "turned off" : "turned on") \(logName(row))")
        if row.isPage {
            engine.async {
                _ = self.engine.setPageTicked(row.id, !row.ticked)
                let error = !row.ticked && !self.engine.isActive ? self.engine.activate() : nil
                DispatchQueue.main.async {
                    if let error { self.notify("Can't turn on Multi-Speaker", error) }
                    self.refresh()
                }
            }
            return
        }
        if let paired = row.paired, !row.ticked {
            connecting = row.id
            DispatchQueue.global(qos: .userInitiated).async {
                let uid = Bluetooth.connect(paired)
                if let uid { self.engine.async { _ = self.engine.setSelected(uid, true) } }
                DispatchQueue.main.async {
                    self.connecting = nil
                    if uid == nil {
                        self.notify("Couldn't connect \(paired.name)", "Make sure it's on and not connected to another device, like your phone.")
                    }
                    self.refresh()
                }
            }
            return
        }
        engine.async { _ = self.engine.setSelected(row.id, !row.ticked) }
        refresh()
    }

    /// Renames a device in SoundMaxxing: an iPhone or iPad (its page shows the name too), or a Mac speaker
    /// (macOS keeps its own name; an empty name goes back to it).
    func rename(_ id: String, _ name: String) {
        if let row = (speakers + pages).first(where: { $0.id == id }) { Log.note("panel: renamed \(logName(row))") }
        let isPage = pages.contains { $0.id == id }
        engine.async { isPage ? self.engine.renamePage(id, to: name) : self.engine.renameSpeaker(id, to: name) }
        refresh()
    }

    func setLevel(_ id: String, _ value: Double) {
        // Moving a muted device's slider brings it back, as in a media player.
        if (speakers + pages).first(where: { $0.id == id })?.muted == true { setMuted(id, false) }
        engine.async { self.engine.setLevel(id, value) }
        levels[id] = value
        if let row = (speakers + pages).first(where: { $0.id == id }) {
            let name = logName(row)
            Log.settled("volume \(id)") { "panel: volume of \(name) \(Int((value * 100).rounded()))%" }
        }
    }

    /// The speaker icon left of a device's slider: mutes it or brings it back at the same volume.
    func toggleMute(_ row: DeviceRow) {
        let on = !((speakers + pages).first { $0.id == row.id }?.muted ?? row.muted)
        Log.note("panel: \(on ? "muted" : "unmuted") \(logName(row))")
        setMuted(row.id, on)
    }

    /// How the log calls a device (see `LogName`): what it is, from its icon, and a number.
    private func logName(_ row: DeviceRow) -> String {
        let kinds = ["laptopcomputer": row.isPage ? "Mac" : "Mac speakers", "hifispeaker": "Bluetooth speaker",
                     "airpodspro": "AirPods", "display": "display", "airplayaudio": "AirPlay speaker", "ipad": "iPad", "iphone": "iPhone"]
        return LogName.of(row.id, kinds[row.symbol] ?? (row.isPage ? "Browser" : "speaker"))
    }

    private func setMuted(_ id: String, _ on: Bool) {
        if let index = speakers.firstIndex(where: { $0.id == id }) { speakers[index].muted = on }
        if let index = pages.firstIndex(where: { $0.id == id }) { pages[index].muted = on }
        engine.async { self.engine.setMuted(id, on) }
    }

    /// Same as the volume keys: changes every speaker together, keeping their balance.
    func setMasterVolume(_ value: Double) {
        if masterMuted { toggleMasterMute() }
        engine.async { Audio.setVolume(of: Audio.defaultOutput, to: Float(value)) }
        masterVolume = value
    }

    /// The speaker icon left of the volume for all speakers: the same as the mute key.
    func toggleMasterMute() {
        let on = !masterMuted
        Log.note("panel: \(on ? "muted" : "unmuted") all speakers")
        masterMuted = on
        engine.async {
            Audio.setMute(Audio.defaultOutput, on)
            self.engine.applyGainsNow()
        }
    }

    /// The line under a device paused because it couldn't keep up, saying why and what helps.
    static func pausedText(_ reason: WiFiGuard.PauseReason) -> String {
        switch reason {
        case .background: return "Paused: it's in the background. Open SoundMaxxing on it to play."
        case .wifi: return "Paused: its Wi‑Fi is too weak. Move it closer to the router."
        case .slow: return "Paused: it fell behind. It tries again by itself."
        }
    }

    /// Under each Bluetooth speaker while two or more play (see `MultiSpeaker.bluetoothSharing`).
    static let bluetoothSharingText = "Two Bluetooth speakers at once can crackle. For clean sound, connect one to another device that plays SoundMaxxing."


    func setOpenAtLogin(_ on: Bool) {
        Log.note("panel: Open at Login \(on ? "on" : "off")")
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
        } catch {
            notify("Couldn't change Open at Login", error.localizedDescription)
        }
        refresh()
    }

    func setAskBeforeMicrophone(_ on: Bool) {
        Log.note("panel: Ask Before Using the Microphone \(on ? "on" : "off")")
        Settings.askBeforeMicrophone = on
        askBeforeMicrophone = on
    }


    /// Sync: with the microphone (when allowed) every device is measured and lined up in about a second;
    /// without it, every device is re-timed from what it reports.
    func syncNow() {
        guard working == nil else { return }
        Log.note("panel: Sync")
        withMicrophone { allowed in
            if allowed {
                self.run(.sync) { try self.engine.listenSync() }
            } else {
                self.run(.sync) { try self.engine.onQueue { try self.engine.syncAll() } }
            }
        }
    }

    /// Surround: every speaker equally loud, measured with the microphone.
    func surroundNow() {
        guard working == nil else { return }
        Log.note("panel: Surround")
        withMicrophone { allowed in
            // Without the microphone there's nothing to measure: say so on the button.
            guard allowed else {
                let blocked = [.denied, .restricted].contains(AVCaptureDevice.authorizationStatus(for: .audio))
                return self.show(.surround, .partly(Microphone.uid() == nil ? "Surround needs a microphone."
                    : blocked ? "Surround needs the microphone: System Settings > Privacy & Security > Microphone."
                    : "Surround needs the microphone."))
            }
            self.run(.surround) { try self.engine.surroundBalance() }
        }
    }

    /// A device just started playing: line it up with the microphone if it needs it (a Bluetooth speaker,
    /// or a display that doesn't state its delay) and the microphone is always allowed. Otherwise its
    /// reported delay is used right away.
    private func deviceStarted(_ id: String) {
        guard !Settings.askBeforeMicrophone, Microphone.isAuthorized else { return }
        engine.async {
            guard self.engine.needsListening(id) else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                guard self.working == nil, self.active, !self.listening else { return }
                self.run(.sync) { try self.engine.listenSync(ids: [id]) }
            }
        }
    }

    /// Runs a sync or Surround off the main thread and shows how it went on its button.
    private func run(_ action: Action, _ body: @escaping () throws -> [String]) {
        working = action
        outcome = nil
        DispatchQueue.global(qos: .userInitiated).async {
            let result = Result { try body() }
            DispatchQueue.main.async {
                self.working = nil
                switch result {
                case .success(let lines):
                    // A device that couldn't be heard or timed shows on the button, with the details.
                    let unheard = lines.filter { $0.contains(": couldn't") }
                    self.show(action, unheard.isEmpty ? .done : .partly(lines.joined(separator: "\n")))
                    Log.note("\(action == .sync ? "Sync" : "Surround"): " + (unheard.isEmpty ? "done" : "\(unheard.count) of \(lines.count) devices not heard"))
                case .failure(let error):
                    self.show(action, .partly(error.localizedDescription))
                    Log.note("\(action == .sync ? "Sync" : "Surround") failed: \(error.localizedDescription)")
                }
                self.refresh()
            }
        }
    }

    /// Shows how it went on the action's button for a few seconds (a check, or an orange mark with the
    /// detail on hover).
    private func show(_ action: Action, _ result: Outcome) {
        outcome = (action, result)
        outcomeTimer?.invalidate()
        outcomeTimer = Timer.scheduledTimer(withTimeInterval: 4, repeats: false) { [weak self] _ in self?.outcome = nil }
    }

    /// Asks before using the microphone, unless Always Allow was chosen. macOS also asks, once.
    private func withMicrophone(_ completion: @escaping (Bool) -> Void) {
        guard Microphone.uid() != nil else { return completion(false) }
        guard Settings.askBeforeMicrophone else { return Microphone.requestAccess(completion) }
        ask("Use the microphone for a moment?", buttons: ["Allow Once", "Always Allow", "Don't Allow"],
            icon: NSImage(systemSymbolName: "mic.fill", accessibilityDescription: nil)) { choice in
            let answers = ["allowed once", "always allowed", "not allowed"]
            Log.note("panel: microphone " + (answers.indices.contains(choice) ? answers[choice] : "question closed"))
            switch choice {
            case 0: Microphone.requestAccess(completion)
            case 1:
                self.setAskBeforeMicrophone(false)
                Microphone.requestAccess(completion)
            case 2: completion(false)
            default: break  // the panel closed: nothing runs
            }
        }
    }

    /// The + question: a QR code that pairs one device (see `Pairing`). It closes by itself once the device
    /// has paired. Another Mac can't scan it well with its camera, so the link can also go by AirDrop (it
    /// opens in the other device's browser) or be copied; either keeps it working for 10 minutes.
    func addPage() {
        Log.note("panel: + (add a device)")
        let code = StreamServer.shared.startPairing()
        pairingCard(code: code, link: StreamServer.pageURL + "/#pair=" + code, sent: false)
    }

    /// The + card. After AirDrop it stays, as a question in the panel does (even if AirDrop's window closed the
    /// panel, which then opens again when AirDrop is done), and closes by itself once the device has paired.
    /// A link that has left the Mac works for 10 minutes.
    private func pairingCard(code: String, link: String, sent: Bool) {
        let url = URL(string: link)
        let canAirDrop = url.map(AirDropSender.canSend) ?? false
        let buttons = ["Done"] + (canAirDrop ? ["AirDrop"] : []) + ["Copy Link"]
        ask("Scan with your device", buttons: buttons, picture: Self.qrCode(for: link), tag: code, stays: sent) { choice in
            Log.note("panel: + card: " + (buttons.indices.contains(choice) ? buttons[choice] : "closed"))
            switch buttons.indices.contains(choice) ? buttons[choice] : "" {
            case "AirDrop":
                guard let url else { return }
                StreamServer.shared.endPairing(code, keepForSeconds: 600)
                self.pairingCard(code: code, link: link, sent: true)
                AirDropSender.shared.send(url, finished: { [weak self] in
                    if self?.panelOpen == false && self?.question?.tag == code { self?.showPanel() }
                }, otherwise: { [weak self] in
                    Log.note("AirDrop didn't open: the link was copied instead")
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(link, forType: .string)
                    self?.notify("AirDrop didn't open", "The link is copied instead: send it to the device another way.")
                })
            case "Copy Link":
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(link, forType: .string)
                StreamServer.shared.endPairing(code, keepForSeconds: 600)
            default:
                // Done, or the panel closed: the code stops working, unless its link was sent.
                StreamServer.shared.endPairing(code, keepForSeconds: sent ? 600 : 0)
            }
        }
    }

    /// A device paired with this code: its question closes.
    private func paired(_ code: String) {
        if question?.tag == code { answer(0) }
        refresh()
    }

    /// Lip sync for video: on, or off. The first time, it installs its small audio driver (macOS asks for
    /// the Mac's password once, and the sound pauses for a few seconds while it loads).
    func setLipSync(_ on: Bool) {
        Log.note("panel: Lip Sync for Video \(on ? "on" : "off")")
        guard on, !lipSyncInstalled else {
            engine.async { self.engine.setLipSync(on) }
            return refresh()
        }
        ask("Turn on lip sync for video?", "SoundMaxxing adds a small audio driver so video waits for your speakers.",
            buttons: ["Turn On", "Cancel"]) { choice in
            guard choice == 0 else { return }
            Settings.lipSyncEnabled = true
            DispatchQueue.global(qos: .userInitiated).async {
                let installed = LipSyncOutput.install()
                DispatchQueue.main.async {
                    if !installed { self.notify("Lip sync isn't on", "The driver wasn't added (the password prompt was cancelled).") }
                    self.refresh()
                }
            }
        }
    }

    /// Asks, then removes SoundMaxxing completely (see `Uninstaller`) and quits.
    func uninstall() {
        ask("Uninstall SoundMaxxing?", Uninstaller.summary, buttons: ["Uninstall", "Cancel"]) { choice in
            guard choice == 0 else { return }
            Log.note("panel: uninstalled")
            self.engine.onQueue { self.engine.prepareForQuit() }
            Uninstaller.run()
            exit(0)
        }
    }

    /// After a crash: asks, once, whether to send the report (see `CrashReport`). Nothing is sent otherwise.
    private func askAboutCrash() {
        guard question == nil, TestOptions.demo == nil else { return }
        DispatchQueue.global(qos: .utility).async {
            guard let report = CrashReport.pending() else { return }
            DispatchQueue.main.async {
                guard self.panelOpen, self.question == nil else { return }
                self.ask("SoundMaxxing quit unexpectedly", "Send a report so it can be fixed? It says what failed and what the app did just before, without names or addresses.",
                         buttons: ["Send Report", "Don't Send"]) { choice in
                    guard choice >= 0 else { return }  // the panel closed: asked again next time
                    CrashReport.markHandled(report)
                    guard choice == 0 else { return Log.note("crash report not sent: the person chose not to") }
                    UserDefaults.standard.set(report.path, forKey: "crashReportToSend")
                    CrashReport.send(report) { sent in
                        if sent { UserDefaults.standard.removeObject(forKey: "crashReportToSend") }
                        self.notify(sent ? "Thanks, the report was sent" : "The report couldn't be sent",
                                    sent ? "It's now an issue on GitHub." : "SoundMaxxing will try again the next time it starts.")
                    }
                }
            }
        }
    }

    /// A report the person chose to send, that didn't get through last time: tried again, once.
    private func retryCrashReport() {
        guard let path = UserDefaults.standard.string(forKey: "crashReportToSend") else { return }
        UserDefaults.standard.removeObject(forKey: "crashReportToSend")
        guard FileManager.default.fileExists(atPath: path) else { return }
        CrashReport.send(URL(fileURLWithPath: path)) { _ in }
    }

    /// Removes one iPhone or iPad: it's forgotten and disconnected, and has to scan the code to come back.
    func removePage(_ row: DeviceRow) {
        ask("Remove “\(row.name)”?", "To add it again, scan the code.", buttons: ["Remove", "Cancel"],
            icon: NSImage(systemSymbolName: Self.pageSymbol(row.name), accessibilityDescription: nil)) { choice in
            guard choice == 0 else { return }
            Log.note("panel: removed \(self.logName(row))")
            self.engine.async { self.engine.forgetPage(row.id) }
            self.refresh()
        }
    }

    func showProblem() {
        let audio = problem?.contains("System Audio Recording") == true
        if let url = audio ? AudioCapturePermission.settings : URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy") {
            NSWorkspace.shared.open(url)
        }
    }

    /// The banner's button: opens where it points, and the banner goes.
    func bannerAction() {
        guard let action = banner?.action else { return }
        NSWorkspace.shared.open(action.url)
        dismissBanner()
    }

    func quit() { NSApp.terminate(nil) }

    /// Clicks the menu bar icon, which opens (or closes) the panel.
    private static func clickMenuBarIcon() {
        func button(in view: NSView?) -> NSStatusBarButton? {
            guard let view else { return nil }
            if let button = view as? NSStatusBarButton { return button }
            return view.subviews.lazy.compactMap { button(in: $0) }.first
        }
        // The icon on the sharpest screen (the Mac's own, usually), so the panel opens there.
        let icons = NSApp.windows.filter { String(describing: type(of: $0)).contains("StatusBar") }
            .sorted { ($0.screen?.backingScaleFactor ?? 1) > ($1.screen?.backingScaleFactor ?? 1) }
        for window in icons {
            if let found = button(in: window.contentView) { return found.performClick(nil) }
        }
    }

    /// The panel's window, while it's open.
    private static var panelWindow: NSWindow? {
        NSApp.windows.first { window in
            window.isVisible && !String(describing: type(of: window)).contains("StatusBar") && window.frame.width >= 300
                && window.frame.width <= 340
        }
    }

    /// Opens the panel under the menu bar icon, on the screen you're using (the one with the pointer).
    func showPanel() {
        if let open = Self.panelWindow {
            NSApp.activate(ignoringOtherApps: true)
            return open.makeKeyAndOrderFront(nil)
        }
        Self.clickMenuBarIcon()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
            // The screen the panel is on, from where it is (its `screen` can lag just after it opens).
            func screen(at point: NSPoint) -> NSScreen? { NSScreen.screens.first { NSMouseInRect(point, $0.frame, false) } }
            guard let panel = Self.panelWindow, let from = screen(at: NSPoint(x: panel.frame.midX, y: panel.frame.maxY - 4)),
                  let here = screen(at: NSEvent.mouseLocation), here != from else { return }
            // Same distance from the right edge as on the icon's screen, just under this screen's menu bar.
            let fromRight = from.frame.maxX - panel.frame.minX
            let x = min(max(here.frame.maxX - fromRight, here.frame.minX + 8), here.frame.maxX - panel.frame.width - 8)
            panel.setFrameTopLeftPoint(NSPoint(x: x, y: here.visibleFrame.maxY))
        }
    }

    // MARK: Helpers

    /// Shows a problem at the top of the panel for a while. Never blocks.
    func notify(_ title: String, _ message: String, action: (title: String, url: URL)? = nil) {
        banner = (title, message, action)
        bannerTimer?.invalidate()
        bannerTimer = Timer.scheduledTimer(withTimeInterval: 15, repeats: false) { [weak self] _ in self?.banner = nil }
    }

    func dismissBanner() { banner = nil }

    /// A QR code at most `side` points wide, crisp on any screen: whole pixels per square, at 1x and 2x.
    private static func qrCode(for text: String, side: CGFloat = 220) -> NSImage? {
        guard let filter = CIFilter(name: "CIQRCodeGenerator") else { return nil }
        filter.setValue(Data(text.utf8), forKey: "inputMessage")
        filter.setValue("M", forKey: "inputCorrectionLevel")
        guard let code = filter.outputImage, code.extent.width > 0 else { return nil }
        let perSquare = max(1, (side / code.extent.width).rounded(.down))
        let size = NSSize(width: code.extent.width * perSquare, height: code.extent.height * perSquare)
        let image = NSImage(size: size)
        let context = CIContext()
        for scale in [1.0, 2.0] {
            let scaled = code.transformed(by: CGAffineTransform(scaleX: perSquare * scale, y: perSquare * scale))
            guard let bitmap = context.createCGImage(scaled, from: scaled.extent) else { return nil }
            let representation = NSBitmapImageRep(cgImage: bitmap)
            representation.size = size
            image.addRepresentation(representation)
        }
        return image
    }

    /// From a kind ("iPad") or a name ("iPad 2").
    private static func pageSymbol(_ kindOrName: String) -> String {
        if kindOrName.localizedCaseInsensitiveContains("ipad") { return "ipad" }
        if kindOrName.localizedCaseInsensitiveContains("iphone") || kindOrName.localizedCaseInsensitiveContains("android") { return "iphone" }
        if kindOrName.localizedCaseInsensitiveContains("mac") { return "laptopcomputer" }
        return "macbook.and.iphone"
    }

    private static func symbol(for device: OutputDevice) -> String {
        switch device.transport {
        case kAudioDeviceTransportTypeBuiltIn: return "laptopcomputer"
        case kAudioDeviceTransportTypeBluetooth, kAudioDeviceTransportTypeBluetoothLE:
            return device.name.localizedCaseInsensitiveContains("airpods") ? "airpodspro" : "hifispeaker"
        case kAudioDeviceTransportTypeHDMI, kAudioDeviceTransportTypeDisplayPort: return "display"
        case kAudioDeviceTransportTypeAirPlay: return "airplayaudio"
        default: return "speaker.wave.2"
        }
    }
}

// MARK: - Panel

struct PanelView: View {
    @ObservedObject var model: AppModel
    @State private var showingOptions = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Multi-Speaker").font(.system(size: 13, weight: .semibold))
                Spacer()
                Toggle("", isOn: Binding(get: { model.active }, set: { model.setActive($0) }))
                    .toggleStyle(.switch)
                    .labelsHidden()
                    .accessibilityLabel("Multi-Speaker")
            }
            .padding(.horizontal, 14)
            .padding(.top, 12)
            .padding(.bottom, 8)

            if let volume = model.masterVolume {
                VolumeSlider(value: Binding(get: { volume }, set: { model.setMasterVolume($0) }), large: true,
                             muted: model.masterMuted, onMute: model.toggleMasterMute)
                    .padding(.horizontal, 14)
                    .padding(.bottom, 10)
                    .help("All speakers")
            }

            if let banner = model.banner {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "exclamationmark.circle.fill").foregroundStyle(.orange)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(banner.title).font(.system(size: 11, weight: .semibold))
                        Text(banner.message).font(.system(size: 11)).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        if let action = banner.action {
                            Button(action.title, action: model.bannerAction)
                                .controlSize(.small)
                                .padding(.top, 3)
                        }
                    }
                    Spacer(minLength: 4)
                    Button(action: model.dismissBanner) { Image(systemName: "xmark").font(.system(size: 9, weight: .bold)) }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Dismiss")
                }
                .padding(10)
                .background(RoundedRectangle(cornerRadius: 8).fill(Color.orange.opacity(0.12)))
                .padding(.horizontal, 10)
                .padding(.bottom, 8)
            }

            if let problem = model.problem {
                Button(action: model.showProblem) {
                    Label(problem, systemImage: "exclamationmark.triangle.fill")
                        .font(.system(size: 11))
                        .foregroundStyle(.orange)
                        .lineLimit(3)
                        .multilineTextAlignment(.leading)
                }
                .buttonStyle(.plain)
                .padding(.horizontal, 14)
                .padding(.bottom, 8)
            }

            Divider().padding(.horizontal, 14).padding(.bottom, 4)
            ForEach(model.speakers) { row in deviceRow(row) }
            ForEach(model.pages) { row in deviceRow(row) }
            AddRow(action: model.addPage, limit: model.pageLimit)

            Divider().padding(.horizontal, 14).padding(.vertical, 6)
            HStack(spacing: 8) {
                ActionButton(symbol: "arrow.triangle.2.circlepath", title: "Sync", action: .sync, model: model, run: model.syncNow)
                ActionButton(symbol: "hifispeaker.2", title: "Surround", action: .surround, model: model, run: model.surroundNow)
            }
            .disabled(!model.active)
            .padding(.horizontal, 14)

            Divider().padding(.horizontal, 14).padding(.vertical, 6)
            HStack {
                // Options open in a popover, not a menu: a menu from this panel didn't appear at all when
                // the panel was on a second display.
                Button { showingOptions.toggle() } label: {
                    Image(systemName: "ellipsis.circle").frame(width: 22, height: 22).contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .help("Options")
                .accessibilityLabel("Options")
                .popover(isPresented: $showingOptions, arrowEdge: .bottom) {
                    OptionsView(model: model) { showingOptions = false }
                }
                Spacer()
                Button(action: model.quit) { Image(systemName: "power").frame(width: 22, height: 22).contentShape(Rectangle()) }
                    .buttonStyle(.borderless)
                    .keyboardShortcut("q")
                    .help("Quit")
            }
            .font(.system(size: 13))
            .padding(.horizontal, 14)
            .padding(.bottom, 10)
        }
        .frame(width: 320)
        // Its own height, or more if a question's card needs it.
        .frame(minHeight: model.question == nil ? nil : model.question?.picture == nil ? 260 : 500)
        .fixedSize(horizontal: false, vertical: true)
        .overlay {
            if let question = model.question {
                ZStack {
                    // The panel behind, dimmed; clicks on it wait for the answer.
                    Color.black.opacity(0.22).contentShape(Rectangle()).onTapGesture {}
                    QuestionView(question: question) { model.answer($0) }
                }
            }
        }
        .onAppear { model.panelOpened() }
        .onDisappear { model.panelClosed() }
        .onChange(of: model.demoShowsOptions) { open in showingOptions = open }
    }

    private func deviceRow(_ row: AppModel.DeviceRow) -> some View {
        let busy = model.connecting == row.id
        return DeviceRowView(symbol: row.symbol, name: row.name, ticked: row.ticked, available: row.available,
                             lit: model.active && row.ticked && row.available, interrupted: row.interrupted, busy: busy,
                             status: row.status, action: { model.toggle(row) }, rename: { model.rename(row.id, $0) },
                             remove: row.isPage ? { model.removePage(row) } : nil) {
            if row.ticked && row.available {
                VolumeSlider(value: Binding(get: { model.levels[row.id] ?? 1 }, set: { model.setLevel(row.id, $0) }), large: false,
                             muted: row.muted, onMute: { model.toggleMute(row) })
            }
        }
    }
}

/// Sync or Surround: an icon and one word. While it listens, the icon becomes an orange microphone.
private struct ActionButton: View {
    let symbol: String
    let title: String
    let action: AppModel.Action
    @ObservedObject var model: AppModel
    let run: () -> Void
    @State private var hovering = false

    var body: some View {
        let working = model.working == action
        let outcome = model.outcome?.action == action ? model.outcome?.result : nil
        Button(action: run) {
            HStack(spacing: 6) {
                ZStack {
                    if working && model.listening {
                        PulsingMic()
                    } else if working {
                        ProgressView().controlSize(.small)
                    } else if case .done = outcome {
                        Image(systemName: "checkmark").foregroundStyle(Color.accentColor)
                    } else if case .partly = outcome {
                        Image(systemName: "exclamationmark.circle").foregroundStyle(.orange)
                    } else {
                        Image(systemName: symbol)
                    }
                }
                .font(.system(size: 12, weight: .medium))
                .frame(width: 18)
                Text(title).font(.system(size: 12, weight: .medium))
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 7)
            .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(hovering ? 0.12 : 0.07)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(model.working != nil)
        .onHover { hovering = $0 }
        .help(outcomeHelp(outcome) ?? title)
    }

    private func outcomeHelp(_ outcome: AppModel.Outcome?) -> String? {
        if case .partly(let detail) = outcome { return detail }
        return nil
    }
}

/// The microphone is on: an orange microphone (macOS's colour for it) that gently pulses.
private struct PulsingMic: View {
    @State private var dim = false
    var body: some View {
        Image(systemName: "mic.fill")
            .foregroundStyle(.orange)
            .opacity(dim ? 0.35 : 1)
            .onAppear { withAnimation(.easeInOut(duration: 0.7).repeatForever()) { dim = true } }
    }
}

/// A device: a round icon, blue when it's on (paler while Multi-Speaker is off), its name, and (when on)
/// its volume slider, as in Control Center. The icon is its switch. Any device's name is renamed the way a
/// file is in Finder: click the name (it's highlighted under the pointer), type, then Return, the check in
/// the field or a click anywhere else keeps it; Escape leaves it as it was. Hovering an iPhone or iPad
/// shows its remove button.
private struct DeviceRowView<Extra: View>: View {
    let symbol: String
    let name: String
    let ticked: Bool
    let available: Bool
    let lit: Bool
    let interrupted: Bool
    let busy: Bool
    /// A line under the name when something keeps it from playing well.
    let status: String?
    let action: () -> Void
    let rename: ((String) -> Void)?
    let remove: (() -> Void)?
    @ViewBuilder let extra: () -> Extra
    @State private var hovering = false
    @State private var hoveringIcon = false
    @State private var hoveringName = false
    @State private var editing = false
    @State private var draft = ""
    @State private var clickAway = ClickAway()
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                Button(action: action) {
                    ZStack {
                        Circle().fill(interrupted && ticked ? Color.orange
                                      : ticked ? Color.accentColor.opacity(lit ? 1 : 0.45) : Color.primary.opacity(hoveringIcon ? 0.18 : 0.1))
                            .brightness(ticked && hoveringIcon ? 0.08 : 0)
                        Image(systemName: symbol)
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(ticked ? Color.white : Color.primary)
                    }
                    .frame(width: 26, height: 26)
                    .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .onHover { hoveringIcon = $0 }
                .help(ticked ? "Turn off" : "Turn on")
                if editing {
                    TextField("", text: $draft)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(size: 13))
                        .overlay(alignment: .trailing) {
                            Button { finishEditing(keep: true) } label: {
                                Image(systemName: "checkmark.circle.fill").font(.system(size: 13)).foregroundStyle(Color.accentColor)
                            }
                            .buttonStyle(.plain)
                            .padding(.trailing, 4)
                            .help("Done")
                        }
                        .focused($focused)
                        .onSubmit { finishEditing(keep: true) }
                        .onExitCommand { finishEditing(keep: false) }
                        .onChange(of: focused) { focused in if !focused { finishEditing(keep: true) } }
                        .onAppear {
                            focused = true
                            clickAway.start()
                        }
                } else {
                    nameLabel
                    Spacer(minLength: 8)
                }
                if let remove, hovering, !editing {
                    Button(action: remove) {
                        Image(systemName: "xmark.circle.fill").font(.system(size: 13)).foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .help("Remove")
                }
                if busy { ProgressView().controlSize(.small) }
            }
            .opacity(available ? 1 : 0.45)
            .accessibilityElement(children: .combine)
            .accessibilityLabel("\(name), \(ticked ? "on" : "off")")
            .accessibilityAction(named: "Rename") { if rename != nil { startEditing() } }
            .accessibilityAction(named: "Remove") { remove?() }
            if let status {
                Text(status)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.leading, 36)
            }
            extra().padding(.leading, 36)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .padding(.horizontal, 6)
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .onDisappear { if editing { finishEditing(keep: true) } }
    }

    /// The name: a click starts renaming, and the pointer shows it.
    @ViewBuilder private var nameLabel: some View {
        let text = Text(name).font(.system(size: 13)).lineLimit(1)
        if rename != nil {
            text.padding(.horizontal, 4).padding(.vertical, 1)
                .background(RoundedRectangle(cornerRadius: 4).fill(Color.primary.opacity(hoveringName ? 0.1 : 0)))
                .padding(.horizontal, -4)
                .contentShape(Rectangle())
                .textPointer($hoveringName)
                .onTapGesture { startEditing() }
                .help("Rename")
        } else {
            text
        }
    }

    private func startEditing() {
        hoveringName = false
        draft = name
        editing = true
    }

    private func finishEditing(keep: Bool) {
        guard editing else { return }
        editing = false
        clickAway.stop()
        if keep, draft != name { rename?(draft) }
    }
}

extension View {
    /// The text pointer over something that can be renamed, and whether the pointer is over it. SwiftUI sets
    /// it itself on macOS 15 and later. Pushing and popping the pointer by hand left it stuck as a text
    /// pointer when a row changed under it, so it showed over names that couldn't be renamed.
    @ViewBuilder func textPointer(_ hovering: Binding<Bool>) -> some View {
        if #available(macOS 15.0, *) {
            pointerStyle(.horizontalText).onHover { hovering.wrappedValue = $0 }
        } else {
            onContinuousHover { phase in
                switch phase {
                case .active:
                    hovering.wrappedValue = true
                    NSCursor.iBeam.set()
                case .ended:
                    hovering.wrappedValue = false
                    NSCursor.arrow.set()
                }
            }
        }
    }
}

/// Sends a link by AirDrop, from the + card: macOS's AirDrop window opens, and the device that takes it opens
/// the link in its browser (at once on a device with the same Apple Account, after Accept on others).
///
/// What kept AirDrop's window from appearing at first:
/// - Over a full-screen app (the panel can open there, and it did on both of this Mac's displays), an app's
///   ordinary windows go to the desktop behind it. AirDrop's window opens next to one of the app's and
///   joins it; so it gets an invisible panel like the menu bar panel, which shows over anything, and its
///   own windows are raised to the same level.
/// - It expects SoundMaxxing to be the app in front, and a click in the menu bar panel doesn't make it that
///   (macOS 14 and later don't let an app come forward by itself). So SoundMaxxing first asks macOS to open
///   it, as clicking its Dock icon does, which brings it forward.
/// If it still doesn't show, the link is copied instead and the panel says so.
final class AirDropSender: NSObject, NSSharingServiceDelegate {
    static let shared = AirDropSender()
    /// Coming forward for AirDrop: opening the app again mustn't open the panel too.
    private(set) static var comingForward = false
    private var service: NSSharingService?
    private var anchor: NSPanel?

    static func canSend(_ url: URL) -> Bool { NSSharingService(named: .sendViaAirDrop)?.canPerform(withItems: [url]) == true }

    /// Runs when AirDrop is done, sent or not.
    private var finished: (() -> Void)?

    /// Opens AirDrop with `url`, in the middle of the display the button was clicked on; `finished` runs once
    /// AirDrop is done, `otherwise` if it couldn't open.
    func send(_ url: URL, finished: @escaping () -> Void, otherwise: @escaping () -> Void) {
        guard Self.canSend(url) else { return otherwise() }
        finish()
        self.finished = finished
        let screen = NSScreen.screens.first { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) } ?? NSScreen.main
        Self.comingForward = true
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL, configuration: configuration) { _, _ in }
        waitUntilInFront(deadline: Date().addingTimeInterval(3)) { [weak self] _ in
            Self.comingForward = false
            self?.present(url, on: screen, otherwise: otherwise)
        }
    }

    private func waitUntilInFront(deadline: Date, _ done: @escaping (Bool) -> Void) {
        if NSApp.isActive { return done(true) }
        guard Date() < deadline else { return done(false) }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { self.waitUntilInFront(deadline: deadline, done) }
    }

    private func present(_ url: URL, on screen: NSScreen?, otherwise: @escaping () -> Void) {
        guard let service = NSSharingService(named: .sendViaAirDrop), let screen else { return otherwise() }
        let middle = NSPoint(x: screen.frame.midX, y: screen.frame.midY)
        let anchor = NSPanel(contentRect: NSRect(x: middle.x - 1, y: middle.y - 1, width: 2, height: 2),
                             styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        anchor.isOpaque = false
        anchor.backgroundColor = .clear
        anchor.ignoresMouseEvents = true
        anchor.isReleasedWhenClosed = false
        anchor.hidesOnDeactivate = false
        anchor.level = .popUpMenu
        anchor.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        anchor.orderFrontRegardless()
        self.anchor = anchor
        self.service = service
        service.delegate = self
        let before = Set(NSApp.windows.map(ObjectIdentifier.init))
        service.perform(withItems: [url])
        // AirDrop's windows, as they appear (within half a second here): over anything, like the anchor.
        func airDropWindows() -> [NSWindow] { NSApp.windows.filter { !before.contains(ObjectIdentifier($0)) && $0 !== anchor } }
        for wait in [0.02, 0.1, 0.3, 0.6, 1.0, 1.5] {
            DispatchQueue.main.asyncAfter(deadline: .now() + wait) { [weak self] in
                guard self?.anchor === anchor else { return }
                for window in airDropWindows() where window.level != .popUpMenu {
                    window.collectionBehavior.formUnion([.canJoinAllSpaces, .fullScreenAuxiliary])
                    window.level = .popUpMenu
                }
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
            guard let self, self.anchor === anchor else { return }
            guard !airDropWindows().contains(where: { $0.isVisible && $0.occlusionState.contains(.visible) }) else { return }
            airDropWindows().forEach { $0.orderOut(nil) }
            self.finish()
            otherwise()
        }
        // If macOS never says it's done, let go anyway.
        DispatchQueue.main.asyncAfter(deadline: .now() + 600) { [weak self] in if self?.anchor === anchor { self?.finish() } }
    }

    func sharingService(_ sharingService: NSSharingService, sourceWindowForShareItems items: [Any],
                        sharingContentScope: UnsafeMutablePointer<NSSharingService.SharingContentScope>) -> NSWindow? { anchor }
    func sharingService(_ sharingService: NSSharingService, didShareItems items: [Any]) { done() }
    func sharingService(_ sharingService: NSSharingService, didFailToShareItems items: [Any], error: Error) { done() }

    private func done() {
        let finished = self.finished
        finish()
        finished?()
    }

    private func finish() {
        anchor?.close()
        anchor = nil
        service = nil
        finished = nil
    }
}

/// While a name is being edited: a click anywhere outside its field ends the editing (the click still
/// does what it does), as in Finder.
private final class ClickAway {
    private var monitor: Any?

    func start() {
        stop()
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { event in
            guard let window = event.window, let editor = window.firstResponder as? NSTextView,
                  let field = editor.delegate as? NSView else { return event }
            if !field.convert(field.bounds, to: nil).contains(event.locationInWindow) { window.makeFirstResponder(nil) }
            return event
        }
    }

    func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
    }

    deinit { stop() }
}

/// The options, laid out like a menu: a row per option and a checkmark for the ones that are on. Choosing
/// one closes it, as a menu would. Timing is automatic (the command line can still shift a device by hand).
private struct OptionsView: View {
    @ObservedObject var model: AppModel
    let close: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            OptionRow(title: "Ask Before Using the Microphone", checked: model.askBeforeMicrophone) {
                close(); model.setAskBeforeMicrophone(!model.askBeforeMicrophone)
            }
            OptionRow(title: "Open at Login", checked: model.openAtLogin) { close(); model.setOpenAtLogin(!model.openAtLogin) }
            OptionRow(title: "Lip Sync for Video", checked: model.lipSyncOn) { close(); model.setLipSync(!model.lipSyncOn) }
            Divider().padding(.horizontal, 8).padding(.vertical, 4)
            OptionRow(title: "Uninstall SoundMaxxing…") { close(); model.uninstall() }
            Text("Version \(Self.version)")
                .font(.system(size: 11)).foregroundStyle(.secondary)
                .padding(.horizontal, 30).padding(.top, 4).padding(.bottom, 3)
                .accessibilityLabel("SoundMaxxing version \(Self.version)")
        }
        .padding(5)
        .frame(width: 286)
    }

    static let version = OptionsViewVersion.current
}

enum OptionsViewVersion {
    static let current = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
}

/// One option, highlighted under the pointer in the accent colour like a menu item.
private struct OptionRow: View {
    let title: String
    var checked: Bool? = nil
    var more = false
    var back = false
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Group {
                    if back { Image(systemName: "chevron.left") } else if checked == true { Image(systemName: "checkmark") }
                }
                .font(.system(size: 11, weight: .semibold))
                .frame(width: 14)
                Text(title).font(.system(size: 13, weight: back ? .semibold : .regular))
                Spacer(minLength: 8)
                if more { Image(systemName: "chevron.right").font(.system(size: 11, weight: .semibold)) }
            }
            .foregroundStyle(hovering ? Color.white : Color.primary)
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(RoundedRectangle(cornerRadius: 6).fill(hovering ? Color.accentColor : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .accessibilityLabel(title)
        .accessibilityAddTraits(checked == true ? .isSelected : [])
    }
}

/// Adds an iPhone or iPad: a plus in the same place as the devices' icons. Only the plus adds one; the
/// question mark on the right shows how many can play at once on this network.
private struct AddRow: View {
    let action: () -> Void
    let limit: Int
    @State private var hoveringPlus = false
    @State private var showingLimit = false

    var body: some View {
        HStack(spacing: 10) {
            Button(action: action) {
                ZStack {
                    Circle().fill(Color.primary.opacity(hoveringPlus ? 0.1 : 0))
                    Circle().strokeBorder(Color.primary.opacity(hoveringPlus ? 0.4 : 0.25), style: StrokeStyle(lineWidth: 1, dash: [3, 2]))
                    Image(systemName: "plus").font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(hoveringPlus ? Color.primary : Color.secondary)
                }
                .frame(width: 26, height: 26)
                .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .onHover { hoveringPlus = $0 }
            .help("Add a device")
            .accessibilityLabel("Add a device")
            Spacer()
            Button { showingLimit.toggle() } label: {
                Image(systemName: "questionmark.circle").font(.system(size: 13)).foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("How many devices can play")
            .popover(isPresented: $showingLimit, arrowEdge: .trailing) {
                Text("Up to \(limit) devices on this network")
                    .font(.system(size: 12))
                    .padding(12)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .padding(.horizontal, 6)
    }
}

/// A volume slider with one speaker before it, as in YouTube and Spotify: the speaker shows the volume (more
/// waves, louder) and is the mute button. It shows a slash while muted, and unmuting (or moving the slider)
/// brings back the same volume.
private struct VolumeSlider: View {
    @Binding var value: Double
    let large: Bool
    var muted = false
    var onMute: (() -> Void)? = nil
    @State private var hoveringMute = false

    var body: some View {
        let size: CGFloat = large ? 11 : 9
        HStack(spacing: 5) {
            Button { onMute?() } label: {
                Image(systemName: Self.symbol(value: value, muted: muted))
                    .font(.system(size: size))
                    .foregroundStyle(muted || hoveringMute ? Color.primary : Color.secondary)
                    // As wide as the loudest speaker, so the slider stays put as the waves change.
                    .frame(width: size * 2, height: size + 7, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(onMute == nil)
            .onHover { hoveringMute = $0 }
            .help(muted ? "Unmute" : "Mute")
            .accessibilityLabel(muted ? "Unmute" : "Mute")
            Slider(value: $value, in: 0...1).controlSize(large ? .small : .mini)
                .opacity(muted ? 0.45 : 1)
                .accessibilityLabel(large ? "Volume, all speakers" : "Volume")
        }
    }

    /// The speaker for a volume: a slash while muted, otherwise one to three waves.
    static func symbol(value: Double, muted: Bool) -> String {
        if muted { return "speaker.slash.fill" }
        if value <= 0.001 { return "speaker.fill" }
        return value < 0.34 ? "speaker.wave.1.fill" : value < 0.67 ? "speaker.wave.2.fill" : "speaker.wave.3.fill"
    }
}

/// A question asked inside the panel (see `AppModel.ask`).
struct PanelQuestion {
    let title: String
    let message: String
    let icon: NSImage
    let picture: NSImage?
    let buttons: [String]
    /// What it's about (the + question's pairing code), to close it from elsewhere.
    let tag: String?
    /// Stays when the panel closes (the + card once its link has been sent: it closes when the device pairs).
    var stays = false
    let handler: (Int) -> Void
}

/// A question on a card over the panel, laid out like a macOS alert: the icon, the question in bold, a line
/// under it, a picture (the QR code) if any, and the buttons stacked, the first the default (Return).
/// Escape picks Cancel, Don't Allow or Done. It's part of the panel, so the panel stays open: a separate
/// window took a click outside the panel, which closed it.
private struct QuestionView: View {
    let question: PanelQuestion
    let answer: (Int) -> Void

    var body: some View {
        let buttons = question.buttons
        let cancel = buttons.lastIndex { ["Cancel", "Don't Allow", "Done"].contains($0) }
        VStack(spacing: 10) {
            if question.icon.isTemplate {
                Image(nsImage: question.icon).resizable().scaledToFit().frame(width: 30, height: 30).foregroundStyle(Color.accentColor)
            } else {
                Image(nsImage: question.icon).resizable().scaledToFit().frame(width: 48, height: 48)
            }
            Text(question.title).font(.system(size: 13, weight: .semibold)).multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            if !question.message.isEmpty {
                Text(question.message).font(.system(size: 11)).foregroundStyle(.secondary).multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let picture = question.picture {
                Image(nsImage: picture).interpolation(.none).frame(width: picture.size.width, height: picture.size.height)
            }
            VStack(spacing: 6) {
                ForEach(Array(buttons.enumerated()), id: \.offset) { index, name in
                    let button = Button { answer(index) } label: { Text(name).frame(maxWidth: .infinity) }
                        .controlSize(.large)
                    if index == 0 {
                        button.buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
                    } else if index == cancel {
                        button.buttonStyle(.bordered).keyboardShortcut(.cancelAction)
                    } else {
                        button.buttonStyle(.bordered)
                    }
                }
            }
            .padding(.top, 4)
        }
        .padding(.horizontal, 18)
        .padding(.top, 18)
        .padding(.bottom, 14)
        .frame(width: 264)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color(nsColor: .windowBackgroundColor)))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color.primary.opacity(0.12)))
        .shadow(color: .black.opacity(0.25), radius: 14, y: 5)
    }
}
