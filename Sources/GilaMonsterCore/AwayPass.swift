import CryptoKit
import Foundation

// Away pass (K1024 slice 2; owner decisions, 2026-12-06: cap stepper 1 to 10 default 4, children-may-play servers
// allowed with nobody online still required, Revoke Today's Allows also ends the pass, shortest 5 minutes, longest
// 12 hours, early end when the server jar, any plugin jar or any waiting change differs).
//
// The owner makes one pass, by a click, for one server. Until it ends, a session may start, stop or restart that
// server without asking, at most `cap` times, and each action still checks that nobody is online. This file holds
// the model only: what a pass covers, when it ends, and the print of the server's jars it's tied to.
//
// A pass lives in the running app's memory and nowhere else, so it isn't Codable. Its end is checked against a
// monotonic tick (which keeps counting through sleep) and the wall clock together, and whichever ends it first wins:
// moving the clock can end a pass early, never stretch it. Anything that can't be read counts as a reason to end.

/// Why a pass ended. Stored in the record by its raw value.
public enum AwayPassEnd: String, Sendable, CaseIterable, Equatable {
    case timeUp = "time-up"
    case capReached = "cap-reached"
    case jarChanged = "jar-changed"
    case jarUnreadable = "jar-unreadable"
    case revoked
    case turnedOff = "turned-off"
    case clockBack = "clock-back"
    case serverGone = "server-gone"

    /// For the notice and the menu line, after "The away pass ended: ".
    public var words: String {
        switch self {
        case .timeUp: "its time ran out."
        case .capReached: "it used its last action."
        case .jarChanged: "the server jar, a plugin or a waiting change is different from when you made it."
        case .jarUnreadable: "GilaMonster couldn't read the server jar, a plugin or the waiting changes."
        case .revoked: "you ended it."
        case .turnedOff: "session access was turned off."
        case .clockBack: "the Mac's clock moved back past the moment you made it."
        case .serverGone: "its server is no longer in GilaMonster."
        }
    }

    /// Ends the owner should hear about right away, because something changed under the pass.
    public var urgent: Bool {
        switch self {
        case .jarChanged, .jarUnreadable, .clockBack: true
        case .timeUp, .capReached, .revoked, .turnedOff, .serverGone: false
        }
    }
}

/// A plain-words reason a pass couldn't be made.
public struct AwayPassRefusal: Error, Equatable, Sendable, CustomStringConvertible {
    public let message: String
    public init(_ message: String) { self.message = message }
    public var description: String { message }
}

/// The sha256 of a server's jar, every plugin jar and every jar waiting in `plugins/update`, plus its waiting changes
/// and the bytes of each file they've staged, at the moment a pass is made. A pass ends when a fresh print differs, or
/// can't be made. Live config files (server.properties, plugin configs) aren't part of it.
public struct JarPrint: Sendable, Equatable {
    /// One waiting change as the print sees it: its id, and the file it staged in `.gilamonster/staged`, if any.
    public struct Waiting: Sendable, Equatable {
        public let id: UUID
        public let stagedFile: String?
        public init(id: UUID, stagedFile: String? = nil) { self.id = id; self.stagedFile = stagedFile }
        public init(_ change: PendingChange) {
            switch change.kind {
            case let .software(stagedFile, _, _), let .pluginInstall(_, stagedFile, _, _, _): self.init(id: change.id, stagedFile: stagedFile)
            case .config, .pluginRemove, .pluginToggle, .playerRestore: self.init(id: change.id)
            }
        }
    }

    /// The server jar's sha256, in hex.
    public let server: String
    /// Each plugin jar's file name and sha256, in hex.
    public let plugins: [String: String]
    /// Each jar in `plugins/update`, which Paper swaps in at the next start, by file name and sha256 (K1024 review F1).
    public let update: [String: String]
    /// The waiting changes, sorted, so the order they were added in doesn't matter. Each is its id, and for a change
    /// with a staged file, the id, a colon and that file's sha256 (K1024 review F2).
    public let pending: [String]

    public init(server: String, plugins: [String: String], update: [String: String] = [:], pending: [String]) {
        self.server = server
        self.plugins = plugins
        self.update = update
        self.pending = pending.sorted()
    }

    /// Reads the print, or nil when anything can't be read: a missing or unreadable server jar, a jar or staged file
    /// name that isn't a plain file name, a plugins or update folder that exists but can't be listed, or a plugin jar,
    /// update jar or staged file that can't be read. A server with no plugins folder has no plugins, and one with no
    /// update folder has no updates. Reads whole jars, so call `read` from off the main thread.
    public static func read(root: URL, jarName: String, pending: [Waiting]) -> JarPrint? {
        let paths = ServerPaths(root: root)
        guard isPlainName(jarName), let server = sha256(of: root.appendingPathComponent(jarName)) else { return nil }
        guard let plugins = jars(in: paths.plugins) else { return nil }
        guard let update = jars(in: paths.plugins.appendingPathComponent("update", isDirectory: true)) else { return nil }
        var waiting: [String] = []
        for change in pending {
            guard let file = change.stagedFile else { waiting.append(change.id.uuidString); continue }
            guard isPlainName(file), let sum = sha256(of: paths.staged.appendingPathComponent(file)) else { return nil }
            waiting.append("\(change.id.uuidString):\(sum)")
        }
        return JarPrint(server: server, plugins: plugins, update: update, pending: waiting)
    }

    /// The sha256 of each `.jar` directly in `dir`, by file name. Empty when there's nothing at `dir`; nil when
    /// something is there that can't be listed (a file, a broken link, a folder without permission) or a jar in it
    /// can't be read.
    static func jars(in dir: URL) -> [String: String]? {
        var out: [String: String] = [:]
        var isDir: ObjCBool = false
        if FileManager.default.fileExists(atPath: dir.path, isDirectory: &isDir) {
            guard isDir.boolValue, let names = try? FileManager.default.contentsOfDirectory(atPath: dir.path) else { return nil }
            for name in names where name.lowercased().hasSuffix(".jar") {
                guard let sum = sha256(of: dir.appendingPathComponent(name)) else { return nil }
                out[name] = sum
            }
        } else if (try? FileManager.default.attributesOfItem(atPath: dir.path)) != nil {
            // Something is there (a broken link, say) that can't be looked into.
            return nil
        }
        return out
    }

    /// `read`, on a detached task so big jars don't hold up the main thread. The caller rechecks the pass after the
    /// await, since it may have ended meanwhile.
    public static func readDetached(root: URL, jarName: String, pending: [Waiting]) async -> JarPrint? {
        await Task.detached(priority: .userInitiated) { read(root: root, jarName: jarName, pending: pending) }.value
    }

    /// Nil when the fresh print matches; otherwise why the pass ends. A print that couldn't be read counts as changed.
    public func end(comparedWith fresh: JarPrint?) -> AwayPassEnd? {
        guard let fresh else { return .jarUnreadable }
        return fresh == self ? nil : .jarChanged
    }

    static func isPlainName(_ name: String) -> Bool {
        !name.isEmpty && name != "." && name != ".." && !name.contains("/") && !name.contains("\0")
    }

    /// Streams the file in 1 MB pieces. Nil for anything that isn't a readable regular file.
    static func sha256(of url: URL) -> String? {
        guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey]), values.isRegularFile == true,
              let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        var hasher = SHA256()
        // `read(upToCount:)` throws on a read error and gives nil (or empty data) at the end of the file.
        while true {
            let chunk: Data?
            do { chunk = try handle.read(upToCount: 1 << 20) } catch { return nil }
            guard let chunk, !chunk.isEmpty else { break }
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }
}

/// One away pass, in memory only.
public struct AwayPass: Sendable, Equatable {
    public static let shortest: TimeInterval = 5 * 60
    public static let longest: TimeInterval = 12 * 3600
    public static let caps = 1...10
    public static let defaultCap = 4
    /// Lines kept for the menu.
    public static let menuLines = 5

    /// One action the pass let through, for the menu.
    public struct Line: Sendable, Equatable {
        public let at: Date
        public let action: SessionAction
    }

    /// 8 hex digits, for the record and the menu. Not a secret: it only tells passes apart.
    public let id: String
    public let serverID: UUID
    public let serverName: String
    public let made: Date
    public let ends: Date
    public let madeTick: UInt64
    public let endsTick: UInt64
    public let cap: Int
    public private(set) var used = 0
    /// Newest last, at most `menuLines`.
    public private(set) var actions: [Line] = []
    /// The session access epoch when the pass was made. Turning session access off moves it on.
    public let epoch: Int
    public let print: JarPrint

    /// The monotonic tick, in nanoseconds. It keeps counting while the Mac sleeps.
    public static func tickNow() -> UInt64 { clock_gettime_nsec_np(CLOCK_MONOTONIC) }

    /// Makes a pass, or says in plain words why it can't. The service adds its own refusals (access off, a pass
    /// already running, a record that can't be written) before calling this.
    public static func make(serverID: UUID, serverName: String, isLab: Bool, isTrialCopy: Bool, ends: Date, cap: Int,
                            print: JarPrint?, epoch: Int, now: Date, tick: UInt64) throws -> AwayPass {
        guard isOfferable(isLab: isLab, isTrialCopy: isTrialCopy) else {
            throw AwayPassRefusal("An away pass can't be made for the Lab or a test copy.")
        }
        let length = ends.timeIntervalSince(now)
        guard length >= shortest else { throw AwayPassRefusal("Pick an end at least 5 minutes from now.") }
        guard length <= longest else { throw AwayPassRefusal("Pick an end no more than 12 hours from now.") }
        guard caps.contains(cap) else { throw AwayPassRefusal("Pick between 1 and 10 actions.") }
        guard let print else {
            throw AwayPassRefusal("GilaMonster couldn't read the server jar, a plugin or the waiting changes, so it can't tell later whether they changed.")
        }
        let span = UInt64((length * 1_000_000_000).rounded(.down))
        let (endsTick, overflow) = tick.addingReportingOverflow(span)
        guard !overflow else { throw AwayPassRefusal("GilaMonster couldn't read the Mac's clock.") }
        return AwayPass(id: String(format: "%08x", UInt32.random(in: .min ... .max)), serverID: serverID, serverName: serverName,
                        made: now, ends: ends, madeTick: tick, endsTick: endsTick, cap: cap, epoch: epoch, print: print)
    }

    /// The only actions a pass covers. Listed one by one with no default, so an action added later is left out until
    /// someone decides otherwise.
    public static func covers(_ action: SessionAction) -> Bool {
        switch action {
        case .start, .stop, .restart: true
        case .backupStatus, .hostingStatus, .gateCheck, .packAdd, .recipeSet, .recipeBuild, .publish, .handoff,
             .hostingStart, .hostingStop, .hostingAdd, .hostingRemove, .runCommand: false
        }
    }

    /// Nil while the pass is live; otherwise why it ended. Fails closed: a tick before the pass was made, or a wall
    /// clock before it, ends it.
    public func live(tick: UInt64, now: Date, epoch: Int) -> AwayPassEnd? {
        if epoch != self.epoch { return .turnedOff }
        if tick < madeTick { return .clockBack }
        if tick >= endsTick { return .timeUp }
        if now < made { return .clockBack }
        if now >= ends { return .timeUp }
        if used >= cap { return .capReached }
        return nil
    }

    public var remaining: Int { max(0, cap - used) }

    /// Uses one slot for `action`, before the action is recorded, so a record that fails still keeps the slot used.
    /// False, with nothing changed, when the action isn't covered or no slot is left.
    public mutating func spend(_ action: SessionAction, at: Date) -> Bool {
        guard Self.covers(action), used < cap else { return false }
        used += 1
        actions.append(Line(at: at, action: action))
        if actions.count > Self.menuLines { actions.removeFirst(actions.count - Self.menuLines) }
        return true
    }

    /// The Lab and test copies are never offered.
    public static func isOfferable(isLab: Bool, isTrialCopy: Bool) -> Bool { !isLab && !isTrialCopy }

    /// The servers a pass may be made for.
    @MainActor public static func offerable(_ servers: [ServerController]) -> [ServerController] {
        servers.filter { isOfferable(isLab: $0.isLab, isTrialCopy: $0.isTrialCopy) }
    }
}
