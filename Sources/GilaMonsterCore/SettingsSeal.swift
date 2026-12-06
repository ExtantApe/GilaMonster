import CryptoKit
import Foundation
import Security

// The tamper seal (K1024, owner decision 2026-12-06).
//
// Session access's settings and each server's children mark are plain JSON files, so anything running as this macOS
// account could edit them. Each file now carries an HMAC-SHA256 over its contents, made with a key kept in a Keychain
// item only GilaMonster reads without asking. A file whose seal is missing or wrong is read as the safe side: session
// access off, its ask-first list empty, children may play, no standing permission. The owner is told.
//
// This is one layer, and the README says what it doesn't stop (F3, F4):
// - A program running as this account that can add or replace a Keychain item can plant a key it knows, before
//   GilaMonster makes its own or by deleting and re-adding the item, and then seal files of its own. `readKey` takes
//   any 32-byte item under this name; it can't tell who made it.
// - A file GilaMonster sealed earlier still passes when it's copied back. There's no counter.
// - GilaMonster itself, or anything that can drive it, isn't stopped either.
// So the tiers rely on this plus the sessions' own sandbox.

public enum SettingsSeal {
    public static let keychainService = "GilaMonster settings seal"
    public static let keychainAccount = "key"

    private static let lock = NSLock()
    nonisolated(unsafe) private static var key: SymmetricKey?
    nonisolated(unsafe) private static var noticeSet: [String] = []
    nonisolated(unsafe) private static var attempted = false
    nonisolated(unsafe) private static var rereading = false

    /// Set by the app: starts another read of the key, off the main thread, and calls `rereadDone` when it ends. Called
    /// when a save fails for want of the key, so one dismissed password window or locked Keychain at launch doesn't
    /// leave every later save failing (F11). Never more than one read at a time.
    nonisolated(unsafe) public static var onNoKey: (@Sendable () -> Void)?

    /// Asks the app to read the key again, unless a read is already under way.
    static func askForKeyAgain() {
        lock.lock()
        let hook = onNoKey
        let start = hook != nil && !rereading
        if start { rereading = true }
        lock.unlock()
        if start { hook?() }
    }

    public static func rereadDone() { lock.lock(); rereading = false; lock.unlock() }

    /// True once the Keychain has been asked, so a file read before then isn't reported as a missing key.
    public static var keyAttempted: Bool { lock.lock(); defer { lock.unlock() }; return attempted }

    /// Whether the key is in hand. Until it is, sealed files can't be checked or written.
    public static var hasKey: Bool { lock.lock(); defer { lock.unlock() }; return key != nil }

    /// For checks, and for clearing: uses this key from now on. The app reads the real one with `readKey`.
    public static func useKey(_ data: Data?) {
        lock.lock(); key = data.map { SymmetricKey(data: $0) }; lock.unlock()
    }

    /// Reads the key from the Keychain, and with `create` makes one if there's none. Can wait on a macOS password
    /// window, so the app calls it off the main thread. True when the key is now in hand.
    @discardableResult
    public static func readKey(create: Bool, keychain: SecKeychain? = nil) -> Bool {
        defer { lock.lock(); attempted = true; lock.unlock() }
        var q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: keychainService,
                                kSecAttrAccount as String: keychainAccount, kSecReturnData as String: true]
        if let keychain { q[kSecMatchSearchList as String] = [keychain] }
        var found: CFTypeRef?
        let status = SecItemCopyMatching(q as CFDictionary, &found)
        if status == errSecSuccess, let data = found as? Data, data.count == 32 { useKey(data); return true }
        guard status == errSecItemNotFound, create else { return false }
        var bytes = [UInt8](repeating: 0, count: 32)
        guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess else { return false }
        var add: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: keychainService,
                                  kSecAttrAccount as String: keychainAccount, kSecValueData as String: Data(bytes),
                                  kSecAttrLabel as String: keychainService]
        if let keychain { add[kSecUseKeychain as String] = keychain }
        guard SecItemAdd(add as CFDictionary, nil) == errSecSuccess else { return false }
        useKey(Data(bytes))
        return true
    }

    public enum Verdict: Equatable, Sendable { case good, missing, bad, noKey }

    /// The seal for these bytes, as hex, or nil without a key. `purpose` keeps a seal made for one file from passing
    /// for another's.
    static func seal(_ payload: Data, purpose: String) -> String? {
        lock.lock(); let k = key; lock.unlock()
        guard let k else { return nil }
        let mac = HMAC<SHA256>.authenticationCode(for: Data((purpose + "\n").utf8) + payload, using: k)
        return Data(mac).map { String(format: "%02x", $0) }.joined()
    }

    static func verify(_ payload: Data, purpose: String, seal sent: String?) -> Verdict {
        guard let expected = seal(payload, purpose: purpose) else { return .noKey }
        guard let sent, !sent.isEmpty else { return .missing }
        return SessionAccess.constantTimeEqual(sent, expected) ? .good : .bad
    }

    /// The canonical bytes a seal covers: the value as sorted-keys JSON.
    static func payload<T: Encodable>(_ value: T) -> Data? { try? JSONStore.compactEncoder.encode(value) }

    /// Writes the value's fields plus its seal, atomically, readable only by this account. Throws without a key.
    static func write<T: Encodable>(_ value: T, purpose: String, to url: URL) throws {
        guard !AdvisorTrial.isOn else { throw AppError("The Advisor trial doesn't save anything.") }
        guard let body = payload(value), let mac = seal(body, purpose: purpose),
              var object = try JSONSerialization.jsonObject(with: body) as? [String: Any] else {
            if !hasKey { askForKeyAgain() }
            throw AppError("GilaMonster doesn't have its settings key from the Keychain yet, so nothing was saved. Try again in a moment.")
        }
        object["seal"] = mac
        let data = try JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        try FileOps.ensureDir(url.deletingLastPathComponent())
        try data.write(to: url, options: .atomic)
        chmod(url.path, 0o600)
    }

    /// Reads a sealed file: the value, its seal's verdict, or nil when there's no file or it can't be decoded.
    static func read<T: Codable>(_ type: T.Type, purpose: String, from url: URL) -> (value: T, verdict: Verdict)? {
        guard let data = try? Data(contentsOf: url),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let value = try? JSONStore.decoder.decode(T.self, from: data),
              let body = payload(value) else { return nil }
        return (value, verify(body, purpose: purpose, seal: object["seal"] as? String))
    }

    // MARK: Telling the owner

    /// Set by the app: shows a new notice as it arrives.
    nonisolated(unsafe) public static var onNotice: (@Sendable (String) -> Void)?

    /// Notices about files that were read on the safe side, each once, until the owner dismisses them in Settings.
    public static var notices: [String] { lock.lock(); defer { lock.unlock() }; return noticeSet }

    static func tell(_ text: String) {
        lock.lock()
        let fresh = !noticeSet.contains(text)
        if fresh { noticeSet.append(text); if noticeSet.count > 20 { noticeSet.removeFirst() } }
        let hook = onNotice
        lock.unlock()
        if fresh { hook?(text) }
    }

    public static func dismissNotices() { lock.lock(); noticeSet.removeAll(); lock.unlock() }

    /// The words for a file read on the safe side.
    static func words(_ verdict: Verdict, what: String, safe: String) -> String {
        switch verdict {
        case .missing: "\(what) was saved by an older GilaMonster, before settings were sealed, so \(safe). Check it in Settings > Session access."
        case .bad: "\(what) was changed outside GilaMonster, so \(safe). Check it in Settings > Session access."
        case .noKey: "GilaMonster couldn't read its settings key from the Keychain, so \(safe)."
        case .good: ""
        }
    }
}
