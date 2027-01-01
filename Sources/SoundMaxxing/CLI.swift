import AppKit

/// `SoundMaxxing <command>`: the same features as the panel, from Terminal. Most commands talk to the
/// running menu bar app, which does the playing.
enum CLI {
    static let usage = """
    usage: SoundMaxxing [command]
      (no command)            start the menu bar app
      list                    show the Mac's speakers; [x] = ticked
      select <speaker>...     tick exactly these Mac speakers (names or parts of names)
      on | off                turn Multi-Speaker on or off
      status                  show what's playing, each speaker's timing and volume
      sync                    line up every speaker again from the delay each one reports (no microphone)
      volume <name> <0-100>   set one speaker's, iPhone's or iPad's volume within Multi-Speaker
      mute | unmute <name>    silence one speaker, iPhone or iPad (it stays in time), or bring it back
      connect <speaker>       connect a paired Bluetooth speaker
      pages                   show iPhones and iPads with the player page open
      tick-page <name> [off]  tick (or untick) an iPhone or iPad
      url                     a link that adds an iPhone or iPad (works once, for 10 minutes)
      shift <name> <ms>       play one device later (+) or earlier (−), by hand
      reset-timing            forget timing corrections; every device uses automatic timing
      lipsync install | on | off  lip sync for video (install adds its small audio driver once)
      uninstall               remove SoundMaxxing: the app, its driver, Dock icon, settings and permissions
    """

    static func run(_ arguments: [String]) -> Int32 {
        let rest = Array(arguments.dropFirst())
        switch arguments[0] {
        case "list":
            let ticked = Set(Settings.selected), levels = Settings.levels
            for device in Audio.outputDevices() {
                let level = levels[device.uid].map { String(format: "  volume %.0f%%", $0 * 100) } ?? ""
                print("[\(ticked.contains(device.uid) ? "x" : " ")] \(device.displayName)\(level)")
            }
            for speaker in Bluetooth.disconnectedSpeakers() {
                print("[\(ticked.contains(speaker.outputUID) ? "x" : " ")] \(Settings.speakerName(speaker.outputUID, or: speaker.name))  (Bluetooth, not connected)")
            }
        case "select":
            let devices = Audio.outputDevices()
            var uids: [String] = []
            for query in rest {
                guard let match = devices.first(where: { $0.matches(query) }) else {
                    return fail("No connected speaker matches \"\(query)\". Run `list` to see them.")
                }
                uids.append(match.uid)
            }
            Settings.selected = uids
            _ = callApp("/api/reload")
            print("Ticked: " + uids.compactMap { uid in devices.first { $0.uid == uid }?.displayName }.joined(separator: ", "))
        case "on", "off":
            guard let reply = callApp("/api/\(arguments[0])") else { return fail("Open the SoundMaxxing app first.") }
            if let error = reply["error"] as? String, !error.isEmpty { return fail(error) }
            print("Multi-Speaker is \(arguments[0]).")
        case "status":
            guard let status = callApp("/api/status") else { return fail("Open the SoundMaxxing app first.") }
            print("Multi-Speaker is \(status["active"] as? Bool == true ? "on" : "off").")
            if let error = status["streamError"] as? String, !error.isEmpty { print("Problem: \(error)") }
            print(String(format: "Shared delay: %.0f ms   Volume keys (%@): %.0f%%", status["delayMs"] as? Double ?? 0,
                         status["masterDevice"] as? String ?? "?", (status["masterVolume"] as? Double ?? 0) * 100))
            if let lipSync = status["lipSync"] as? [String: Any], lipSync["installed"] as? Bool == true {
                print(lipSync["on"] as? Bool == true
                      ? String(format: "Lip sync: on, apps hold video back %.0f ms", lipSync["latencyMs"] as? Double ?? 0)
                      : "Lip sync: off" + (lipSync["enabled"] as? Bool == false ? " (turned off: soundmaxxing lipsync on)" : ""))
            }
            if let network = status["network"] as? [String: Any] {
                print("iPhones and iPads on this network: up to \(network["limit"] as? Int ?? 0)"
                      + (network["measured"] as? Bool == true ? " (measured)" : " (not measured yet)")
                      + (network["probing"] as? Bool == true ? ", testing the Wi‑Fi now" : ""))
            }
            for speaker in status["speakers"] as? [[String: Any]] ?? [] {
                let own = speaker["ownVolumeDb"] as? Double ?? 0
                print(String(format: "  %@: macOS reports %.1f ms, plus %.1f ms (%@); own volume %@, software %.1f dB, short of sound %d times",
                             speaker["name"] as? String ?? "?", speaker["reportedMs"] as? Double ?? 0, speaker["hiddenMs"] as? Double ?? 0,
                             speaker["timing"] as? String ?? "?", own == 0 ? "full" : String(format: "%.1f dB", own),
                             20 * log10(max(speaker["gain"] as? Double ?? 0, 1e-6)), speaker["underruns"] as? Int ?? 0))
            }
            for page in status["pages"] as? [[String: Any]] ?? [] where page["ticked"] as? Bool == true {
                let stats = page["stats"] as? [String: Double] ?? [:]
                let reported = page["reportedMs"] as? Double ?? -1
                print(String(format: "  %@ (Wi‑Fi): plays %.1f ms early for its own delay (%@); timing error %.1f ms, late chunks %.0f, sound %@",
                             page["name"] as? String ?? "?", page["hiddenMs"] as? Double ?? 0,
                             reported >= 0 ? String(format: "it reports %.1f ms", reported) : "typical",
                             stats["errorMs"] ?? 0, stats["lateChunks"] ?? 0, (stats["soundRunning"] ?? 0) > 0 ? "on" : "paused by iOS"))
            }
        case "sync":
            guard let reply = callApp("/api/sync", timeout: 15) else { return fail("Open the SoundMaxxing app first.") }
            guard reply["ok"] as? Bool == true else { return fail(reply["error"] as? String ?? "Sync failed.") }
            print("All speakers synced:")
            print(reply["summary"] as? String ?? "")
            print(String(format: "Shared delay: %.0f ms", reply["delayMs"] as? Double ?? 0))
        case "volume":
            guard rest.count >= 2, let percent = Double(rest.last!) else { return fail("usage: volume <name> <0-100>") }
            let name = rest.dropLast().joined(separator: " ")
            guard let reply = callApp("/api/volume?name=\(encode(name))&value=\(percent)") else { return fail("Open the SoundMaxxing app first.") }
            guard reply["ok"] as? Bool == true else { return fail(reply["error"] as? String ?? "No match.") }
            print("\(reply["name"] as? String ?? name): \(Int(percent))%")
        case "mute", "unmute":
            let name = rest.joined(separator: " ")
            guard !name.isEmpty else { return fail("usage: \(arguments[0]) <name>") }
            let on = arguments[0] == "mute"
            guard let reply = callApp("/api/mute?name=\(encode(name))&on=\(on ? 1 : 0)") else { return fail("Open the SoundMaxxing app first.") }
            guard reply["ok"] as? Bool == true else { return fail(reply["error"] as? String ?? "No match.") }
            print("\(reply["name"] as? String ?? name): \(on ? "muted" : "unmuted")")
        case "connect":
            let query = rest.joined(separator: " ")
            guard !query.isEmpty,
                  let speaker = Bluetooth.disconnectedSpeakers().first(where: { $0.name.localizedCaseInsensitiveContains(query) })
            else { return fail("No paired, disconnected Bluetooth speaker matches \"\(query)\".") }
            guard let uid = Bluetooth.connect(speaker) else {
                return fail("Couldn't connect \(speaker.name). Make sure it's on and not playing from another device, like your phone.")
            }
            print("Connected \(speaker.name) (\(uid)).")
        case "pages":
            guard let status = callApp("/api/status") else { return fail("Open the SoundMaxxing app first.") }
            let pages = status["pages"] as? [[String: Any]] ?? []
            if pages.isEmpty { print("No iPhone or iPad connected. To add one, click + in the panel, or run: SoundMaxxing url") }
            for page in pages {
                let stats = page["stats"] as? [String: Double] ?? [:]
                print(String(format: "[%@] %@ (%@)  Wi‑Fi %.0f ms, timing error %.1f ms, late chunks %.0f",
                             page["ticked"] as? Bool == true ? "x" : " ", page["name"] as? String ?? "?", page["address"] as? String ?? "",
                             stats["rttMs"] ?? -1, stats["errorMs"] ?? 0, stats["lateChunks"] ?? 0))
            }
        case "tick-page":
            guard let name = rest.first else { return fail("usage: tick-page <name> [off]") }
            let on = rest.dropFirst().first != "off"
            guard let reply = callApp("/api/tick?page=\(encode(name))&on=\(on ? 1 : 0)") else { return fail("Open the SoundMaxxing app first.") }
            guard reply["ok"] as? Bool == true else { return fail(reply["error"] as? String ?? "No page matches \"\(name)\".") }
            print("\(on ? "Ticked" : "Unticked") \(reply["name"] as? String ?? name).")
        case "url":
            // A pairing link from the app: opening it on an iPhone or iPad pairs it, like scanning the code.
            guard let reply = callApp("/api/pairlink"), let url = reply["url"] as? String else { return fail("Open the SoundMaxxing app first.") }
            print(url)
        case "shift":
            guard rest.count >= 2, let ms = Double(rest.last!) else { return fail("usage: shift <name> <ms>") }
            let name = rest.dropLast().joined(separator: " ")
            guard let reply = callApp("/api/shift?name=\(encode(name))&ms=\(ms)") else { return fail("Open the SoundMaxxing app first.") }
            guard reply["ok"] as? Bool == true else { return fail(reply["error"] as? String ?? "No match.") }
            print("\(name): \(ms > 0 ? "+" : "")\(Int(ms)) ms")
        case "reset-timing":
            guard callApp("/api/reset") != nil else { return fail("Open the SoundMaxxing app first.") }
            print("Timing reset: every speaker, iPhone and iPad uses automatic timing.")
        case "lipsync":
            if rest.first == "install" {
                // Adds the lip-sync driver from inside the app (macOS asks for the password).
                guard LipSyncOutput.install() else { return fail("The lip-sync driver wasn't installed.") }
                print("Lip sync is installed. The Mac's sound restarts for a few seconds.")
                return 0
            }
            let on = rest.first != "off"
            guard let reply = callApp("/api/lipsync?on=\(on ? 1 : 0)") else { return fail("Open the SoundMaxxing app first.") }
            guard reply["installed"] as? Bool == true else { return fail("This Mac doesn't have the lip-sync output.") }
            print("Lip sync \(on ? "on" : "off").")
        case "uninstall":
            // Quit the app first (it hands the Mac's sound back), then remove everything.
            for app in NSRunningApplication.runningApplications(withBundleIdentifier: Bundle.main.bundleIdentifier ?? "") {
                app.terminate()
            }
            for _ in 0..<50 where !NSRunningApplication.runningApplications(withBundleIdentifier: Bundle.main.bundleIdentifier ?? "").isEmpty {
                Thread.sleep(forTimeInterval: 0.1)
            }
            Uninstaller.run()
            print("SoundMaxxing is uninstalled (the app is in the Trash).")
        case "help", "--help", "-h":
            print(usage)
        default:
            print(usage)
            return 1
        }
        return 0
    }

    private static func encode(_ text: String) -> String { text.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? text }

    /// Calls the running menu bar app's local API. Returns nil if the app isn't running.
    private static func callApp(_ path: String, timeout: TimeInterval = 5) -> [String: Any]? {
        guard let url = URL(string: "http://127.0.0.1:\(StreamServer.pagePort)\(path)") else { return nil }
        var request = URLRequest(url: url, timeoutInterval: timeout)
        request.setValue("1", forHTTPHeaderField: "X-SoundMaxxing")
        let done = DispatchSemaphore(value: 0)
        var result: [String: Any]?
        URLSession.shared.dataTask(with: request) { data, _, _ in
            if let data { result = try? JSONSerialization.jsonObject(with: data) as? [String: Any] }
            done.signal()
        }.resume()
        done.wait()
        return result
    }

    private static func fail(_ message: String) -> Int32 {
        FileHandle.standardError.write(Data((message + "\n").utf8))
        return 1
    }
}
