import CoreWLAN
import Darwin
import Foundation
import SystemConfiguration

/// Recognizes the network the Mac is on without any permission: its router's hardware address (from the
/// ARP table) and the Mac's interface. Reading the Wi‑Fi network's name would need Location permission.
enum NetworkIdentity {
    /// For example "en0-a4:2b:b0:12:34:56"; nil when the Mac has no router.
    static func current() -> String? {
        if let key = TestOptions.networkKey { return key }
        guard let (router, interface) = primaryRouter(), let address = hardwareAddress(of: router) else { return nil }
        return "\(interface)-\(address)"
    }

    /// The default router's IPv4 address and the interface that reaches it.
    static func primaryRouter() -> (String, String)? {
        guard let store = SCDynamicStoreCreate(nil, "SoundMaxxing" as CFString, nil, nil),
              let global = SCDynamicStoreCopyValue(store, "State:/Network/Global/IPv4" as CFString) as? [String: Any],
              let router = global["Router"] as? String, let interface = global["PrimaryInterface"] as? String else { return nil }
        return (router, interface)
    }

    /// The hardware address the Mac has learned for an IPv4 address on its network.
    static func hardwareAddress(of ip: String) -> String? {
        var mib: [Int32] = [CTL_NET, PF_ROUTE, 0, AF_INET, NET_RT_FLAGS, RTF_LLINFO]
        var size = 0
        guard sysctl(&mib, 6, nil, &size, nil, 0) == 0, size > 0 else { return nil }
        var buffer = [UInt8](repeating: 0, count: size)
        guard sysctl(&mib, 6, &buffer, &size, nil, 0) == 0 else { return nil }
        var target = in_addr()
        guard inet_pton(AF_INET, ip, &target) == 1 else { return nil }
        return buffer.withUnsafeBytes { raw -> String? in
            var offset = 0
            while offset + MemoryLayout<rt_msghdr>.size <= size {
                let header = raw.loadUnaligned(fromByteOffset: offset, as: rt_msghdr.self)
                let length = Int(header.rtm_msglen)
                guard length > 0 else { break }
                let inetOffset = offset + MemoryLayout<rt_msghdr>.size
                let inet = raw.loadUnaligned(fromByteOffset: inetOffset, as: sockaddr_in.self)
                if inet.sin_addr.s_addr == target.s_addr {
                    let inetLength = Int(inet.sin_len)
                    let linkOffset = inetOffset + (inetLength > 0 ? 1 + ((inetLength - 1) | 3) : 4)
                    guard linkOffset + 8 <= size else { return nil }
                    let link = raw.loadUnaligned(fromByteOffset: linkOffset, as: sockaddr_dl.self)
                    let start = linkOffset + 8 + Int(link.sdl_nlen)
                    guard link.sdl_alen == 6, start + 6 <= size else { return nil }
                    return (0..<6).map { String(format: "%02x", raw[start + $0]) }.joined(separator: ":")
                }
                offset += length
            }
            return nil
        }
    }

    /// The Mac's Wi‑Fi signal (dBm) when it reaches the router over Wi‑Fi; nil on Ethernet.
    static func wifiSignal() -> Int? {
        guard let interface = CWWiFiClient.shared().interface(), let name = interface.interfaceName,
              primaryRouter()?.1 == name, interface.powerOn() else { return nil }
        let rssi = interface.rssiValue()
        return rssi == 0 ? nil : rssi
    }
}

/// Keeps iPhones and iPads within what the Wi‑Fi can carry, without anyone having to set anything.
///
/// - Each network gets its own limit, 24 devices to start with.
/// - The first time a device plays on a new network, a short test (under 10 seconds, silent) sends that
///   device extra filler in steps and stops at the first sign of a queue. On a network that can't carry
///   24 devices' worth comfortably, it lowers the limit so the music uses at most about half of what the
///   network carried (see `shareOfCapacity`). It never raises the limit: one device's test can't show the
///   overhead of many separate phones (each gets its own small transmissions, many times a second).
/// - Real use can raise it: a device that has to wait gets in once the network has been calm for a minute
///   at the limit, and the limit goes back down if that brought strain.
/// - When the Wi‑Fi is too busy anyway (other people's downloads, say), a struggling device first gets
///   lighter sound (fewer bits, in `StreamServer`), new devices wait, and only a device that keeps breaking
///   up is paused; it resumes on its own when things calm down.
final class WiFiGuard {
    static let startingLimit = 24
    static let hardLimit = 64
    /// The test measures one device with big messages, in uncompressed-sound units (about 1.5 Mbit/s
    /// each). Music compresses to about two-thirds of that, so 0.6 of the measured devices' worth means
    /// the music takes at most about half of the network, leaving a margin for the extra overhead of many
    /// separate phones.
    static let shareOfCapacity = 0.6
    /// Filler per extra device, per chunk: one uncompressed chunk.
    static let fillerBytesPerDevice = PageAudio.headerSize + PageFeed.chunkFrames * 4
    /// Past 40 devices' worth the limit would stay at 24 anyway (0.6 × 40), so the test stops there.
    static let probeSteps = [4, 8, 16, 24, 32, 40]

    struct Pause {
        var until: Double
        var backoffMs: Double
    }

    private(set) var networkKey: String?
    private(set) var probing = false
    private(set) var lastProbe: [String: Any] = [:]
    private(set) var paused: [String: Pause] = [:]

    private var keyCheckedAt = 0.0
    private var calmSince: Double?
    private var strainSince: Double?
    private var raisedAt: Double?
    private var breaking: [String: Int] = [:]
    private var lastCounters: [String: (late: Double, drops: Double)] = [:]
    private var resumedAt: [String: (at: Double, backoffMs: Double)] = [:]
    private var playingSince: [String: Double] = [:]
    private var probeAttempts: [String: Int] = [:]
    private var signalOffSince: Double?

    var limit: Int {
        guard let networkKey, let stored = Settings.networkLimits[networkKey] else { return Self.startingLimit }
        return max(1, min(Self.hardLimit, stored))
    }

    var measured: Bool { networkKey.map { Settings.networkLimits[$0] != nil } ?? false }

    func isPaused(_ id: String) -> Bool { paused[id] != nil }

    /// Whether a page's connection shows strain right now: a queue that stays, sound dropped or sent with
    /// fewer bits, chunks arriving late, or most of its head start used up on the way.
    static func strained(_ page: WebSpeaker, pageDelayMs: Double) -> Bool {
        let s = page.stats
        if (s["queueMs"] ?? 0) > 50 || (s["droppedNow"] ?? 0) > 0 || page.bits < 16 || (s["lateRecent"] ?? 0) > 0 { return true }
        if let need = s["needMs"], need > 0, need > pageDelayMs - 50 { return true }
        return false
    }

    /// What to do after an `update`.
    struct Actions {
        var changed = false
        var probe: String?
    }

    /// Every couple of seconds while Multi-Speaker plays. `playing`: the pages that play (ticked, connected,
    /// not paused); `waiting`: how many want to play but have no room.
    func update(playing: [WebSpeaker], waiting: Int, pageDelayMs: (String) -> Double, now: Double = HostClock.nowMs) -> Actions {
        var actions = Actions()
        if calmSince == nil { calmSince = now }
        if now - keyCheckedAt > 10_000 {
            keyCheckedAt = now
            let key = NetworkIdentity.current()
            if key != networkKey {
                networkKey = key
                paused = [:]
                breaking = [:]
                resumedAt = [:]
                raisedAt = nil
                actions.changed = true
            }
        }
        let ids = Set(playing.map(\.id))
        for id in ids where playingSince[id] == nil { playingSince[id] = now }
        for id in playingSince.keys where !ids.contains(id) { playingSince[id] = nil }

        // Strain on the network as a whole.
        let strained = playing.contains { Self.strained($0, pageDelayMs: pageDelayMs($0.id)) }
        if strained {
            strainSince = strainSince ?? now
            calmSince = now
        } else {
            strainSince = nil
        }

        // A device that keeps breaking up is paused; it comes back when things are calm again.
        for page in playing {
            let late = page.stats["lateChunks"] ?? 0, drops = page.stats["droppedTotal"] ?? 0
            let before = lastCounters[page.id]
            lastCounters[page.id] = (late, drops)
            guard let before, (page.stats["soundRunning"] ?? 0) > 0 else { continue }
            let broke = late > before.late || drops > before.drops
            breaking[page.id] = broke ? (breaking[page.id] ?? 0) + 1 : 0
            let count = breaking[page.id] ?? 0
            if (count >= 3 && page.bits <= 10) || count >= 6 {
                var backoff = 30_000.0
                if let last = resumedAt[page.id], now - last.at < 60_000 { backoff = min(last.backoffMs * 2, 300_000) }
                paused[page.id] = Pause(until: now + backoff, backoffMs: backoff)
                breaking[page.id] = 0
                actions.changed = true
            }
        }
        let calmFor = now - (calmSince ?? now)
        for (id, pause) in paused where now >= pause.until && calmFor >= 10_000 {
            paused[id] = nil
            resumedAt[id] = (now, pause.backoffMs)
            lastCounters[id] = nil
            actions.changed = true
        }

        // Learning from real use.
        if let key = networkKey {
            let quiet = playing.allSatisfy { ($0.stats["queueMs"] ?? 0) < 25 }
            if waiting > 0, playing.count >= limit, limit < Self.hardLimit, calmFor >= 60_000, quiet, !probing {
                Settings.networkLimits[key] = limit + 1
                raisedAt = now
                actions.changed = true
            } else if let raised = raisedAt, now - raised < 60_000, let since = strainSince, now - since >= 10_000 {
                Settings.networkLimits[key] = max(1, limit - 1)
                raisedAt = nil
                actions.changed = true
            }
            // The Mac moved (its own signal changed a lot): measure again.
            if let measuredAt = Settings.networkSignals[key], let signal = NetworkIdentity.wifiSignal(), abs(signal - measuredAt) >= 8 {
                signalOffSince = signalOffSince ?? now
                if now - signalOffSince! > 30_000 {
                    probeAttempts[key] = 0
                    Settings.networkSignals[key] = nil
                    signalOffSince = nil
                }
            } else {
                signalOffSince = nil
            }
        }

        // The first time a device plays on a new network: measure it.
        if let key = networkKey, !probing, paused.isEmpty, (probeAttempts[key] ?? 0) < 3,
           !measured || Settings.networkSignals[key] == nil, calmFor >= 8_000 {
            let ready = playing.filter { page in
                (page.stats["soundRunning"] ?? 0) > 0 && (page.stats["ageMs"] ?? 1e9) < 3000 && now - (playingSince[page.id] ?? now) >= 8_000
            }
            if let page = ready.first {
                probeAttempts[key] = (probeAttempts[key] ?? 0) + 1
                actions.probe = page.id
            }
        }
        return actions
    }

    /// The Wi‑Fi test on one playing page, its steps on `queue` (MultiSpeaker's). Calls back on `queue` when
    /// done (or given up).
    func runProbe(on id: String, server: StreamServer, playingCount: Int, queue: DispatchQueue, completion: @escaping () -> Void) {
        guard !probing, let key = networkKey else { return completion() }
        probing = true
        let steps = Self.probeSteps.filter { $0 > playingCount }
        var clean = max(1, playingCount)
        var log: [String] = []
        var index = 0

        func finish(_ reason: String) {
            server.setProbe(nil, extraBytesPerChunk: 0)
            let measuredLimit = max(1, min(Self.startingLimit, Int(Double(clean) * Self.shareOfCapacity)))
            Settings.networkLimits[key] = measuredLimit
            if let signal = NetworkIdentity.wifiSignal() { Settings.networkSignals[key] = signal } else { Settings.networkSignals[key] = 0 }
            lastProbe = ["capacity": clean, "limit": measuredLimit, "steps": log, "ended": reason]
            probing = false
            calmSince = HostClock.nowMs
            completion()
        }

        func runStep() {
            guard index < steps.count else { return finish("network carried every step") }
            let total = steps[index]
            server.setProbe(id, extraBytesPerChunk: (total - playingCount) * Self.fillerBytesPerDevice)
            var checks = 0
            func check() {
                queue.asyncAfter(deadline: .now() + 0.25) {
                    checks += 1
                    let stats = server.takeProbeStats()
                    // A queue that stayed for the whole quarter second, or anything dropped: past what it can carry.
                    let queued = stats.minWaitingMs.isFinite ? stats.minWaitingMs : 0
                    let broke = stats.audioDrops > 0 || stats.fillerDrops > 0 || queued > 60
                    let gone = checks > 2 && stats.chunks == 0  // the page stopped receiving
                    if broke || gone {
                        log.append(String(format: "%d: queue %.0f ms (up to %.0f), dropped %d", total, queued, stats.maxWaitingMs,
                                          stats.audioDrops + stats.fillerDrops))
                        return finish(gone ? "the device stopped playing" : "queue at \(total) devices' worth")
                    }
                    if checks < 6 { return check() }
                    log.append("\(total): clean")
                    clean = total
                    index += 1
                    runStep()
                }
            }
            check()
        }
        runStep()
    }
}
