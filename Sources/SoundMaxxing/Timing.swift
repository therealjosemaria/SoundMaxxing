import CoreAudio
import Foundation
import IOKit

/// How late each speaker really plays, worked out without listening.
///
/// macOS reports most of a speaker's delay. What it can't know is what happens inside the speaker: a
/// Bluetooth speaker's own buffer, or a TV's picture processing (TVs hold the sound back to match the
/// picture). For those, SoundMaxxing uses what the speaker states about itself (TVs and monitors can
/// put their audio delay in their EDID, for HDMI lip sync) or what's typical for that kind of speaker.
/// iPhones and iPads report their own output delay from the browser (see player.html).
enum Timing {
    /// Typical total delay of a Bluetooth speaker, from the Mac handing it sound to hearing it. A JBL
    /// Flip 6 measured between 150 and 240 ms; most Bluetooth (A2DP) speakers fall in that range.
    static let bluetoothTotalMs = 200.0
    /// HDMI and DisplayPort speakers that don't state their delay. A monitor measured about 70 ms.
    static let displayMs = 70.0
    /// iPhones and iPads whose browser doesn't report its output delay (Safari before 18.4).
    static let pageMs = 30.0

    /// The extra delay to assume for a speaker without a correction of its own, and where it comes from.
    static func typicalHiddenMs(_ device: AudioObjectID, uid: String) -> (ms: Double, source: String) {
        let transport = Audio.value(device, kAudioDevicePropertyTransportType, or: UInt32(0))
        let reported = Audio.reportedLatencyMs(device)
        switch transport {
        case kAudioDeviceTransportTypeBluetooth, kAudioDeviceTransportTypeBluetoothLE:
            return (max(0, bluetoothTotalMs - reported), "typical for Bluetooth")
        case kAudioDeviceTransportTypeHDMI, kAudioDeviceTransportTypeDisplayPort:
            if let stated = displayAudioLatencyMs(uid: uid) {
                // If macOS already counts it in what it reports, don't count it twice.
                return (reported + 2 >= stated ? 0 : stated, "stated by the display")
            }
            return (displayMs, "typical for displays")
        default:
            return (0, "reported by macOS")
        }
    }

    // MARK: - Displays (EDID)

    private static let cacheLock = NSLock()
    private static var cache: [String: (ms: Double?, at: Date)] = [:]

    /// The audio delay a TV or monitor states in its EDID, in ms, or nil if it doesn't state one.
    static func displayAudioLatencyMs(uid: String) -> Double? {
        cacheLock.lock()
        defer { cacheLock.unlock() }
        // A display that was just plugged in may not be described yet: look again after a while.
        if let cached = cache[uid], cached.ms != nil || Date().timeIntervalSince(cached.at) < 30 { return cached.ms }
        let ms = edids().first { matches($0, uid: uid) }.flatMap(audioLatencyMs(edid:))
        cache[uid] = (ms, Date())
        return ms
    }

    /// Sync All Speakers: read the displays' EDIDs again.
    static func forgetDisplays() {
        cacheLock.lock()
        cache = [:]
        cacheLock.unlock()
    }

    /// The EDIDs of connected displays (Apple silicon keeps them as "EDID", Intel Macs as "IODisplayEDID").
    private static func edids() -> [[UInt8]] {
        var found: [[UInt8]] = []
        for key in ["EDID", "IODisplayEDID"] {
            var iterator = io_iterator_t()
            let matching = ["IOPropertyExistsMatch": key] as CFDictionary
            guard IOServiceGetMatchingServices(kIOMainPortDefault, matching, &iterator) == KERN_SUCCESS else { continue }
            while case let entry = IOIteratorNext(iterator), entry != 0 {
                if let data = IORegistryEntryCreateCFProperty(entry, key as CFString, kCFAllocatorDefault, 0)?
                    .takeRetainedValue() as? Data, data.count >= 128 {
                    found.append([UInt8](data))
                }
                IOObjectRelease(entry)
            }
            IOObjectRelease(iterator)
        }
        return found
    }

    /// On Apple silicon, a display's sound output is named after its EDID, e.g.
    /// "AAAABBBB-0000-0000-WWYY-0103803C2278": maker and product (bytes 8-11), then the date and the
    /// start of the basic parameters (bytes 16-23). The middle part (the serial number) isn't compared.
    static func matches(_ edid: [UInt8], uid: String) -> Bool {
        let parts = uid.uppercased().split(separator: "-").map(String.init)
        guard edid.count >= 24, parts.count == 5, parts[0].count == 8, parts[3].count == 4, parts[4].count == 12 else { return false }
        func hex(_ range: ClosedRange<Int>) -> String { range.map { String(format: "%02X", edid[$0]) }.joined() }
        return parts[0] == hex(8...11) && parts[3] == hex(16...17) && parts[4] == hex(18...23)
    }

    /// HDMI lip sync: the HDMI vendor block in a CTA-861 extension can state the display's audio delay
    /// ("Audio_Latency": (value - 1) x 2 ms; 0 means not stated, 255 means no audio).
    static func audioLatencyMs(edid: [UInt8]) -> Double? {
        var offset = 128
        while offset + 128 <= edid.count {
            let block = Array(edid[offset..<(offset + 128)])
            offset += 128
            guard block[0] == 0x02, block[1] >= 3 else { continue }  // a CTA-861 extension with data blocks
            let end = min(Int(block[2]), 127)
            var i = 4
            while i < end {
                let tag = block[i] >> 5, length = Int(block[i] & 0x1F)
                guard i + length < 128 else { break }
                // Vendor-specific block with the HDMI Licensing OUI 00-0C-03 (stored low byte first).
                if tag == 3, length >= 5, block[i + 1] == 0x03, block[i + 2] == 0x0C, block[i + 3] == 0x00 {
                    guard length >= 10, block[i + 8] & 0x80 != 0 else { return nil }  // no latency fields
                    let audio = Int(block[i + 10])
                    return (1...251).contains(audio) ? Double(audio - 1) * 2 : nil
                }
                i += 1 + length
            }
        }
        return nil
    }
}
