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
        AppModel.shared.showPanel()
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
    }

    enum Action { case sync, surround }
    enum Outcome { case done, partly(String) }

    @Published private(set) var active = false
    @Published private(set) var speakers: [DeviceRow] = []
    @Published private(set) var pages: [DeviceRow] = []
    @Published private(set) var levels: [String: Double] = [:]
    @Published private(set) var masterVolume: Double?
    @Published private(set) var problem: String?
    @Published private(set) var openAtLogin = false
    @Published private(set) var askBeforeMicrophone = Settings.askBeforeMicrophone
    /// Lip sync for video is on (and its driver installed).
    @Published private(set) var lipSyncOn = false
    /// The lip-sync driver is installed.
    @Published private(set) var lipSyncInstalled = false
    /// Some iPhone or iPad is paired.
    @Published private(set) var hasPairedPages = false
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
    @Published private(set) var banner: (title: String, message: String)?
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
    /// The + window while it's open, and its pairing code.
    private var pairingWindow: (alert: FloatingAlert, code: String)?

    func start() {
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

    /// The panel with example devices, for the README's pictures (SOUNDMAXXING_DEMO). Nothing is connected
    /// and no sound device is touched. Opens the panel and prints its window number (and the
    /// microphone question's, for that scene) for `screencapture -l`.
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
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
            Self.clickMenuBarIcon()
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
                if scene.hasPrefix("microphone") {
                    FloatingAlert.show(title: "Use the microphone for a moment?", message: "",
                                       buttons: ["Allow Once", "Always Allow", "Don't Allow"],
                                       icon: NSImage(systemSymbolName: "mic.fill", accessibilityDescription: nil)) { _ in }
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
                    // Onto the sharpest screen, top right, for 2x pictures.
                    let retina = NSScreen.screens.max { $0.backingScaleFactor < $1.backingScaleFactor }
                    var x = (retina?.visibleFrame.maxX ?? 0) - 24
                    for window in NSApp.windows where window.isVisible && !String(describing: type(of: window)).contains("StatusBar") {
                        guard let retina else { continue }
                        x -= window.frame.width + 24
                        window.setFrameTopLeftPoint(NSPoint(x: x, y: retina.visibleFrame.maxY - 24))
                    }
                    for window in NSApp.windows where window.isVisible && !String(describing: type(of: window)).contains("StatusBar") {
                        print("window \(window.windowNumber) \(Int(window.frame.width))x\(Int(window.frame.height)) \(window.title)")
                    }
                    fflush(stdout)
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
            self.engine.applyGainsNow()
            DispatchQueue.main.async { self.masterVolume = volume }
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
        refresh()
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in self?.refresh() }
        timer?.tolerance = 0.2
    }

    /// The panel closed: nothing is read on a timer any more.
    func panelClosed() {
        panelOpen = false
        timer?.invalidate()
        timer = nil
    }

    /// What the panel shows, read on the engine's queue.
    private struct PanelState {
        var speakers: [DeviceRow] = []
        var pages: [DeviceRow] = []
        var levels: [String: Double] = [:]
        var masterVolume: Double?
        var active = false
        var listening = false
        var pageLimit = WiFiGuard.startingLimit
        var problem: String?
        var openAtLogin = false
        var lipSyncOn = false
        var lipSyncInstalled = false
        var hasPairedPages = false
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
        var rows = devices.map { device in
            DeviceRow(id: device.uid, name: device.name, symbol: Self.symbol(for: device), ticked: ticked.contains(device.uid),
                      available: true, isPage: false, interrupted: false, paired: nil)
        }
        let connected = Set(devices.map(\.uid))
        for paired in (Bluetooth.allowed ? Bluetooth.disconnectedSpeakers() : []) where !connected.contains(paired.outputUID) {
            rows.append(DeviceRow(id: paired.outputUID, name: paired.name, symbol: "hifispeaker", ticked: ticked.contains(paired.outputUID),
                                  available: false, isPage: false, interrupted: false, paired: paired))
        }
        state.speakers = rows

        let open = StreamServer.shared.speakers
        let tickedPages = Set(Settings.tickedPages)
        // A device that wants to play but has to wait for room on the Wi‑Fi, or is paused because its Wi‑Fi
        // can't keep up, shows ticked with an orange icon, like one paused by iOS.
        var pageRows = open.map { page in
            let waiting = engine.isWaitingForRoom(page.id) || engine.wifi.isPaused(page.id)
            return DeviceRow(id: page.id, name: page.name, symbol: Self.pageSymbol(page.kind), ticked: tickedPages.contains(page.id) || waiting,
                             available: true, isPage: true, interrupted: page.stats["soundRunning"] == 0 || waiting, paired: nil)
        }
        for id in Settings.tickedPages where !open.contains(where: { $0.id == id }) {
            let name = engine.pageName(id)
            pageRows.append(DeviceRow(id: id, name: name, symbol: Self.pageSymbol(name), ticked: true, available: false,
                                      isPage: true, interrupted: false, paired: nil))
        }
        state.pages = pageRows
        state.levels = Dictionary(uniqueKeysWithValues: (rows + pageRows).map { ($0.id, engine.level(of: $0.id)) })
        state.masterVolume = Audio.volume(of: Audio.defaultOutput).map(Double.init)
        state.active = engine.isActive
        state.listening = engine.isListening
        state.pageLimit = engine.pageLimit
        state.problem = engine.problem ?? StreamServer.shared.startError
        state.openAtLogin = SMAppService.mainApp.status == .enabled
        state.lipSyncInstalled = LipSyncOutput.isInstalled
        state.lipSyncOn = Settings.lipSyncEnabled && state.lipSyncInstalled
        state.hasPairedPages = engine.hasPairedPages
        return state
    }

    private func show(_ state: PanelState) {
        speakers = state.speakers
        pages = state.pages
        levels = state.levels
        masterVolume = state.masterVolume
        active = state.active
        listening = state.listening
        pageLimit = state.pageLimit
        problem = state.problem
        openAtLogin = state.openAtLogin
        lipSyncOn = state.lipSyncOn
        lipSyncInstalled = state.lipSyncInstalled
        hasPairedPages = state.hasPairedPages
        if active != lastActive {
            lastActive = active
            if #available(macOS 26.0, *) { ControlCenter.shared.reloadControls(ofKind: Self.controlKind) }
        }
    }

    // MARK: Actions

    func setActive(_ on: Bool) {
        active = on  // the switch moves at once; the rest follows when it's done
        engine.async {
            var error: String?
            if on { error = self.engine.activate() } else { self.engine.deactivate() }
            DispatchQueue.main.async {
                if let error { self.notify("Can't turn on Multi-Speaker", error) }
                self.refresh()
            }
        }
    }

    func toggle(_ row: DeviceRow) {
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

    func rename(_ id: String, _ name: String) {
        engine.async { self.engine.renamePage(id, to: name) }
        refresh()
    }

    func setLevel(_ id: String, _ value: Double) {
        engine.async { self.engine.setLevel(id, value) }
        levels[id] = value
    }

    /// Same as the volume keys: changes every speaker together, keeping their balance.
    func setMasterVolume(_ value: Double) {
        engine.async { Audio.setVolume(of: Audio.defaultOutput, to: Float(value)) }
        masterVolume = value
    }

    func setOpenAtLogin(_ on: Bool) {
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
        } catch {
            notify("Couldn't change Open at Login", error.localizedDescription)
        }
        refresh()
    }

    func setAskBeforeMicrophone(_ on: Bool) {
        Settings.askBeforeMicrophone = on
        askBeforeMicrophone = on
    }

    func shift(_ id: String, by amount: Double) { engine.async { self.engine.shift(id, byMs: amount) } }
    func resetTiming() { engine.async { self.engine.resetTiming() } }

    /// Sync: with the microphone (when allowed) every device is measured and lined up in about a second;
    /// without it, every device is re-timed from what it reports.
    func syncNow() {
        guard working == nil else { return }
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
                    let unheard = lines.filter { $0.hasSuffix("couldn't hear it") }
                    self.show(action, unheard.isEmpty ? .done : .partly(lines.joined(separator: "\n")))
                case .failure(let error):
                    self.show(action, .partly(error.localizedDescription))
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
        FloatingAlert.show(title: "Use the microphone for a moment?", message: "",
                           buttons: ["Allow Once", "Always Allow", "Don't Allow"],
                           icon: NSImage(systemSymbolName: "mic.fill", accessibilityDescription: nil)) { choice in
            switch choice {
            case 0: Microphone.requestAccess(completion)
            case 1:
                self.setAskBeforeMicrophone(false)
                Microphone.requestAccess(completion)
            default: completion(false)
            }
        }
    }

    /// The + window: a QR code that pairs one iPhone or iPad (see `Pairing`). It closes by itself once the
    /// device has paired. Copy Link keeps the link working for 10 minutes, to send it to the device.
    func addPage() {
        if let open = pairingWindow {
            open.alert.dismiss()
            StreamServer.shared.endPairing(open.code)
        }
        let code = StreamServer.shared.startPairing()
        let link = StreamServer.pageURL + "/#pair=" + code
        var accessory: NSView?
        if let image = Self.qrCode(for: link) {
            let view = NSImageView(frame: NSRect(origin: .zero, size: image.size))
            view.image = image
            view.imageScaling = .scaleNone
            accessory = view
        }
        let alert = FloatingAlert.show(title: "Scan with your iPhone or iPad", message: "", buttons: ["Done", "Copy Link"],
                                       accessory: accessory) { [weak self] choice in
            if self?.pairingWindow?.code == code { self?.pairingWindow = nil }
            if choice == 1 {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(link, forType: .string)
            }
            StreamServer.shared.endPairing(code, keepForSeconds: choice == 1 ? 600 : 0)
        }
        pairingWindow = (alert, code)
    }

    /// A device paired with this code: its window closes.
    private func paired(_ code: String) {
        if let open = pairingWindow, open.code == code {
            open.alert.dismiss()
            pairingWindow = nil
        }
        refresh()
    }

    /// Lip sync for video: on, or off. The first time, it installs its small audio driver (macOS asks for
    /// the Mac's password once, and the sound pauses for a few seconds while it loads).
    func setLipSync(_ on: Bool) {
        guard on, !lipSyncInstalled else {
            engine.async { self.engine.setLipSync(on) }
            return refresh()
        }
        FloatingAlert.show(title: "Turn on lip sync for video?",
                           message: "SoundMaxxing adds a small audio driver so video waits for your speakers.",
                           buttons: ["Turn On", "Cancel"], icon: NSApp.applicationIconImage) { choice in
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
        FloatingAlert.show(title: "Uninstall SoundMaxxing?", message: Uninstaller.summary, buttons: ["Uninstall", "Cancel"],
                           icon: NSApp.applicationIconImage) { choice in
            guard choice == 0 else { return }
            self.engine.onQueue { self.engine.prepareForQuit() }
            Uninstaller.run()
            exit(0)
        }
    }

    func forgetPages() {
        FloatingAlert.show(title: "Forget all iPhones and iPads?", message: "", buttons: ["Forget", "Cancel"]) { choice in
            if choice == 0 { self.engine.async { self.engine.forgetPages() } }
            self.refresh()
        }
    }

    func showProblem() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy") { NSWorkspace.shared.open(url) }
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
    func notify(_ title: String, _ message: String) {
        banner = (title, message)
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
                VolumeSlider(value: Binding(get: { volume }, set: { model.setMasterVolume($0) }), large: true)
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
        .onAppear { model.panelOpened() }
        .onDisappear { model.panelClosed() }
    }

    private func deviceRow(_ row: AppModel.DeviceRow) -> some View {
        let busy = model.connecting == row.id
        return DeviceRowView(symbol: row.symbol, name: row.name, ticked: row.ticked, available: row.available,
                             lit: model.active && row.ticked && row.available, interrupted: row.interrupted, busy: busy,
                             action: { model.toggle(row) }, rename: row.isPage ? { model.rename(row.id, $0) } : nil) {
            if row.ticked && row.available {
                VolumeSlider(value: Binding(get: { model.levels[row.id] ?? 1 }, set: { model.setLevel(row.id, $0) }), large: false)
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

/// A device: a round icon that lights up while it plays, its name, a checkmark when ticked, and (when
/// ticked) its volume slider. Click the row to tick or untick it. iPhones and iPads have a small pencil
/// next to their name to rename them.
private struct DeviceRowView<Extra: View>: View {
    let symbol: String
    let name: String
    let ticked: Bool
    let available: Bool
    let lit: Bool
    let interrupted: Bool
    let busy: Bool
    let action: () -> Void
    let rename: ((String) -> Void)?
    @ViewBuilder let extra: () -> Extra
    @State private var hovering = false
    @State private var editing = false
    @State private var draft = ""
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                Button(action: action) {
                    ZStack {
                        Circle().fill(interrupted && ticked ? Color.orange : lit ? Color.accentColor : Color.primary.opacity(0.1))
                        Image(systemName: symbol)
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(lit || (interrupted && ticked) ? Color.white : Color.primary)
                    }
                    .frame(width: 26, height: 26)
                }
                .buttonStyle(.plain)
                if editing {
                    TextField("", text: $draft)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(size: 13))
                        .focused($focused)
                        .onSubmit(finishEditing)
                        .onExitCommand { editing = false }
                        .onAppear { focused = true }
                } else {
                    Button(action: action) {
                        HStack(spacing: 6) {
                            Text(name).font(.system(size: 13)).lineLimit(1)
                            Spacer(minLength: 8)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    if let rename, hovering {
                        Button {
                            draft = name
                            editing = true
                            _ = rename
                        } label: {
                            Image(systemName: "pencil").font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                        .help("Rename")
                    }
                }
                if busy {
                    ProgressView().controlSize(.small)
                } else if ticked {
                    Button(action: action) {
                        Image(systemName: "checkmark").font(.system(size: 12, weight: .semibold)).foregroundStyle(Color.accentColor)
                    }
                    .buttonStyle(.plain)
                }
            }
            .opacity(available ? 1 : 0.45)
            .accessibilityElement(children: .combine)
            .accessibilityLabel("\(name), \(ticked ? "on" : "off")")
            extra().padding(.leading, 36)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(RoundedRectangle(cornerRadius: 7).fill(hovering ? Color.primary.opacity(0.07) : .clear))
        .padding(.horizontal, 6)
        .onHover { hovering = $0 }
    }

    private func finishEditing() {
        editing = false
        rename?(draft)
    }
}

/// Adds an iPhone or iPad: a plus in the same place as the devices' icons. The question mark on the
/// right shows how many can play at once on this network.
/// The options, laid out like a menu: a row per option, a checkmark for the ones that are on, and Fine-Tune
/// Timing as a second page. Choosing one closes it, as a menu would.
private struct OptionsView: View {
    @ObservedObject var model: AppModel
    let close: () -> Void
    @State private var timing = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if timing { timingPage } else { mainPage }
        }
        .padding(5)
        .frame(width: 286)
    }

    @ViewBuilder private var mainPage: some View {
        OptionRow(title: "Fine-Tune Timing", more: true) { timing = true }
        OptionRow(title: "Ask Before Using the Microphone", checked: model.askBeforeMicrophone) {
            close(); model.setAskBeforeMicrophone(!model.askBeforeMicrophone)
        }
        OptionRow(title: "Open at Login", checked: model.openAtLogin) { close(); model.setOpenAtLogin(!model.openAtLogin) }
        OptionRow(title: "Lip Sync for Video", checked: model.lipSyncOn) { close(); model.setLipSync(!model.lipSyncOn) }
        if model.hasPairedPages {
            OptionRow(title: "Forget iPhones and iPads…") { close(); model.forgetPages() }
        }
        Divider().padding(.horizontal, 8).padding(.vertical, 4)
        OptionRow(title: "Uninstall SoundMaxxing…") { close(); model.uninstall() }
        Text("Version \(Self.version)")
            .font(.system(size: 11)).foregroundStyle(.secondary)
            .padding(.horizontal, 30).padding(.top, 4).padding(.bottom, 3)
            .accessibilityLabel("SoundMaxxing version \(Self.version)")
    }

    static let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"

    @ViewBuilder private var timingPage: some View {
        OptionRow(title: "Fine-Tune Timing", back: true) { timing = false }
        Text("Play a speaker earlier (−) or later (+), in ms.")
            .font(.system(size: 11)).foregroundStyle(.secondary)
            .padding(.horizontal, 10).padding(.bottom, 6)
        let playing = (model.speakers + model.pages).filter { $0.ticked && $0.available }
        if playing.isEmpty {
            Text("Nothing is playing.").font(.system(size: 12)).foregroundStyle(.secondary).padding(.horizontal, 10).padding(.bottom, 6)
        }
        ForEach(playing) { row in
            HStack(spacing: 4) {
                Text(row.name).font(.system(size: 12)).lineLimit(1)
                Spacer(minLength: 6)
                ForEach([-10, -1, 1, 10], id: \.self) { ms in
                    Button(ms > 0 ? "+\(ms)" : "−\(-ms)") { model.shift(row.id, by: Double(ms)) }
                        .buttonStyle(.bordered).controlSize(.small)
                        .help("Play \(abs(ms)) ms \(ms > 0 ? "later" : "earlier")")
                }
            }
            .padding(.horizontal, 10).padding(.vertical, 3)
        }
        Divider().padding(.horizontal, 8).padding(.vertical, 4)
        OptionRow(title: "Reset Timing") { close(); model.resetTiming() }
    }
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

private struct AddRow: View {
    let action: () -> Void
    let limit: Int
    @State private var hovering = false
    @State private var showingLimit = false

    var body: some View {
        HStack(spacing: 10) {
            Button(action: action) {
                HStack(spacing: 10) {
                    ZStack {
                        Circle().strokeBorder(Color.primary.opacity(0.25), style: StrokeStyle(lineWidth: 1, dash: [3, 2]))
                        Image(systemName: "plus").font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
                    }
                    .frame(width: 26, height: 26)
                    Spacer()
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Add iPhone or iPad")
            .accessibilityLabel("Add iPhone or iPad")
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
        .background(RoundedRectangle(cornerRadius: 7).fill(hovering ? Color.primary.opacity(0.07) : .clear))
        .padding(.horizontal, 6)
        .onHover { hovering = $0 }
    }
}

private struct VolumeSlider: View {
    @Binding var value: Double
    let large: Bool

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "speaker.fill").font(.system(size: large ? 11 : 9)).foregroundStyle(.secondary)
            Slider(value: $value, in: 0...1).controlSize(large ? .small : .mini)
            Image(systemName: "speaker.wave.3.fill").font(.system(size: large ? 11 : 9)).foregroundStyle(.secondary)
        }
        .accessibilityLabel(large ? "Volume, all speakers" : "Volume")
    }
}

/// A question in a small window of its own, like an alert. It never blocks the app (a blocking alert hidden
/// behind other windows froze the panel), and it's a panel that doesn't need SoundMaxxing in front: macOS
/// doesn't let an app bring itself forward while you're in another one, and an ordinary alert window then
/// stayed hidden, so the buttons that ask something (Sync, Surround, +, Uninstall…) seemed to do nothing.
/// It opens on the screen you're using, takes the first click, and Return and Escape work.
final class FloatingAlert: NSObject {
    private static var open: [FloatingAlert] = []
    private let panel = AlertPanel()
    private let handler: (Int) -> Void

    private init(_ handler: @escaping (Int) -> Void) {
        self.handler = handler
        super.init()
    }

    @discardableResult
    static func show(title: String, message: String, buttons: [String], icon: NSImage? = nil, accessory: NSView? = nil,
                     handler: @escaping (Int) -> Void) -> FloatingAlert {
        let alert = FloatingAlert(handler)
        open.append(alert)
        let view = AlertView(icon: icon ?? NSApp.applicationIconImage, title: title, message: message, accessory: accessory,
                             buttons: buttons) { [weak alert] choice in alert?.choose(choice) }
        let host = FirstClickHostingView(rootView: view)
        // The content fills the whole window, hidden title bar included, so the window is exactly its size.
        if #available(macOS 14.0, *) { host.safeAreaRegions = [] }
        let size = host.fittingSize
        host.frame.size = size
        alert.panel.contentView = host
        alert.panel.setFrame(NSRect(origin: alert.panel.frame.origin, size: size), display: false)
        // On the screen with the pointer, a little above the middle, like macOS's own alerts.
        let screen = NSScreen.screens.first { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) } ?? NSScreen.main
        if let area = screen?.visibleFrame {
            let size = alert.panel.frame.size
            alert.panel.setFrameOrigin(NSPoint(x: area.midX - size.width / 2, y: area.midY - size.height / 2 + area.height / 8))
        }
        alert.panel.orderFrontRegardless()
        alert.panel.makeKey()
        // A popover or menu closing just now can take the focus back: take it again once it's gone.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak alert] in
            if let panel = alert?.panel, panel.isVisible { panel.makeKey() }
        }
        return alert
    }

    private func choose(_ choice: Int) {
        panel.orderOut(nil)
        Self.open.removeAll { $0 === self }
        handler(choice)
    }

    /// Closes it without an answer (its handler isn't called).
    func dismiss() {
        panel.orderOut(nil)
        Self.open.removeAll { $0 === self }
    }
}

/// Takes a click even while its window isn't the focused one, so a button never needs a second click.
private final class FirstClickHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// The alert's window: floating, on every Space, and usable without activating the app.
private final class AlertPanel: NSPanel {
    init() {
        super.init(contentRect: NSRect(x: 0, y: 0, width: 260, height: 160),
                   styleMask: [.titled, .fullSizeContentView, .nonactivatingPanel], backing: .buffered, defer: false)
        titleVisibility = .hidden
        titlebarAppearsTransparent = true
        isMovableByWindowBackground = true
        [.closeButton, .miniaturizeButton, .zoomButton].forEach { standardWindowButton($0)?.isHidden = true }
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
    }

    override var canBecomeKey: Bool { true }
}

/// Laid out like a macOS alert: the icon, the question in bold, a line under it, and the buttons stacked,
/// the first one the default (Return). Escape picks Cancel, Don't Allow or Done.
private struct AlertView: View {
    let icon: NSImage
    let title: String
    let message: String
    let accessory: NSView?
    let buttons: [String]
    let choose: (Int) -> Void

    var body: some View {
        let cancel = buttons.lastIndex { ["Cancel", "Don't Allow", "Done"].contains($0) }
        VStack(spacing: 10) {
            if icon.isTemplate {
                Image(nsImage: icon).resizable().scaledToFit().frame(width: 34, height: 34).foregroundStyle(Color.accentColor)
                    .padding(.bottom, 2)
            } else {
                Image(nsImage: icon).resizable().scaledToFit().frame(width: 56, height: 56)
            }
            Text(title).font(.system(size: 13, weight: .semibold)).multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            if !message.isEmpty {
                Text(message).font(.system(size: 11)).foregroundStyle(.secondary).multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let accessory {
                Hosted(view: accessory).frame(width: accessory.frame.width, height: accessory.frame.height)
            }
            VStack(spacing: 6) {
                ForEach(Array(buttons.enumerated()), id: \.offset) { index, name in
                    let button = Button { choose(index) } label: { Text(name).frame(maxWidth: .infinity) }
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
        .padding(.top, 20)
        .padding(.bottom, 16)
        .frame(width: max(260, (accessory?.frame.width ?? 0) + 40))
    }
}

/// An AppKit view (the QR code) inside the alert.
private struct Hosted: NSViewRepresentable {
    let view: NSView
    func makeNSView(context: Context) -> NSView { view }
    func updateNSView(_ nsView: NSView, context: Context) {}
}
