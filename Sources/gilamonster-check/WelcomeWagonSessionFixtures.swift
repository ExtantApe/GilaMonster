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
/// Any step that fails stops the run, so a refusal can never pass only because the file wasn't there.
@discardableResult
func plantWelcomeWagonSession(_ paths: ServerPaths, uuid: String, name: String = "MadeUp", since: Date = Date().addingTimeInterval(-60),
                              expires: Date = Date().addingTimeInterval(3600), body: String? = nil, cookie: String = madeUpSessionCookie()) -> String {
    let folder = paths.plugins.appendingPathComponent("WelcomeWagon/sessions", isDirectory: true)
    do {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    } catch { fatalError("couldn't make the made-up sessions folder: \(error)") }
    precondition(chmod(folder.path, 0o700) == 0, "couldn't set the made-up sessions folder to 0700")
    let file = welcomeWagonSessionFile(paths, cookie: cookie)
    let json = body ?? #"{"uuid":"\#(uuid)","name":"\#(name)","expires":\#(Int(expires.timeIntervalSince1970)),"since":\#(Int(since.timeIntervalSince1970))}"#
    do {
        try Data(json.utf8).write(to: file)
    } catch { fatalError("couldn't write a made-up session file: \(error)") }
    precondition(chmod(file.path, 0o600) == 0, "couldn't set a made-up session file to 0600")
    return cookie
}

/// Whether a path exists as itself, without following a link.
func existsAsItself(_ url: URL) -> Bool {
    var info = stat()
    return lstat(url.path, &info) == 0
}

/// The Cookie header value a browser signed in on WelcomeWagon's page would send.
func welcomeWagonCookieHeader(_ cookie: String) -> String { "\(WelcomeWagonSessions.cookie)=\(cookie)" }
