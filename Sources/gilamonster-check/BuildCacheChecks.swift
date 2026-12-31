import CryptoKit
import Foundation
@testable import GilaMonsterCore

/// K1330: the test jar refresh. Made-up jars served from disk in place of the network, in the suite's own folders.
/// Nothing here reads a server folder or the real jar folder, and the test-server lock it looks at is a made-up path.
private final class FakeSources: @unchecked Sendable {
    private let lock = NSLock()
    private var found: [String: BuildCacheFound] = [:]
    private var broken: Set<String> = []
    private(set) var calls = 0
    func set(_ id: String, _ f: BuildCacheFound?) { lock.lock(); found[id] = f; lock.unlock() }
    func breakSource(_ id: String) { lock.lock(); broken.insert(id); lock.unlock() }
    func lookup(_ e: BuildCacheEntry) async throws -> BuildCacheFound {
        lock.lock(); calls += 1; let f = found[e.id]; let b = broken.contains(e.id); lock.unlock()
        if b { throw AppError("made-up source is down") }
        guard let f else { throw AppError("nothing made up for \(e.id)") }
        return f
    }
}

private func sha256(_ text: String) -> String { SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined() }

@MainActor func buildCacheChecks() async {
    section("Build cache: test jars (K1330)")
    let root = folder("k1330")
    let served = folder("k1330-served")
    func body(_ id: String, _ v: String) -> String { "made-up jar \(id) \(v)" }
    func make(_ tag: String, free: Int64 = 100_000_000_000, sources: FakeSources, now: @escaping @Sendable () -> Date = { Date() }) -> BuildCacheEnvironment {
        let base = root.appendingPathComponent(tag, isDirectory: true)
        try? FileManager.default.createDirectory(at: base.appendingPathComponent("jars"), withIntermediateDirectories: true)
        return BuildCacheEnvironment(folder: base.appendingPathComponent("state"), jarFolder: base.appendingPathComponent("jars"),
                                     serversFolder: root.appendingPathComponent("servers", isDirectory: true),
                                     testServerLock: base.appendingPathComponent("lock"),
                                     freeSpace: { _ in free }, now: now, lookup: { try await sources.lookup($0) })
    }
    /// A found release whose file the fake download serves from disk.
    func release(_ id: String, _ v: String, hash: String? = nil, url: String? = nil, snapshot: Bool = false) -> BuildCacheFound {
        let address = url ?? "https://made-up.example/\(id)/\(v).jar"
        let file = served.appendingPathComponent("\(id)-\(v).jar")
        write(body(id, v), file)
        BuildCacheServed.files[address] = file
        return BuildCacheFound(version: v, downloadURL: address, fileName: "x.jar",
                               hashes: ExpectedHashes(sha256: hash ?? sha256(body(id, v))), snapshot: snapshot)
    }
    HTTP.downloadOverride = { url in
        guard let file = BuildCacheServed.files[url.absoluteString] else { throw AppError("not served") }
        return (file, nil)
    }
    defer { HTTP.downloadOverride = nil }
    func jars(_ env: BuildCacheEnvironment) -> Set<String> { Set(FileOps.children(env.jarFolder).map(\.lastPathComponent)) }
    func entry(_ env: BuildCacheEnvironment, _ id: String) -> BuildCacheEntry { BuildCache.load(env).entries.first { $0.id == id }! }

    // A hash that doesn't match is refused and leaves nothing behind.
    do {
        let s = FakeSources(); let env = make("hash", sources: s)
        s.set("luckperms", release("luckperms", "1.0.0", hash: sha256("something else")))
        let report = await BuildCache.refresh(env)
        check(report.failed.contains("luckperms"), "a wrong hash fails the entry")
        check(entry(env, "luckperms").proposal == nil, "no proposal from a refused download")
        check(jars(env).filter { !$0.hasPrefix(".") }.isEmpty, "the refused file is gone and nothing else was written")
        check(entry(env, "luckperms").lastError?.contains("checksum") == true, "the card can say why")
    }

    // A pin never moves on its own. Accepting moves it, and only then does the stable name change.
    do {
        let s = FakeSources(); let env = make("pins", sources: s)
        s.set("luckperms", release("luckperms", "1.0.0"))
        _ = await BuildCache.refresh(env)
        check(entry(env, "luckperms").pinned == nil && entry(env, "luckperms").proposal?.version == "1.0.0", "a first sighting is a proposal, not a pin")
        check(!FileOps.exists(env.jarFolder.appendingPathComponent("LuckPerms-Bukkit.jar")), "the stable name isn't made before a yes")
        try? BuildCache.accept("luckperms", env)
        equal(entry(env, "luckperms").pinned?.version, "1.0.0", "accepting pins it")
        equal(try? String(contentsOf: env.jarFolder.appendingPathComponent("LuckPerms-Bukkit.jar")), body("luckperms", "1.0.0"), "the stable name now holds the pinned jar")
        s.set("luckperms", release("luckperms", "1.1.0"))
        _ = await BuildCache.refresh(env); _ = await BuildCache.refresh(env)
        equal(entry(env, "luckperms").pinned?.version, "1.0.0", "two refreshes later the pin hasn't moved")
        equal(entry(env, "luckperms").proposal?.version, "1.1.0", "the newer one waits as a proposal")
        equal(try? String(contentsOf: env.jarFolder.appendingPathComponent("LuckPerms-Bukkit.jar")), body("luckperms", "1.0.0"), "the stable name still holds the pinned jar")
        s.set("luckperms", release("luckperms", "0.9.0"))
        _ = await BuildCache.refresh(env)
        equal(entry(env, "luckperms").proposal?.version, "1.1.0", "an older release isn't offered over a newer proposal")
        try? BuildCache.decline("luckperms", env)
        check(entry(env, "luckperms").proposal == nil, "declining clears the proposal")
        check(!jars(env).contains(where: { $0.contains("1.1.0") }), "and removes that file by its recorded name")
    }

    // Old versions go by the names in the list. Files the list doesn't know stay, whatever they're called.
    do {
        let s = FakeSources(); let env = make("prune", sources: s)
        for name in ["unrelated.jar", "LuckPerms-Bukkit-9.9.9.jar", "notes.txt"] { write("mine", env.jarFolder.appendingPathComponent(name)) }
        for v in ["1.0.0", "1.1.0", "1.2.0", "1.3.0"] {
            s.set("luckperms", release("luckperms", v))
            _ = await BuildCache.refresh(env)
            try? BuildCache.accept("luckperms", env)
        }
        let e = entry(env, "luckperms")
        equal(e.pinned?.version, "1.3.0", "newest is pinned")
        equal(e.previous?.version, "1.2.0", "one previous version is kept")
        let names = jars(env)
        check(!names.contains(where: { $0.contains("1.0.0") || $0.contains("1.1.0") }), "older versions are pruned")
        check(names.contains(e.pinned!.fileName) && names.contains(e.previous!.fileName), "the last two versions stay")
        check(names.isSuperset(of: ["unrelated.jar", "LuckPerms-Bukkit-9.9.9.jar", "notes.txt"]), "files the list never recorded are never touched, even with a matching prefix")
    }

    // A file that was already at a new download's name, and that the list never recorded, is kept and reported.
    do {
        let s = FakeSources(); let env = make("unrecorded", sources: s)
        s.set("luckperms", release("luckperms", "4.0.0"))
        _ = await BuildCache.refresh(env)
        try? BuildCache.decline("luckperms", env)
        var m = BuildCache.load(env)
        let name = m.entries.first { $0.id == "luckperms" }!.proposal?.fileName
        // Put the owner's own file at the name the next version would use.
        s.set("luckperms", release("luckperms", "4.1.0"))
        let target = env.jarFolder.appendingPathComponent("LuckPerms-Bukkit-4.1.0.jar")
        write("owner's own file", target)
        m = BuildCache.load(env)
        let report = await BuildCache.refresh(env)
        equal(try? String(contentsOf: target), "owner's own file", "a file the list never recorded isn't overwritten")
        check(entry(env, "luckperms").lastError?.contains("left alone") == true, "the card says it was left alone")
        check(!report.proposed.contains("luckperms"), "nothing was proposed from the blocked name")
        _ = name
    }

    // The stable name is never replaced when it holds a jar the list didn't record, on adopt or on Accept.
    do {
        let s = FakeSources(); let env = make("alias", sources: s)
        let alias = env.jarFolder.appendingPathComponent("LuckPerms-Bukkit.jar")
        write("owner's jar", alias)
        s.set("luckperms", release("luckperms", "5.0.0"))
        _ = await BuildCache.refresh(env)
        equal(try? String(contentsOf: alias), "owner's jar", "a refresh leaves an unrecorded stable-name file as it was")
        let m = BuildCache.load(env)
        let e = m.entries.first { $0.id == "luckperms" }!
        if e.pinned == nil, e.proposal != nil {
            var refused = false
            do { try BuildCache.accept("luckperms", env) } catch { refused = true }
            check(refused, "Accept refuses to replace a stable-name file the list didn't record")
            equal(try? String(contentsOf: alias), "owner's jar", "and the file is untouched")
        } else {
            check(e.pinned == nil || e.pinned?.adopted == true, "nothing was adopted over a different file")
        }
    }

    // The disk floor stops a run before it asks anyone for anything.
    do {
        let s = FakeSources(); let env = make("disk", free: 20_000_000_000, sources: s)
        let report = await BuildCache.refresh(env)
        equal(report.outcome, .stoppedLowDisk(free: 20_000_000_000), "under 50 GB stops and reports the free space")
        equal(s.calls, 0, "no source was asked")
        check(BuildCache.load(env).events.first?.text.contains("20 GB") == true, "the list says how much was free")
        check(BuildCache.load(env).lastGoodRun == nil, "a stopped run isn't a good run")
    }

    // A source that fails leaves the rest alone.
    do {
        let s = FakeSources(); let env = make("fail", sources: s)
        s.breakSource("viaversion")
        s.set("luckperms", release("luckperms", "2.0.0"))
        s.set("essentialsx", release("essentialsx", "3.0.0"))
        let report = await BuildCache.refresh(env)
        check(report.proposed.contains("luckperms") && report.proposed.contains("essentialsx"), "the others still got their proposals")
        check(entry(env, "viaversion").lastError?.contains("down") == true, "the broken one says why")
        check(BuildCache.load(env).lastGoodRun == nil, "a run with a failure isn't a good run")
        check(BuildCache.overviewLine(BuildCache.load(env), enabled: true, now: Date())?.contains("couldn't update") == true, "Overview says something failed")
    }

    // Refused sources: not https, no checksum, a snapshot where none is allowed.
    do {
        let s = FakeSources(); let env = make("refuse", sources: s)
        s.set("luckperms", release("luckperms", "1.0.0", url: "http://made-up.example/plain.jar"))
        var nohash = release("essentialsx", "1.0.0"); nohash.hashes = ExpectedHashes()
        s.set("essentialsx", nohash)
        s.set("bluemap", release("bluemap", "5.0-SNAPSHOT", snapshot: true))
        s.set("viaversion", release("viaversion", "5.0.0-SNAPSHOT", snapshot: true))
        let report = await BuildCache.refresh(env)
        check(report.failed.contains("luckperms"), "http is refused")
        check(report.failed.contains("essentialsx"), "a download with no checksum is refused")
        check(report.failed.contains("bluemap"), "a snapshot is refused where the project also publishes releases")
        check(report.proposed.contains("viaversion"), "a snapshot is offered where the project publishes nothing else")
        check(entry(env, "viaversion").proposal?.snapshot == true, "and is flagged as one")
    }

    // Nothing runs under a held test-server lock, or with the jar folder inside the servers folder.
    do {
        let s = FakeSources(); let env = make("lock", sources: s)
        try? FileManager.default.createDirectory(at: env.testServerLock, withIntermediateDirectories: true)
        let report = await BuildCache.refresh(env)
        check({ if case .skipped = report.outcome { return true } else { return false } }(), "a held lock skips the run")
        equal(s.calls, 0, "and asks no one")
        check(FileOps.exists(env.testServerLock), "the lock is left as it was")
        var inside = make("inside", sources: s)
        inside.jarFolder = inside.serversFolder.appendingPathComponent("a-server/jars")
        let r2 = await BuildCache.refresh(inside)
        check({ if case .skipped = r2.outcome { return true } else { return false } }(), "a jar folder inside the servers folder is refused")
        check(!FileOps.exists(inside.jarFolder), "and isn't created")
    }

    // A gap, then launch, wake and tick in a row: one run.
    do {
        let clock = ClockBox(Date(timeIntervalSince1970: 1_800_000_000))
        let good = FakeSources()
        for e in BuildCache.defaultEntries { good.set(e.id, release(e.id, "1.0.0")) }
        let env = make("catchup", sources: good, now: { clock.now })
        let firstRun = await BuildCache.refresh(env)
        check(firstRun.failed.isEmpty && BuildCache.load(env).lastGoodRun != nil, "a run where every source answers is a good run")
        clock.now = clock.now.addingTimeInterval(5 * 86_400)
        let calls0 = good.calls
        let first = await BuildCache.runIfDue(env)
        let second = await BuildCache.runIfDue(env)
        let third = await BuildCache.runIfDue(env)
        check(first != nil && second == nil && third == nil, "launch, wake and tick after a gap run once")
        equal(good.calls - calls0, BuildCache.defaultEntries.count, "each source was asked once")
        clock.now = clock.now.addingTimeInterval(11 * 3600)
        let early = await BuildCache.runIfDue(env)
        check(early == nil, "11 hours later it isn't due")
        clock.now = clock.now.addingTimeInterval(14 * 3600)
        let late = await BuildCache.runIfDue(env)
        check(late != nil, "past 24 hours it is")
        clock.now = clock.now.addingTimeInterval(11 * 86_400)
        check(BuildCache.overviewLine(BuildCache.load(env), enabled: true, now: clock.now)?.contains("days ago") == true, "over 10 days says so on Overview")
        check(BuildCache.overviewLine(BuildCache.load(env), enabled: false, now: clock.now) == nil, "off says nothing")
    }

    // A jar already in the folder becomes the first pin, as a copy. The original stays.
    do {
        let s = FakeSources(); let env = make("adopt", sources: s)
        write("old made-up jar", env.jarFolder.appendingPathComponent("LuckPerms-Bukkit-5.5.71.jar"))
        _ = await BuildCache.refresh(env)
        let e = entry(env, "luckperms")
        check(e.pinned?.adopted == true, "adopted as found")
        equal(try? String(contentsOf: env.jarFolder.appendingPathComponent("LuckPerms-Bukkit-5.5.71.jar")), "old made-up jar", "the original is untouched")
        equal(try? String(contentsOf: env.jarFolder.appendingPathComponent("LuckPerms-Bukkit.jar")), "old made-up jar", "the stable name points at it")
    }

    // The resolver step: Gradle's own answer is read, and a missing Gradle is said plainly.
    await buildCacheGradleChecks(root)
    buildCacheReviewChecks(root)

    try? FileManager.default.removeItem(at: root)
    try? FileManager.default.removeItem(at: served)
}

private final class ClockBox: @unchecked Sendable { var now: Date; init(_ d: Date) { now = d } }
enum BuildCacheServed { nonisolated(unsafe) static var files: [String: URL] = [:] }

@MainActor func buildCacheGradleChecks(_ root: URL) async {
    let lines = BuildCacheGradle.parse("noise\nGM-OK io.papermc.paper:paper-api:26.3.build.+ 4\nGM-FAIL de.bluecolored:bluemap-api:+ Could not resolve\n")
    equal(lines.count, 2, "only the task's own lines are read")
    check(lines[0].ok && !lines[1].ok && lines[1].note == "Could not resolve", "ok and failed are told apart, with the reason")

    let home = root.appendingPathComponent("gradle-home", isDirectory: true)
    check(BuildCacheGradle.findGradle(in: home) == nil, "no Gradle is found in an empty home")
    for v in ["8.5", "9.8.2", "9.10"] {
        let bin = home.appendingPathComponent("wrapper/dists/gradle-\(v)-bin/abc/gradle-\(v)/bin", isDirectory: true)
        try? FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        write("#!/bin/sh\n", bin.appendingPathComponent("gradle"))
        chmod(bin.appendingPathComponent("gradle").path, 0o755)
    }
    check(BuildCacheGradle.findGradle(in: home)?.path.contains("gradle-9.10") == true, "the newest Gradle is chosen by number, not by letters")
    check(!BuildCacheGradle.cacheBusy(gradleHome: home), "no lock file means not busy")

    let env = BuildCacheEnvironment(folder: root.appendingPathComponent("gradle-state"), jarFolder: root.appendingPathComponent("gradle-jars"),
                                    serversFolder: root.appendingPathComponent("servers"), testServerLock: root.appendingPathComponent("gradle-lock"),
                                    freeSpace: { _ in 100_000_000_000 })
    let java = JavaRuntime(path: "/made/up/jdk/bin/java", version: "25", major: 25, vendor: nil, managed: false)
    let ran = await BuildCacheGradle.refresh(env, gradleHome: home, java: java) { _, javaHome, project in
        "GM-OK a:b:1 1\nGM-FAIL c:d:+ nope\n"
    }
    if case let .refreshed(l) = ran { equal(l.count, 2, "the answer is read") } else { check(false, "a run with a made-up Gradle reports its lines") }
    check(FileOps.exists(BuildCacheGradle.projectFolder(env).appendingPathComponent("build.gradle.kts")), "the resolver project is written in GilaMonster's own folder")
    check(BuildCache.load(env).gradle.lastGoodRun == nil, "a library that didn't resolve isn't a good run")
    let none = await BuildCacheGradle.refresh(env, gradleHome: root.appendingPathComponent("no-gradle"), java: java) { _, _, _ in "" }
    check({ if case .notRun(let why) = none { return why.contains("No Gradle") } else { return false } }(), "no Gradle is said in words and nothing is run")
    let noJava = await BuildCacheGradle.refresh(env, gradleHome: home, java: nil) { _, _, _ in "" }
    check({ if case .notRun = noJava { return true } else { return false } }(), "no Java is said in words")
    try? FileManager.default.createDirectory(at: env.testServerLock, withIntermediateDirectories: true)
    let locked = await BuildCacheGradle.refresh(env, gradleHome: home, java: java) { _, _, _ in throw AppError("should not run under the lock") }
    check({ if case .notRun = locked { return true } else { return false } }(), "a held test-server lock skips the library refresh")
}

@MainActor func buildCacheReviewChecks(_ root: URL) {
    section("Build cache: review follow-ups (K1330)")
    let fm = FileManager.default
    let servers = root.appendingPathComponent("rv-servers", isDirectory: true)
    try? fm.createDirectory(at: servers, withIntermediateDirectories: true)
    let link = root.appendingPathComponent("rv-link")
    try? fm.createSymbolicLink(at: link, withDestinationURL: servers)
    check(BuildCache.isInside(link.appendingPathComponent("new/deeper"), servers), "a link above a folder that doesn't exist yet can't hide the servers folder")
    check(BuildCache.isInside(URL(fileURLWithPath: servers.path.uppercased() + "/x"), servers) || !fm.fileExists(atPath: servers.path.uppercased()),
          "a different letter case doesn't hide it either")
    check(!BuildCache.isInside(root.appendingPathComponent("rv-elsewhere/jars"), servers), "a folder elsewhere is fine")

    let env = BuildCacheEnvironment(folder: root.appendingPathComponent("rv-state"), jarFolder: root.appendingPathComponent("rv-jars"),
                                    serversFolder: servers, testServerLock: root.appendingPathComponent("rv-lock"), freeSpace: { _ in 100_000_000_000 })
    var m = BuildCacheManifest()
    var e = BuildCache.defaultEntries[3]
    e.proposal = BuildCachePin(version: "9", build: nil, fileName: "../evil.jar", sha256: "00", size: 1, date: Date(), snapshot: false, adopted: false)
    m.entries = [e]
    try? BuildCache.save(m, env)
    var refused = false
    do { try BuildCache.accept(e.id, env) } catch { refused = true }
    check(refused, "a recorded name with a path in it is never accepted")
}
