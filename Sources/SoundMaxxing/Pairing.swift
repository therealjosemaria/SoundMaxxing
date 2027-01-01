import CryptoKit
import Foundation

/// Pairing an iPhone or iPad: like Bluetooth pairing, with the camera.
///
/// - The **+** window shows a QR code of a link with a one-time code after the `#`
///   (`http://<Mac>:8770/#pair=<code>`). Browsers never send that part over the network, so the code goes
///   only from the Mac's screen to the device's camera.
/// - The page proves it has the code (an HMAC of a random challenge the Mac sends on each connection), and
///   both sides work out the device's own key from the code. The key never crosses the network either.
/// - Each later connection proves the key the same way, with a new challenge, so someone watching the
///   Wi‑Fi can't replay it, and knowing a device's ID gets nobody anywhere.
/// - A code pairs one device, and only while its window is open (or for 10 minutes after Copy Link).
///
/// `player.html` computes the same proofs.
enum Pairing {
    /// A random code or key: 16 bytes, as URL-safe base64 (22 characters).
    static func newCode() -> String {
        Data((0..<16).map { _ in UInt8.random(in: .min ... .max) }).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }

    /// A challenge for one connection: 16 random bytes in hex.
    static func newNonce() -> String { (0..<16).map { _ in String(format: "%02x", UInt8.random(in: .min ... .max)) }.joined() }

    /// HMAC-SHA256 of `message` with `key` (both as UTF-8), in lowercase hex.
    static func hmac(key: String, _ message: String) -> String {
        HMAC<SHA256>.authenticationCode(for: Data(message.utf8), using: SymmetricKey(data: Data(key.utf8)))
            .map { String(format: "%02x", $0) }.joined()
    }

    /// Whether `proof` is the HMAC of `message` with `key` (compared in constant time).
    static func verify(_ proof: Any?, key: String, _ message: String) -> Bool {
        guard let proof = (proof as? String)?.lowercased(), proof.utf8.count == 64 else { return false }
        var difference: UInt8 = 0
        for (a, b) in zip(hmac(key: key, message).utf8, proof.utf8) { difference |= a ^ b }
        return difference == 0
    }

    /// What each proof covers.
    static func pairMessage(nonce: String, id: String) -> String { "pair:\(nonce):\(id)" }
    static func keyMessage(nonce: String, id: String) -> String { "key:\(nonce):\(id)" }
    static func helloMessage(nonce: String, id: String) -> String { "hello:\(nonce):\(id)" }
}

/// The paired iPhones and iPads and their keys, by device ID. Thread-safe (the server pairs devices on
/// its own queue).
enum PairedPages {
    private static let lock = NSLock()
    private static let storeKey = "pageKeys"

    private static var keys: [String: String] {
        get { UserDefaults.standard.dictionary(forKey: storeKey) as? [String: String] ?? [:] }
        set { UserDefaults.standard.set(newValue, forKey: storeKey) }
    }

    static func key(for id: String) -> String? {
        lock.lock()
        defer { lock.unlock() }
        return keys[id]
    }

    static func store(_ key: String, for id: String) {
        lock.lock()
        defer { lock.unlock() }
        keys[id] = key
    }

    /// The paired devices.
    static var ids: Set<String> {
        lock.lock()
        defer { lock.unlock() }
        return Set(keys.keys)
    }

    static func forget(_ id: String) {
        lock.lock()
        defer { lock.unlock() }
        keys[id] = nil
    }

    static func forgetAll() {
        lock.lock()
        defer { lock.unlock() }
        keys = [:]
    }
}
