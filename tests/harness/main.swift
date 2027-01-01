import Foundation
// Test harness: SoundMaxxing's server (StreamServer and MultiSpeaker's serving) without the app's panel, built
// from the app's own sources by tests/run.sh. The tests talk to it over the network and its local API, and
// with commands on stdin:
//   pair                      prints "CODE <code>", a pairing code that works until "end <code>"
//   end <code>                closes that code's window
//   forget                    forgets every paired device
//   status                    lists connected pages and paired IDs
//   need <age> <running> [n]  what the shared delay counts for a page with these stats
//   reading <hidden> <late>   whether Sync applies a page's reading
//   guard                     WiFiGuard's pause and resume scenarios ("GUARD <name> <reason>")
//   pagestate                 what a page is told in each case ("PAGESTATE <name> <state> <reason>")
//   devices                   the Mac's speakers ("DEVICE <uid>", then "DEVICES END")
setvbuf(stdout, nil, _IOLBF, 0)
let engine = MultiSpeaker.shared
engine.onPaired = { code in print("PAIRED \(code)") }
engine.onPagesChanged = { print("PAGES CHANGED") }
engine.async { engine.startServing(); print("READY") }
Thread.detachNewThread {
    while let line = readLine() {
        let parts = line.split(separator: " ").map(String.init)
        switch parts.first {
        case "pair": print("CODE \(StreamServer.shared.startPairing())")
        case "end": if parts.count > 1 { StreamServer.shared.endPairing(parts[1]); print("ENDED") }
        case "forget": engine.async { engine.forgetPages(); print("FORGOTTEN") }
        case "status": engine.async { print("STATUS", StreamServer.shared.speakers.map { "\($0.name)=\($0.id)" }, "paired:", PairedPages.ids.sorted()) }
        case "need":
            // need <ageMs> <soundRunning> [needMs]: what the shared delay counts for a page with these stats.
            var stats: [String: Double] = [:]
            if parts.count > 1, let age = Double(parts[1]) { stats["ageMs"] = age }
            if parts.count > 2, let running = Double(parts[2]) { stats["soundRunning"] = running }
            if parts.count > 3, let need = Double(parts[3]) { stats["needMs"] = need }
            print("NEED \(MultiSpeaker.pageNeedMs(stats))")
        case "reading":
            // reading <hiddenMs> <lateMs>: whether Sync applies a page's reading.
            if parts.count > 2, let hidden = Double(parts[1]), let late = Double(parts[2]) {
                print("READING \(MultiSpeaker.possiblePageReading(hiddenMs: hidden, lateMs: late))")
            }
        case "guard":
            // Scenarios for WiFiGuard's pauses: prints GUARD lines.
            func page(_ id: String, late: Double, hidden: Double = 0, queue: Double = 0, age: Double = 500) -> WebSpeaker {
                WebSpeaker(id: id, name: id, kind: "iPhone", address: "", rate: 48000, bits: 16,
                           stats: ["lateChunks": late, "droppedTotal": 0, "soundRunning": 1, "hidden": hidden, "queueMs": queue,
                                   "ageMs": age, "needMs": 60])
            }
            func run(hidden: Double, queue: Double, checks: Int) -> (WiFiGuard, Double) {
                let guardian = WiFiGuard()
                var now = 20_000.0
                for k in 0...checks {
                    _ = guardian.update(playing: [page("p", late: Double(k), hidden: hidden, queue: queue)], waiting: 0, pageDelayMs: { _ in 300 }, now: now)
                    now += 2000
                }
                return (guardian, now)
            }
            let reason = { (g: WiFiGuard) in g.pauseReason("p")?.rawValue ?? "none" }
            print("GUARD slow2", reason(run(hidden: 0, queue: 0, checks: 2).0))
            print("GUARD slow3", reason(run(hidden: 0, queue: 0, checks: 3).0))
            print("GUARD background3", reason(run(hidden: 1, queue: 0, checks: 3).0))
            print("GUARD wifi3", reason(run(hidden: 0, queue: 80, checks: 3).0))
            print("GUARD wifi6", reason(run(hidden: 0, queue: 80, checks: 6).0))
            // Paused in the background: still hidden → stays paused; in front again → plays at once.
            var (g, now) = run(hidden: 1, queue: 0, checks: 3)
            _ = g.update(playing: [], pausedPages: [page("p", late: 3, hidden: 1, age: 100)], waiting: 0, pageDelayMs: { _ in 300 }, now: now)
            print("GUARD background-still-hidden", reason(g))
            _ = g.update(playing: [], pausedPages: [page("p", late: 3, hidden: 0, age: 100)], waiting: 0, pageDelayMs: { _ in 300 }, now: now + 1000)
            print("GUARD background-in-front", reason(g))
            // An old report that says it's in front doesn't count.
            (g, now) = run(hidden: 1, queue: 0, checks: 3)
            _ = g.update(playing: [], pausedPages: [page("p", late: 3, hidden: 0, age: 9000)], waiting: 0, pageDelayMs: { _ in 300 }, now: now)
            print("GUARD background-stale-report", reason(g))
            // Paused for the Wi‑Fi: still paused after 10 s, back after its 30 s once the Wi‑Fi has been calm.
            (g, now) = run(hidden: 0, queue: 80, checks: 6)
            _ = g.update(playing: [], pausedPages: [page("p", late: 6, queue: 0)], waiting: 0, pageDelayMs: { _ in 300 }, now: now + 10_000)
            print("GUARD wifi-after-10s", reason(g))
            _ = g.update(playing: [], pausedPages: [page("p", late: 6, queue: 0)], waiting: 0, pageDelayMs: { _ in 300 }, now: now + 31_000)
            print("GUARD wifi-after-31s", reason(g))
        case "pagestate":
            // pagestate: what a page is told, for each case.
            let cases: [(String, Bool, WiFiGuard.PauseReason?, Bool, Bool)] = [
                ("on", true, nil, false, true), ("off-active", false, nil, false, true), ("paused-off", true, nil, false, false),
                ("background", true, .background, false, true), ("wifi", true, .wifi, false, true), ("slow", true, .slow, false, true),
                ("paused-while-off", true, .wifi, false, false), ("room", false, nil, true, true)]
            for (name, ticked, pause, waiting, active) in cases {
                let (state, reason) = MultiSpeaker.pageState(ticked: ticked, pause: pause, waiting: waiting, active: active)
                print("PAGESTATE \(name) \(state) \(reason.isEmpty ? "-" : reason)")
            }
        case "devices":
            engine.async {
                for device in Audio.outputDevices() { print("DEVICE \(device.uid)") }
                print("DEVICES END")
            }
        default: print("?")
        }
    }
}
dispatchMain()
