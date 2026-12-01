import Darwin
import Foundation

/// The save-pause lock shared with another backup tool (K943). The formats are agreed with that tool; see
/// docs/save-pause-lock.md. Nothing here deletes, renames or writes `.save-pause.lock` itself.
public enum SavePauseLock {
    public static let prefix = ".save-pause."
    public static let lockName = ".save-pause.lock"
    public static let whoName = ".save-pause.who"
    public static let holdPrefix = ".save-pause.hold."

    /// Every name the two tools use. Left out of backups, restores and copies.
    public static func isOwnFile(_ name: String) -> Bool { name.hasPrefix(prefix) }

    public enum Kind: String, Sendable { case copy, stop }

    /// What `.save-pause.who` says, as far as it can be trusted.
    public struct Who: Equatable, Sendable {
        public var kind: Kind
        public var who: String
        public var pid: Int32?
    }

    /// The lock, held through an fd opened with O_CLOEXEC, so no server process inherits it. Closing the fd releases it.
    public final class Held: @unchecked Sendable {
        public let root: URL
        public private(set) var kind: Kind
        private var fd: Int32
        init(root: URL, kind: Kind, fd: Int32) { self.root = root; self.kind = kind; self.fd = fd }
        public var isHeld: Bool { fd >= 0 }
        /// Keeps the lock and says it's held for something else now: a pause that ends while its server is stopping
        /// hands the lock to the stop, so the other tool doesn't start a copy of a server on its way down.
        public func relabel(as kind: Kind, who: String = "GilaMonster", pid: Int32 = getpid()) {
            guard fd >= 0, kind != self.kind else { return }
            self.kind = kind
            SavePauseLock.writeWho(root, line: SavePauseLock.whoLine(kind, who: who, pid: pid), pid: pid)
        }
        /// Removes `.who`, then unlocks. Safe to call twice.
        public func release() {
            guard fd >= 0 else { return }
            unlink(root.appendingPathComponent(SavePauseLock.whoName).path)
            close(fd)
            fd = -1
        }
        deinit { release() }
    }

    public enum Take {
        case taken(Held)
        case busy
        /// The lock file couldn't be opened or locked for a reason other than being held. In words.
        case failed(String)
    }

    /// Why an open or lock failed, in words a person can act on, for the log and issues.
    static func plainWhy(_ code: Int32) -> String {
        switch code {
        case ELOOP: "a link is in its place"
        case EACCES, EPERM: "GilaMonster isn't allowed to"
        case ENOENT, ENOTDIR: "the server folder isn't there"
        case EROFS: "the disk is read-only"
        case ENOSPC, EDQUOT: "the disk is full"
        default: "macOS refused (error \(code))"
        }
    }

    /// Tries once, without waiting. On success writes `.who` as `<kind> <who> <pid>`.
    public static func take(_ root: URL, as kind: Kind, who: String = "GilaMonster", pid: Int32 = getpid()) -> Take {
        let path = root.appendingPathComponent(lockName).path
        // O_NOFOLLOW: a link in its place is refused, never followed. O_CREAT only makes an empty file; it's never written.
        // O_NONBLOCK: a pipe planted at the name can't hang the open; only an ordinary file is used.
        let fd = open(path, O_RDONLY | O_CREAT | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK, 0o644)
        guard fd >= 0 else {
            return .failed("GilaMonster couldn't open \(lockName), the file it shares with other backup tools in the server folder: \(plainWhy(errno)).")
        }
        var info = stat()
        guard fstat(fd, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG else {
            close(fd)
            return .failed("\(lockName), the file GilaMonster shares with other backup tools in the server folder, isn't an ordinary file, so GilaMonster can't use it.")
        }
        if flock(fd, LOCK_EX | LOCK_NB) != 0 {
            let code = errno
            close(fd)
            if code == EWOULDBLOCK { return .busy }
            return .failed("GilaMonster couldn't use \(lockName), the file it shares with other backup tools in the server folder: \(plainWhy(code)).")
        }
        let held = Held(root: root, kind: kind, fd: fd)
        writeWho(root, line: whoLine(kind, who: who, pid: pid), pid: pid)
        return .taken(held)
    }

    static func whoLine(_ kind: Kind, who: String, pid: Int32) -> String {
        "\(kind.rawValue) \(sanitize(who, cap: 40).replacingOccurrences(of: " ", with: "-")) \(pid)"
    }

    /// Old file removed first, then the new line written beside it and renamed in.
    static func writeWho(_ root: URL, line: String, pid: Int32) {
        let who = root.appendingPathComponent(whoName)
        let temp = root.appendingPathComponent("\(prefix)tmp.\(pid)")
        unlink(who.path)
        // A link or anything else left at the temp name is removed, never followed: O_EXCL with O_NOFOLLOW makes a new file.
        unlink(temp.path)
        let fd = open(temp.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o644)
        guard fd >= 0 else { return }
        let bytes = Array((line + "\n").utf8)
        let written = bytes.withUnsafeBytes { write(fd, $0.baseAddress, $0.count) }
        close(fd)
        guard written == bytes.count else { unlink(temp.path); return }
        if rename(temp.path, who.path) != 0 { unlink(temp.path) }
    }

    /// Reads `.who` for a lock that's held. Only `stop` by a live pid is trusted; anything else counts as `copy`.
    public static func readWho(_ root: URL) -> Who {
        let text = readCapped(root.appendingPathComponent(whoName)) ?? ""
        return parseWho(text)
    }

    public static func parseWho(_ text: String, alive: (Int32) -> Bool = isAlive) -> Who {
        let line = text.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
        let parts = line.split(separator: " ", omittingEmptySubsequences: true).map(String.init)
        let who = parts.count >= 2 ? sanitize(parts[1], cap: 40) : "another backup tool"
        guard parts.count == 3, let kind = Kind(rawValue: parts[0]), let pid = Int32(parts[2]), pid > 0 else {
            return Who(kind: .copy, who: parts.count == 3 ? who : "another backup tool", pid: nil)
        }
        if kind == .stop, !alive(pid) { return Who(kind: .copy, who: who, pid: pid) }
        return Who(kind: kind, who: who, pid: pid)
    }

    /// A pid that exists, whoever owns it.
    public static func isAlive(_ pid: Int32) -> Bool {
        guard pid > 0 else { return false }
        return kill(pid, 0) == 0 || errno == EPERM
    }

    // MARK: Hold markers

    public struct Hold: Equatable, Sendable {
        public var pid: Int32
        public var who: String
        public var why: String
        /// For the log and the page.
        public var words: String { "\(who): \(why)" }
    }

    /// The live hold markers, oldest pid first. Only the other tool removes them.
    public static func liveHolds(_ root: URL, alive: (Int32) -> Bool = isAlive) -> [Hold] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? []
        var out: [Hold] = []
        for name in names where name.hasPrefix(holdPrefix) {
            guard let pid = Int32(name.dropFirst(holdPrefix.count)), pid > 0, alive(pid) else { continue }
            out.append(parseHold(readCapped(root.appendingPathComponent(name)) ?? "", pid: pid))
        }
        return out.sorted { $0.pid < $1.pid }
    }

    /// `until <holderpid> <who> <why>` or `pid <holderpid> <who> <why>`. A line that doesn't fit still holds.
    public static func parseHold(_ text: String, pid: Int32) -> Hold {
        let line = text.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
        let parts = line.split(separator: " ", maxSplits: 3, omittingEmptySubsequences: true).map(String.init)
        guard parts.count >= 3, ["until", "pid"].contains(parts[0]), Int32(parts[1]) != nil else {
            return Hold(pid: pid, who: "another backup tool", why: "no reason given")
        }
        let why = parts.count == 4 ? sanitize(parts[3], cap: 120) : ""
        return Hold(pid: pid, who: sanitize(parts[2], cap: 40), why: why.isEmpty ? "no reason given" : why)
    }

    /// Untrusted text made safe to show: no control characters, spaces folded, capped.
    public static func sanitize(_ text: String, cap: Int) -> String {
        let kept = text.unicodeScalars.map { scalar -> Character in
            CharacterSet.controlCharacters.contains(scalar) || CharacterSet.illegalCharacters.contains(scalar)
                || (0x202A...0x202E).contains(scalar.value) || (0x2066...0x2069).contains(scalar.value) ? " " : Character(scalar)
        }
        let folded = String(kept).split(separator: " ", omittingEmptySubsequences: true).joined(separator: " ")
        guard folded.count > cap else { return folded.isEmpty ? "unknown" : folded }
        return String(folded.prefix(cap - 1)) + "…"
    }

    /// The first 4 KB, as text. A marker or `.who` that's huge or a link isn't read further.
    static func readCapped(_ url: URL) -> String? {
        let fd = open(url.path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var buffer = [UInt8](repeating: 0, count: 4096)
        let count = read(fd, &buffer, buffer.count)
        guard count > 0 else { return count == 0 ? "" : nil }
        return String(decoding: buffer.prefix(count), as: UTF8.self)
    }
}
