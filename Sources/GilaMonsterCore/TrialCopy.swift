import Darwin
import Foundation

/// Test copies of a server, for Test First and the upgrade check, made the way backups are (K935).
///
/// A test copy of a running server used to keep saving paused while `cp` copied the whole server folder, map tiles
/// and logs included, and quietly tried a full copy when cloning failed. Now it's planned with saving on, everything
/// that isn't a world is copied with saving on, and only the worlds are copied with saving paused, under the same
/// pause limit as a backup. Before anything is paused:
/// - a short, fixed list of folders nothing needs in a test copy is left out, each only when it's a real folder with
///   no sign of a world in it (`skipList`). Everything else is copied. Nothing is left out for its size or by a guess;
/// - the copy is clones when it can be. When it can't (another disk, a link, not APFS), a full byte-for-byte copy is
///   made only if the disk has room for all of it plus the floor, and the log says so and why;
/// - the free space has to be at least the floor: the smaller of 5 GB and 5% of the disk (owner, 2026-12-02).
///
/// Each test copy's folder has a mark beside it (`<name>.gilamonster-trial`), so a copy cut short by a crash or a
/// force quit is removed at the next launch. Without the mark, no copy is made.
public enum TrialCopies {
    public static let markSuffix = ".gilamonster-trial"
    public static let trialPrefix = "trial-"
    public static let upgradePrefix = "upgrade-check-"

    /// Where test copies go: beside the server's own folder, in GilaMonster's folder there.
    public static func folder(besideServer root: URL) -> URL { DrillCopies.folder(besideServer: root) }

    /// A new test copy's name: the prefix, the server's folder name, a hyphen and the time in whole seconds.
    public static func newName(_ prefix: String, forServer root: URL, date: Date = Date()) -> String {
        "\(prefix)\(root.lastPathComponent)-\(Int(date.timeIntervalSince1970))"
    }

    /// True for a name GilaMonster gives a test copy's folder.
    public static func isTrialName(_ name: String) -> Bool {
        guard let prefix = [trialPrefix, upgradePrefix].first(where: { name.hasPrefix($0) }), let dash = name.lastIndex(of: "-") else { return false }
        let start = name.index(name.startIndex, offsetBy: prefix.count)
        guard start < dash else { return false }
        let tail = name[name.index(after: dash)...]
        return !tail.isEmpty && tail.allSatisfy { $0.isASCII && $0.isNumber }
    }

    /// The mark's file: a plain file beside the copy, so it's never part of the server that boots.
    public static func markURL(_ folder: URL) -> URL {
        folder.deletingLastPathComponent().appendingPathComponent(folder.lastPathComponent + markSuffix)
    }

    static func unmark(_ folder: URL) {
        let mark = markURL(folder)
        if DrillCopies.kind(mark) == S_IFREG { try? FileManager.default.removeItem(at: mark) }
    }

    /// True when this is a test copy's folder GilaMonster made and marked: the only folders removed here.
    public static func isMarked(_ folder: URL) -> Bool {
        let parent = folder.deletingLastPathComponent()
        return isTrialName(folder.lastPathComponent) && parent.lastPathComponent == DrillCopies.usualFolderName
            && DrillCopies.kind(parent) == S_IFDIR && DrillCopies.kind(folder) == S_IFDIR && DrillCopies.kind(markURL(folder)) == S_IFREG
    }

    /// The marked folder a copy goes in: the copy itself, or the folder it's directly inside. Nil when neither is.
    public static func markedFolder(holding copy: URL) -> URL? {
        if isMarked(copy) { return copy }
        let parent = copy.deletingLastPathComponent()
        return isMarked(parent) ? parent : nil
    }

    // MARK: The test copies this GilaMonster is using

    private final class Running: @unchecked Sendable {
        private let lock = NSLock()
        private var folders: Set<String> = []
        private var copying = 0
        func with<T>(_ body: (inout Set<String>, inout Int) -> T) -> T {
            lock.lock(); defer { lock.unlock() }
            return body(&folders, &copying)
        }
    }
    private static let running = Running()

    /// True while a test copy is being copied from a server. Quitting asks first, as it does during a backup.
    public static var copying: Bool { running.with { _, n in n > 0 } }
    static func copyStarted() { running.with { _, n in n += 1 } }
    static func copyEnded() { running.with { _, n in n = max(0, n - 1) } }

    /// Makes a new test copy's folder with its mark. False when the mark can't be written or something is already
    /// there, and then nothing is left behind.
    public static func begin(_ folder: URL) -> Bool {
        guard isTrialName(folder.lastPathComponent), folder.deletingLastPathComponent().lastPathComponent == DrillCopies.usualFolderName,
              (try? FileOps.ensureDir(folder.deletingLastPathComponent())) != nil else { return false }
        guard DrillCopies.kind(folder) == nil, DrillCopies.kind(markURL(folder)) == nil else { return false }
        guard FileManager.default.createFile(atPath: markURL(folder).path, contents: Data("Made by GilaMonster for one test copy. Removed with the copy.\n".utf8)) else { return false }
        guard (try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)) != nil else { unmark(folder); return false }
        running.with { folders, _ in _ = folders.insert(folder.path) }
        return true
    }

    /// The test copy is over: removes the folder and its mark. Only a marked test copy is removed.
    public static func finish(_ folder: URL) {
        if isMarked(folder) { try? FileManager.default.removeItem(at: folder) }
        if DrillCopies.kind(folder) == nil { unmark(folder) }
        running.with { folders, _ in _ = folders.remove(folder.path) }
    }

    /// For the checks: a fresh start, as when the app opens.
    static func reopen() { running.with { folders, n in folders = []; n = 0 } }

    // MARK: The sweep at launch

    public struct Sweep: Equatable, Sendable {
        public var removed: [String] = []
        /// Names that look like test copies but carry no mark, so they were left alone.
        public var unmarked: [String] = []
        /// Copies with a Java still running in them, or that couldn't be removed. Left as they are.
        public var left: [String] = []
        public var skipped: String?

        public func line(_ folder: URL) -> String? {
            var parts: [String] = []
            if !removed.isEmpty { parts.append("Removed \(removed.count) leftover test cop\(removed.count == 1 ? "y" : "ies") from \(folder.path): \(removed.joined(separator: ", "))") }
            if !left.isEmpty { parts.append("Left \(left.joined(separator: ", ")) in \(folder.path): a Java is still running in it, or it couldn't be removed") }
            if let skipped, parts.isEmpty { return "Left \(folder.path) alone: \(skipped)" }
            return parts.isEmpty ? nil : parts.joined(separator: ". ") + "."
        }
    }

    /// A Java still running in a test copy, from the copy's own pid file (the copy itself, or its `copy` folder for an
    /// upgrade check), and only if it really is running in that folder.
    static func javaRunning(in folder: URL) -> Bool {
        for root in [folder, folder.appendingPathComponent("copy", isDirectory: true)] {
            guard let data = try? Data(contentsOf: ServerPaths(root: root).pid), data.count < 64,
                  let pid = try? JSONStore.decoder.decode(Int32.self, from: data) else { continue }
            if DrillCopies.isDrillJava(pid: pid, copy: root) { return true }
        }
        return false
    }

    /// Removes test copies left in one folder by a GilaMonster that went away while it had them. `busy` must be the
    /// truth: another GilaMonster, or a copy being made now, could own one, so nothing is looked at. A copy with a
    /// Java still running in it is left alone.
    public static func sweep(_ folder: URL, busy: Bool) -> Sweep {
        var out = Sweep()
        guard !busy else { out.skipped = "another GilaMonster or a test copy is running"; return out }
        guard folder.lastPathComponent == DrillCopies.usualFolderName else { out.skipped = "it isn't a test-copies folder"; return out }
        guard let top = DrillCopies.kind(folder) else { return out }
        guard top == S_IFDIR else { out.skipped = "it's a link or a file, where a folder was expected"; return out }
        if DrillCopies.kind(folder.deletingLastPathComponent()) != S_IFDIR { out.skipped = "the folder it's in is a link"; return out }
        let mine = running.with { folders, _ in folders }
        let names = ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).sorted()
        for name in names where isTrialName(name) {
            let copy = folder.appendingPathComponent(name, isDirectory: true)
            guard DrillCopies.kind(copy) == S_IFDIR, !mine.contains(copy.path) else { continue }
            guard isMarked(copy) else { out.unmarked.append(name); continue }
            guard !javaRunning(in: copy) else { out.left.append(name); continue }
            do { try FileManager.default.removeItem(at: copy); unmark(copy); out.removed.append(name) } catch { out.left.append(name) }
        }
        // A mark whose copy is gone (the app went away between the two removals) goes too.
        for name in names where name.hasSuffix(markSuffix) {
            let copyName = String(name.dropLast(markSuffix.count))
            let copy = folder.appendingPathComponent(copyName, isDirectory: true)
            if isTrialName(copyName), DrillCopies.kind(copy) == nil, !mine.contains(copy.path) { unmark(copy) }
        }
        return out
    }

    /// The sweep beside each server and in the servers folder.
    public static func sweep(besideServers roots: [URL], serversFolder: URL? = nil, busy: Bool) -> [(folder: URL, result: Sweep)] {
        var seen: Set<String> = []
        let folders = roots.map { folder(besideServer: $0) } + (serversFolder.map { [folder(besideServer: $0.appendingPathComponent("a-server"))] } ?? [])
        let once = folders.filter { seen.insert($0.standardizedFileURL.path).inserted }
        return once.map { ($0, sweep($0, busy: busy)) }
    }
}

extension TrialCopies {
    /// Whether Wait, Then Quit can go ahead: no backup running and no test copy being made (K935 review).
    public static func waitIsOver(backupsRunning: Int) -> Bool { backupsRunning == 0 && !copying }
}

/// What a test copy copies, and whether the disk has room for it (K935). Worked out with saving on.
public struct TrialCopyPlan: Sendable {
    /// One folder from the fixed list that was left out, with its size, for the log.
    public struct Skip: Equatable, Sendable { public var path: String; public var reason: String; public var bytes: Int64 }

    /// What's copied: top-level items, and the items inside a folder that holds a left-out folder.
    public var items: [String] = []
    public var skipped: [Skip] = []
    /// Listed folders that were copied after all, and why, for the log.
    public var kept: [String: String] = [:]
    /// Which items are copied with saving paused, and which after.
    public var plan = BackupPause.Plan()
    /// Why the copy can't be clones, when it can't: then it's a full copy, if there's room.
    public var fullCopyWhy: String?
    /// The measured size of everything copied, with every link followed the way `cp -RL` follows it. Each file counts
    /// the larger of its length and its blocks on disk, so neither a sparse or compressed file a full copy might expand,
    /// nor a small file's whole block, is undercounted (K984).
    public var bytes: Int64 = 0
    /// Something the walk couldn't read, a link to nothing, or a link back into a folder that holds it. Any of these
    /// refuses the copy, because what `cp -RL` would make of it can't be known beforehand (K935 review). A plain file
    /// or folder in the server folder that's gone by the time the walk reaches it isn't one of these: the server moves
    /// files into place while it saves, so it's skipped. Inside a linked tree it still refuses (K984).
    public var unreadable: String?

    /// What `cp -RL` really copies from the planned items: every link is followed, at the top and deeper down.
    struct FollowedWalk {
        var bytes: Int64 = 0
        /// The first link inside a planned folder. Top-level links are found by `cannotClone`.
        var nestedLink: String?
        /// The first thing reached on another disk than the server folder.
        var otherDisk: String?
        /// Planned items with a link inside that reaches something only a world has, and that thing.
        var linkedWorld: [String: String] = [:]
        var unreadable: String?
        /// Plain files and folders that were gone when the walk reached them, for the checks.
        var vanished: [String] = []
    }

    /// For the checks only: called with each folder's path once its names are read, so a check can remove one.
    nonisolated(unsafe) static var walkListed: ((String) -> Void)?

    /// True when the path is gone: no entry at all, not even a link. A dangling link is still there.
    static func isGone(_ path: String) -> Bool {
        var info = stat()
        return lstat(path, &info) != 0 && errno == ENOENT
    }

    /// The part of a world a link reaches, when it reaches one: the target itself has a world's name, or the target
    /// or a folder above it holds something only a world has. A link to `world/playerdata` or to `world/level.dat`
    /// under another name is a linked world, though nothing under the link's own name says so (K984).
    static func worldAbove(linkTarget path: String) -> String? {
        guard let real = realpath(path, nil) else { return nil }
        defer { free(real) }
        var url = URL(fileURLWithPath: String(cString: real))
        let isMarker = { (name: String) in
            BackupPause.markerNames.contains(name) || BackupPause.markerExtensions.contains((name as NSString).pathExtension.lowercased())
        }
        if isMarker(url.lastPathComponent) { return url.lastPathComponent }
        var info = stat()
        if lstat(url.path, &info) == 0, info.st_mode & S_IFMT != S_IFDIR { url.deleteLastPathComponent() }
        while url.path != "/" {
            if isMarker(url.lastPathComponent) { return url.lastPathComponent }
            for name in BackupPause.markerNames where lstat(url.appendingPathComponent(name).path, &info) == 0 {
                return url.lastPathComponent + "/" + name
            }
            url.deleteLastPathComponent()
        }
        return nil
    }

    /// Walks every planned item the way `cp -RL` copies it. Stops at the first thing it can't read. Not limited by an
    /// entry count, because the copy itself isn't either; it runs before saving is paused.
    static func followedWalk(_ root: URL, items: [String]) -> FollowedWalk {
        var out = FollowedWalk()
        var rootInfo = stat()
        guard stat(root.path, &rootInfo) == 0 else { out.unreadable = "the server folder"; return out }
        var ancestors: [String] = []
        func visit(_ path: String, _ rel: String, item: String, viaLink: Bool) -> Bool {
            var info = stat()
            guard lstat(path, &info) == 0 else {
                // Gone since its folder was read (the server saves by writing a new file and renaming it): skipped.
                // Inside a linked tree nothing says why it went, so it refuses.
                if errno == ENOENT, !viaLink { out.vanished.append(rel); return true }
                out.unreadable = rel; return false
            }
            var linked = viaLink
            if info.st_mode & S_IFMT == S_IFLNK {
                guard stat(path, &info) == 0 else { out.unreadable = "\(rel), a link to something that isn't there or can't be read"; return false }
                if rel != item, out.nestedLink == nil { out.nestedLink = rel }
                linked = true
                if out.linkedWorld[item] == nil, let world = worldAbove(linkTarget: path) { out.linkedWorld[item] = "\(rel), linked to \(world)" }
            }
            let name = (rel as NSString).lastPathComponent
            if linked, out.linkedWorld[item] == nil,
               BackupPause.markerNames.contains(name) || BackupPause.markerExtensions.contains((name as NSString).pathExtension.lowercased()) {
                out.linkedWorld[item] = rel
            }
            if info.st_dev != rootInfo.st_dev, out.otherDisk == nil { out.otherDisk = rel }
            switch info.st_mode & S_IFMT {
            case S_IFDIR:
                let key = "\(info.st_dev):\(info.st_ino)"
                guard !ancestors.contains(key) else { out.unreadable = "\(rel), a link back into a folder that holds it"; return false }
                guard let names = try? FileManager.default.contentsOfDirectory(atPath: path) else {
                    // A plain folder gone since its parent was read is skipped. A link whose folder went is a link to
                    // nothing now, and anything gone inside a linked tree, still refuses.
                    if !linked, isGone(path) { out.vanished.append(rel); return true }
                    out.unreadable = rel; return false
                }
                walkListed?(path)
                ancestors.append(key)
                defer { ancestors.removeLast() }
                for child in names.sorted() where !visit(path + "/" + child, rel + "/" + child, item: item, viaLink: linked) { return false }
            case S_IFREG:
                out.bytes += max(Int64(info.st_size), Int64(info.st_blocks) * 512)
            default:
                break
            }
            return true
        }
        for item in items where !visit(root.appendingPathComponent(item).path, item, item: item, viaLink: false) { break }
        return out
    }

    /// The fixed list, as paths inside the server folder, each with why a test copy doesn't need it. A path is left
    /// out only when it, and every folder above it, is a real folder (not a link), and nothing in it looks like a world.
    public static let skipList: [(path: String, reason: String)] = [
        ("logs", "the server's own log files; a test copy starts with none"),
        ("crash-reports", "reports from earlier crashes; a test copy doesn't need them"),
        ("plugins/dynmap/web/tiles", "dynmap's drawn map tiles; dynmap is off in test copies"),
        ("bluemap/web/maps", "BlueMap's drawn maps; BlueMap is off in test copies"),
    ]

    /// Nil when a listed path can be left out, or why it's copied after all. Nil also never comes from a guess: the
    /// folder has to be looked through in full to four levels with nothing found, and the deeper look for a loaded
    /// world must find nothing too.
    static func whyKept(_ root: URL, _ path: String, budget: Int = 200_000) -> String? {
        var url = root
        for part in path.split(separator: "/") {
            url.appendPathComponent(String(part))
            switch DrillCopies.kind(url) {
            case nil: return "it isn't there"
            case S_IFDIR: continue
            case S_IFLNK: return "\(String(url.path.dropFirst(root.path.count + 1))) is a link"
            default: return "\(String(url.path.dropFirst(root.path.count + 1))) isn't a folder"
            }
        }
        switch BackupPause.worldMarker(in: url, budget: budget) {
        case .none: break
        case .marker(let found): return "it might hold a world (\(found))"
        case .undecided(let why): return "it couldn't be checked for a world: \(why)"
        }
        if let lock = BackupPause.deepSessionLock(in: url, budget: budget) { return "it might hold a world (\(lock))" }
        return nil
    }

    /// Works out the copy of `root` into `clones` (the test-copies folder). Slow on a big server only as far as
    /// measuring goes; it runs before saving is paused.
    public static func make(_ root: URL, clones: URL, budget: Int = 200_000) -> TrialCopyPlan {
        var out = TrialCopyPlan()
        var skips: Set<String> = []
        for entry in skipList {
            if let why = whyKept(root, entry.path, budget: budget) {
                if why != "it isn't there" { out.kept[entry.path] = why }
            } else {
                skips.insert(entry.path)
                out.skipped.append(Skip(path: entry.path, reason: entry.reason, bytes: FileOps.directorySize(root.appendingPathComponent(entry.path))))
            }
        }
        // A folder that holds a left-out folder is copied item by item, so the rest of it is still copied.
        func add(_ path: String) {
            if skips.contains(path) { return }
            if skips.contains(where: { $0.hasPrefix(path + "/") }) {
                let names = ((try? FileManager.default.contentsOfDirectory(atPath: root.appendingPathComponent(path).path)) ?? []).sorted()
                for name in names { add(path + "/" + name) }
            } else {
                out.items.append(path)
            }
        }
        for item in Backups.items(root, scope: .everything) { add(item) }
        // cp -cRL follows links deeper down too, and quietly makes a full copy of whatever it can't clone, so the
        // whole tree is walked first (K935 review).
        let walk = followedWalk(root, items: out.items)
        out.unreadable = walk.unreadable
        out.fullCopyWhy = BackupPause.cannotClone(root, items: out.items, clones: clones)
            ?? walk.nestedLink.map { "\($0) is a link" }
            ?? walk.otherDisk.map { "\($0) is on another disk" }
        var plan = BackupPause.plan(root, items: out.items, budget: budget)
        // A folder with a link inside to a world's files is a world: copied with saving paused.
        let linkedWorlds = plan.after.filter { walk.linkedWorld[$0] != nil }
        if !linkedWorlds.isEmpty {
            plan.after.removeAll { linkedWorlds.contains($0) }
            for item in linkedWorlds { plan.why[item] = "it links to a world (\(walk.linkedWorld[item] ?? item))" }
            plan.worlds = (plan.worlds + linkedWorlds).sorted()
            plan.held = plan.worlds + plan.held.filter { !plan.worlds.contains($0) }
        }
        // A loose file inside a folder that was split up (a plugin's jar, say) isn't a world's: copied after, unless
        // its name is one a world's files have.
        let nestedFiles = plan.held.filter { item in
            guard item.contains("/"), !plan.worlds.contains(item), DrillCopies.kind(root.appendingPathComponent(item)) == S_IFREG else { return false }
            let name = (item as NSString).lastPathComponent
            return !BackupPause.markerNames.contains(name) && !BackupPause.markerExtensions.contains((name as NSString).pathExtension.lowercased())
        }
        if !nestedFiles.isEmpty {
            plan.held.removeAll { nestedFiles.contains($0) }
            plan.after = (plan.after + nestedFiles).sorted()
        }
        out.plan = plan
        out.bytes = walk.bytes
        return out
    }

    // MARK: Room on the disk

    /// The least free space a test copy leaves: 5 GB, or 5% of the disk if that's less, so a copy is refused only
    /// when free space is under both (owner, 2026-12-02).
    public static let floorBytes: Int64 = 5_000_000_000
    public static let floorShare = 0.05

    public static func floor(total: Int64) -> Int64 { min(floorBytes, Int64(Double(total) * floorShare)) }

    /// The free and total space of the disk a folder is on. Changed only by the checks.
    nonisolated(unsafe) static var spaceProbe: (URL) -> (free: Int64, total: Int64)? = { url in
        var probe = url
        while !FileOps.exists(probe), probe.path != "/" { probe.deleteLastPathComponent() }
        guard let values = try? probe.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeTotalCapacityKey]),
              let free = values.volumeAvailableCapacityForImportantUsage, let total = values.volumeTotalCapacity else { return nil }
        return (free, Int64(total))
    }

    /// Nil when there's room, or why not, in words for the person. Unknown free space is no room.
    public func roomRefusal(free: Int64?, total: Int64?) -> String? {
        if let unreadable {
            return "GilaMonster couldn't look through \(unreadable), so it couldn't tell what the test copy would hold. Nothing was copied."
        }
        guard let free, let total, total > 0 else { return "GilaMonster couldn't read how much free space the disk has, so it made no copy." }
        let floor = Self.floor(total: total)
        if fullCopyWhy != nil {
            let needed = bytes + floor
            guard free >= needed else {
                return "A full copy is needed (\(fullCopyWhy ?? "it can't be cloned")), and it needs about \(Format.bytes(needed)) free: \(Format.bytes(bytes)) for the copy and \(Format.bytes(floor)) left over. The disk has \(Format.bytes(free)) free. Nothing was copied."
            }
            return nil
        }
        guard free >= floor else {
            return "The disk has \(Format.bytes(free)) free, and a test copy needs at least \(Format.bytes(floor)) free to start. Nothing was copied."
        }
        return nil
    }
}

extension ServerController {
    /// Copies the server into `copy`, a marked test copy's folder or the folder directly inside one (K935). With
    /// saving on it plans, checks for room, and copies the folders with no world. Then it pauses saving, copies
    /// the worlds and loose files with the backup's pause limit, and turns saving back on before it returns. On any failure, the
    /// partial copy is removed and saving is resumed; nothing is ever retried another way.
    public func copyServerForTrial(to copy: URL) async throws {
        let what = "copying the server for a test copy"
        guard let marked = TrialCopies.markedFolder(holding: copy) else {
            throw AppError("The test copy's folder has no mark from GilaMonster, so nothing was copied.")
        }
        TrialCopies.copyStarted()
        let stops = BackupClones.stopCount
        var hold: SavingHold?
        var finished = false
        defer {
            if !finished {
                if copy.standardizedFileURL.path == marked.standardizedFileURL.path { TrialCopies.finish(copy) } else { try? FileManager.default.removeItem(at: copy) }
            }
            if let hold, !hold.ended { Task { await self.endSavingPause(hold, after: what) } }
            TrialCopies.copyEnded()
        }
        let root = paths.root, clones = marked.deletingLastPathComponent()
        appendWrapper("Planning the test copy with saving on.", level: .info)
        let made = await Task.detached(priority: .utility) { TrialCopyPlan.make(root, clones: clones) }.value
        for skip in made.skipped {
            appendWrapper("Left out of the test copy: \(skip.path) (\(Format.bytes(skip.bytes))), \(skip.reason).", level: .info)
        }
        for (path, why) in made.kept.sorted(by: { $0.key < $1.key }) {
            appendWrapper("Copied into the test copy after all: \(path), because \(why).", level: .info)
        }
        let space = TrialCopyPlan.spaceProbe(clones)
        if let refusal = made.roomRefusal(free: space?.free, total: space?.total) {
            appendWrapper(refusal, level: .warn)
            throw AppError(refusal)
        }
        if let why = made.fullCopyWhy {
            appendWrapper("This test copy is a full byte-for-byte copy of \(Format.bytes(made.bytes)), because \(why). The disk has \(Format.bytes(space?.free ?? 0)) free, enough for it and the floor.", level: .info)
        }
        if let why = BackupClones.stopCheck(since: stops)() { throw AppError("The test copy was stopped: \(why) Nothing was copied.") }
        try FileOps.ensureDir(copy)
        let clone = ClonePlan(folder: copy, plan: made.plan, stops: stops, clone: made.fullCopyWhy == nil, followLinks: true, what: "a test copy")
        do {
            _ = try await copyAfter(clone)
        } catch {
            throw trialStopError(error)
        }
        let paused: (hold: SavingHold, saved: Bool)
        do { paused = try await beginSavingPause(for: what) } catch is CancellationError {
            throw AppError("The test copy was called off while it waited for another backup tool. Nothing was kept.")
        } catch let skip as LockWaitSkipped {
            throw AppError("\(skip.message) Try again later, once the other tool has finished.")
        }
        hold = paused.hold
        if let group = paused.hold.group {
            if !paused.saved { appendWrapper("The server didn't confirm its save in time. Copying the worlds anyway.", level: .warn) }
            do {
                _ = try await copyHeld(clone, hold: paused.hold, server: group.process, deadline: Date().addingTimeInterval(Self.backupPauseLimit))
            } catch {
                // At the limit the watch may already be turning saving on: wait for its answer, so the copy
                // never returns with saving still off.
                _ = await finishSavingPause(paused.hold, after: what)
                throw trialStopError(error)
            }
            _ = await finishSavingPause(paused.hold, after: what)
        } else {
            // The server isn't running: nothing to pause, so the worlds are copied as they are.
            let quit = BackupClones.stopCheck(since: stops)
            for item in clone.plan.held {
                switch await clone.copy(item, from: root, stopIf: quit) {
                case .copied: continue
                case .stopped: throw trialStopError(CloneStop.quitting)
                case .failed(let why): throw trialStopError(CloneStop.failed(item: item, why: why))
                }
            }
        }
        Trial.dropSavePauseFiles(copy)
        finished = true
    }

    /// What a stopped test copy means for the person. Nothing was kept in any of these cases.
    func trialStopError(_ error: Error) -> AppError {
        switch error as? CloneStop {
        case .limit:
            let limit = Self.backupPauseLimit
            let minutes = Int((limit / 60).rounded()), seconds = Int(limit.rounded())
            let span = limit >= 60 ? "\(minutes) minute\(minutes == 1 ? "" : "s")" : "\(seconds) second\(seconds == 1 ? "" : "s")"
            let detail = "Copying the worlds kept saving paused for \(span), the most GilaMonster allows, so the test copy was stopped and saving was turned back on. No test copy was made."
            appendWrapper(detail, level: .warn)
            recordEvent(.backup, "Test copy stopped at the pause limit", detail: detail)
            return AppError(detail)
        case .quitting:
            return AppError("The test copy was stopped because GilaMonster is quitting. Nothing was kept.")
        case .serverStopped:
            return AppError("The server stopped while its worlds were being copied, so the copy may not match itself. No test copy was made. Try again: a stopped server needs no pause.")
        case .failed(let item, let why):
            return AppError("\(item) couldn't be copied, so no test copy was made. \(why)")
        case .diskLow(let why):
            // A test copy doesn't set the clone watch today; said plainly if one ever does.
            return AppError("\(why) The test copy was stopped and nothing was kept.")
        case nil:
            return error as? AppError ?? AppError("The test copy was stopped: \(error.localizedDescription)")
        }
    }
}
