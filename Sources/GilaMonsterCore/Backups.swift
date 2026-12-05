import Foundation

public struct BackupRecord: Codable, Identifiable, Equatable, Sendable {
    public var id: String { fileName }
    public var fileName: String
    public var date: Date
    public var size: Int64
    public var scope: BackupScope
    public var trigger: String
    public var software: String
    public var mcVersion: String
    public var serverName: String
    public var pinned = false
    public var warning: String?
    /// What was running, so a whole-folder restore can start straight away as it was.
    public var softwareState: SoftwareState?
    public var launch: LaunchConfig?
    /// The folder it was found in. Set when listing, so a backup on another drive is opened, pinned or deleted there.
    public var location: String?
    /// BlueMap's map folders this backup left out because the server's switch was on (K1023 part F). Nil in every
    /// backup that holds them, including all made before the switch. A whole-folder restore keeps the server's own.
    public var mapTilesLeftOut: [String]?
}

/// What a backup does with BlueMap's drawn maps (K1023 part F).
public enum MapTilesChoice: Sendable, Equatable {
    /// Follow the server's switch.
    case asSet
    /// Keep them whatever the switch says, as the Shelf does: its copy may be the only one left.
    case keep
    /// The archive is made from a clone that already left these out of the live files.
    case leftOutByClone([String])
}

public enum Backups {
    public static func destination(_ profile: ServerProfile) -> URL {
        if let chosen = profile.backup.destination { return URL(fileURLWithPath: chosen, isDirectory: true) }
        return defaultDestination(for: profile)
    }

    /// `<servers folder>/GilaMonster/backups/<server name>`, or a numbered name if another server has that one.
    public static func defaultDestination(for profile: ServerProfile) -> URL {
        let base = ServerFolders.folderName(for: profile.name) ?? profile.id.uuidString
        var candidate = AppPaths.backups.appendingPathComponent(base, isDirectory: true)
        var suffix = 2
        while let owner = owner(of: candidate), owner != profile.id {
            candidate = AppPaths.backups.appendingPathComponent("\(base) \(suffix)", isDirectory: true)
            suffix += 1
        }
        return candidate
    }

    /// This server's own folder inside a storage target, such as `/Volumes/Drive/GilaMonster backups/<server>`. Several
    /// servers can share a target; each gets a folder of its own, claimed like the default one.
    public static func targetFolder(_ target: String, for profile: ServerProfile) -> URL {
        let root = URL(fileURLWithPath: (target as NSString).expandingTildeInPath, isDirectory: true)
        let base = ServerFolders.folderName(for: profile.name) ?? profile.id.uuidString
        var candidate = root.appendingPathComponent(base, isDirectory: true)
        var suffix = 2
        while let owner = owner(of: candidate), owner != profile.id {
            candidate = root.appendingPathComponent("\(base) \(suffix)", isDirectory: true)
            suffix += 1
        }
        return candidate
    }

    /// Is this one of the automatic folders, as opposed to one somebody chose?
    public static func isDefaultLocation(_ folder: URL) -> Bool {
        let parent = folder.deletingLastPathComponent().pathComponents.suffix(2)
        return Array(parent) == [AppPaths.ownFolderName, "backups"]
    }

    private static func ownerFile(_ folder: URL) -> URL { folder.appendingPathComponent(".gilamonster-server") }

    static func owner(of folder: URL) -> UUID? {
        guard let text = try? String(contentsOf: ownerFile(folder), encoding: .utf8) else { return nil }
        return UUID(uuidString: text.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    /// Claims a folder for a server, so another server with the same name gets its own.
    public static func claim(_ folder: URL, for id: UUID) throws {
        try FileOps.ensureDir(folder)
        try FileOps.writeAtomic(id.uuidString, to: ownerFile(folder))
    }

    /// Why a backup folder can't be left out of the backup cleanly (K1023 review).
    enum Holding: Equatable {
        /// Its way down passes things that aren't backups, named here (a few at most).
        case others([String])
        /// The backup folder is itself a world.
        case world
        /// The backup folder itself holds things that aren't backups, named here.
        case holds([String])
        /// A folder on the way couldn't be read or its real path couldn't be found, so what it holds is unknown.
        case unreadable(String)
    }

    /// Where a backup folder sits among the server folder's top-level items (K1023 review).
    struct DestinationPlace: Equatable {
        /// Items that are the backup folder, or hold nothing but the way down to it and backup material. Left out of
        /// the backup, since they hold only backups.
        var leftOut: [String] = []
        /// Items that hold the backup folder next to anything else, or a backup folder that is itself a world.
        /// Leaving them out would drop server files; keeping them would copy the backup folder into itself. A backup
        /// refuses instead.
        var holding: [String] = []
        /// Why each item in `holding` is there.
        var why: [String: Holding] = [:]
        /// A path whose real location couldn't be found. Nothing can be said about the place, so a backup refuses.
        var unresolved: String?
        /// The backup folder is the server folder itself, links and letter case resolved. Its archives would land
        /// among the server's files and every whole-folder backup would hold the ones before it, so it refuses.
        var isServerFolder = false
    }

    /// Compares real paths, links resolved on both sides, so a top-level link to the backup folder, or a backup
    /// folder reached through a link to the server folder, is found the same as a plain one. Letter case and `..`
    /// come out as they are on disk.
    static func destinationPlace(_ items: [String], root: URL, destination: URL) -> DestinationPlace {
        var out = DestinationPlace()
        let dest = realParts(destination)
        if !dest.resolved { out.unresolved = destination.path }
        if dest.parts == realParts(root).parts { out.isServerFolder = true }
        for item in items {
            let held = realParts(root.appendingPathComponent(item))
            if !held.resolved, out.unresolved == nil { out.unresolved = root.appendingPathComponent(item).path }
            guard dest.parts.count >= held.parts.count, Array(dest.parts.prefix(held.parts.count)) == held.parts else { continue }
            if let why = whatElse(from: held.parts, to: dest.parts) {
                out.holding.append(item)
                out.why[item] = why
            } else {
                out.leftOut.append(item)
            }
        }
        return out
    }

    /// Top-level items to leave out because the backup is being written there and they hold only backups.
    static func withoutDestination(_ items: [String], root: URL, destination: URL) -> [String] {
        let place = destinationPlace(items, root: root, destination: destination)
        return items.filter { !place.leftOut.contains($0) }
    }

    // MARK: BlueMap's drawn maps (K1023 part F)

    /// The folders the map switch can leave out: BlueMap's drawn maps at its default place. Its settings
    /// (`plugins/BlueMap`) and the web app's own files beside the maps are always backed up. A map kept somewhere else
    /// isn't looked for, so it's backed up as usual.
    public static let mapTileFolders = ["bluemap/web/maps"]

    /// The map folders to leave out of `items`: none unless `on`, and only a folder under one of the items, which is
    /// a real folder all the way down (no links) with nothing in it that looks like a world. Anything unsure is kept.
    static func mapTilesToLeaveOut(_ root: URL, items: [String], on: Bool) -> [String] {
        guard on else { return [] }
        return mapTileFolders.filter { path in
            guard let first = path.split(separator: "/").first, items.contains(String(first)) else { return false }
            return TrialCopyPlan.whyKept(root, path) == nil
        }
    }

    /// `items` with the folders in `skips` taken out: an item holding one is listed a level at a time, so everything
    /// beside it still goes in. Paths only, so nothing in the server folder is touched. A folder that can't be listed
    /// is kept whole, and its skip is dropped from `leftOut`, which says only what really stays out.
    static func expanded(_ items: [String], leavingOut skips: [String], root: URL) -> (items: [String], leftOut: [String]) {
        guard !skips.isEmpty else { return (items, []) }
        var out: [String] = []
        var reached = Set<String>()
        func add(_ path: String) {
            if skips.contains(path) { reached.insert(path); return }
            guard skips.contains(where: { $0.hasPrefix(path + "/") }) else { out.append(path); return }
            guard DrillCopies.kind(root.appendingPathComponent(path)) == S_IFDIR,
                  let names = try? FileManager.default.contentsOfDirectory(atPath: root.appendingPathComponent(path).path)
            else { out.append(path); return }
            for name in names.sorted() { add(path + "/" + name) }
        }
        for item in items { add(item) }
        return (out, skips.filter { reached.contains($0) })
    }

    /// What a backup of `items` archives once the map switch is applied, and which map folders it leaves out.
    static func archived(_ items: [String], profile: ServerProfile, root: URL) -> (items: [String], leftOut: [String]) {
        expanded(items, leavingOut: mapTilesToLeaveOut(root, items: items, on: profile.backup.leavesOutMapTiles), root: root)
    }

    /// Why a backup into `destination` must not start, or nil. It refuses when the folder sits inside a server item
    /// next to anything that isn't a backup, is itself a world, or can't be read or resolved. Fails closed: the item
    /// is neither dropped nor copied into itself.
    static func nestedDestinationRefusal(_ items: [String], root: URL, destination: URL, lead: String = "The backup wasn't started", advice given: String? = nil) -> String? {
        let place = destinationPlace(items, root: root, destination: destination)
        let advice = given ?? "Choose a backup folder outside the server folder, or an empty folder of its own at the top of it."
        func shown(_ names: [String]) -> String { names.prefix(3).joined(separator: ", ") + (names.count > 3 ? " and \(names.count - 3) more" : "") }
        if let path = place.unresolved {
            return "\(lead): GilaMonster couldn't find where \(path) really is, so it can't tell whether the backup folder \(destination.path) is inside the server's files. \(advice)"
        }
        if place.isServerFolder {
            return "\(lead): the backup folder \(destination.path) is the server folder itself, so its backups would sit among the server's files and each whole-folder backup would hold the ones before it. \(advice)"
        }
        guard let item = place.holding.first else { return nil }
        switch place.why[item] ?? .others([]) {
        case .world:
            return "\(lead): the backup folder \(destination.path) is a world in the server folder (it holds level.dat or a region folder). \(advice)"
        case .unreadable(let path):
            return "\(lead): the backup folder \(destination.path) is in the server folder, and GilaMonster couldn't read \(path) to check it holds only backups. \(advice)"
        case .holds(let names):
            return "\(lead): the backup folder \(destination.path) is in the server folder and holds things that aren't GilaMonster backups (\(shown(names))). A backup would leave them out. \(advice)\(leftoverDrill(names, root: root, destination: destination))"
        case .others(let names):
            return "\(lead): the backup folder \(destination.path) is inside \(item) in the server folder, next to things that aren't backups (\(shown(names))). A backup would have to leave them out or copy the backup folder into itself. \(advice)\(leftoverDrill(names, root: root, destination: destination))"
        }
    }

    /// A test copy left in the backup folder without its mark refuses every backup until it's gone, so say what to do
    /// with it (K1023 fifth review). GilaMonster doesn't remove it itself: without the mark it can't tell it made it.
    /// Only for a folder with a drill copy's name and no mark beside it, found on disk in the backup folder or a
    /// folder on the way down to it; a stray file or another folder in there gets no hint (K1023 sixth review).
    private static func leftoverDrill(_ names: [String], root: URL, destination: URL) -> String {
        let prefix = DrillCopies.besideBackupsFolderName + "/"
        let top = root.standardizedFileURL.path
        for name in names.sorted() where name.hasPrefix(prefix) && DrillCopies.isDrillName(String(name.dropFirst(prefix.count))) {
            var base = destination.standardizedFileURL
            while base.path.hasPrefix(top + "/") {
                let copy = base.appendingPathComponent(name)
                var info = stat()
                if lstat(copy.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR, !FileOps.exists(DrillCopies.markURL(copy)) {
                    return " \(name) looks like a test copy left behind without its mark. If you don't need it, move it out of the backup folder or delete it, then try again."
                }
                base = base.deletingLastPathComponent()
            }
        }
        return ""
    }

    /// The path's parts with links, letter case and `..` resolved for the deepest part that exists, and the rest
    /// worked out as written (nothing there yet, so no links). `resolved` is false when realpath fails on a part
    /// that exists; the parts are then the path as written.
    /// For the checks only: a real path that fails to resolve can't be made on demand, so this stands in for one.
    nonisolated(unsafe) static var unresolvableStandIn: ((String) -> Bool)?

    private static func realParts(_ url: URL) -> (parts: [String], resolved: Bool) {
        let written = (url.path as NSString).pathComponents
        var cut = written.count
        while cut > 1, !FileOps.exists(URL(fileURLWithPath: NSString.path(withComponents: Array(written.prefix(cut))))) { cut -= 1 }
        let existing = NSString.path(withComponents: Array(written.prefix(cut)))
        if unresolvableStandIn?(existing) == true { return ((url.standardizedFileURL.path as NSString).pathComponents, false) }
        var resolved = true
        var parts = existing.withCString { p -> [String] in
            guard let r = realpath(p, nil) else { resolved = false; return (existing as NSString).pathComponents }
            defer { free(r) }
            return (String(cString: r) as NSString).pathComponents
        }
        for part in written.dropFirst(cut) {
            if part == "." || part.isEmpty { continue }
            if part == ".." { if parts.count > 1 { parts.removeLast() }; continue }
            parts.append(part)
        }
        if !resolved { parts = (url.standardizedFileURL.path as NSString).pathComponents }
        return (parts, resolved)
    }

    /// What else is met walking from `start` down to `end`, or nil when every folder on the way holds nothing but
    /// the next step and backup material, and `end` itself isn't a world. A folder that can't be read counts as
    /// unknown, never as empty.
    private static func whatElse(from start: [String], to end: [String]) -> Holding? {
        func url(_ parts: [String]) -> URL { URL(fileURLWithPath: NSString.path(withComponents: parts), isDirectory: true) }
        let destination = url(end)
        if FileOps.exists(destination.appendingPathComponent("level.dat")) || FileOps.isDirectory(destination.appendingPathComponent("region")) { return .world }
        var depth = start.count
        while depth < end.count {
            let here = url(Array(end.prefix(depth)))
            let next = end[depth]
            guard let children = try? FileOps.listing(here) else { return .unreadable(here.path) }
            let claimed = owner(of: here) != nil
            var others: [String] = []
            for child in children where child.lastPathComponent != next {
                switch backupMaterial(child, inClaimed: claimed) {
                case .yes: continue
                case .unreadable(let path): return .unreadable(path)
                case .no(let name): others.append(name)
                }
            }
            if !others.isEmpty { return .others(others.sorted()) }
            depth += 1
        }
        // The backup folder's own contents are left out with it, so they must be backups too: a folder of worlds or
        // plugins picked as the backup folder refuses (K1023 third review). A folder not made yet holds nothing.
        guard let inside = try? FileOps.listing(destination) else { return .unreadable(destination.path) }
        var held: [String] = []
        for child in inside {
            switch backupMaterial(child, inClaimed: true) {
            case .yes: continue
            case .unreadable(let path): return .unreadable(path)
            case .no(let name): held.append(name)
            }
        }
        return held.isEmpty ? nil : .holds(held.sorted())
    }

    /// A name GilaMonster gives its archives: `yyyy-MM-dd_HH-mm-ss_<trigger>`, maybe with `-<n>`, then `.tar.gz`,
    /// `.partial` or `.tar.gz.part`. A downloaded or hand-made archive has another name, so it isn't taken for a
    /// backup and left out (K1023 third review).
    static func isStampedArchive(_ name: String) -> Bool {
        name.range(of: #"^[0-9]{4}-[0-9]{2}-[0-9]{2}_[0-9]{2}-[0-9]{2}-[0-9]{2}_[A-Za-z0-9-]+\.(tar\.gz|partial|tar\.gz\.part)$"#, options: .regularExpression) != nil
    }

    private enum Material: Equatable { case yes, no(String), unreadable(String) }

    /// Is this something GilaMonster's backups put there? Archives and partial archives with GilaMonster's names,
    /// sidecars next to their archive, the claim file, .DS_Store, and folders that are claimed backup folders, or a claimed folder's Shelf
    /// or MergedPlayers, holding only the same. Links count as other things, and anything holding level.dat or a
    /// region folder is never backup material.
    private static func backupMaterial(_ item: URL, inClaimed: Bool) -> Material {
        let name = item.lastPathComponent
        if name == ".DS_Store" { return .yes }
        var info = stat()
        guard lstat(item.path, &info) == 0 else { return .unreadable(item.path) }
        let kind = info.st_mode & S_IFMT
        if kind == S_IFLNK { return .no(name) }
        if kind == S_IFREG {
            if name == ".gilamonster-server" || isStampedArchive(name) { return .yes }
            if name.hasSuffix(".json") {
                let base = item.deletingPathExtension().lastPathComponent
                let parent = item.deletingLastPathComponent()
                for archive in [base + ".tar.gz", base + ".partial"] where isStampedArchive(archive) && FileOps.exists(parent.appendingPathComponent(archive)) { return .yes }
            }
            return .no(name)
        }
        guard kind == S_IFDIR else { return .no(name) }
        if name == "level.dat" || name == "region" { return .no(name) }
        let claimed = owner(of: item) != nil
        // GilaMonster's own folders in a backup folder (K1023 fourth review): MergedPlayers (mergePlayers),
        // PlayerSnapshots (Players.folder, taken on every leave) and CleanedUp (Maintenance.holdingArea). CleanedUp
        // holds server files the owner moved out with Clean Up on purpose, plugin jars and old configs included, so
        // those are fine to leave out; a world moved there (an unmanaged world folder can be) refuses, like any world.
        if inClaimed, ["MergedPlayers", "PlayerSnapshots", "CleanedUp"].contains(name) { return holdsNoWorld(item) }
        if inClaimed, name == DrillCopies.besideBackupsFolderName { return drillCopiesOnly(item) }
        guard claimed || (inClaimed && name == "Shelf") else { return .no(name) }
        guard let children = try? FileOps.listing(item) else { return .unreadable(item.path) }
        for child in children {
            switch backupMaterial(child, inClaimed: claimed) {
            case .yes: continue
            case .unreadable(let path): return .unreadable(path)
            case .no: return .no(name)
            }
        }
        return .yes
    }

    /// The folder drills unpack into beside a backup (`.test-copies`). Each copy is an unpacked backup, a world
    /// included, and is removed when the drill ends or at the next launch, so leaving it out loses nothing. Backup
    /// material only when everything in it is a drill copy with its mark file beside it, or a mark file; anything
    /// else in there refuses.
    private static func drillCopiesOnly(_ folder: URL) -> Material {
        guard let children = try? FileOps.listing(folder) else { return .unreadable(folder.path) }
        let names = Set(children.map(\.lastPathComponent))
        for child in children {
            let name = child.lastPathComponent
            if name == ".DS_Store" { continue }
            var info = stat()
            guard lstat(child.path, &info) == 0 else { return .unreadable(child.path) }
            let kind = info.st_mode & S_IFMT
            if kind == S_IFREG, name.hasSuffix(DrillCopies.markSuffix) { continue }
            // The same name rule the sweep uses (DrillCopies.isMarkedCopy), so the two agree on what's a drill copy.
            if kind == S_IFDIR, DrillCopies.isDrillName(name), names.contains(name + DrillCopies.markSuffix) { continue }
            return .no("\(folder.lastPathComponent)/\(name)")
        }
        return .yes
    }

    /// GilaMonster's copies of player files, or files moved out by Clean Up: backup material as long as nothing in it is a world.
    private static func holdsNoWorld(_ folder: URL) -> Material {
        var failed: String?
        guard let walk = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil, options: [],
                                                        errorHandler: { url, _ in failed = url.path; return false }) else { return .unreadable(folder.path) }
        for case let url as URL in walk where url.lastPathComponent == "level.dat" || url.lastPathComponent == "region" { return .no(folder.lastPathComponent) }
        if let failed { return .unreadable(failed) }
        return .yes
    }

    /// Worlds are any top-level folder containing `level.dat`, so extra world plugins are covered too.
    public static func worldFolders(_ root: URL) -> [String] {
        // Folia has no level.dat until it stops, so the region folder counts too.
        FileOps.children(root).filter {
            FileOps.exists($0.appendingPathComponent("level.dat")) || FileOps.isDirectory($0.appendingPathComponent("region"))
        }.map(\.lastPathComponent).sorted()
    }

    /// A whole-folder backup is everything needed to run as it was, offline if need be: jars, libraries and
    /// caches included. Only GilaMonster's own bookkeeping stays out, because a restore shouldn't rewind that.
    static let skippedTopLevel: Set<String> = [".gilamonster", ".DS_Store"]

    public static func items(_ root: URL, scope: BackupScope) -> [String] {
        let worlds = worldFolders(root)
        switch scope {
        case .worlds:
            return worlds
        case .standard:
            let settings = FileOps.children(root).map(\.lastPathComponent).filter {
                let ext = ($0 as NSString).pathExtension.lowercased()
                return ["properties", "yml", "yaml", "json", "txt", "toml"].contains(ext)
            }
            return (worlds + settings + ["config", "plugins"].filter { FileOps.exists(root.appendingPathComponent($0)) }).sorted()
        case .everything:
            return FileOps.children(root).map(\.lastPathComponent).filter { !skippedTopLevel.contains($0) && !SavePauseLock.isOwnFile($0) }.sorted()
        }
    }

    static func stamp(_ date: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd_HH-mm-ss"
        return f.string(from: date)
    }

    /// Holds shelved upgrades. Being a subfolder keeps them out of listings and retention entirely.
    public static func shelf(_ profile: ServerProfile) -> URL {
        destination(profile).appendingPathComponent("Shelf", isDirectory: true)
    }

    /// Proves an archive can actually bring these worlds back: it exists, every byte decompresses
    /// (gzip checks its own CRC), and each world's `level.dat` is listed inside.
    public static func verify(_ record: BackupRecord, in folder: URL, expectingWorlds worlds: [String]) async throws {
        let archive = folder.appendingPathComponent(record.fileName)
        guard FileOps.exists(archive), FileOps.size(archive) > 0 else {
            throw AppError("The backup \(record.fileName) is missing from \(folder.path).")
        }
        let listing = try await Tool.run("/usr/bin/tar", ["-tzf", archive.path])
        guard listing.ok else { throw AppError("The backup \(record.fileName) is damaged and can't be read.") }
        let entries = Set(listing.out.split(whereSeparator: \.isNewline).map(String.init))
        for world in worlds where !entries.contains("\(world)/level.dat") && !entries.contains("\(world)/region/") {
            throw AppError("The backup \(record.fileName) doesn't contain the world \(world).")
        }
    }

    // MARK: Backups being written

    /// Each tar writing a backup now, and its partial file, so Quit can stop it and leave nothing behind (D213).
    public struct Job: Sendable {
        var process: Process?
        public var partial: URL
        public var server: String = ""
        public var started: Date = Date()
        /// About how big the finished backup will be, for progress. Zero when there's nothing to go by.
        public var expected: Int64 = 0
    }
    final class InFlight: @unchecked Sendable {
        let lock = NSLock()
        var jobs: [UUID: Job] = [:]
        func with<T>(_ body: (inout [UUID: Job]) -> T) -> T { lock.lock(); defer { lock.unlock() }; return body(&jobs) }
    }

    /// The backups being written now, with how far each has got, for the quit question (D215).
    public static func running() -> [BackupProgress] {
        inFlight.with { Array($0.values) }.map {
            BackupProgress(server: $0.server, written: FileOps.size($0.partial), expected: $0.expected, started: $0.started)
        }.sorted { $0.started < $1.started }
    }
    static let inFlight = InFlight()

    /// Whether any backup is being written now.
    public static var writing: Bool { inFlight.with { !$0.isEmpty } }

    /// Stops every backup being written and removes its partial file. For Quit: a backup cut short can't be resumed,
    /// and a partial left behind takes space (one was 47 GB, 2026-11-15). Waits up to `wait` seconds for tar to stop.
    @discardableResult
    public static func cancelInFlight(wait: TimeInterval = 5) -> [URL] {
        // A backup still cloning its files has no tar yet: its copy stops too (K923).
        BackupClones.stopCopies()
        let jobs = inFlight.with { j -> [Job] in let all = Array(j.values); j = [:]; return all }
        for job in jobs { job.process?.terminate() }
        let deadline = Date().addingTimeInterval(wait)
        for job in jobs {
            while job.process?.isRunning == true, Date() < deadline { Thread.sleep(forTimeInterval: 0.1) }
            if job.process?.isRunning == true { kill(job.process!.processIdentifier, SIGKILL); job.process?.waitUntilExit() }
            try? FileManager.default.removeItem(at: job.partial)
        }
        return jobs.map(\.partial)
    }

    public static func create(_ profile: ServerProfile, root: URL, trigger: String, scope: BackupScope? = nil, into folder: URL? = nil,
                              alsoStopIf: (@Sendable () -> String?)? = nil, expected: Int64 = 0, note: String? = nil,
                              needed knownNeeded: Int64? = nil, mapTiles: MapTilesChoice = .asSet) async throws -> BackupRecord {
        let scope = scope ?? profile.backup.scope
        let dest = folder ?? destination(profile)
        let all = items(root, scope: scope)
        // A backup folder inside a server item that holds more than backups is refused, never dropped or copied into itself.
        if let why = nestedDestinationRefusal(all, root: root, destination: dest) { throw AppError(why) }
        let whole = withoutDestination(all, root: root, destination: dest)
        // BlueMap's drawn maps, when the server's switch is on (K1023 part F). Worked out here from the paths, so the
        // rule holds whoever calls; the live files are only read.
        let mapTilesLeftOut: [String]
        let items: [String]
        switch mapTiles {
        case .asSet: (items, mapTilesLeftOut) = archived(whole, profile: profile, root: root)
        case .keep: (items, mapTilesLeftOut) = (whole, [])
        case .leftOutByClone(let paths): (items, mapTilesLeftOut) = (whole, paths.filter { mapTileFolders.contains($0) })
        }
        guard !items.isEmpty else {
            throw AppError(scope == .worlds ? "There's no world to back up yet. Start the server once first." : "There's nothing to back up yet.")
        }
        // A drive that isn't plugged in has no folder to write to. Making one would fill the Mac's own disk instead.
        guard DriveCheck.isConnected(dest) else {
            throw AppError("The backup wasn't started: \(DriveCheck.name(dest)) isn't connected, and nothing was written to the Mac's own disk instead.")
        }
        do { try FileOps.ensureDir(dest) } catch {
            throw AppError("Can't write to the backup folder \(dest.path). If it's on an external drive, check it's connected.")
        }
        // A compressed backup can't exceed the source by much; require the full size to be safe. A caller that sized
        // the live files already passes that, so a clone of hundreds of thousands of files isn't walked twice (K1023).
        let needed = knownNeeded ?? items.reduce(Int64(0)) { $0 + FileOps.directorySize(root.appendingPathComponent($1).resolvingSymlinksInPath()) }
        // Fails closed, before anything is written: the disk keeps its floor free afterwards (2026-11-14).
        let room = (DiskGuard.standIn ?? DiskGuard.space)(dest)
        if let why = DiskGuard.refusal(free: room.free, capacity: room.capacity, needed: needed) {
            throw AppError("The backup wasn't started. \(why)")
        }

        let date = Date()
        // Two backups in the same second must never share a name: the second would replace the first.
        var base = "\(stamp(date))_\(trigger)"
        var attempt = 2
        while FileOps.exists(dest.appendingPathComponent(base + ".tar.gz")) {
            base = "\(stamp(date))_\(trigger)-\(attempt)"
            attempt += 1
        }
        let archive = dest.appendingPathComponent(base + ".tar.gz")
        let partial = dest.appendingPathComponent(base + ".partial")
        let job = UUID()
        inFlight.with { $0[job] = Job(process: nil, partial: partial, server: profile.name, started: Date(), expected: expected) }
        defer {
            inFlight.with { $0[job] = nil }
            try? FileManager.default.removeItem(at: partial)
        }

        // -H: a linked world folder goes in as its contents, not as a link to somewhere that might be gone later.
        var args = ["-czHf", partial.path, "--exclude", "session.lock", "--exclude", ".DS_Store"]
        args += ["-C", root.path] + items
        // And while it runs: if the disk drops under the in-flight floor anyway, tar stops and the partial file goes.
        // And the drive's backup cap, counting this partial file as it grows (D213).
        let diskWatch = DiskGuard.watch(dest)
        let stopIf: @Sendable () -> String? = { diskWatch() ?? alsoStopIf?() }
        let result = try await Tool.run("/usr/bin/tar", args, stopIf: stopIf, onStart: { process in
            inFlight.with { $0[job]?.process = process }
        })
        if let stopped = result.stoppedBecause { throw AppError("The backup was stopped part way and its partial file removed. \(stopped)") }
        var warning: String?
        // tar stores a link as a link, so what it points at isn't in the backup. Better said than found out later.
        let linked = items.filter { (try? FileManager.default.destinationOfSymbolicLink(atPath: root.appendingPathComponent($0).path)) != nil }
        if !linked.isEmpty { warning = "\(linked.joined(separator: ", ")) \(linked.count == 1 ? "is a link" : "are links") to a folder elsewhere. The contents are in this backup, and restoring puts them inside the server folder, leaving the original location alone." }
        if !result.ok {
            // Files changing mid-read make tar complain. If the archive reads back whole, it's usable.
            let verify = try await Tool.run("/usr/bin/tar", ["-tzf", partial.path])
            guard verify.ok else { throw AppError("The backup failed: \(result.err.prefix(300))") }
            warning = [warning, "Some files changed while being copied."].compactMap { $0 }.joined(separator: " ")
        }
        if let note { warning = [warning, note].compactMap { $0 }.joined(separator: " ") }
        try FileOps.move(partial, to: archive)
        let record = BackupRecord(
            fileName: archive.lastPathComponent, date: date, size: FileOps.size(archive), scope: scope, trigger: trigger,
            software: profile.software.label, mcVersion: profile.software.mcVersion, serverName: profile.name, warning: warning,
            softwareState: profile.software, launch: profile.launch, mapTilesLeftOut: mapTilesLeftOut.isEmpty ? nil : mapTilesLeftOut)
        try JSONStore.save(record, to: sidecar(for: archive))
        return record
    }

    /// The cheap checks `create` makes before it writes, made by a backup before it clones or pauses anything, so a
    /// backup that can't be written is refused while the server is untouched (K1023). `freed` is what the drive cap's
    /// plan will remove first. Gives the refusal, or nil.
    public static func preflight(_ dest: URL, needed: Int64, freed: Int64 = 0) -> String? {
        guard DriveCheck.isConnected(dest) else {
            return "The backup wasn't started: \(DriveCheck.name(dest)) isn't connected, and nothing was written to the Mac's own disk instead."
        }
        let room = (DiskGuard.standIn ?? DiskGuard.space)(dest)
        if let why = DiskGuard.refusal(free: room.free.map { $0 + max(0, freed) }, capacity: room.capacity, needed: needed) {
            return "The backup wasn't started. \(why)"
        }
        return nil
    }

    static func sidecar(for archive: URL) -> URL {
        archive.deletingPathExtension().deletingPathExtension().appendingPathExtension("json")
    }

    public static func list(_ profile: ServerProfile, in folder: URL? = nil) -> [BackupRecord] {
        let dest = folder ?? destination(profile)
        let decoder = JSONStore.decoder
        return FileOps.children(dest).filter { $0.lastPathComponent.hasSuffix(".tar.gz") }.compactMap { archive in
            guard let data = try? Data(contentsOf: sidecar(for: archive)), var record = try? decoder.decode(BackupRecord.self, from: data) else { return nil }
            record.location = dest.path
            return record
        }.sorted { $0.date > $1.date }
    }

    /// Every backup this server has, in its own folder and in each storage target that's connected now.
    /// One found in two places is listed once, from the first.
    public static func listAll(_ profile: ServerProfile) -> [BackupRecord] {
        var seen = Set<String>()
        var out: [BackupRecord] = []
        for folder in [destination(profile)] + profile.backup.smart.targets.map({ targetFolder($0, for: profile) }) + fallbackFolders(profile) {
            // Only a folder this server claimed: another server's backups are never shown or touched here.
            if folder != destination(profile), owner(of: folder) != profile.id { continue }
            for r in list(profile, in: folder) where seen.insert(r.fileName).inserted { out.append(r) }
        }
        return out.sorted { $0.date > $1.date }
    }

    /// This server's folder for fallback backups, when it has the drive-only rule.
    public static func fallbackFolders(_ profile: ServerProfile) -> [URL] {
        profile.backup.fallback.map { [targetFolder($0.path, for: profile)] } ?? []
    }

    /// Every folder this server keeps backups in: the backup folder, each smart target's folder, the fallback and
    /// the mirror. A restore protects them all (K1023 seventh review).
    public static func allFolders(_ profile: ServerProfile) -> [URL] {
        var out = [destination(profile)] + profile.backup.smart.targets.map { targetFolder($0, for: profile) } + fallbackFolders(profile)
        if let m = profile.backup.mirror, !m.isEmpty { out.append(URL(fileURLWithPath: m, isDirectory: true)) }
        return out
    }

    /// The closing words of a restore refusal. True from a plain restore or a rollback, where nothing has changed
    /// yet; a rename or merge that stopped part-way has already changed files, so `partWay` takes it out and says
    /// what is true there (K1023 seventh review).
    public static let untouchedNote = "The server's files weren't touched."

    /// Names as APFS compares them: letter case and Unicode normalization ignored, so an archive's `Backups` is the
    /// live `backups` (K1023 seventh review).
    static func folded(_ name: String) -> String {
        name.precomposedStringWithCanonicalMapping.folding(options: .caseInsensitive, locale: nil)
    }

    /// Where a record's archive is: the folder it was listed from, or the server's own folder.
    public static func folder(of record: BackupRecord, profile: ServerProfile) -> URL {
        record.location.map { URL(fileURLWithPath: $0, isDirectory: true) } ?? destination(profile)
    }

    public static func setPinned(_ record: BackupRecord, pinned: Bool, profile: ServerProfile, in folder: URL? = nil) throws {
        var updated = record
        updated.pinned = pinned
        updated.location = nil
        try JSONStore.save(updated, to: sidecar(for: (folder ?? Self.folder(of: record, profile: profile)).appendingPathComponent(record.fileName)))
    }

    /// Writes a record's sidecar again after the backup was made, the way pinning does: a note found later (K943).
    static func rewriteSidecar(_ record: BackupRecord, in folder: URL) throws {
        var updated = record
        updated.location = nil
        try JSONStore.save(updated, to: sidecar(for: folder.appendingPathComponent(record.fileName)))
    }

    public static func delete(_ record: BackupRecord, profile: ServerProfile, in folder: URL? = nil) throws {
        let archive = (folder ?? Self.folder(of: record, profile: profile)).appendingPathComponent(record.fileName)
        try FileManager.default.removeItem(at: archive)
        try? FileManager.default.removeItem(at: sidecar(for: archive))
    }

    // MARK: A second location

    /// Copies a finished backup to a second place, then checks the copy reads as the same file.
    /// Anything that goes wrong here leaves the original alone: it's an extra copy, never the only one.
    public static func mirror(_ record: BackupRecord, profile: ServerProfile, to folder: URL) async throws {
        let source = destination(profile).appendingPathComponent(record.fileName)
        guard FileOps.exists(source) else { throw AppError("That backup isn't where it should be.") }
        let target = folder.appendingPathComponent(record.fileName)
        // Names can come round again within a second, so the same name and size don't prove it's the same backup.
        if FileOps.exists(target), FileOps.size(target) == record.size {
            let same = try await Task.detached(priority: .utility) { try Hashing.digests(of: source).sha1 == Hashing.digests(of: target).sha1 }.value
            if same { return }
        }
        do { try FileOps.ensureDir(folder) } catch {
            throw AppError("Can't write to \(folder.path). If it's on another drive, check it's connected.")
        }
        let room = (DiskGuard.standIn ?? DiskGuard.space)(folder)
        if let why = DiskGuard.refusal(free: room.free, capacity: room.capacity, needed: record.size) {
            throw AppError("Not copied to \(folder.path). \(why)")
        }
        let part = folder.appendingPathComponent(record.fileName + ".part")
        try? FileManager.default.removeItem(at: part)
        defer { try? FileManager.default.removeItem(at: part) }
        // Off the main thread, because a big backup over a slow drive takes a while.
        try await Task.detached(priority: .utility) { try FileManager.default.copyItem(at: source, to: part) }.value
        let (original, copy) = try await Task.detached(priority: .utility) { (try Hashing.digests(of: source).sha1, try Hashing.digests(of: part).sha1) }.value
        guard original == copy else { throw AppError("The copy at \(folder.path) didn't match, so it was discarded.") }
        try FileOps.move(part, to: target)
        try JSONStore.save(record, to: sidecar(for: target))
    }

    /// The same retention as the main folder, so a second location doesn't grow forever.
    @discardableResult
    public static func pruneMirror(_ profile: ServerProfile, folder: URL, protecting: String? = nil) -> [BackupRecord] {
        let doomed = prunable(list(profile, in: folder), keepLast: max(1, profile.backup.keepLast), keepDays: profile.backup.keepDays, protecting: protecting)
        for record in doomed { try? delete(record, profile: profile, in: folder) }
        return doomed
    }

    /// Backups only the second location still has, such as after the main drive failed.
    public static func onlyInMirror(_ profile: ServerProfile, folder: URL) -> [BackupRecord] {
        let here = Set(list(profile).map(\.fileName))
        return list(profile, in: folder).filter { !here.contains($0.fileName) }
    }

    public static func copyBack(_ record: BackupRecord, profile: ServerProfile, from folder: URL) async throws {
        let dest = destination(profile)
        try FileOps.ensureDir(dest)
        let source = folder.appendingPathComponent(record.fileName)
        let part = dest.appendingPathComponent(record.fileName + ".part")
        try? FileManager.default.removeItem(at: part)
        defer { try? FileManager.default.removeItem(at: part) }
        try await Task.detached(priority: .utility) { try FileManager.default.copyItem(at: source, to: part) }.value
        let listing = try await Tool.run("/usr/bin/tar", ["-tzf", part.path])
        guard listing.ok else { throw AppError("That copy can't be read, so it wasn't brought back.") }
        try FileOps.move(part, to: dest.appendingPathComponent(record.fileName))
        try JSONStore.save(record, to: sidecar(for: dest.appendingPathComponent(record.fileName)))
    }

    /// Safety copies from before a restore are pinned so they outlast retention, but they're whole backups,
    /// so repeated restores could fill a disk. Only the most recent few stay pinned, and the rest go back to normal retention.
    public static func trimSafetyCopies(_ profile: ServerProfile, keep: Int = 3) {
        let safety = list(profile).filter { $0.trigger == "before-restore" && $0.pinned }.sorted { $0.date > $1.date }
        for old in safety.dropFirst(keep) { try? setPinned(old, pinned: false, profile: profile) }
    }

    /// Which backups the retention policy would remove. Pinned ones never are, and don't use up the "keep the latest" count.
    public static func prunable(_ records: [BackupRecord], keepLast: Int, keepDays: Int, now: Date = Date(), protecting: String? = nil) -> [BackupRecord] {
        // Dates are stored to the second, so the name settles a tie: same-second backups get a higher suffix.
        func attempt(_ name: String) -> Int {
            let base = name.replacingOccurrences(of: ".tar.gz", with: "")
            return base.split(separator: "-").last.flatMap { Int($0) } ?? 1
        }
        let sorted = records.sorted { $0.date == $1.date ? attempt($0.fileName) > attempt($1.fileName) : $0.date > $1.date }
        let cutoff = now.addingTimeInterval(-Double(keepDays) * 86_400)
        var kept = 0
        return sorted.compactMap { record in
            if record.pinned { return nil }
            kept += 1
            if record.fileName == protecting { return nil }
            if kept <= keepLast { return nil }
            if keepDays > 0, record.date >= cutoff { return nil }
            return record
        }
    }

    /// `protecting` is a backup that's just been made, which must never be what gets removed.
    @discardableResult
    public static func prune(_ profile: ServerProfile, protecting: String? = nil) -> [BackupRecord] {
        let doomed = prunable(list(profile), keepLast: max(1, profile.backup.keepLast), keepDays: profile.backup.keepDays, protecting: protecting)
        for record in doomed { try? delete(record, profile: profile) }
        return doomed
    }

    /// A folder a restore involves, and what to call it in a refusal, with advice that works for that kind of folder
    /// (K1023 eighth review).
    enum PlaceKind: Equatable {
        case backupFolder, storage, mirror, shelf, readFolder, leftBehind
        /// The fallback folder, with the drive named in the switch that turns it off ("Back up only to <drive>").
        case fallback(drive: String)
        var name: String {
            switch self {
            case .backupFolder: "the backup folder"
            case .storage: "the storage folder"
            case .fallback: "the fallback backup folder"
            case .mirror: "the second location (Also copy to)"
            case .shelf: "the Shelf"
            case .readFolder: "the folder this backup is read from"
            case .leftBehind: "GilaMonster backups"
            }
        }
        var advice: String {
            switch self {
            case .backupFolder, .shelf: "Move the backups to a folder outside the server folder, choose it as the backup folder, and restore from there."
            case .storage: "Remove that folder from Storage on the Backups page, or add one outside the server folder instead, then try again."
            case .fallback(let drive): "Turn off Back up only to \(drive) on the Backups page, then try again."
            case .mirror: "On the Backups page, choose Stop next to Also copy to, or choose a folder outside the server folder, then try again."
            case .readFolder: "Move the backup and its .json file to a folder outside the server folder, choose that folder as the backup folder, and restore it from the Backups list."
            // Said of any folder, a world or plugins included, so it never tells the owner to move server files out
            // (K1023 ninth review).
            case .leftBehind: "Move those backups (a folder with a .gilamonster-server file in it, or .tar.gz files with GilaMonster's dated names and their .json files) to a folder outside the server folder, then try again."
            }
        }
    }

    /// What a restore must leave alone, worked out before anything is read or moved. Names are folded (`folded`).
    struct RestoreGuard {
        /// Top-level items that hold only backups: never moved aside, and an archive's copy of them isn't put back.
        var leftOut: Set<String> = []
        /// Top-level items that hold backups next to other things: never moved aside, and an archive with its own copy
        /// refuses, with the kind of folder that put it here.
        var holding: [String: PlaceKind] = [:]
        /// Top-level folders that couldn't be read to check for backups, with the refusal for each. Only refused when the
        /// archive has its own copy, since a worlds, settings and plugins restore moves nothing else (K1023 ninth review).
        var unreadable: [String: String] = [:]
    }

    /// Every folder a restore involves, in the order a refusal names them: where it reads from, every folder this
    /// server keeps backups in, the Shelf and the archive's own folder (K1023 seventh and eighth reviews).
    static func restorePlaces(_ profile: ServerProfile, archiveFolder: URL, from folder: URL?) -> [(url: URL, kind: PlaceKind)] {
        let dest = destination(profile)
        let shelfFolder = shelf(profile).standardizedFileURL
        // Resume reads from the Shelf, so its refusals name the Shelf, with the Shelf's advice (K1023 ninth review).
        func readKind(_ url: URL) -> PlaceKind {
            url.standardizedFileURL == shelfFolder ? .shelf : url.standardizedFileURL == dest.standardizedFileURL ? .backupFolder : .readFolder
        }
        var out: [(url: URL, kind: PlaceKind)] = [(folder ?? dest, readKind(folder ?? dest)), (dest, .backupFolder)]
        out += profile.backup.smart.targets.map { (targetFolder($0, for: profile), .storage) }
        out += fallbackFolders(profile).map { ($0, .fallback(drive: DriveCheck.name(dest))) }
        if let m = profile.backup.mirror, !m.isEmpty { out.append((URL(fileURLWithPath: m, isDirectory: true), .mirror)) }
        out += [(shelf(profile), .shelf), (archiveFolder, readKind(archiveFolder))]
        return out
    }

    /// What a top-level folder holds, for folders of backups the settings no longer name. `.tooLarge` is a folder
    /// too deep or too big to finish checking, which counts as unknown, never as clean.
    enum LeftBehind: Equatable { case onlyBackups, withOthers, unreadable(String), tooLarge(String) }

    /// How far the left-behind walk goes before it stops and refuses: 32 folders below the top-level item, and
    /// 250,000 names in all under it. A normal server's plugins, libraries and versions folders hold a few thousand
    /// names, and the walk reads names only (no file is opened, apart from a claim file), so it takes well under a
    /// second there. A render folder of map tiles can pass the name bound, and then a restore that would move it
    /// refuses (K1023 tenth review). Lowered only by the checks.
    nonisolated(unsafe) static var leftBehindLimits = (depth: 32, names: 250_000)

    /// Makes `entries` see a read error on the folders it names, before any entry, as a failing disk would. Set only by
    /// the checks.
    nonisolated(unsafe) static var readErrorStandIn: ((String) -> Bool)?

    /// One folder's entries by name and kind, read with `readdir`, without opening or following anything. Nil when
    /// it can't be read, including a listing cut short by an error: `readdir` returns nil both at the end and on an
    /// error, told apart only by errno, and a shortened list would hide backups (K1023 eleventh review).
    private static func entries(_ path: String) -> [(name: String, kind: mode_t)]? {
        guard let dir = opendir(path) else { return nil }
        var out: [(name: String, kind: mode_t)] = []
        let failAt = readErrorStandIn?(path) == true
        while true {
            errno = 0
            let next: UnsafeMutablePointer<dirent>?
            if failAt { errno = EIO; next = nil } else { next = readdir(dir) }
            guard let ent = next else {
                let failed = errno != 0
                if closedir(dir) != 0 || failed { return nil }
                return out
            }
            var copy = ent.pointee
            let name = withUnsafePointer(to: &copy.d_name) { String(cString: UnsafeRawPointer($0).assumingMemoryBound(to: CChar.self)) }
            if name == "." || name == ".." { continue }
            var kind: mode_t
            switch Int32(copy.d_type) {
            case DT_DIR: kind = S_IFDIR
            case DT_REG: kind = S_IFREG
            case DT_LNK: kind = S_IFLNK
            default:
                var info = stat()
                guard lstat(path + "/" + name, &info) == 0 else { closedir(dir); return nil }
                kind = info.st_mode & S_IFMT
            }
            out.append((name, kind))
        }
    }

    /// Does this top-level item hold GilaMonster backups whatever the settings say now: a server's claim, or at least
    /// one GilaMonster archive, anywhere inside it? A backup folder, storage folder or mirror the owner moved away
    /// from is still full of backups, and a restore must not move it aside or put an old copy in its place (K1023
    /// eighth review). The folder picked for a storage target or a mirror can be any folder, so the claimed
    /// `<picked>/<server>` or the mirror's `<picked>/<server folder name>` can sit at any depth: the walk goes all the
    /// way down, without following links, inside `leftBehindLimits` (tenth review). A world (a folder holding
    /// level.dat or a region folder) is checked itself and one level in, then not descended further; it holds other
    /// files either way. Nil when it holds no backups; a folder that can't be read is `.unreadable`, and one past the
    /// limits `.tooLarge`, never taken as empty.
    static func backupsLeftBehind(_ item: URL) -> LeftBehind? {
        var info = stat()
        guard lstat(item.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR else { return nil }
        let limits = leftBehindLimits
        var names = 0
        var found = false
        var others = false
        enum Stop: Error { case unreadable(String), tooLarge(String) }

        func list(_ path: String) throws -> [(name: String, kind: mode_t)] {
            guard let got = entries(path) else { throw Stop.unreadable(path) }
            names += got.count
            if names > limits.names { throw Stop.tooLarge("GilaMonster stopped checking \(item.path) for backups after \(limits.names) files and folders, so it can't tell whether backups are kept in it.") }
            return got
        }
        func isArchive(_ e: (name: String, kind: mode_t)) -> Bool { e.kind == S_IFREG && isStampedArchive(e.name) }
        func isClaimed(_ path: String, _ here: [(name: String, kind: mode_t)]) -> Bool {
            here.contains { $0.name == ".gilamonster-server" } && owner(of: URL(fileURLWithPath: path, isDirectory: true)) != nil
        }

        // Walks one folder: `found` for a claim or an archive, `others` for anything that isn't backup material.
        // Stops early once both are known.
        func walk(_ path: String, depth: Int) throws {
            if found && others { return }
            let here = try list(path)
            let claimed = isClaimed(path, here)
            if claimed || here.contains(where: isArchive) { found = true }
            if here.contains(where: { $0.name == "level.dat" || ($0.name == "region" && $0.kind == S_IFDIR) }) {
                // A world: its own entries and the folders directly inside it are checked, then no deeper.
                others = true
                for sub in here where !found && sub.kind == S_IFDIR {
                    let subPath = path + "/" + sub.name
                    let inner = try list(subPath)
                    if inner.contains(where: isArchive) || isClaimed(subPath, inner) { found = true }
                }
                return
            }
            for e in here {
                if found && others { return }
                let childPath = path + "/" + e.name
                if claimed {
                    // Inside a claimed folder the existing rules decide what's backup material.
                    switch backupMaterial(URL(fileURLWithPath: childPath), inClaimed: true) {
                    case .yes: break
                    case .no: others = true
                    case .unreadable(let p): throw Stop.unreadable(p)
                    }
                    continue
                }
                switch e.kind {
                case S_IFDIR:
                    if depth + 1 > limits.depth { throw Stop.tooLarge("GilaMonster stopped checking \(item.path) for backups more than \(limits.depth) folders down, so it can't tell whether backups are kept in it.") }
                    try walk(childPath, depth: depth + 1)
                case S_IFREG:
                    if e.name == ".DS_Store" || e.name == ".gilamonster-server" || isStampedArchive(e.name) { continue }
                    if e.name.hasSuffix(".json") {
                        let base = String(e.name.dropLast(5))
                        if [base + ".tar.gz", base + ".partial"].contains(where: { a in isStampedArchive(a) && here.contains { $0.name == a } }) { continue }
                    }
                    others = true
                default:
                    others = true
                }
            }
        }

        do {
            try walk(item.path, depth: 0)
        } catch Stop.unreadable(let path) {
            return .unreadable("GilaMonster couldn't read \(path) to check whether it holds backups.")
        } catch Stop.tooLarge(let why) {
            return .tooLarge(why)
        } catch {
            return .unreadable("GilaMonster couldn't read \(item.path) to check whether it holds backups.")
        }
        guard found else { return nil }
        // A world with backups in it lands here too, so it's never replaced (K1023 ninth review).
        return others ? .withOthers : .onlyBackups
    }

    /// The checks a restore makes before reading the archive, shared by the restore and the checks the controller
    /// runs before stopping the server, so the two can't drift (K1023 eighth review). Throws the refusal.
    static func restoreGuard(scope: BackupScope, profile: ServerProfile, root: URL, archiveFolder: URL, from folder: URL?) throws -> RestoreGuard {
        let places = restorePlaces(profile, archiveFolder: archiveFolder, from: folder)
        // A whole-folder restore moves aside everything at the top that isn't in the backup. With a backup folder
        // being the server folder itself, that's the restore point, every other archive and the Shelf, and they'd be
        // deleted with the work folder. So it refuses before anything is read or moved (K1023 fifth review).
        // Worlds, settings and plugins refuses too: it takes the top-level .json files, which there include the
        // archives' sidecars, so an old copy would replace the current ones and unpin restore points (sixth review).
        if scope != .worlds {
            for place in places where destinationPlace([], root: root, destination: place.url).isServerFolder {
                throw AppError("The restore wasn't started: \(place.kind.name) \(place.url.path) is the server folder itself, so this restore would move or replace the backups kept there, and their records, along with the server's files. \(place.kind.advice) \(untouchedNote)")
            }
        }
        // Any of the places can sit inside the server folder, and the top-level items holding them must never be
        // moved aside or replaced, or they'd be deleted with the work folder on success, newer backups and a
        // rollback's Shelf copy included (K1023 sixth review). A place that can't be resolved refuses (fail closed).
        let topLevel = FileOps.children(root).map(\.lastPathComponent)
        var out = RestoreGuard()
        for place in places {
            let found = destinationPlace(topLevel, root: root, destination: place.url)
            if let path = found.unresolved {
                throw AppError("The restore wasn't started: GilaMonster couldn't find where \(path) really is, so it can't tell what this restore would move or replace. \(untouchedNote)")
            }
            out.leftOut.formUnion(found.leftOut.map(folded))
            for item in found.holding where out.holding[folded(item)] == nil { out.holding[folded(item)] = place.kind }
        }
        // Folders of backups the settings no longer name (K1023 eighth review). A worlds restore moves only the worlds
        // in the archive, so it skips this; a folder of backups that is a world isn't protected there, as before. A
        // folder that can't be read refuses a whole-folder restore, which moves or replaces everything at the top,
        // and otherwise only when the archive has its own copy (K1023 ninth review).
        if scope != .worlds {
            for name in topLevel.sorted() where !skippedTopLevel.contains(name) && !SavePauseLock.isOwnFile(name) && !out.leftOut.contains(folded(name)) && out.holding[folded(name)] == nil {
                switch backupsLeftBehind(root.appendingPathComponent(name)) {
                case .onlyBackups?: out.leftOut.insert(folded(name))
                case .withOthers?: out.holding[folded(name)] = .leftBehind
                case .unreadable(let why)?:
                    let refusal = "The restore wasn't started: \(why) A restore that moved or replaced it could lose backups kept there. Make it readable, or move it out of the server folder, then try again. \(untouchedNote)"
                    if scope == .everything { throw AppError(refusal) }
                    out.unreadable[folded(name)] = refusal
                case .tooLarge(let why)?:
                    let refusal = "The restore wasn't started: \(why) A restore that moved or replaced it could lose backups kept there. Move it out of the server folder, then try again. \(untouchedNote)"
                    if scope == .everything { throw AppError(refusal) }
                    out.unreadable[folded(name)] = refusal
                case nil: break
                }
            }
        }
        out.leftOut.subtract(out.holding.keys)
        return out
    }

    /// The refusal for an archive whose top-level `items` include one that holds backups next to other things, or nil.
    static func holdingRefusal(_ guarded: RestoreGuard, items: [String]) -> String? {
        if let item = items.sorted().first(where: { guarded.unreadable[folded($0)] != nil }) { return guarded.unreadable[folded(item)] }
        guard let item = items.sorted().first(where: { guarded.holding[folded($0)] != nil }), let kind = guarded.holding[folded(item)] else { return nil }
        return "The restore wasn't started: the backup has its own copy of \(item), which in the server folder now holds \(kind.name) next to other files, and putting the old copy back would replace them. \(kind.advice) \(untouchedNote)"
    }

    /// Every check a restore makes before it moves anything, with nothing moved or written: asked before the server
    /// is stopped, so a refusal leaves it running (K1023 eighth review). `archive` is the backup's file, listed for its
    /// top-level items only when something could clash; nil for a restore point not made yet, which will hold the
    /// server's top-level items as they are now.
    public static func checkRestore(scope: BackupScope, profile: ServerProfile, root: URL, archive: URL?, from folder: URL?) async throws {
        let archiveFolder = archive?.deletingLastPathComponent() ?? folder ?? destination(profile)
        let guarded = try restoreGuard(scope: scope, profile: profile, root: root, archiveFolder: archiveFolder, from: folder)
        guard !guarded.holding.isEmpty || !guarded.unreadable.isEmpty else { return }
        var items = self.items(root, scope: .everything)
        if let archive { items = try await topLevelItems(archive) }
        if let why = holdingRefusal(guarded, items: items) { throw AppError(why) }
    }

    /// The top-level names in an archive, from its listing, with nothing extracted.
    static func topLevelItems(_ archive: URL) async throws -> [String] {
        let listed = try await Tool.run("/usr/bin/tar", ["-tzf", archive.path])
        guard listed.ok else { throw AppError("Couldn't read that backup, so nothing was started. \(untouchedNote) \(listed.err.prefix(200))") }
        return Array(Set(listed.out.split(separator: "\n").compactMap { line in
            line.split(separator: "/").first(where: { $0 != "." }).map(String.init)
        }))
    }

    /// The map folders a whole-folder restore of `record` keeps from the server: those the record says it left out,
    /// limited to the ones the switch can leave out, so an edited sidecar can't name anything else.
    static func keptMapFolders(_ record: BackupRecord) -> [String] {
        guard record.scope == .everything else { return [] }
        return mapTileFolders.filter { (record.mapTilesLeftOut ?? []).contains($0) }
    }

    /// True when `path` under `base`, and every folder above it there, is a real folder (not a link or a file).
    static func realFolders(_ path: String, under base: URL) -> Bool {
        var url = base
        for part in path.split(separator: "/") {
            url.appendPathComponent(String(part))
            guard DrillCopies.kind(url) == S_IFDIR else { return false }
        }
        return true
    }

    /// True when every folder above `path` under `base` is a real folder or not there yet, so moving something to
    /// `path` stays inside `base` and replaces nothing.
    static func roomFor(_ path: String, under base: URL) -> Bool {
        var url = base
        for part in path.split(separator: "/").dropLast() {
            url.appendPathComponent(String(part))
            switch DrillCopies.kind(url) {
            case nil: return true
            case S_IFDIR: continue
            default: return false
            }
        }
        return true
    }

    /// Replaces the items in a backup with their saved copies. The server must be stopped. Returns the top-level
    /// items the archive had that were kept as they are, because they now hold only backups.
    @discardableResult
    public static func restore(_ record: BackupRecord, profile: ServerProfile, root: URL, from folder: URL? = nil) async throws -> [String] {
        let archive = (folder ?? Self.folder(of: record, profile: profile)).appendingPathComponent(record.fileName)
        let guarded = try restoreGuard(scope: record.scope, profile: profile, root: root, archiveFolder: archive.deletingLastPathComponent(), from: folder)
        let protected = guarded.leftOut.union(guarded.holding.keys)
        let leftOutFolded = guarded.leftOut
        // Refused from the archive's listing before the work folder is made, so a refusal writes nothing.
        if !guarded.holding.isEmpty || !guarded.unreadable.isEmpty, let why = holdingRefusal(guarded, items: try await topLevelItems(archive)) { throw AppError(why) }
        let meta = ServerPaths(root: root).meta
        let work = meta.appendingPathComponent("restore-\(UUID().uuidString)", isDirectory: true)
        let extracted = work.appendingPathComponent("new", isDirectory: true)
        let replaced = work.appendingPathComponent("old", isDirectory: true)
        try FileOps.ensureDir(extracted)
        try FileOps.ensureDir(replaced)
        // Kept when an undo couldn't put everything back, since what's left in `old` is the server's own files.
        var keepWork = false
        defer { if !keepWork { try? FileManager.default.removeItem(at: work) } }

        let result = try await Tool.run("/usr/bin/tar", ["-xzf", archive.path, "-C", extracted.path])
        guard result.ok else { throw AppError("Couldn't read that backup, so the restore didn't start. \(untouchedNote) \(result.err.prefix(200))") }
        // An item that holds a backup folder next to server files can't be put back without replacing that backup
        // folder, so it refuses before anything moves. A second layer to the listing check above.
        if let why = holdingRefusal(guarded, items: FileOps.children(extracted).map(\.lastPathComponent)) { throw AppError(why) }

        var moved: [(new: URL, target: URL, saved: URL?)] = []
        var keptLive: [String] = []
        do {
            // A whole-folder restore puts things back exactly as they were, so whatever was added since has to go.
            // Never the backup's own location, if it happens to be inside the server folder.
            if record.scope == .everything {
                let restored = Set(FileOps.children(extracted).map(\.lastPathComponent))
                // In name order, so a failure part-way is the same each time (K1023 sixth review).
                let kept = FileOps.children(root).map(\.lastPathComponent).filter { !protected.contains(folded($0)) }.sorted()
                // The shared save-pause files (K943) stay: another tool may hold the lock through its open file.
                for name in kept where !restored.contains(name) && !skippedTopLevel.contains(name) && !SavePauseLock.isOwnFile(name) {
                    let target = root.appendingPathComponent(name)
                    let saved = replaced.appendingPathComponent(name)
                    try FileOps.move(target, to: saved)
                    moved.append((target, target, saved))
                }
            }
            // An old backup made before they were left out never puts them back. In name order, so a failure part-way
            // is the same each time. An old archive's copy of a folder that now holds only backups stays out: the live
            // backups win.
            for item in FileOps.children(extracted).sorted(by: { $0.lastPathComponent < $1.lastPathComponent })
            where !SavePauseLock.isOwnFile(item.lastPathComponent) {
                if leftOutFolded.contains(folded(item.lastPathComponent)) { keptLive.append(item.lastPathComponent); continue }
                let target = root.appendingPathComponent(item.lastPathComponent)
                var saved: URL?
                if FileOps.exists(target) {
                    saved = replaced.appendingPathComponent(item.lastPathComponent)
                    try FileOps.move(target, to: saved!)
                }
                moved.append((item, target, saved))
                try FileOps.move(item, to: target)
            }
            // A backup that left BlueMap's drawn maps out has none to put back, so the server's own maps are kept where
            // they were, and BlueMap draws what's missing or changed (K1023 part F). Only a name the switch can leave
            // out is honoured, never one an edited sidecar adds, and nothing restored is ever replaced.
            if record.scope == .everything {
                for path in keptMapFolders(record) {
                    let saved = replaced.appendingPathComponent(path)
                    let target = root.appendingPathComponent(path)
                    guard realFolders(path, under: replaced), DrillCopies.kind(target) == nil, roomFor(path, under: root) else { continue }
                    try FileOps.moveNew(saved, to: target)
                    // Undone first, so the folder goes back inside its saved parent before that parent moves back.
                    moved.append((target, saved, target))
                }
            }
        } catch {
            // Put back whatever already moved, so a failed restore changes nothing. If a step can't be undone, say so
            // and keep the work folder, which then holds the server files that weren't put back (K1023 fourth review).
            var notUndone: [String] = []
            for step in moved.reversed() {
                do {
                    if let saved = step.saved {
                        try FileOps.move(saved, to: step.target)
                    } else if FileOps.exists(step.target) || (try? FileManager.default.destinationOfSymbolicLink(atPath: step.target.path)) != nil {
                        try FileManager.default.removeItem(at: step.target)
                    }
                } catch {
                    notUndone.append(step.target.lastPathComponent)
                }
            }
            if !notUndone.isEmpty {
                keepWork = true
                throw AppError("The restore failed part-way and couldn't all be undone: \(notUndone.sorted().joined(separator: ", ")) may not be as they were. The server's own copies that weren't put back are in \(replaced.path). \(error.localizedDescription)")
            }
            throw AppError("The restore failed and was undone. \(error.localizedDescription)")
        }
        return keptLive
    }
}
