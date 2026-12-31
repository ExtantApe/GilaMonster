import Foundation

// K1330: keeps the jars the bot tests load current, so a test run doesn't stop on a missing or stale file.
//
// What it is: a list of files (the tested Paper builds and the third-party plugins the suites load), each pinned to
// one version and one SHA-256, in a plain `test-jars.json` anyone can read. A refresh looks for something newer,
// downloads it beside the pinned file, checks its hash and records a proposal. A pin moves only when a person
// accepts, so a test run can't change under someone. Older pins are pruned by the exact names the list holds.
//
// What it never touches: server folders, a live server, or any file it didn't record. It stops under 50 GB free and
// while a test-server run holds the shared lock.

// MARK: - The list

public struct BuildCachePin: Codable, Equatable, Sendable {
    public var version: String
    /// Paper's build number, for ordering. Nil for plugins.
    public var build: Int?
    /// The name in the jar folder. Always a plain `.jar` name, never a path.
    public var fileName: String
    public var sha256: String
    public var size: Int64
    public var date: Date
    /// A snapshot build, from a plugin that publishes nothing else. Shown as such in the list.
    public var snapshot: Bool
    /// Found already in the folder when the list was made, so its source and version were never checked.
    public var adopted: Bool

    public var label: String {
        var text = version
        if snapshot { text += " (snapshot)" }
        if adopted { text += " (as found)" }
        return text
    }
}

public struct BuildCacheEntry: Codable, Equatable, Sendable, Identifiable {
    public enum Source: Codable, Equatable, Sendable {
        case paper(mc: String)
        case plugin(PluginSource)
    }
    public var id: String
    public var title: String
    public var source: Source
    /// A name that never changes, kept pointing at the pinned jar, so a test can name the file without a version.
    public var alias: String
    /// The jar this entry replaces, from before the list existed. Adopted once, then left alone.
    public var legacyFile: String?
    /// Allowed to offer a snapshot, but only when the project publishes no release at all.
    public var snapshotOnly: Bool = false
    public var pinned: BuildCachePin?
    /// The previous pin, kept so a bad update can be undone by hand. Never more than one.
    public var previous: BuildCachePin?
    public var proposal: BuildCachePin?
    public var lastError: String?
    public var lastChecked: Date?
}

public struct BuildCacheEvent: Codable, Equatable, Sendable, Identifiable {
    public enum Kind: String, Codable, Sendable { case adopted, proposed, accepted, declined, pruned, failed, stopped, skipped, gradle }
    public var id: UUID = UUID()
    public var date: Date
    public var kind: Kind
    public var entry: String?
    public var text: String
}

public struct BuildCacheManifest: Codable, Equatable, Sendable {
    public var format = 1
    public var entries: [BuildCacheEntry] = []
    public var lastRun: Date?
    public var lastGoodRun: Date?
    /// Newest first, capped, so the file stays small.
    public var events: [BuildCacheEvent] = []
    public var gradle: BuildCacheGradleState = .init()
    public static let eventLimit = 60
}

public struct BuildCacheGradleState: Codable, Equatable, Sendable {
    public var lastRun: Date?
    public var lastGoodRun: Date?
    public var lastNote: String?
}

// MARK: - What a source answered

public struct BuildCacheFound: Sendable {
    public var version: String
    public var build: Int?
    public var downloadURL: String
    public var fileName: String
    public var hashes: ExpectedHashes
    public var snapshot: Bool
    public init(version: String, build: Int? = nil, downloadURL: String, fileName: String, hashes: ExpectedHashes, snapshot: Bool = false) {
        self.version = version; self.build = build; self.downloadURL = downloadURL
        self.fileName = fileName; self.hashes = hashes; self.snapshot = snapshot
    }
}

public struct BuildCacheEnvironment: Sendable {
    /// Holds `test-jars.json` and the Gradle resolver. GilaMonster's own folder.
    public var folder: URL
    public var jarFolder: URL
    /// Refused as a place for jars, and never read.
    public var serversFolder: URL
    /// The shared test-server lock: a folder that exists while a test server is up.
    public var testServerLock: URL
    public var freeSpace: @Sendable (URL) -> Int64?
    public var now: @Sendable () -> Date
    public var lookup: @Sendable (BuildCacheEntry) async throws -> BuildCacheFound

    public init(folder: URL, jarFolder: URL, serversFolder: URL, testServerLock: URL,
                freeSpace: @escaping @Sendable (URL) -> Int64? = { FileOps.freeSpace(at: $0) },
                now: @escaping @Sendable () -> Date = { Date() },
                lookup: @escaping @Sendable (BuildCacheEntry) async throws -> BuildCacheFound = BuildCache.liveLookup) {
        self.folder = folder; self.jarFolder = jarFolder; self.serversFolder = serversFolder; self.testServerLock = testServerLock
        self.freeSpace = freeSpace; self.now = now; self.lookup = lookup
    }

    public var manifestURL: URL { folder.appendingPathComponent("test-jars.json") }

    /// The real folders. The jar folder is changeable in settings, and falls back when the choice is unusable.
    public static func live() -> BuildCacheEnvironment {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let chosen = AppDefaults.store.string(forKey: BuildCache.jarFolderKey).map { URL(fileURLWithPath: $0, isDirectory: true) }
        return BuildCacheEnvironment(
            folder: AppPaths.home.appendingPathComponent("BuildCache", isDirectory: true),
            jarFolder: chosen ?? BuildCache.defaultJarFolder,
            serversFolder: AppPaths.servers,
            testServerLock: home.appendingPathComponent(".cache/hog-test-server.lock", isDirectory: true))
    }
}

// MARK: - The refresh

public struct BuildCacheReport: Equatable, Sendable {
    public enum Outcome: Equatable, Sendable {
        case finished
        /// Not run, with the reason.
        case skipped(String)
        /// Stopped on the disk floor, with the free space it saw.
        case stoppedLowDisk(free: Int64)
    }
    public var outcome: Outcome
    public var proposed: [String] = []
    public var failed: [String] = []
    public var unchanged: [String] = []
}

public enum BuildCache {
    public static let jarFolderKey = "buildCacheJarFolder"
    public static let enabledKey = "buildCacheEnabled"
    /// Below this much free space, a refresh stops (50 GB, the studio's floor for this work).
    public static let diskFloor: Int64 = 50 * 1_000_000_000
    public static let dueAfter: TimeInterval = 24 * 3600
    public static let tickEvery: TimeInterval = 12 * 3600
    public static let warnAfter: TimeInterval = 10 * 24 * 3600

    public static var defaultJarFolder: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".cache/latchkey-test/jars", isDirectory: true)
    }

    /// The plugins the bot suites load, and the tested Paper lines.
    public static let defaultEntries: [BuildCacheEntry] = {
        func paper(_ mc: String) -> BuildCacheEntry {
            BuildCacheEntry(id: "paper-\(mc)", title: "Paper \(mc)", source: .paper(mc: mc), alias: "paper-\(mc).jar", legacyFile: "paper-\(mc).jar")
        }
        func plugin(_ id: String, _ title: String, project: String, alias: String, legacy: String, snapshotOnly: Bool = false) -> BuildCacheEntry {
            BuildCacheEntry(id: id, title: title, source: .plugin(.modrinth(project: project, allowBeta: false)), alias: alias, legacyFile: legacy, snapshotOnly: snapshotOnly)
        }
        return [paper("26.1.2"), paper("26.2"), paper("26.3"),
                plugin("viaversion", "ViaVersion", project: "viaversion", alias: "ViaVersion.jar", legacy: "ViaVersion-5.12.3-SNAPSHOT.jar", snapshotOnly: true),
                plugin("viabackwards", "ViaBackwards", project: "viabackwards", alias: "ViaBackwards.jar", legacy: "ViaBackwards-5.12.3-SNAPSHOT.jar", snapshotOnly: true),
                plugin("luckperms", "LuckPerms", project: "Vebnzrzj", alias: "LuckPerms-Bukkit.jar", legacy: "LuckPerms-Bukkit-5.5.71.jar"),
                plugin("multiverse-core", "Multiverse-Core", project: "3wmN97b8", alias: "multiverse-core.jar", legacy: "multiverse-core-5.8.2.jar"),
                plugin("multiverse-inventories", "Multiverse-Inventories", project: "multiverse-inventories", alias: "multiverse-inventories.jar", legacy: "multiverse-inventories-5.3.6.jar"),
                plugin("vaultunlocked", "VaultUnlocked", project: "ayRaM8J7", alias: "VaultUnlocked.jar", legacy: "VaultUnlocked-2.20.3.jar"),
                plugin("griefprevention", "GriefPrevention", project: "griefprevention", alias: "GriefPrevention.jar", legacy: "GriefPrevention-16.18.8.jar"),
                plugin("bluemap", "BlueMap", project: "bluemap", alias: "bluemap-paper.jar", legacy: "bluemap-5.29-paper.jar"),
                plugin("essentialsx", "EssentialsX", project: "essentialsx", alias: "EssentialsX.jar", legacy: "EssentialsX-2.22.0.jar")]
    }()

    // MARK: Disk and names

    /// The real path of the nearest part that exists, with the rest added back, so a link above a folder that
    /// doesn't exist yet can't hide where it would land. Case is folded, since the Mac's disks usually ignore it.
    static func realPath(_ url: URL) -> String {
        var existing = url.standardizedFileURL
        var rest: [String] = []
        while !FileManager.default.fileExists(atPath: existing.path), existing.path != "/" {
            rest.insert(existing.lastPathComponent, at: 0)
            existing = existing.deletingLastPathComponent()
        }
        var resolved = existing.resolvingSymlinksInPath()
        for part in rest { resolved.appendPathComponent(part) }
        return resolved.standardizedFileURL.path.lowercased()
    }

    /// True when `inner` is `outer` or inside it, by real path, so a link can't hide it.
    public static func isInside(_ inner: URL, _ outer: URL) -> Bool {
        let a = realPath(inner)
        let b = realPath(outer)
        return a == b || a.hasPrefix(b.hasSuffix("/") ? b : b + "/")
    }

    /// A name for a pinned file: the entry's own stem and the version, letters, digits, dots and hyphens only.
    static func fileName(for entry: BuildCacheEntry, version: String) -> String {
        let stem = (entry.alias as NSString).deletingPathExtension
        let cleaned = String(version.map { $0.isLetter || $0.isNumber || $0 == "." || $0 == "-" ? $0 : "-" })
        return SoftwareBuild.safeJarName("\(stem)-\(cleaned).jar", fallback: "\(stem)-\(UUID().uuidString.prefix(8)).jar")
    }

    // MARK: Load and save

    public static func load(_ env: BuildCacheEnvironment) -> BuildCacheManifest {
        var manifest = JSONStore.load(env.manifestURL, defaults: BuildCacheManifest())
        // Entries added in a later version appear; entries the owner's file already has are left as they are.
        for entry in defaultEntries where !manifest.entries.contains(where: { $0.id == entry.id }) { manifest.entries.append(entry) }
        return manifest
    }

    static func save(_ manifest: BuildCacheManifest, _ env: BuildCacheEnvironment) throws {
        var m = manifest
        if m.events.count > BuildCacheManifest.eventLimit { m.events = Array(m.events.prefix(BuildCacheManifest.eventLimit)) }
        try JSONStore.save(m, to: env.manifestURL)
    }

    static func log(_ m: inout BuildCacheManifest, _ env: BuildCacheEnvironment, _ kind: BuildCacheEvent.Kind, _ entry: String?, _ text: String) {
        m.events.insert(BuildCacheEvent(date: env.now(), kind: kind, entry: entry, text: text), at: 0)
    }

    // MARK: One refresh at a time

    nonisolated(unsafe) private static var inFlight = false
    private static let flightLock = NSLock()
    static func begin() -> Bool {
        flightLock.lock(); defer { flightLock.unlock() }
        if inFlight { return false }
        inFlight = true
        return true
    }
    static func end() { flightLock.lock(); inFlight = false; flightLock.unlock() }

    // MARK: Schedule

    /// A run is due when there's none on record or the last good one is over a day old.
    public static func isDue(_ manifest: BuildCacheManifest, now: Date) -> Bool {
        guard let good = manifest.lastGoodRun else { return true }
        return now.timeIntervalSince(good) > dueAfter
    }

    /// Called on launch, on wake and from the 12 hour tick. After a long gap all three can fire in a row, and the
    /// first run makes the rest not due, so a catch-up runs once.
    @discardableResult
    public static func runIfDue(_ env: BuildCacheEnvironment) async -> BuildCacheReport? {
        guard isDue(load(env), now: env.now()) else { return nil }
        return await refresh(env)
    }

    // MARK: Refresh

    @discardableResult
    public static func refresh(_ env: BuildCacheEnvironment) async -> BuildCacheReport {
        guard begin() else { return BuildCacheReport(outcome: .skipped("A refresh is already running.")) }
        defer { end() }
        var manifest = load(env)

        func skip(_ why: String, _ kind: BuildCacheEvent.Kind = .skipped) -> BuildCacheReport {
            log(&manifest, env, kind, nil, why)
            try? save(manifest, env)
            return BuildCacheReport(outcome: .skipped(why))
        }
        if isInside(env.jarFolder, env.serversFolder) {
            return skip("The jar folder is inside the servers folder, so nothing was downloaded. Pick a folder outside it.", .stopped)
        }
        if FileOps.exists(env.testServerLock) {
            return skip("A test server is running (the test-server lock is held), so the refresh waits.")
        }
        guard let free = env.freeSpace(env.jarFolder) else { return skip("The free space couldn't be read, so nothing was downloaded.", .stopped) }
        if free < diskFloor {
            log(&manifest, env, .stopped, nil, "Stopped: \(gigabytes(free)) free, under the \(gigabytes(diskFloor)) floor.")
            try? save(manifest, env)
            return BuildCacheReport(outcome: .stoppedLowDisk(free: free))
        }
        do { try FileOps.ensureDir(env.jarFolder) } catch { return skip("The jar folder couldn't be made: \(error.localizedDescription)", .stopped) }

        var report = BuildCacheReport(outcome: .finished)
        for index in manifest.entries.indices {
            let id = manifest.entries[index].id
            adopt(&manifest, index, env)
            do {
                if let text = try await check(&manifest.entries[index], env) {
                    report.proposed.append(id)
                    log(&manifest, env, .proposed, id, text)
                } else {
                    report.unchanged.append(id)
                }
                manifest.entries[index].lastError = nil
            } catch {
                let message = (error as? AppError)?.message ?? error.localizedDescription
                manifest.entries[index].lastError = message
                report.failed.append(id)
                log(&manifest, env, .failed, id, "\(manifest.entries[index].title): \(message)")
            }
            manifest.entries[index].lastChecked = env.now()
        }
        manifest.lastRun = env.now()
        if report.failed.isEmpty { manifest.lastGoodRun = env.now() }
        try? save(manifest, env)
        return report
    }

    private static func gigabytes(_ bytes: Int64) -> String { String(format: "%.0f GB", Double(bytes) / 1_000_000_000) }

    /// Makes the first pin from a jar already in the folder: a copy under its own versioned name, so the original
    /// stays exactly where it was.
    private static func adopt(_ m: inout BuildCacheManifest, _ index: Int, _ env: BuildCacheEnvironment) {
        guard m.entries[index].pinned == nil, let legacy = m.entries[index].legacyFile,
              SoftwareBuild.safeJarName(legacy, fallback: "") == legacy else { return }
        let source = env.jarFolder.appendingPathComponent(legacy)
        guard FileOps.exists(source), let digests = try? Hashing.digests(of: source) else { return }
        let entry = m.entries[index]
        let name = fileName(for: entry, version: "as-found-\(digests.sha256.prefix(8))")
        let target = env.jarFolder.appendingPathComponent(name)
        do {
            if !FileOps.exists(target) { try FileManager.default.copyItem(at: source, to: target) }
            let pin = BuildCachePin(version: "as found", build: nil, fileName: name, sha256: digests.sha256,
                                    size: FileOps.size(target), date: env.now(), snapshot: legacy.contains("SNAPSHOT"), adopted: true)
            // The stable name is only pointed at the copy when nothing is there, or what is there is this very jar.
            let aliasFile = env.jarFolder.appendingPathComponent(entry.alias)
            if FileOps.exists(aliasFile), (try? Hashing.digests(of: aliasFile).sha256) != digests.sha256 {
                log(&m, env, .failed, entry.id, "\(entry.title): \(entry.alias) is already there and isn't the jar that was found, so it was left alone and nothing was adopted.")
                return
            }
            m.entries[index].pinned = pin
            try point(entry.alias, at: name, env)
            log(&m, env, .adopted, entry.id, "\(entry.title): took \(legacy) as the first pin.")
        } catch {
            log(&m, env, .failed, entry.id, "\(entry.title): couldn't adopt \(legacy): \(error.localizedDescription)")
        }
    }

    /// Looks for something newer. Returns the event text when a proposal was made, nil when there is nothing new.
    private static func check(_ entry: inout BuildCacheEntry, _ env: BuildCacheEnvironment) async throws -> String? {
        let found = try await env.lookup(entry)
        guard let url = URL(string: found.downloadURL), url.scheme == "https", url.host != nil else {
            throw AppError("The source gave a download that isn't an https address, so it was refused.")
        }
        guard found.hashes.hasStrongHash, found.hashes.sha256 != nil || found.hashes.sha512 != nil || found.hashes.sha1 != nil else {
            throw AppError("The source gave no checksum for \(found.version), so it was refused.")
        }
        if found.snapshot && !entry.snapshotOnly {
            throw AppError("\(found.version) is a snapshot, and \(entry.title) isn't set to offer snapshots.")
        }
        if let pin = entry.proposal, pin.version == found.version { return nil }
        if let pin = entry.pinned {
            if pin.version == found.version { return nil }
            if let a = found.build, let b = pin.build, a <= b { return nil }
            switch PluginVersions.order(found.version, against: pin.version) {
            case .same, .older: return nil
            default: break
            }
        }
        let name = fileName(for: entry, version: found.version)
        let target = env.jarFolder.appendingPathComponent(name)
        guard isInside(target.deletingLastPathComponent(), env.jarFolder) else { throw AppError("The file name wasn't a plain name.") }
        if entry.pinned?.fileName == name { return nil }
        // A file already at that name that this entry's proposal doesn't own is never replaced. It may be one the
        // owner put there, or an as-found original. It stays, and the refresh says so.
        if FileOps.exists(target), entry.proposal?.fileName != name {
            throw AppError("A file named \(name) is already in the jar folder and the list didn't record it, so it was left alone and \(found.version) wasn't downloaded.")
        }
        let incoming = env.jarFolder.appendingPathComponent(".incoming-\(UUID().uuidString).part")
        defer { try? FileManager.default.removeItem(at: incoming) }
        let result = try await HTTP.download(url, to: incoming, expect: found.hashes)
        if FileOps.exists(target) { try FileManager.default.removeItem(at: target) }  // only this entry's own proposal file gets here
        try FileOps.move(incoming, to: target)
        // An older proposal nobody accepted goes, by its recorded name.
        if let old = entry.proposal { removeRecorded(old.fileName, keeping: entry, env) }
        entry.proposal = BuildCachePin(version: found.version, build: found.build, fileName: name, sha256: result.digests.sha256,
                                       size: FileOps.size(target), date: env.now(), snapshot: found.snapshot, adopted: false)
        return "\(entry.title): \(found.version) is ready to accept\(found.snapshot ? " (snapshot)" : "")."
    }

    // MARK: Accepting

    /// Moves the pin to the proposal, and nothing else does. The older pin is kept once; anything older goes.
    public static func accept(_ id: String, _ env: BuildCacheEnvironment) throws {
        guard begin() else { throw AppError("A refresh is running. Try again when it has finished.") }
        defer { end() }
        guard !isInside(env.jarFolder, env.serversFolder) else { throw AppError("The jar folder is inside the servers folder, so nothing was changed.") }
        var m = load(env)
        guard let index = m.entries.firstIndex(where: { $0.id == id }), let proposal = m.entries[index].proposal else {
            throw AppError("There is nothing waiting to accept for that jar.")
        }
        guard SoftwareBuild.safeJarName(proposal.fileName, fallback: "") == proposal.fileName else { throw AppError("The recorded file name wasn't a plain name, so it wasn't accepted.") }
        let file = env.jarFolder.appendingPathComponent(proposal.fileName)
        guard FileOps.exists(file), try Hashing.digests(of: file).sha256 == proposal.sha256 else {
            throw AppError("The downloaded file changed or went missing since it was checked, so it wasn't accepted. Refresh again.")
        }
        // The stable name is replaced only when it holds a jar the list recorded (or nothing).
        let aliasFile = env.jarFolder.appendingPathComponent(m.entries[index].alias)
        if FileOps.exists(aliasFile) {
            let have = try Hashing.digests(of: aliasFile).sha256
            let known = [m.entries[index].pinned?.sha256, m.entries[index].previous?.sha256].compactMap { $0 }
            guard known.contains(have) else {
                throw AppError("\(m.entries[index].alias) holds a jar the list didn't record, so it wasn't replaced. Move it aside and accept again.")
            }
        }
        var entry = m.entries[index]
        let dropped = entry.previous
        entry.previous = entry.pinned
        entry.pinned = proposal
        entry.proposal = nil
        try point(entry.alias, at: proposal.fileName, env)
        m.entries[index] = entry
        log(&m, env, .accepted, id, "\(entry.title): now on \(proposal.label).")
        if let dropped {
            removeRecorded(dropped.fileName, keeping: entry, env)
            log(&m, env, .pruned, id, "\(entry.title): removed \(dropped.fileName).")
        }
        try save(m, env)
    }

    public static func decline(_ id: String, _ env: BuildCacheEnvironment) throws {
        guard begin() else { throw AppError("A refresh is running. Try again when it has finished.") }
        defer { end() }
        guard !isInside(env.jarFolder, env.serversFolder) else { throw AppError("The jar folder is inside the servers folder, so nothing was changed.") }
        var m = load(env)
        guard let index = m.entries.firstIndex(where: { $0.id == id }), let proposal = m.entries[index].proposal else { return }
        m.entries[index].proposal = nil
        removeRecorded(proposal.fileName, keeping: m.entries[index], env)
        log(&m, env, .declined, id, "\(m.entries[index].title): left \(proposal.version) alone.")
        try save(m, env)
    }

    /// Deletes one file by the exact name the list recorded, when no pin still uses it.
    private static func removeRecorded(_ name: String, keeping entry: BuildCacheEntry, _ env: BuildCacheEnvironment) {
        guard SoftwareBuild.safeJarName(name, fallback: "") == name, name != entry.alias, name != entry.legacyFile else { return }
        let inUse = [entry.pinned, entry.previous, entry.proposal].contains { $0?.fileName == name }
        guard !inUse else { return }
        let url = env.jarFolder.appendingPathComponent(name)
        guard isInside(url.deletingLastPathComponent(), env.jarFolder) else { return }
        try? FileManager.default.removeItem(at: url)
    }

    /// Makes `alias` a copy of the pinned file, swapped in whole so a test never sees half a jar.
    private static func point(_ alias: String, at name: String, _ env: BuildCacheEnvironment) throws {
        guard SoftwareBuild.safeJarName(alias, fallback: "") == alias else { throw AppError("The stable name isn't a plain file name.") }
        let temp = env.jarFolder.appendingPathComponent(".alias-\(UUID().uuidString).part")
        defer { try? FileManager.default.removeItem(at: temp) }
        try FileManager.default.copyItem(at: env.jarFolder.appendingPathComponent(name), to: temp)
        let destination = env.jarFolder.appendingPathComponent(alias)
        if FileOps.exists(destination) {
            _ = try FileManager.default.replaceItemAt(destination, withItemAt: temp)
        } else {
            try FileOps.move(temp, to: destination)
        }
    }

    // MARK: What to say

    /// The one line on Overview, or nil when all is well. Off means nothing to say.
    public static func overviewLine(_ m: BuildCacheManifest, enabled: Bool, now: Date) -> String? {
        guard enabled else { return nil }
        let failed = m.entries.filter { $0.lastError != nil }
        if !failed.isEmpty {
            return "The test jar refresh couldn't update \(failed.map(\.title).prefix(3).joined(separator: ", "))\(failed.count > 3 ? " and more" : "")."
        }
        guard let good = m.lastGoodRun else { return "The test jar refresh hasn't finished a run yet." }
        if now.timeIntervalSince(good) > warnAfter {
            return "The test jars were last refreshed \(Int(now.timeIntervalSince(good) / 86400)) days ago."
        }
        return nil
    }

    // MARK: Live sources

    /// Asks the real sources: Paper's own download service and each plugin's own release page.
    @Sendable public static func liveLookup(_ entry: BuildCacheEntry) async throws -> BuildCacheFound {
        switch entry.source {
        case let .paper(mc):
            guard let build = try await SoftwareCatalog.latestBuild(.paper, mc: mc) else { throw AppError("Paper has no stable build of \(mc).") }
            return BuildCacheFound(version: "build \(build.build ?? 0)", build: build.build, downloadURL: build.downloadURL,
                                   fileName: build.fileName, hashes: build.hashes)
        case let .plugin(source):
            var check = try await PluginSources.check(source, mc: nil, flavor: .paper)
            var snapshot = false
            if check.candidate == nil, entry.snapshotOnly, case let .modrinth(project, _) = source {
                check = try await PluginSources.check(.modrinth(project: project, allowBeta: true), mc: nil, flavor: .paper)
                snapshot = true
            }
            guard let c = check.candidate, let url = c.downloadURL else { throw AppError("\(entry.title) has no download at its source.") }
            return BuildCacheFound(version: c.version, downloadURL: url, fileName: c.fileName ?? "\(entry.id).jar",
                                   hashes: c.hashes, snapshot: snapshot || c.version.uppercased().contains("SNAPSHOT"))
        }
    }
}
