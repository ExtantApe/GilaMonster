import CryptoKit
import Darwin
import Foundation
@testable import GilaMonsterCore

// Made-up WelcomeWagon browser sessions, written the way WelcomeWagon writes them (K62): one file per session in
// plugins/WelcomeWagon/sessions, named by the SHA-256 of the cookie, folder 0700 and file 0600. Every file goes inside
// the run's own temporary folder, which the run removes when it ends.

/// A cookie value shaped like WelcomeWagon's: 32 random bytes, base64url without padding, 43 characters.
func madeUpSessionCookie() -> String {
    var generator = SystemRandomNumberGenerator()
    let raw = Data((0..<32).map { _ in UInt8.random(in: 0...255, using: &generator) })
    return raw.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
}

func sha256Hex(_ text: String) -> String {
    SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
}

/// The session file a cookie would have.
func welcomeWagonSessionFile(_ paths: ServerPaths, cookie: String) -> URL {
    paths.plugins.appendingPathComponent("WelcomeWagon/sessions/\(sha256Hex(cookie)).json")
}

/// Writes a made-up session file and returns the cookie value that finds it. `body` replaces the JSON when given.
@discardableResult
func plantWelcomeWagonSession(_ paths: ServerPaths, uuid: String, name: String = "MadeUp", since: Date = Date().addingTimeInterval(-60),
                              expires: Date = Date().addingTimeInterval(3600), body: String? = nil, cookie: String = madeUpSessionCookie()) -> String {
    let folder = paths.plugins.appendingPathComponent("WelcomeWagon/sessions", isDirectory: true)
    try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    chmod(folder.path, 0o700)
    let file = welcomeWagonSessionFile(paths, cookie: cookie)
    let json = body ?? #"{"uuid":"\#(uuid)","name":"\#(name)","expires":\#(Int(expires.timeIntervalSince1970)),"since":\#(Int(since.timeIntervalSince1970))}"#
    try? Data(json.utf8).write(to: file)
    chmod(file.path, 0o600)
    return cookie
}

/// The Cookie header value a browser signed in on WelcomeWagon's page would send.
func welcomeWagonCookieHeader(_ cookie: String) -> String { "\(WelcomeWagonSessions.cookie)=\(cookie)" }
