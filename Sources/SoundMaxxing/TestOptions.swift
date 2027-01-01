import Foundation

/// Switches for testing on one Mac without an iPhone or iPad. All are environment variables and
/// none are set in normal use. For example, a browser on this Mac as a stand-in iPhone:
///
///     SOUNDMAXXING_ALLOW_LOCAL_PAGE=1 SOUNDMAXXING_TAP_EXCLUDE=com.google.Chrome \
///       build/SoundMaxxing.app/Contents/MacOS/SoundMaxxing
///
/// then open http://<Mac's address>:8770/?autostart=1 in Chrome started with
/// --autoplay-policy=no-user-gesture-required.
///
/// - `SOUNDMAXXING_ALLOW_LOCAL_PAGE=1`: let a browser on this Mac open the player page.
/// - `SOUNDMAXXING_TAP_EXCLUDE=<bundle ID prefix>`: leave that app's sound out of the capture, so a
///   local test page doesn't hear itself.
/// - `SOUNDMAXXING_DEBUG=1`: log page connections to standard error.
/// - `SOUNDMAXXING_MUTE=1`: everything plays silently (speakers, iPhones, iPads), to test without sound.
/// - `SOUNDMAXXING_NETWORK_KEY=<name>`: treat the network as this one, so tests don't touch the real
///   network's device limit.
/// - `SOUNDMAXXING_PORT_OFFSET=<n>`: use other ports (for tests next to the running app).
/// - `SOUNDMAXXING_DEMO=panel|syncing|microphone|add|trouble|options` (add `-light` or `-dark`): show the
///   panel with example devices, for the README's pictures (`docs/images/make-pictures.mjs` takes them).
///   Touches no sound device and connects nothing; prints the window numbers.
/// - `SOUNDMAXXING_TEST_API=1`: the local API's endpoints for measurements and screenshots (`/api/bulk`,
///   `/api/bulkstop`, `/api/priority`, `/api/capturefind`, `/api/showpanel`), used by the load test and by
///   `Driver/tests`.
enum TestOptions {
    static let muted = ProcessInfo.processInfo.environment["SOUNDMAXXING_MUTE"] != nil
    static let testAPI = ProcessInfo.processInfo.environment["SOUNDMAXXING_TEST_API"] != nil
    static let networkKey = ProcessInfo.processInfo.environment["SOUNDMAXXING_NETWORK_KEY"].flatMap { $0.isEmpty ? nil : $0 }
    /// `SOUNDMAXXING_PORT_OFFSET=<n>`: serve on 8770+n and 8771+n, so a test can run next to the real app.
    static let portOffset = UInt16(ProcessInfo.processInfo.environment["SOUNDMAXXING_PORT_OFFSET"] ?? "") ?? 0
    static let demo = ProcessInfo.processInfo.environment["SOUNDMAXXING_DEMO"].flatMap { $0.isEmpty ? nil : $0 }
}
