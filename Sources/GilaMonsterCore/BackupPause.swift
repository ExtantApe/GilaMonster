import Darwin
import Foundation

/// What a backup of a running server copies while saving is paused, and what it copies once saving is back on (K923).
///
/// Saving used to stay paused while every item of the backup was cloned. With a whole-folder backup and a map plugin's
/// tiles (about 600,000 files), that was 51 minutes with players on and nothing saving. Pausing only keeps the game's
/// own world files still, so only those need it:
/// - **Copied while paused:** every folder that is, or might be, a world, and the loose files at the top of the server
///   folder (a handful of small files the server writes, cheap to include).
/// - **Copied after:** every other folder (plugins, map tiles, logs, libraries, caches). The game doesn't stop plugins
///   writing when saving is paused, so pausing never held these still anyway.
///
/// Fails closed: a folder counts as a world when it holds anything a world has (level.dat, a region folder, 26.x's
/// dimensions folder, the nether or end folders, region files, Paper's per-world config, Bukkit's uid.dat) within four
/// levels, when bukkit.yml names it as the world container, or when it can't be looked through in full to that depth.
/// Past four levels, a `session.lock` (in every world Paper has open) also counts, as far as the entry budget goes.
/// Only a folder looked through and found to have none of those is copied after saving is back on.
public enum BackupPause {
    public struct Plan: Equatable, Sendable {
        /// Copied while saving is paused: worlds first, then the loose top-level files.
        public var held: [String] = []
        /// Copied once saving is back on.
        public var after: [String] = []
        /// The held folders, for the log.
        public var worlds: [String] = []
        /// Why a folder that isn't a plain world was held anyway, for the log.
        public var why: [String: String] = [:]
    }

    /// Names that only a world has, as a file or a folder.
    static let markerNames: Set<String> = ["level.dat", "level.dat_old", "session.lock", "uid.dat", "paper-world.yml",
                                           "region", "dimensions", "DIM-1", "DIM1"]
    /// Region file endings, old and new.
    static let markerExtensions: Set<String> = ["mca", "mcc", "mcr"]
    /// How deep a folder is looked through for a world. A world container's worlds are two levels down, and a plugin
    /// that makes a world inside its own folder puts it three down (`plugins/<plugin>/<folder>/<world>/level.dat`).
    static let markerDepth = 4

    /// What looking through a folder found.
    enum Finding: Equatable { case none, marker(String), undecided(String) }

    /// Looks through a folder, down to `depth` levels, for anything only a world has. Stops at the first one. Gives
    /// `.undecided` when part of it can't be read or there are more than `budget` entries to look at, so the caller
    /// can treat it as a world.
    static func worldMarker(in folder: URL, depth: Int = markerDepth, budget: Int = 200_000) -> Finding {
        final class Flag: @unchecked Sendable { var failed: String? }
        let flag = Flag()
        guard let walk = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: [.isSymbolicLinkKey], options: [],
                                                        errorHandler: { url, error in flag.failed = url.lastPathComponent; return true })
        else { return .undecided("it couldn't be read") }
        var seen = 0
        let base = folder.path.count + 1
        while let url = walk.nextObject() as? URL {
            seen += 1
            if seen > budget { return .undecided("it has more than \(budget) entries within \(depth) levels") }
            let name = url.lastPathComponent
            if markerNames.contains(name) || markerExtensions.contains((name as NSString).pathExtension.lowercased()) {
                return .marker(folder.lastPathComponent + "/" + String(url.path.dropFirst(min(base, url.path.count))))
            }
            if walk.level >= depth { walk.skipDescendants() }
        }
        if let failed = flag.failed { return .undecided("part of it (\(failed)) couldn't be read") }
        return .none
    }

    /// A deeper look for a loaded world, past `markerDepth`: Paper keeps `session.lock` in every world it has open.
    /// Best effort within `budget` entries; running out isn't taken as a world (the four-level look is the one that
    /// fails closed), so a folder of map tiles is still copied after saving is back on.
    static func deepSessionLock(in folder: URL, budget: Int = 200_000) -> String? {
        guard let walk = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil, options: [], errorHandler: { _, _ in true }) else { return nil }
        var seen = 0
        let base = folder.path.count + 1
        while let url = walk.nextObject() as? URL {
            seen += 1
            if seen > budget { return nil }
            if url.lastPathComponent == "session.lock" {
                return folder.lastPathComponent + "/" + String(url.path.dropFirst(min(base, url.path.count)))
            }
        }
        return nil
    }

    /// The world container from bukkit.yml (`settings: world-container: <folder>`), as the top-level item it lives in.
    static func worldContainer(_ root: URL) -> String? {
        guard let text = try? String(contentsOf: root.appendingPathComponent("bukkit.yml"), encoding: .utf8) else { return nil }
        for line in text.split(whereSeparator: \.isNewline) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard trimmed.hasPrefix("world-container:") else { continue }
            var value = trimmed.dropFirst("world-container:".count).trimmingCharacters(in: .whitespaces)
            if let hash = value.firstIndex(of: "#") { value = value[..<hash].trimmingCharacters(in: .whitespaces) }
            value = value.trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
            guard !value.isEmpty, !value.hasPrefix("/") else { return nil }
            // `./realms` and `realms/` name the same folder; `.` alone is the server folder itself.
            return value.split(separator: "/").map(String.init).first { $0 != "." }
        }
        return nil
    }

    /// Splits a backup's top-level items. Every item lands in exactly one list, so the backup holds the same files.
    /// Slow on a big folder only as far as four levels go, and it runs before saving is paused.
    public static func plan(_ root: URL, items: [String], budget: Int = 200_000) -> Plan {
        var plan = Plan()
        let known = Set(Backups.worldFolders(root) + [worldContainer(root)].compactMap { $0 })
        var worlds: [String] = [], files: [String] = []
        for item in items {
            let url = root.appendingPathComponent(item)
            var info = stat()
            guard lstat(url.path, &info) == 0 else { worlds.append(item); plan.why[item] = "it couldn't be looked at"; continue }
            switch info.st_mode & S_IFMT {
            case S_IFREG:
                files.append(item)
            case S_IFDIR:
                if known.contains(item) { worlds.append(item); continue }
                switch worldMarker(in: url, budget: budget) {
                case .none:
                    if let lock = deepSessionLock(in: url, budget: budget) {
                        worlds.append(item); plan.why[item] = "it might hold a world (\(lock))"
                    } else {
                        plan.after.append(item)
                    }
                case .marker(let path): worlds.append(item); plan.why[item] = "it might hold a world (\(path))"
                case .undecided(let why): worlds.append(item); plan.why[item] = "it couldn't be checked for a world: \(why)"
                }
            default:
                // A link or anything else unusual: held, so nothing that might be a world is copied while it saves.
                worlds.append(item); plan.why[item] = "it isn't a plain folder"
            }
        }
        plan.worlds = worlds.sorted()
        plan.held = plan.worlds + files.sorted()
        plan.after.sort()
        return plan
    }

    // MARK: Whether a clone is possible

    /// Nil when every item can be cloned into `clones` (one APFS volume, no links, nothing on another disk), or why
    /// not. Checked before saving is paused. `cp -c` quietly makes a full copy where it can't clone, which could fill
    /// the Mac's disk and take as long as the old pause, so anything else uses the archive-the-live-files path.
    public static func cannotClone(_ root: URL, items: [String], clones: URL) -> String? {
        var rootFS = statfs(), clonesFS = statfs(), rootInfo = stat()
        guard statfs(root.path, &rootFS) == 0, lstat(root.path, &rootInfo) == 0 else { return "the server folder couldn't be read" }
        let type = withUnsafeBytes(of: rootFS.f_fstypename) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        guard type == "apfs" else { return "the server's disk isn't APFS" }
        guard statfs(clones.path, &clonesFS) == 0 else { return "the clones folder couldn't be read" }
        guard rootFS.f_fsid.val.0 == clonesFS.f_fsid.val.0, rootFS.f_fsid.val.1 == clonesFS.f_fsid.val.1 else {
            return "the clones folder is on another disk"
        }
        for item in items {
            var info = stat()
            guard lstat(root.appendingPathComponent(item).path, &info) == 0 else { return "\(item) couldn't be read" }
            if info.st_mode & S_IFMT == S_IFLNK { return "\(item) is a link" }
            if info.st_dev != rootInfo.st_dev { return "\(item) is on another disk" }
        }
        return nil
    }

    // MARK: Copying, with files that come and go

    /// The paths `cp` said vanished while it copied `source`, or nil when any complaint is something else. Each line
    /// is `cp: <path>: No such file or directory`, or the extended-attributes form of it.
    public static func vanished(stderr: String, source: String) -> [String]? {
        var paths: [String] = []
        for line in stderr.split(whereSeparator: \.isNewline).map(String.init) where !line.isEmpty {
            let tail = ": No such file or directory"
            guard line.hasPrefix("cp: "), line.hasSuffix(tail) else { return nil }
            var path = String(line.dropFirst(4).dropLast(tail.count))
            if let range = path.range(of: ": unable to copy extended attributes to ") { path = String(path[..<range.lowerBound]) }
            guard path == source || path.hasPrefix(source + "/") else { return nil }
            paths.append(path)
        }
        return paths
    }

    /// How copying one item went.
    public enum ItemResult: Equatable, Sendable {
        /// Copied. `gone` lists files the server removed while it was being copied, which aren't in the folder now.
        case copied(gone: [String])
        case failed(String)
        case stopped(String)
    }

    /// Clones one top-level item. A file that vanished while being copied and is still gone was removed by the server,
    /// so the backup matches the folder as it is; one that came back (a tile or log replaced in place) is copied again.
    /// Any other complaint fails the item, so a backup is never quietly missing files.
    /// `lowPriority: false` for the worlds: they're copied while saving is paused, and macOS slows utility work's disk
    /// use (about half the speed, measured on 20,000 made-up files), which would lengthen the pause.
    /// The copy tool. Changed only by the checks, to play a cp that misbehaves.
    nonisolated(unsafe) static var copyTool = "/bin/cp"

    /// The flags for one copy: `-c` clones (the default), and `-L` copies what a link points to. A test copy follows
    /// links, so a linked world becomes a real copy and the test server never writes to the real one (K935). A test
    /// copy that can't be made of clones asks for a plain full copy by leaving `-c` out, chosen and logged beforehand.
    static func copyFlags(clone: Bool, followLinks: Bool) -> String { "-" + (clone ? "c" : "") + "R" + (followLinks ? "L" : "") }

    public static func cloneItem(_ source: URL, to destination: URL, lowPriority: Bool = true, stopIf: (@Sendable () -> String?)? = nil,
                                 onStart: (@Sendable (Process) -> Void)? = nil, clone: Bool = true, followLinks: Bool = false) async -> ItemResult {
        if let why = stopIf?() { return .stopped(why) }
        let flags = copyFlags(clone: clone, followLinks: followLinks)
        guard let result = try? await Tool.run(copyTool, [flags, source.path, destination.path], lowPriority: lowPriority, stopIf: stopIf, onStart: onStart) else {
            return .failed("cp couldn't be started")
        }
        if let why = result.stoppedBecause { return .stopped(why) }
        if result.ok { return .copied(gone: []) }
        // Only cp finishing on its own, with the status it gives for files it couldn't copy, can mean "some vanished".
        // Killed, stopped or cut off at the output cap, it may have stopped anywhere (K923 review).
        guard result.exitedNormally, result.code == 1 else {
            return .failed(result.exitedNormally ? "cp stopped with code \(result.code)" : "cp was stopped part way (signal \(result.code))")
        }
        guard let paths = vanished(stderr: result.err, source: source.path), !paths.isEmpty else {
            return .failed(result.err.isEmpty ? "cp stopped with code \(result.code)" : String(result.err.prefix(300)))
        }
        return await recover(paths, source: source, destination: destination, lowPriority: lowPriority, stopIf: stopIf, flags: flags)
    }

    /// The second look at files that vanished mid-copy: still gone is fine, back again is copied again.
    static func recover(_ paths: [String], source: URL, destination: URL, lowPriority: Bool = true, stopIf: (@Sendable () -> String?)? = nil,
                        flags: String = "-cR") async -> ItemResult {
        var gone: [String] = []
        for path in Set(paths).sorted() {
            var info = stat()
            guard lstat(path, &info) == 0 else { gone.append(path); continue }
            let target = destination.path + path.dropFirst(source.path.count)
            let parent = (target as NSString).deletingLastPathComponent
            try? FileManager.default.removeItem(atPath: target)
            do { try FileManager.default.createDirectory(atPath: parent, withIntermediateDirectories: true) } catch {
                return .failed("\(path) changed while being copied, and couldn't be copied again")
            }
            if let why = stopIf?() { return .stopped(why) }
            let again = try? await Tool.run(copyTool, [flags, path, target], lowPriority: lowPriority, stopIf: stopIf)
            if let why = again?.stoppedBecause { return .stopped(why) }
            if again?.ok == true { continue }
            // Gone again in the moment between looking and copying: the server removed it after all.
            if lstat(path, &info) != 0, let again, again.exitedNormally, again.code == 1, vanished(stderr: again.err, source: path) != nil { gone.append(path); continue }
            return .failed("\(path) changed while being copied, and copying it again failed: \(again?.err.prefix(200) ?? "")")
        }
        return .copied(gone: gone)
    }
}
