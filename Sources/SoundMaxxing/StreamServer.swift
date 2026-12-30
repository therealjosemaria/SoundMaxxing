import Foundation
import Network

/// An iPhone or iPad with the SoundMaxxing page open.
struct WebSpeaker {
    let id: String
    let name: String
    let kind: String
    let address: String
    /// The sample rate the page plays at; its feed is converted to it on the Mac.
    let rate: Double
    /// 16 normally; fewer bits when its Wi‑Fi can't keep up (see `StreamServer.broadcast`).
    let bits: Int
    let stats: [String: Double]
}

/// Serves the player page and streams the Mac's sound to iPhones and iPads.
///
/// Port 8770 serves the page (and, to this Mac only, a small JSON API); port 8771 is the WebSocket
/// (`WebSocketServer`, with priority marking). Audio messages are described in `PageAudio`. Text messages
/// are JSON: hello, ping, stats, join and leave from the page; pong, config, resync, replaced and refused
/// from the Mac. Binary messages whose first byte is 0 are filler for the Wi‑Fi test; pages ignore them.
final class StreamServer {
    static let shared = StreamServer()
    static let pagePort: UInt16 = 8770 + TestOptions.portOffset
    static let socketPort: UInt16 = 8771 + TestOptions.portOffset
    /// Connections at most. Wi‑Fi runs out long before this (see the README's load test); the live check
    /// in `MultiSpeaker` stops new devices from joining when it does.
    private static let maxPeers = 64

    /// What one page should do: how far behind capture to play, whether it plays, and a state word
    /// for its screen ("on", "off", "paused", "waiting" or "denied").
    struct PageConfig {
        var delayMs: Double
        var enabled: Bool
        var state: String
        var volume: Double = 1
    }

    /// Called on the main queue when a page connects or disconnects.
    var onChange: (() -> Void)?
    /// Names a page from its ID and kind ("iPad"). Called on the server's queue; must be thread-safe.
    var nameForPage: ((String, String) -> String)?
    /// Called on the main queue when a page asks to play: (id, name, explicit). `explicit` is true when
    /// the person pressed Play on the page, false when the page has just started or reconnected.
    var onJoinRequest: ((String, String, Bool) -> Void)?
    /// Called on the main queue when a page's Stop button was pressed.
    var onLeave: ((String) -> Void)?
    /// Handles `/api/...` requests from this Mac: (path, query, reply(status, json)). Called on the main queue.
    var apiHandler: ((String, [String: String], @escaping (Int, String) -> Void) -> Void)?
    private(set) var startError: String?
    /// A priority test is running (until this host time, ms): `/bulk` serves filler downloads, and
    /// lighter sound for struggling pages is held off so both halves of the test send the same.
    private var bulkUntilMs = 0.0
    var bulkTestRunning: Bool { HostClock.nowMs < bulkUntilMs }

    /// For the status: whether iPhones and iPads can connect, and what went wrong opening the port.
    var socketState: (ipv4: Bool, problems: [String]) {
        queue.sync { (socketServer?.isListeningIPv4 ?? false, socketServer?.problems ?? []) }
    }

    private let queue = DispatchQueue(label: "soundmaxxing.server")
    private var pageListener: NWListener?
    private var socketServer: WebSocketServer?
    private var peers: [ObjectIdentifier: Peer] = [:]
    /// The Wi‑Fi test: extra filler sent with each chunk to one page (see `WiFiGuard`).
    private var probe: (id: String, filler: Data)?
    private var probeStats = ProbeStats()
    private var configs: [String: PageConfig] = [:]
    private var fallback = PageConfig(delayMs: 200, enabled: false, state: "waiting")
    private let pageTemplate: String = {
        guard let url = Bundle.main.url(forResource: "player", withExtension: "html"),
              let html = try? String(contentsOf: url, encoding: .utf8) else { return "SoundMaxxing page is missing." }
        return html
    }()
    /// Changes whenever the page changes, so open pages can reload themselves after an update.
    private lazy var pageVersion: String = {
        var hash: UInt64 = 5381
        for byte in pageTemplate.utf8 { hash = (hash &* 33) ^ UInt64(byte) }
        return String(hash, radix: 36)
    }()

    // MARK: - Public interface (thread-safe)

    func start() {
        queue.async {
            guard self.pageListener == nil else { return }
            do {
                let page = try NWListener(using: .tcp, on: NWEndpoint.Port(rawValue: Self.pagePort)!)
                page.newConnectionHandler = { [weak self] connection in self?.servePage(connection) }
                page.stateUpdateHandler = { [weak self] state in self?.listenerChanged(state) }
                page.start(queue: self.queue)
                self.pageListener = page
                let sockets = WebSocketServer(queue: self.queue)
                sockets.onConnection = { [weak self] connection in self?.accept(connection) }
                if let problem = sockets.start(port: Self.socketPort) {
                    self.startError = "Couldn't open port \(Self.socketPort): \(problem)"
                }
                self.socketServer = sockets
            } catch {
                self.startError = "Couldn't open ports \(Self.pagePort)-\(Self.socketPort): \(error.localizedDescription)"
            }
        }
    }

    /// Pages that are connected right now.
    var speakers: [WebSpeaker] {
        queue.sync {
            peers.values.compactMap { peer in
                var stats = peer.stats
                let connection = peer.connection
                connection.pollAcks()
                stats["ageMs"] = peer.lastStatsMs > 0 ? HostClock.nowMs - peer.lastStatsMs : 1e9
                stats["queueMs"] = connection.queueMs
                stats["deliveryMs"] = connection.deliveryMs
                stats["waitingMs"] = connection.waitingMs
                stats["queuedAudio"] = Double(connection.queuedAudio)
                stats["droppedNow"] = Double(connection.drops(withinMs: 6000))
                stats["droppedRecent"] = Double(connection.drops(withinMs: 30_000))
                stats["droppedTotal"] = Double(connection.dropCount)
                let priority = connection.priority
                stats["dscp"] = Double(priority.dscp)
                stats["serviceType"] = Double(priority.service)
                return peer.id.map {
                    WebSpeaker(id: $0, name: peer.name, kind: peer.kind, address: peer.address, rate: peer.rate, bits: 16 - peer.shift, stats: stats)
                }
            }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        }
    }

    /// Which pages play, how far behind the Mac's capture each one plays, and what each one shows.
    func update(configs: [String: PageConfig], fallback: PageConfig) {
        queue.async {
            self.configs = configs
            self.fallback = fallback
            self.peers.values.forEach(self.sendConfig)
        }
    }

    /// Sync All Speakers: every page locks onto the Mac's clock again and measures its own output delay again.
    func resyncPages() {
        queue.async {
            for peer in self.peers.values where peer.id != nil { self.send(["type": "resync"], to: peer) }
        }
    }

    /// Asks one page to play a test sound (`chirp` or `noise`) when it would play sound captured at Mac
    /// time `atMs`. Only while a sync or Surround listens.
    func sendTestSound(to id: String, kind: String, atMs: Double, gain: Double) {
        queue.async {
            for peer in self.peers.values where peer.id == id {
                self.send(["type": kind, "atMs": atMs, "gain": gain], to: peer)
            }
        }
    }

    /// The priority test: asks one page to download `bytes` of filler from this Mac over `streams` plain
    /// (unmarked) connections, competing with its music on the same path. Serves them for `seconds`.
    func startBulkTest(page id: String, bytes: Int, streams: Int, seconds: Double) {
        queue.async {
            self.bulkUntilMs = HostClock.nowMs + seconds * 1000
            for peer in self.peers.values where peer.id == id {
                self.send(["type": "bulk", "bytes": bytes, "streams": streams], to: peer)
            }
        }
    }

    func stopBulkTest() {
        queue.async {
            self.bulkUntilMs = 0
            for peer in self.peers.values { self.send(["type": "bulkstop"], to: peer) }
        }
    }

    /// Turns each half of the priority mark on or off for every page (off only to measure what it does).
    func setPriority(dscp: Bool, service: Bool) {
        queue.async {
            WebSocketConnection.markDSCP = dscp
            WebSocketConnection.markService = service
            for peer in self.peers.values { peer.connection.setPriority(dscp: dscp, service: service) }
        }
    }

    /// A page was renamed on the Mac: it shows its new name.
    func setName(_ id: String, _ name: String) {
        queue.async {
            for peer in self.peers.values where peer.id == id {
                peer.name = name
                self.sendConfig(to: peer)
            }
        }
    }

    /// Sends a chunk to every page that plays at its rate.
    ///
    /// Each page's connection is watched: when its Wi‑Fi can't keep up (a queue stays, or sound had to be
    /// dropped), it gets the same sound with fewer bits (12, then 10: slightly more hiss, still in time and
    /// far smaller), and full quality again once it has kept up for 30 seconds. Nothing about this is
    /// shown; see the README.
    func broadcast(_ chunk: PageChunk) {
        queue.async {
            for peer in self.peers.values where peer.proto >= 2 && peer.rate == chunk.rate && self.receivesAudio(peer) {
                let connection = peer.connection
                connection.pollAcks()
                self.adjustQuality(peer)
                let dropsBefore = connection.dropCount
                connection.sendBinary(chunk.encoded(shift: peer.shift), kind: .audio)
                guard let probe = self.probe, probe.id == peer.id else { continue }
                self.probeStats.chunks += 1
                self.probeStats.audioDrops += connection.dropCount - dropsBefore
                if !connection.sendBinary(probe.filler, kind: .probe) { self.probeStats.fillerDrops += 1 }
                let waiting = connection.waitingMs
                self.probeStats.minWaitingMs = min(self.probeStats.minWaitingMs, waiting)
                self.probeStats.maxWaitingMs = max(self.probeStats.maxWaitingMs, waiting)
            }
        }
    }

    /// What the Wi‑Fi test saw since it was last asked.
    struct ProbeStats {
        var chunks = 0
        var audioDrops = 0
        var fillerDrops = 0
        /// The oldest waiting message's age, lowest and highest seen: a lowest that stays high is a queue.
        var minWaitingMs = Double.infinity
        var maxWaitingMs = 0.0
    }

    /// The Wi‑Fi test: sends `extraBytesPerChunk` of filler with each chunk to one page (nil or 0 stops it).
    /// The filler is binary with a first byte of 0, which pages ignore. The send buffer grows with the
    /// step to about a twentieth of a second of it: enough to keep the Wi‑Fi busy, small enough that a device
    /// that can't keep up only has a moment of filler to get through once the test stops.
    func setProbe(_ id: String?, extraBytesPerChunk: Int) {
        queue.async {
            if let old = self.probe, old.id != id || extraBytesPerChunk <= 0 {
                for peer in self.peers.values where peer.id == old.id { peer.connection.setSendBuffer(WebSocketConnection.normalSendBuffer) }
                self.probe = nil
            }
            guard let id, extraBytesPerChunk > 0 else { return }
            let perSecond = Double(extraBytesPerChunk) * 48_000 / Double(PageFeed.chunkFrames)
            let buffer = Int32(max(Double(WebSocketConnection.normalSendBuffer), min(4_000_000, perSecond * 0.05)))
            for peer in self.peers.values where peer.id == id { peer.connection.setSendBuffer(buffer) }
            self.probe = (id, Data(count: max(PageAudio.headerSize, extraBytesPerChunk)))
            self.probeStats = ProbeStats()
        }
    }

    func takeProbeStats() -> ProbeStats {
        queue.sync {
            let stats = probeStats
            probeStats = ProbeStats()
            return stats
        }
    }

    /// Fewer bits while a page's Wi‑Fi can't keep up; back to full quality after 30 s of keeping up.
    private func adjustQuality(_ peer: Peer) {
        let now = HostClock.nowMs
        let connection = peer.connection
        let struggling = !bulkTestRunning && (connection.queueMs > 60 || connection.queuedAudio >= 3 || connection.drops(withinMs: 3000) > 0)
        if struggling {
            if peer.shift < 6, now - peer.shiftChangedMs > 3000 {
                peer.shift = peer.shift == 0 ? 4 : 6
                peer.shiftChangedMs = now
                log("\(peer.name): Wi‑Fi can't keep up, sending \(16 - peer.shift)-bit sound")
            }
            peer.lastStruggleMs = now
        } else if peer.shift > 0, now - peer.lastStruggleMs > 30_000, now - peer.shiftChangedMs > 30_000 {
            peer.shift = peer.shift == 6 ? 4 : 0
            peer.shiftChangedMs = now
            log("\(peer.name): back to \(16 - peer.shift)-bit sound")
        }
    }

    /// The address iPhones and iPads should open.
    static var pageURL: String {
        "http://\(NetAddress.lanAddress() ?? (ProcessInfo.processInfo.hostName)):\(pagePort)"
    }

    // MARK: - Listeners

    private func listenerChanged(_ state: NWListener.State) {
        if case .failed(let error) = state {
            startError = "Couldn't open ports \(Self.pagePort)-\(Self.socketPort): \(error.localizedDescription)"
        }
    }

    // MARK: - Page (HTTP)

    private func servePage(_ connection: NWConnection) {
        connection.start(queue: queue)
        readRequest(connection, Data())
    }

    private func readRequest(_ connection: NWConnection, _ received: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 16 * 1024) { [weak self] data, _, isComplete, error in
            guard let self else { return }
            var buffer = received
            if let data { buffer.append(data) }
            if let end = buffer.range(of: Data("\r\n\r\n".utf8)) {
                self.respond(to: String(decoding: buffer[..<end.lowerBound], as: UTF8.self), on: connection)
            } else if isComplete || error != nil || buffer.count > 64 * 1024 {
                connection.cancel()
            } else {
                self.readRequest(connection, buffer)
            }
        }
    }

    private func respond(to head: String, on connection: NWConnection) {
        let target = head.split(separator: "\r\n").first?.split(separator: " ").dropFirst().first.map(String.init) ?? "/"
        let parts = target.split(separator: "?", maxSplits: 1).map(String.init)
        let path = parts.first ?? "/"
        var query: [String: String] = [:]
        for pair in (parts.count > 1 ? parts[1] : "").split(separator: "&") {
            let kv = pair.split(separator: "=", maxSplits: 1).map { String($0).removingPercentEncoding ?? String($0) }
            if kv.count == 2 { query[kv[0]] = kv[1] }
        }
        func reply(_ status: Int, _ type: String, _ body: String) {
            let reason = [200: "OK", 403: "Forbidden", 404: "Not Found"][status] ?? "Error"
            let response = "HTTP/1.1 \(status) \(reason)\r\nContent-Type: \(type)\r\nContent-Length: \(body.utf8.count)\r\n"
                + "Cache-Control: no-store\r\nConnection: close\r\n\r\n" + body
            connection.send(content: Data(response.utf8), completion: .contentProcessed { _ in connection.cancel() })
        }
        if path == "/bulk" {
            guard bulkTestRunning else { return reply(404, "text/plain", "not found") }
            let total = min(Int(query["bytes"] ?? "") ?? 0, 8_000_000_000)
            let head = "HTTP/1.1 200 OK\r\nContent-Type: application/octet-stream\r\nContent-Length: \(total)\r\n"
                + "Access-Control-Allow-Origin: *\r\nCache-Control: no-store\r\nConnection: close\r\n\r\n"
            connection.send(content: Data(head.utf8), completion: .idempotent)
            // Keep about 4 MB on its way at all times, so the download runs as fast as the Wi‑Fi allows.
            let block = Data(count: 256 * 1024)
            final class Progress { var queued = 0, inFlight = 0 }
            let progress = Progress()
            func fill() {
                while progress.inFlight < 16, progress.queued < total, bulkTestRunning {
                    let part = min(block.count, total - progress.queued)
                    progress.queued += part
                    progress.inFlight += 1
                    connection.send(content: part == block.count ? block : block.prefix(part), completion: .contentProcessed { [weak self] error in
                        self?.queue.async {
                            progress.inFlight -= 1
                            if error != nil { return connection.cancel() }
                            fill()
                        }
                    })
                }
                if progress.inFlight == 0 && (progress.queued >= total || !bulkTestRunning) { connection.cancel() }
            }
            fill()
        } else if path == "/" {
            let page = pageTemplate.replacingOccurrences(of: "__SOCKET_PORT__", with: String(Self.socketPort))
                .replacingOccurrences(of: "__PAGE_VERSION__", with: pageVersion)
            reply(200, "text/html; charset=utf-8", page)
        } else if path.hasPrefix("/api/") {
            // Only this Mac, and only callers that set our header: a web page can't add custom headers to
            // a cross-site request without a CORS preflight, which we never approve.
            let marked = head.lowercased().contains("\r\nx-soundmaxxing: 1")
            guard NetAddress.isLoopback(connection.endpoint), marked, let api = apiHandler else {
                return reply(403, "text/plain", "forbidden")
            }
            DispatchQueue.main.async {
                api(path, query) { status, json in self.queue.async { reply(status, "application/json", json) } }
            }
        } else {
            reply(404, "text/plain", "not found")
        }
    }

    // MARK: - Players (WebSocket)

    private func accept(_ connection: WebSocketConnection) {
        let peer = Peer(connection)
        let key = ObjectIdentifier(peer)
        let fromThisMac = NetAddress.isFromThisMac(host: connection.address)
        log("connection from \(peer.address), from this Mac: \(fromThisMac), peers: \(peers.count)")
        connection.onClose = { [weak self] in self?.drop(key) }
        if (fromThisMac && ProcessInfo.processInfo.environment["SOUNDMAXXING_ALLOW_LOCAL_PAGE"] == nil) || peers.count >= Self.maxPeers {
            connection.onOpen = { [weak self] in
                self?.send(["type": "refused", "reason": fromThisMac
                        ? "This page is for iPhones and iPads. Your Mac's own speakers are already in the SoundMaxxing menu."
                        : "Too many devices are connected."], to: peer)
                self?.queue.asyncAfter(deadline: .now() + 1) { connection.close() }
            }
            return
        }
        peers[key] = peer
        connection.onText = { [weak self] data in
            guard let message = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return }
            self?.handle(message, from: peer)
        }
    }

    private func handle(_ message: [String: Any], from peer: Peer) {
        switch message["type"] as? String {
        case "hello":
            guard let id = message["id"] as? String, !id.isEmpty else { return }
            let cleanID = String(id.prefix(64))
            // A reloaded page reconnects with the same ID: drop the old connection, telling it why, so a
            // page still open elsewhere doesn't reconnect and push this one out in turn.
            for (key, other) in peers where other !== peer && other.id == cleanID {
                send(["type": "replaced"], to: other)
                let stale = other.connection
                queue.asyncAfter(deadline: .now() + 0.3) { stale.close() }
                peers[key] = nil
            }
            peer.id = cleanID
            peer.proto = message["proto"] as? Int ?? 1
            if let rate = message["rate"] as? Double, rate >= 8000, rate <= 192_000 { peer.rate = rate.rounded() }
            if let sent = message["kind"] as? String {
                let kind = ["iPad", "iPhone", "Android", "Browser"].contains(sent) ? sent : "Browser"
                peer.kind = kind
                peer.name = nameForPage?(cleanID, kind) ?? kind
            } else {
                // A page from an earlier version: it reloads itself as soon as it gets its config, and
                // is named then (it doesn't say what kind of device it is).
                peer.name = "Device"
            }
            sendConfig(to: peer)
            notifyChange()
            // A page that has just been started asks to play; a page that merely reconnected doesn't.
            if message["start"] as? Bool == true {
                let pageName = peer.name
                DispatchQueue.main.async { self.onJoinRequest?(cleanID, pageName, false) }
            }
        case "join":
            guard let id = peer.id else { return }
            let pageName = peer.name
            DispatchQueue.main.async { self.onJoinRequest?(id, pageName, true) }
        case "leave":
            guard let id = peer.id else { return }
            DispatchQueue.main.async { self.onLeave?(id) }
        case "ping":
            send(["type": "pong", "t0": message["t0"] as? Double ?? 0, "mac": HostClock.nowMs], to: peer)
        case "stats":
            peer.stats = message.compactMapValues { $0 as? Double }
            peer.lastStatsMs = HostClock.nowMs
        default:
            break
        }
    }

    private func drop(_ key: ObjectIdentifier) {
        guard let peer = peers.removeValue(forKey: key) else { return }
        log("dropped \(peer.name) (\(peer.address))")
        if probe?.id == peer.id { probe = nil }
        peer.connection.close()
        notifyChange()
    }

    private func log(_ message: @autoclosure () -> String) {
        if ProcessInfo.processInfo.environment["SOUNDMAXXING_DEBUG"] != nil {
            FileHandle.standardError.write(Data(("server: " + message() + "\n").utf8))
        }
    }

    private func notifyChange() {
        DispatchQueue.main.async { self.onChange?() }
    }

    private func receivesAudio(_ peer: Peer) -> Bool {
        guard let id = peer.id else { return false }
        return configs[id]?.enabled == true
    }

    private func sendConfig(to peer: Peer) {
        guard let id = peer.id else { return }
        let config = configs[id] ?? fallback
        send(["type": "config", "delayMs": config.delayMs, "enabled": config.enabled, "state": config.state, "volume": config.volume,
              "version": pageVersion, "name": peer.name], to: peer)
    }

    private func send(_ message: [String: Any], to peer: Peer) {
        guard let data = try? JSONSerialization.data(withJSONObject: message) else { return }
        peer.connection.sendText(data)
    }
}

private final class Peer {
    let connection: WebSocketConnection
    var id: String?
    var name = "Device"
    var kind = "Browser"
    var proto = 1
    var rate: Double = 48_000
    var stats: [String: Double] = [:]
    var lastStatsMs: Double = 0
    /// Bits removed from each sample (0 = full 16-bit quality).
    var shift = 0
    var shiftChangedMs: Double = 0
    var lastStruggleMs: Double = 0

    init(_ connection: WebSocketConnection) { self.connection = connection }

    var address: String { connection.address }
}

/// Small helpers for addresses.
enum NetAddress {
    static func hostString(_ endpoint: NWEndpoint) -> String? {
        guard case .hostPort(let host, _) = endpoint else { return nil }
        switch host {
        case .ipv4(let address): return "\(address)"
        case .ipv6(let address): return address.asIPv4.map { "\($0)" } ?? "\(address)".components(separatedBy: "%")[0]
        case .name(let name, _): return name
        @unknown default: return nil
        }
    }

    static func isLoopback(_ endpoint: NWEndpoint) -> Bool {
        guard let host = hostString(endpoint) else { return false }
        return host.hasPrefix("127.") || host == "::1"
    }

    static func isFromThisMac(host: String) -> Bool {
        host.hasPrefix("127.") || host == "::1" || localAddresses().contains(host)
    }

    /// This Mac's Wi‑Fi or Ethernet IPv4 address, e.g. 192.168.1.20.
    static func lanAddress() -> String? {
        addresses(onlyLAN: true).first
    }

    static func localAddresses() -> Set<String> { Set(addresses(onlyLAN: false)) }

    private static func addresses(onlyLAN: Bool) -> [String] {
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0, let first = list else { return [] }
        defer { freeifaddrs(list) }
        var result: [String] = []
        for entry in sequence(first: first, next: { $0.pointee.ifa_next }) {
            guard let address = entry.pointee.ifa_addr else { continue }
            let family = Int32(address.pointee.sa_family)
            guard family == AF_INET || family == AF_INET6 else { continue }
            let flags = Int32(entry.pointee.ifa_flags)
            if onlyLAN {
                let name = String(cString: entry.pointee.ifa_name)
                guard family == AF_INET, flags & IFF_UP != 0, flags & IFF_LOOPBACK == 0, name.hasPrefix("en") else { continue }
            }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            guard getnameinfo(address, socklen_t(address.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 else { continue }
            result.append(String(cString: host).components(separatedBy: "%")[0])
        }
        return result
    }
}
