import Darwin
import Foundation

/// Watches the Mac's disk that holds a backup's clone, for the whole life of the clone (K1023).
///
/// A clone costs almost nothing when it's made, because it shares its blocks with the live files. It grows only as the
/// running server rewrites files the clone still holds the old blocks of, and while the clone is alive the archive is
/// written too. Until K1023 only the backup drive's free space was watched, so this disk could fill unseen. Now the
/// disk holding the clone is checked when the clone is made, between items while the worlds are copied, and every
/// couple of seconds while the archive is written. If it falls under `DiskGuard.minimumFree`, or its free space can't
/// be read, the backup stops, the clone is removed and no backup is made. After the archive is done the clone stays
/// alive while its drift is measured (up to `CloneDivergence.timeBudget`), and the same check stops that walk early,
/// so the clone goes at once. It fails closed, and once tripped it stays tripped.
public final class CloneSpaceWatch: @unchecked Sendable {
    public let folder: URL
    private let space: (URL) -> (free: Int64?, capacity: Int64?)
    private let lock = NSLock()
    private var reason: String?
    /// Free space on the clone's disk at the first reading, for the divergence log line.
    public private(set) var freeAtStart: Int64?

    public init(_ folder: URL) {
        self.folder = folder
        space = DiskGuard.standIn ?? DiskGuard.space
    }

    /// Why the backup must stop, or nil while there's room. Sticky: the first reason is kept.
    public func check() -> String? {
        lock.lock(); if let reason { lock.unlock(); return reason }; lock.unlock()
        let free = space(folder).free
        lock.lock(); defer { lock.unlock() }
        if freeAtStart == nil { freeAtStart = free }
        if reason == nil, let why = Self.refusal(free: free) { reason = why }
        return reason
    }

    /// The reason it tripped, without reading the disk again.
    public var tripped: String? { lock.lock(); defer { lock.unlock() }; return reason }

    /// The free space now, for the log. Nil when it can't be read.
    public func freeNow() -> Int64? { space(folder).free }

    /// Why a clone on a disk with `free` bytes left must not go on. Unknown counts as too little.
    public static func refusal(free: Int64?) -> String? {
        guard let free else { return "GilaMonster couldn't read how much room is left on the Mac's disk that holds the backup's working copy." }
        guard free < DiskGuard.minimumFree else { return nil }
        return "The Mac's disk that holds the backup's working copy was down to \(Format.bytes(free)) free, under the \(Format.bytes(DiskGuard.minimumFree)) GilaMonster always leaves free."
    }

    /// What the person reads when the watch stopped a backup.
    public static func stoppedMessage(_ why: String) -> String {
        "\(why) The backup was stopped and its working copy removed, so no backup was made this time. Free some space on the Mac, or back up while the server is stopped, which needs no working copy."
    }
}

/// How far a backup's clone and the live server drifted apart while the archive was made (K1023).
///
/// A clone file the server has since rewritten or removed no longer shares its blocks: the clone holds the old ones on
/// its own. Counted from the clone's side, a file counts when its live twin is gone, or was changed at or after the
/// clone began. The whole clone file's blocks are added, so the total is an upper bound: a region file rewritten in
/// place splits only the blocks that changed. Bounded by a file count and a time, so a huge server can't keep the clone
/// alive for long; then the total is a lower bound of that upper bound, and said so.
public enum CloneDivergence {
    public struct Result: Equatable, Sendable {
        public var files = 0
        public var bytes: Int64 = 0
        public var looked = 0
        /// Every clone file was looked at.
        public var complete = true
    }

    public static var fileBudget = 2_000_000
    public static var timeBudget: TimeInterval = 30

    public static func measure(clone: URL, live: URL, since: Date, stopIf: (@Sendable () -> String?)? = nil) -> Result {
        var out = Result()
        let started = Date()
        let cutoff = since.timeIntervalSince1970
        let base = clone.standardizedFileURL.path
        guard let walker = FileManager.default.enumerator(atPath: base) else { return out }
        while let relative = walker.nextObject() as? String {
            if out.looked >= fileBudget || (out.looked % 1000 == 0 && (Date().timeIntervalSince(started) > timeBudget || stopIf?() != nil)) {
                out.complete = false
                break
            }
            var c = stat()
            guard lstat(base + "/" + relative, &c) == 0, (c.st_mode & S_IFMT) == S_IFREG else { continue }
            out.looked += 1
            var l = stat()
            let livePath = live.appendingPathComponent(relative).path
            let changed: Bool
            if lstat(livePath, &l) != 0 {
                changed = true
            } else {
                let mtime = TimeInterval(l.st_mtimespec.tv_sec) + TimeInterval(l.st_mtimespec.tv_nsec) / 1e9
                changed = mtime >= cutoff
            }
            if changed {
                out.files += 1
                out.bytes += Int64(c.st_blocks) * 512
            }
        }
        return out
    }

    /// The log line, and whether it's worth a warning (over 1 GB).
    public static func line(_ r: Result, freeBefore: Int64?, freeAfter: Int64?) -> (text: String, warn: Bool) {
        let bound = r.complete ? "up to" : "at least"
        var text: String
        if r.files == 0 {
            text = r.complete
                ? "The backup's working copy and the live server didn't drift apart while the archive was made (\(r.looked) files looked at)."
                : "No drift found between the backup's working copy and the live server in the first \(r.looked) files looked at; the rest weren't checked, to keep the backup short."
        } else {
            text = "While the archive was made, the server changed or removed \(r.files) file\(r.files == 1 ? "" : "s") after they were copied, so the working copy held \(bound) \(Format.bytes(r.bytes)) of its own on the Mac's disk."
            if !r.complete { text += " Only the first \(r.looked) files were looked at." }
        }
        if let freeBefore, let freeAfter {
            text += " That disk went from \(Format.bytes(freeBefore)) to \(Format.bytes(freeAfter)) free over the backup, counting everything else on the Mac."
        }
        return (text, r.bytes > 1 << 30)
    }
}
