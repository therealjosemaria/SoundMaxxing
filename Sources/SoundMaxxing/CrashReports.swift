import CoreAudio
import Foundation
import SystemConfiguration

/// A log of what SoundMaxxing does and what was clicked in its panel, on this Mac only:
/// ~/Library/Logs/SoundMaxxing/SoundMaxxing.log, at most 256 KB (then the older half is dropped). No names,
/// no addresses: devices are called by their kind and a number (see `LogName`). Its last 10 minutes before
/// a crash go with a crash report, so the crash can be understood.
enum Log {
    private static let queue = DispatchQueue(label: "soundmaxxing.log", qos: .utility)
    private static let folder = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/SoundMaxxing")
    static let file = folder.appendingPathComponent("SoundMaxxing.log")
    private static let maxBytes = 256 * 1024
    private static let time: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return formatter
    }()

    static func note(_ message: String) {
        // Only the app writes it: test programs built from these sources have no bundle and leave it alone.
        guard Bundle.main.bundleIdentifier != nil else { return }
        let line = "\(time.string(from: Date())) \(message)\n"
        queue.async {
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            if let size = (try? FileManager.default.attributesOfItem(atPath: file.path))?[.size] as? Int, size > maxBytes,
               let data = try? Data(contentsOf: file) {
                try? data.suffix(maxBytes / 2).write(to: file)
            }
            if let handle = try? FileHandle(forWritingTo: file) {
                handle.seekToEndOfFile()
                handle.write(Data(line.utf8))
                try? handle.close()
            } else {
                try? Data(line.utf8).write(to: file)
            }
        }
    }

    /// The lines from `minutes` before `end` until just after it, at most `maxBytes` (the latest ones), for a
    /// crash report.
    static func window(endingAt end: Date, minutes: Double = 10, maxBytes: Int = 64 * 1024) -> String {
        queue.sync {
            let text = (try? String(contentsOf: file, encoding: .utf8)) ?? ""
            var kept: [Substring] = []
            var bytes = 0
            for line in text.split(separator: "\n").reversed() {
                guard let at = time.date(from: String(line.prefix(19))) else { continue }
                if at > end.addingTimeInterval(5) { continue }
                if at < end.addingTimeInterval(-minutes * 60) || bytes + line.utf8.count + 1 > maxBytes { break }
                kept.append(line)
                bytes += line.utf8.count + 1
            }
            return kept.reversed().joined(separator: "\n")
        }
    }

    /// Notes `message()` once `key` has been quiet for a second: a slider being dragged is one line, its
    /// final value.
    static func settled(_ key: String, _ message: @escaping () -> String) {
        DispatchQueue.main.async {
            pending[key]?.cancel()
            let item = DispatchWorkItem { pending[key] = nil; note(message()) }
            pending[key] = item
            DispatchQueue.main.asyncAfter(deadline: .now() + 1, execute: item)
        }
    }
    private static var pending: [String: DispatchWorkItem] = [:]
}

/// How the log calls a device: its kind and a number, in the order they first appear ("Bluetooth speaker
/// 2", "iPhone 1"), never its name or its address. The numbers last until the app quits.
enum LogName {
    private static var names: [String: String] = [:]
    private static var counts: [String: Int] = [:]
    private static let lock = NSLock()

    static func of(_ id: String, _ kind: String) -> String {
        lock.lock()
        defer { lock.unlock() }
        if let name = names[id] { return name }
        let number = (counts[kind] ?? 0) + 1
        counts[kind] = number
        names[id] = "\(kind) \(number)"
        return "\(kind) \(number)"
    }

    /// One of the Mac's speakers, by what it is.
    static func of(_ device: OutputDevice) -> String {
        let kind: String
        switch device.transport {
        case kAudioDeviceTransportTypeBuiltIn: kind = "Mac speakers"
        case kAudioDeviceTransportTypeBluetooth, kAudioDeviceTransportTypeBluetoothLE:
            kind = device.name.localizedCaseInsensitiveContains("airpods") ? "AirPods" : "Bluetooth speaker"
        case kAudioDeviceTransportTypeHDMI, kAudioDeviceTransportTypeDisplayPort: kind = "display"
        case kAudioDeviceTransportTypeAirPlay: kind = "AirPlay speaker"
        default: kind = "speaker"
        }
        return of(device.uid, kind)
    }

    /// Several speakers by their IDs, as macOS lists them (on the engine's queue).
    static func speakers(_ uids: some Collection<String>) -> String {
        let devices = Audio.outputDevices()
        let names = uids.map { uid in devices.first { $0.uid == uid }.map(of) ?? of(uid, "speaker") }.sorted()
        return names.isEmpty ? "none" : names.joined(separator: ", ")
    }
}

/// Crash reports: after a crash, the next time the panel opens, SoundMaxxing asks whether to send the
/// report (see `AppModel.askAboutCrash`). Nothing is sent without that. A report is macOS's own crash
/// report (what failed, and where) and the log from the 10 minutes before it, without the Mac's name, the
/// person's name or network addresses. It goes to SoundMaxxing's collector, which files it in a private
/// GitHub repository that only the developer sees.
enum CrashReport {
    static let endpoint = URL(string: "https://0905rp5.tail0835d6.ts.net/soundmaxxing/report")!
    private static let handledKey = "crashReportsHandledUntil"
    private static var folder: URL { FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/DiagnosticReports") }

    /// The newest crash report macOS wrote for SoundMaxxing in the last week that hasn't been answered.
    static func pending() -> URL? {
        let handled = UserDefaults.standard.double(forKey: handledKey)
        let weekAgo = Date().timeIntervalSince1970 - 7 * 86_400
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        return files.filter { $0.lastPathComponent.hasPrefix("SoundMaxxing") && $0.pathExtension == "ips" }
            .compactMap { url -> (URL, Double)? in
                guard let date = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate else { return nil }
                return (url, date.timeIntervalSince1970)
            }
            .filter { $0.1 > max(handled, weekAgo) }
            .max { $0.1 < $1.1 }?.0
    }

    /// Answered (sent, or not to be sent): not asked about again, nor any older one.
    static func markHandled(_ report: URL) {
        let date = (try? report.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? Date()
        UserDefaults.standard.set(date.timeIntervalSince1970, forKey: handledKey)
    }

    /// Sends it. Calls back on the main queue: whether it arrived.
    static func send(_ report: URL, completion: @escaping (Bool) -> Void) {
        let crash = (try? String(contentsOf: report, encoding: .utf8)) ?? ""
        let info = Bundle.main.infoDictionary ?? [:]
        let version = ProcessInfo.processInfo.operatingSystemVersion
        let body: [String: String] = [
            "app": info["CFBundleShortVersionString"] as? String ?? "?",
            "build": info["CFBundleVersion"] as? String ?? "?",
            "macos": "\(version.majorVersion).\(version.minorVersion).\(version.patchVersion)",
            "model": model(),
            "crash": redact(crash),
            "log": redact(Log.window(endingAt: crashTime(crash) ?? Date())),
        ]
        var request = URLRequest(url: endpoint, timeoutInterval: 30)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try? JSONSerialization.data(withJSONObject: body)
        URLSession.shared.dataTask(with: request) { _, response, error in
            let sent = error == nil && (response as? HTTPURLResponse)?.statusCode == 200
            Log.note(sent ? "crash report sent" : "crash report not sent: \(error?.localizedDescription ?? "no answer")")
            DispatchQueue.main.async { completion(sent) }
        }.resume()
    }

    /// When it crashed, from the crash report's first line ("timestamp": "2027-01-02 02:31:54.00 +1100").
    static func crashTime(_ crash: String) -> Date? {
        guard let first = crash.split(separator: "\n", maxSplits: 1).first,
              let header = try? JSONSerialization.jsonObject(with: Data(first.utf8)) as? [String: Any],
              let stamp = header["timestamp"] as? String else { return nil }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss.SS Z"
        return formatter.date(from: stamp)
    }

    /// The Mac's model, e.g. "MacBookPro18,3".
    static func model() -> String {
        var size = 0
        sysctlbyname("hw.model", nil, &size, nil, 0)
        var value = [CChar](repeating: 0, count: max(size, 1))
        sysctlbyname("hw.model", &value, &size, nil, 0)
        return String(cString: value)
    }

    /// Takes out what could say who or where: the home folder, the person's and the Mac's names, macOS's
    /// identifiers for this Mac, and network addresses.
    static func redact(_ text: String) -> String {
        var out = text.replacingOccurrences(of: NSHomeDirectory(), with: "~")
        let computer = SCDynamicStoreCopyComputerName(nil, nil) as String? ?? ""
        for name in [NSFullUserName(), NSUserName(), computer] where name.count >= 3 {
            out = out.replacingOccurrences(of: name, with: "…")
        }
        let patterns = [
            (#"("(crashReporterKey|sleepWakeUUID|bootSessionUUID|deviceIdentifierForVendor|rolloutId|experimentId)"\s*:\s*)"[^"]*""#, "$1\"\""),
            (#"\b\d{1,3}\.\d{1,3}\.\d{1,3}\.\d{1,3}\b"#, "x.x.x.x"),
            (#"\b([0-9a-fA-F]{1,4}:){3,7}[0-9a-fA-F]{1,4}\b"#, "x:x:x:x"),
        ]
        for (pattern, template) in patterns {
            out = out.replacingOccurrences(of: pattern, with: template, options: .regularExpression)
        }
        return out
    }
}
