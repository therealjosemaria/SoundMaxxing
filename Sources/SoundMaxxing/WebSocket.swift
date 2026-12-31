import CryptoKit
import Darwin
import Foundation

// The WebSocket server for iPhones and iPads, on plain sockets rather than Network.framework, for two
// reasons:
//
// - Priority. Every packet is marked as interactive video: DSCP AF41 in the IP header, which routers use to
//   send it ahead of downloads and other bulk traffic, and the matching Wi‑Fi access category on the Mac's
//   own radio. Network.framework can mark only the Mac's own half of the trip, not the router's.
// - Knowing when sound arrives. The connection knows which messages the device has acknowledged (TCP),
//   so a queue building up shows within a second, long before the music breaks up.
//
// Everything runs on the server's serial queue.

final class WebSocketServer {
    /// Called on the queue for each new connection, before it reads anything.
    var onConnection: ((WebSocketConnection) -> Void)?
    /// What went wrong opening a listener, most recent last (it's tried again every 2 s until it works).
    private(set) var problems: [String] = []
    private let queue: DispatchQueue
    private var sources: [DispatchSourceRead] = []
    private var listening = Set<Int32>()
    private var port: UInt16 = 0
    private var attempts = 0

    init(queue: DispatchQueue) { self.queue = queue }

    /// Listens on `port`, IPv4 and IPv6. Returns nil once listening, or what went wrong. Call on the queue.
    /// A listener that can't open yet (the port still held for a moment after a restart, say) is tried
    /// again every 2 seconds: IPv4, which iPhones and iPads use, until it works; IPv6 for a minute.
    func start(port: UInt16) -> String? {
        self.port = port
        openMissing()
        return listening.isEmpty ? (problems.last ?? "unknown error") : nil
    }

    private func openMissing() {
        attempts += 1
        for family in [AF_INET, AF_INET6] where !listening.contains(family) {
            let (source, error) = openListener(family: family, port: port)
            if let source {
                sources.append(source)
                listening.insert(family)
            } else if let error {
                problems.append((family == AF_INET ? "IPv4: " : "IPv6: ") + error)
                if problems.count > 10 { problems.removeFirst() }
            }
        }
        let wanted = !listening.contains(AF_INET) || (!listening.contains(AF_INET6) && attempts < 30)
        guard wanted else { return }
        queue.asyncAfter(deadline: .now() + 2) { [weak self] in self?.openMissing() }
    }

    var isListeningIPv4: Bool { listening.contains(AF_INET) }

    private func openListener(family: Int32, port: UInt16) -> (DispatchSourceRead?, String?) {
        let fd = socket(family, SOCK_STREAM, IPPROTO_TCP)
        guard fd >= 0 else { return (nil, String(cString: strerror(errno))) }
        var one: Int32 = 1
        let size = socklen_t(MemoryLayout<Int32>.size)
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &one, size)
        var result: Int32
        if family == AF_INET6 {
            setsockopt(fd, IPPROTO_IPV6, IPV6_V6ONLY, &one, size)
            var address = sockaddr_in6()
            address.sin6_len = UInt8(MemoryLayout<sockaddr_in6>.size)
            address.sin6_family = sa_family_t(AF_INET6)
            address.sin6_port = port.bigEndian
            address.sin6_addr = in6addr_any
            result = withUnsafePointer(to: &address) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in6>.size)) }
            }
        } else {
            var address = sockaddr_in()
            address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
            address.sin_family = sa_family_t(AF_INET)
            address.sin_port = port.bigEndian
            address.sin_addr = in_addr(s_addr: 0)
            result = withUnsafePointer(to: &address) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
            }
        }
        guard result == 0, Darwin.listen(fd, 64) == 0 else {
            let message = String(cString: strerror(errno))
            Darwin.close(fd)
            return (nil, message)
        }
        _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK)
        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        source.setEventHandler { [weak self] in self?.acceptAll(fd) }
        source.setCancelHandler { Darwin.close(fd) }
        source.resume()
        return (source, nil)
    }

    private func acceptAll(_ listener: Int32) {
        while true {
            var storage = sockaddr_storage()
            var length = socklen_t(MemoryLayout<sockaddr_storage>.size)
            let fd = withUnsafeMutablePointer(to: &storage) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.accept(listener, $0, &length) }
            }
            guard fd >= 0 else { return }  // no more waiting (EAGAIN), or a transient error
            let address = Self.hostString(&storage, length)
            WebSocketConnection.configure(fd, family: Int32(storage.ss_family))
            let connection = WebSocketConnection(fd: fd, address: address, family: Int32(storage.ss_family), queue: queue)
            onConnection?(connection)
            connection.start()
        }
    }

    private static func hostString(_ storage: inout sockaddr_storage, _ length: socklen_t) -> String {
        var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
        let ok = withUnsafePointer(to: &storage) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                getnameinfo($0, length, &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0
            }
        }
        guard ok else { return "" }
        var text = String(cString: host).components(separatedBy: "%")[0]
        if text.hasPrefix("::ffff:") { text.removeFirst(7) }
        return text
    }
}

final class WebSocketConnection {
    /// What a message carries; it decides what's dropped first when the device can't keep up.
    enum Kind { case control, audio, probe }

    let address: String
    /// Called once the handshake is done.
    var onOpen: (() -> Void)?
    var onText: ((Data) -> Void)?
    /// Called once, when the connection closes for any reason.
    var onClose: (() -> Void)?
    private(set) var isOpen = false
    private(set) var isClosed = false

    /// Audio messages not yet handed to the system: at most this many wait; then the oldest is dropped
    /// (it would arrive too late to play anyway) instead of sending stale sound.
    static let maxQueuedAudio = 4
    /// Kernel send buffer: about 0.2 s of sound. Small, so stale sound waits where it can still be dropped.
    static let normalSendBuffer: Int32 = 32 * 1024

    private let fd: Int32
    private let queue: DispatchQueue
    private var readSource: DispatchSourceRead?
    private var writeSource: DispatchSourceWrite?
    private var writeResumed = false
    /// Itself, from start until it closes: nothing else has to hold on to a connection that's refused.
    private var keepAlive: WebSocketConnection?
    private(set) var dropCount = 0
    private var readBuffer = [UInt8](repeating: 0, count: 65_536)
    private var input = [UInt8]()
    private var message = Data()
    private var messageOpcode: UInt8 = 0
    private var handshakeTimeout: DispatchWorkItem?

    private struct Outgoing {
        let data: Data
        let at: Double
        let kind: Kind
    }
    private var outgoing: [Outgoing] = []
    private var headWritten = 0
    private var written: UInt64 = 0
    /// Messages handed to the system, waiting for the device to acknowledge them (by their last byte).
    private var awaiting: [(end: UInt64, at: Double, kind: Kind)] = []
    private var awaitingFirst = 0

    // Delivery: how long messages take from being queued here to being acknowledged by the device.
    private(set) var deliveryMs: Double = 0
    /// The age of the oldest message still waiting, at its lowest in each half second.
    private var waitSlots: [(slot: Int, min: Double)] = []
    private var dropTimes: [Double] = []
    private(set) var probeDrops = 0

    private let family: Int32

    init(fd: Int32, address: String, family: Int32, queue: DispatchQueue) {
        self.fd = fd
        self.address = address
        self.family = family
        self.queue = queue
    }

    /// Whether new and open connections carry each half of the priority mark (turned off only to measure
    /// what each half does): `dscp` for the router, `service` for the Mac's own Wi‑Fi.
    static var markDSCP = true
    static var markService = true

    /// Sets or clears the priority mark on this connection.
    func setPriority(dscp: Bool, service: Bool) { Self.mark(fd, family: family, dscp: dscp, service: service) }

    private static func mark(_ fd: Int32, family: Int32, dscp: Bool, service: Bool) {
        let size = socklen_t(MemoryLayout<Int32>.size)
        // Interactive video: DSCP AF41 (34) for the router, and the same class for the Mac's own Wi‑Fi.
        var tos: Int32 = dscp ? 34 << 2 : 0
        if family == AF_INET6 {
            setsockopt(fd, IPPROTO_IPV6, IPV6_TCLASS, &tos, size)
        } else {
            setsockopt(fd, IPPROTO_IP, IP_TOS, &tos, size)
        }
        var type = Int32(service ? NET_SERVICE_TYPE_VI : NET_SERVICE_TYPE_BE)
        setsockopt(fd, SOL_SOCKET, SO_NET_SERVICE_TYPE, &type, size)
    }

    /// Options for every accepted socket: non-blocking, no Nagle delay (ping replies must be prompt),
    /// keep-alive (a device that vanished is noticed within a minute), and the priority mark.
    static func configure(_ fd: Int32, family: Int32) {
        _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK)
        let size = socklen_t(MemoryLayout<Int32>.size)
        var one: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, size)
        setsockopt(fd, IPPROTO_TCP, TCP_NODELAY, &one, size)
        setsockopt(fd, SOL_SOCKET, SO_KEEPALIVE, &one, size)
        var idle: Int32 = 30, interval: Int32 = 5, count: Int32 = 4
        setsockopt(fd, IPPROTO_TCP, TCP_KEEPALIVE, &idle, size)
        setsockopt(fd, IPPROTO_TCP, TCP_KEEPINTVL, &interval, size)
        setsockopt(fd, IPPROTO_TCP, TCP_KEEPCNT, &count, size)
        mark(fd, family: family, dscp: markDSCP, service: markService)
        var buffer = normalSendBuffer
        setsockopt(fd, SOL_SOCKET, SO_SNDBUF, &buffer, size)
    }

    /// The priority mark actually set on this socket (for checking): (DSCP, service type).
    var priority: (dscp: Int32, service: Int32) {
        var tos: Int32 = 0, service: Int32 = 0
        var size = socklen_t(MemoryLayout<Int32>.size)
        if getsockopt(fd, IPPROTO_IP, IP_TOS, &tos, &size) != 0 {
            size = socklen_t(MemoryLayout<Int32>.size)
            getsockopt(fd, IPPROTO_IPV6, IPV6_TCLASS, &tos, &size)
        }
        size = socklen_t(MemoryLayout<Int32>.size)
        getsockopt(fd, SOL_SOCKET, SO_NET_SERVICE_TYPE, &service, &size)
        return (tos >> 2, service)
    }

    func start() {
        keepAlive = self
        let closer = SocketCloser(fd: fd, watchers: 2)
        let read = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        read.setEventHandler { [weak self] in self?.readAvailable() }
        read.setCancelHandler { closer.watcherStopped() }
        let write = DispatchSource.makeWriteSource(fileDescriptor: fd, queue: queue)
        write.setEventHandler { [weak self] in self?.flush() }
        write.setCancelHandler { closer.watcherStopped() }
        readSource = read
        writeSource = write
        read.resume()
        let timeout = DispatchWorkItem { [weak self] in
            guard let self, !self.isOpen else { return }
            self.close()
        }
        handshakeTimeout = timeout
        queue.asyncAfter(deadline: .now() + 10, execute: timeout)
    }

    /// Changes the kernel send buffer (larger while the Wi‑Fi test sends extra data).
    func setSendBuffer(_ bytes: Int32) {
        var value = bytes
        setsockopt(fd, SOL_SOCKET, SO_SNDBUF, &value, socklen_t(MemoryLayout<Int32>.size))
    }

    // MARK: Sending

    func sendText(_ data: Data) {
        guard isOpen else { return }
        enqueue(Self.frame(opcode: 0x1, data), kind: .control)
    }

    /// Queues an audio or test message. Returns false if it was dropped because too many are waiting.
    @discardableResult
    func sendBinary(_ data: Data, kind: Kind) -> Bool {
        guard isOpen else { return false }
        if kind == .probe, outgoing.filter({ $0.kind == .probe }).count >= 2 {
            probeDrops += 1
            return false
        }
        if kind == .audio {
            let firstMovable = headWritten > 0 ? 1 : 0
            let queuedAudio = outgoing.indices.filter { $0 >= firstMovable && outgoing[$0].kind == .audio }
            if queuedAudio.count >= Self.maxQueuedAudio, let oldest = queuedAudio.first {
                outgoing.remove(at: oldest)
                recordDrop()
            }
        }
        enqueue(Self.frame(opcode: 0x2, data), kind: kind)
        return true
    }

    private func enqueue(_ frame: Data, kind: Kind) {
        guard !isClosed else { return }
        let item = Outgoing(data: frame, at: HostClock.nowMs, kind: kind)
        if kind == .control {
            // Replies and settings go ahead of waiting sound (a late pong would spoil the clock measurement).
            let start = headWritten > 0 ? 1 : 0
            let index = outgoing.indices.first { $0 >= start && outgoing[$0].kind != .control } ?? outgoing.count
            outgoing.insert(item, at: index)
        } else {
            outgoing.append(item)
        }
        flush()
    }

    private func flush() {
        while let head = outgoing.first {
            let remaining = head.data.count - headWritten
            let n = head.data.withUnsafeBytes { raw in Darwin.write(fd, raw.baseAddress! + headWritten, remaining) }
            if n > 0 {
                written += UInt64(n)
                headWritten += n
                if headWritten == head.data.count {
                    awaiting.append((written, head.at, head.kind))
                    outgoing.removeFirst()
                    headWritten = 0
                }
            } else if n < 0 && errno == EINTR {
                continue
            } else if n < 0 && (errno == EAGAIN || errno == EWOULDBLOCK) {
                setWriteWatch(true)
                return
            } else {
                close()
                return
            }
        }
        setWriteWatch(false)
    }

    private func setWriteWatch(_ on: Bool) {
        guard let writeSource, on != writeResumed, !isClosed else { return }
        if on { writeSource.resume() } else { writeSource.suspend() }
        writeResumed = on
    }

    // MARK: Delivery measurements

    /// Looks at what the device has acknowledged so far. Cheap; call it often (every chunk).
    func pollAcks() {
        guard !isClosed else { return }
        if awaitingFirst < awaiting.count {
            var pending: Int32 = 0
            var size = socklen_t(MemoryLayout<Int32>.size)
            if getsockopt(fd, SOL_SOCKET, SO_NWRITE, &pending, &size) == 0 {
                let delivered = written - UInt64(max(0, pending))
                let now = HostClock.nowMs
                while awaitingFirst < awaiting.count, awaiting[awaitingFirst].end <= delivered {
                    let item = awaiting[awaitingFirst]
                    if item.kind != .control { deliveryMs += 0.1 * (now - item.at - deliveryMs) }
                    awaitingFirst += 1
                }
                if awaitingFirst > 256 {
                    awaiting.removeFirst(awaitingFirst)
                    awaitingFirst = 0
                }
            }
        }
        let wait = waitingMs, slot = Int(HostClock.nowMs / 500)
        if let last = waitSlots.last, last.slot == slot {
            waitSlots[waitSlots.count - 1].min = min(last.min, wait)
        } else {
            waitSlots.append((slot, wait))
            waitSlots.removeAll { $0.slot < slot - 4 }
        }
    }

    private func recordDrop() {
        dropCount += 1
        let now = HostClock.nowMs
        dropTimes.append(now)
        dropTimes.removeAll { now - $0 > 30_000 }
    }

    /// A standing queue, in ms: the age of the oldest message not yet acknowledged, at its lowest over the
    /// last two seconds. Normally under about 25 ms (devices acknowledge in batches); a queue that stays
    /// keeps it high. Single slow moments (an iPhone dozing between packets) don't count.
    var queueMs: Double {
        let slot = Int(HostClock.nowMs / 500)
        return waitSlots.filter { $0.slot >= slot - 3 }.map(\.min).min() ?? 0
    }

    /// How long the oldest message still waiting (queued or unacknowledged) has waited, in ms.
    var waitingMs: Double {
        let oldest = [outgoing.first?.at, awaitingFirst < awaiting.count ? awaiting[awaitingFirst].at : nil].compactMap { $0 }.min()
        return oldest.map { HostClock.nowMs - $0 } ?? 0
    }

    var queuedAudio: Int { outgoing.filter { $0.kind == .audio }.count }

    func drops(withinMs window: Double) -> Int {
        let now = HostClock.nowMs
        return dropTimes.filter { now - $0 <= window }.count
    }

    // MARK: Reading

    private func readAvailable() {
        while !isClosed {
            let n = readBuffer.withUnsafeMutableBytes { Darwin.read(fd, $0.baseAddress!, $0.count) }
            if n > 0 {
                input.append(contentsOf: readBuffer[0..<n])
                if input.count > 4 * 1024 * 1024 { return close() }
            } else if n == 0 {
                return close()
            } else if errno == EINTR {
                continue
            } else if errno == EAGAIN || errno == EWOULDBLOCK {
                break
            } else {
                return close()
            }
        }
        if !isOpen { handshake() }
        if isOpen { readFrames() }
    }

    private func handshake() {
        guard let end = Self.find([13, 10, 13, 10], in: input) else {
            if input.count > 16 * 1024 { close() }
            return
        }
        let head = String(decoding: input[0..<end], as: UTF8.self)
        input.removeFirst(end + 4)
        var headers: [String: String] = [:]
        for line in head.components(separatedBy: "\r\n").dropFirst() {
            guard let colon = line.firstIndex(of: ":") else { continue }
            headers[line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        }
        guard head.hasPrefix("GET "), headers["upgrade"]?.lowercased() == "websocket", let key = headers["sec-websocket-key"], !key.isEmpty else {
            writeRaw(Data("HTTP/1.1 400 Bad Request\r\nContent-Length: 0\r\nConnection: close\r\n\r\n".utf8))
            return close()
        }
        // Only SoundMaxxing's own page: it connects to the host it was loaded from, and a browser always
        // says which page is connecting. A page from another site, open on a phone, is turned away.
        if let origin = headers["origin"], !Self.sameHost(origin: origin, host: headers["host"] ?? "") {
            writeRaw(Data("HTTP/1.1 403 Forbidden\r\nContent-Length: 0\r\nConnection: close\r\n\r\n".utf8))
            return close()
        }
        let accept = Data(Insecure.SHA1.hash(data: Data((key + "258EAFA5-E914-47DA-95CA-C5AB0DC85B11").utf8))).base64EncodedString()
        writeRaw(Data("HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Accept: \(accept)\r\n\r\n".utf8))
        isOpen = true
        handshakeTimeout?.cancel()
        onOpen?()
    }

    /// Whether an Origin header ("http://192.168.1.20:8770") names the same host as a Host header
    /// ("192.168.1.20:8771").
    static func sameHost(origin: String, host: String) -> Bool {
        guard let originHost = URLComponents(string: origin)?.host?.lowercased(), !originHost.isEmpty,
              let requestHost = URLComponents(string: "http://" + host)?.host?.lowercased() else { return false }
        func bare(_ host: String) -> String { host.trimmingCharacters(in: CharacterSet(charactersIn: "[]")) }
        return bare(originHost) == bare(requestHost)
    }

    private func writeRaw(_ data: Data) {
        outgoing.insert(Outgoing(data: data, at: HostClock.nowMs, kind: .control), at: headWritten > 0 ? 1 : 0)
        flush()
    }

    private func readFrames() {
        var offset = 0
        while !isClosed {
            let available = input.count - offset
            guard available >= 2 else { break }
            let b0 = input[offset], b1 = input[offset + 1]
            var length = Int(b1 & 0x7F)
            var header = 2
            if length == 126 {
                guard available >= 4 else { break }
                length = Int(input[offset + 2]) << 8 | Int(input[offset + 3])
                header = 4
            } else if length == 127 {
                guard available >= 10 else { break }
                var value: UInt64 = 0
                for i in 0..<8 { value = value << 8 | UInt64(input[offset + 2 + i]) }
                guard value <= 1 << 20 else { return close() }
                length = Int(value)
                header = 10
            }
            guard b1 & 0x80 != 0 else { return close() }  // a browser always masks what it sends
            guard available >= header + 4 + length else { break }
            let maskStart = offset + header
            let mask = (input[maskStart], input[maskStart + 1], input[maskStart + 2], input[maskStart + 3])
            var bytes = [UInt8](repeating: 0, count: length)
            for i in 0..<length {
                let key: UInt8
                switch i & 3 {
                case 0: key = mask.0
                case 1: key = mask.1
                case 2: key = mask.2
                default: key = mask.3
                }
                bytes[i] = input[maskStart + 4 + i] ^ key
            }
            let payload = Data(bytes)
            offset += header + 4 + length
            handleFrame(fin: b0 & 0x80 != 0, opcode: b0 & 0x0F, payload: payload)
        }
        if offset > 0 && !isClosed { input.removeFirst(offset) }
    }

    private func handleFrame(fin: Bool, opcode: UInt8, payload: Data) {
        switch opcode {
        case 0x0:  // continuation
            message.append(payload)
            if message.count > 1 << 20 { return close() }
            if fin { deliver(messageOpcode, message) }
        case 0x1, 0x2:
            if fin { deliver(opcode, payload) } else { messageOpcode = opcode; message = payload }
        case 0x8:  // close: answer, then go
            enqueue(Self.frame(opcode: 0x8, payload.prefix(2)), kind: .control)
            queue.asyncAfter(deadline: .now() + 0.2) { [weak self] in self?.close() }
        case 0x9:  // ping
            enqueue(Self.frame(opcode: 0xA, payload), kind: .control)
        default:
            break
        }
    }

    private func deliver(_ opcode: UInt8, _ data: Data) {
        message = Data()
        if opcode == 0x1 { onText?(data) }
    }

    private static func frame(opcode: UInt8, _ payload: Data) -> Data {
        var data = Data(capacity: payload.count + 10)
        data.append(0x80 | opcode)
        let n = payload.count
        if n < 126 {
            data.append(UInt8(n))
        } else if n <= 0xFFFF {
            data.append(126)
            data.append(UInt8(n >> 8))
            data.append(UInt8(n & 0xFF))
        } else {
            data.append(127)
            for shift in stride(from: 56, through: 0, by: -8) { data.append(UInt8((UInt64(n) >> UInt64(shift)) & 0xFF)) }
        }
        data.append(payload)
        return data
    }

    private static func find(_ pattern: [UInt8], in bytes: [UInt8]) -> Int? {
        guard bytes.count >= pattern.count else { return nil }
        for i in 0...(bytes.count - pattern.count) where bytes[i] == pattern[0] {
            if Array(bytes[i..<(i + pattern.count)]) == pattern { return i }
        }
        return nil
    }

    // MARK: Closing

    func close() {
        guard !isClosed else { return }
        isClosed = true
        isOpen = false
        handshakeTimeout?.cancel()
        outgoing.removeAll()
        if let writeSource {
            writeSource.cancel()
            if !writeResumed { writeSource.resume() }
        }
        readSource?.cancel()
        let handler = onClose
        onClose = nil
        onOpen = nil
        onText = nil
        handler?()
        keepAlive = nil
    }
}

/// Closes a socket once both of its watchers have stopped (their handlers can run after the connection is gone).
private final class SocketCloser {
    private let fd: Int32
    private var watchers: Int

    init(fd: Int32, watchers: Int) {
        self.fd = fd
        self.watchers = watchers
    }

    func watcherStopped() {
        watchers -= 1
        if watchers == 0 { Darwin.close(fd) }
    }
}
