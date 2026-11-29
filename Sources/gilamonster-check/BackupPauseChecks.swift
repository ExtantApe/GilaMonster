import Darwin
import Foundation
@testable import GilaMonsterCore

// K923: a backup of a running server keeps saving paused only while the worlds are copied. Everything else is copied
// once saving is back on. All on made-up folders in the suite's own temp folder, and a stand-in server.

/// Which items need the pause, offline: every world layout, and the cases that fail closed.
@MainActor func backupPausePlanChecks() async {
    let fm = FileManager.default
    section("Backup pause (K923): which folders are copied with saving paused")
    let root = folder("pause-plan/made-up-server")
    func file(_ path: String, _ text: String = "made up") { write(text, root.appendingPathComponent(path)) }
    file("world/level.dat")
    file("world/region/r.0.0.mca")
    file("world/dimensions/minecraft/the_nether/region/r.0.0.mca")            // 26.x: dimensions inside the level
    file("world_nether/DIM-1/region/r.0.0.mca")                                // split nether, with no level.dat
    file("world_the_end/DIM1/region/r.0.0.mca")
    file("folia_world/region/r.0.0.mca")                                       // Folia: no level.dat until it stops
    file("bukkit.yml", "settings:\n  world-container: \"realms\" # made-up container\n")
    try! FileOps.ensureDir(root.appendingPathComponent("realms"))             // the container, empty for now
    file("worlds/arena/level.dat")                                             // a world container bukkit.yml doesn't name
    file("custom/space/entities/r.0.0.mca")                                    // a plugin's world, only region files so far
    file("plugins/MadeUpArena/maps/one/level.dat")                             // a world a plugin keeps in its own folder
    file("plugins/MadeUpArena.jar")
    file("bluemap/web/maps/world/tiles/0/x0/z0.png")                           // map tiles, deeper than the look goes
    file("bluemap/web/maps/world/settings.json")
    file("logs/latest.log")
    file("libraries/made-up.jar")
    file("deep/a/b/c/d/level.dat")                                             // past four levels: not looked for
    file("server.properties", "level-name=world\n")
    file("usercache.json", "[]")
    file("crowded/one.txt"); file("crowded/two.txt"); file("crowded/three.txt"); file("crowded/four.txt")
    file("locked/inside.txt")
    chmod(root.appendingPathComponent("locked").path, 0)
    defer { chmod(root.appendingPathComponent("locked").path, 0o755) }
    try! fm.createSymbolicLink(at: root.appendingPathComponent("linked"), withDestinationURL: root.appendingPathComponent("logs"))

    let items = Backups.items(root, scope: .everything)
    let plan = BackupPause.plan(root, items: items)
    equal((plan.held + plan.after).sorted(), items, "every item is copied once, either while paused or after: the backup holds the same files")
    equal(Set(plan.held).intersection(plan.after), [], "and none twice")
    for world in ["world", "world_nether", "world_the_end", "folia_world", "realms", "worlds", "custom"] {
        check(plan.held.contains(world), "\(world) is copied while saving is paused")
    }
    check(plan.held.contains("plugins"), "a plugin's own world makes its folder count as a world (fails closed)")
    check(plan.why["plugins"]?.contains("plugins/MadeUpArena/maps/one/level.dat") == true, "and the log says why: \(plan.why["plugins"] ?? "nothing")")
    check(plan.held.contains("locked"), "a folder that can't be looked through counts as a world (fails closed)")
    check(plan.held.contains("linked"), "a link counts as a world (fails closed)")
    for other in ["bluemap", "logs", "libraries", "crowded"] { check(plan.after.contains(other), "\(other) is copied after saving is back on") }
    check(plan.after.contains("deep"), "a world more than four levels down isn't looked for: a stated limit")
    for loose in ["server.properties", "usercache.json", "bukkit.yml"] { check(plan.held.contains(loose), "the loose file \(loose) is copied while paused") }
    equal(Array(plan.held.prefix(plan.worlds.count)), plan.worlds, "worlds are copied first")
    let tight = BackupPause.plan(root, items: ["crowded"], budget: 3)
    equal(tight.held, ["crowded"], "a folder with more to look at than the budget counts as a world (fails closed)")
    equal(BackupPause.plan(root, items: Backups.items(root, scope: .worlds)).after, [], "a worlds-only backup is copied entirely while paused")
    equal(BackupPause.worldContainer(root), "realms", "the world container is read from bukkit.yml")

    section("Backup pause (K923): a clone, or the old way")
    let clones = folder("pause-plan/GilaMonster/backup-clones")
    equal(BackupPause.cannotClone(root, items: ["world", "bluemap"], clones: clones), nil, "a server on one APFS disk can be cloned")
    equal(BackupPause.cannotClone(root, items: ["world", "linked"], clones: clones), "linked is a link", "a linked item can't, so the live files are archived as before")

    section("Backup pause (K923): files that vanish while being copied")
    let src = "/made/up/server/bluemap"
    equal(BackupPause.vanished(stderr: "cp: \(src)/web/a.png: No such file or directory\ncp: \(src)/web/b: unable to copy extended attributes to /made/up/clone/bluemap/web/b: No such file or directory\n", source: src),
          ["\(src)/web/a.png", "\(src)/web/b"], "cp's vanished-file lines are read")
    equal(BackupPause.vanished(stderr: "cp: \(src)/web/a.png: Permission denied\n", source: src), nil, "any other complaint isn't a vanished file")
    equal(BackupPause.vanished(stderr: "cp: \(src)/a: No such file or directory\ncp: fts_read: Input/output error\n", source: src), nil, "one other complaint among vanished files fails it")
    equal(BackupPause.vanished(stderr: "cp: /made/up/elsewhere/a: No such file or directory\n", source: src), nil, "a path outside the item isn't taken as vanished")
    let copyFrom = folder("pause-plan/vanish-source"), copyTo = folder("pause-plan/vanish-clone")
    write("came back", copyFrom.appendingPathComponent("tiles/back.png"))
    let back = await BackupPause.recover([copyFrom.appendingPathComponent("tiles/back.png").path, copyFrom.appendingPathComponent("tiles/gone.png").path],
                                         source: copyFrom, destination: copyTo)
    equal(back, .copied(gone: [copyFrom.appendingPathComponent("tiles/gone.png").path]), "a file still gone is listed, so the backup says so")
    equal(try? String(contentsOf: copyTo.appendingPathComponent("tiles/back.png"), encoding: .utf8), "came back", "a file that came back is copied again")
    write("unreadable", copyFrom.appendingPathComponent("tiles/locked.png"))
    chmod(copyFrom.appendingPathComponent("tiles/locked.png").path, 0)
    let refused = await BackupPause.cloneItem(copyFrom.appendingPathComponent("tiles"), to: copyTo.appendingPathComponent("again"))
    chmod(copyFrom.appendingPathComponent("tiles/locked.png").path, 0o644)
    check({ if case .failed = refused { true } else { false } }(), "a file that can't be read fails the copy: never a quietly partial backup (\(refused))")

    section("Backup pause (K923): Quit stops a clone copy")
    let before = BackupClones.stopCount
    Backups.cancelInFlight(wait: 0)
    check(BackupClones.stopCount == before + 1, "cancelling backups at Quit also stops clone copies")
    let stopped = await BackupPause.cloneItem(copyFrom.appendingPathComponent("tiles"), to: copyTo.appendingPathComponent("stopped"), stopIf: BackupClones.stopCheck(since: before))
    equal(stopped, .stopped("GilaMonster is quitting."), "a copy begun before Quit asked doesn't go on")
    check(!fm.fileExists(atPath: copyTo.appendingPathComponent("stopped").path), "and copies nothing")
}

/// Black-box, on a stand-in server, against backupNow itself. The stand-in writes a file into each folder named in
/// `mark-save-on` when it's told save-on, before it answers. So a folder whose late file is in the archive was copied
/// after save-on, and one without it was copied before. These checks use only what the code before K923 had, so they
/// can be run against it.
@MainActor func backupPauseLifecycle(jar: URL, jdk: JavaRuntime) async {
    let fm = FileManager.default
    let root = folder("pause/servers/made-up-pause")
    do {
        try fm.copyItem(at: jar, to: root.appendingPathComponent("standin.jar"))
        write("server-port=25594\nserver-ip=127.0.0.1\nmotd=made up\nlevel-name=world\n", root.appendingPathComponent("server.properties"))
        write("settings:\n  world-container: worlds\n", root.appendingPathComponent("bukkit.yml"))
        write("arena", root.appendingPathComponent("worlds/arena/level.dat"))
        write("nether", root.appendingPathComponent("world_nether/DIM-1/region/r.0.0.mca"))
        write("tile", root.appendingPathComponent("bluemap/web/maps/world/tiles/0/x0/z0.png"))
        write("log", root.appendingPathComponent("logs/latest.log"))
        write("one", root.appendingPathComponent("plugins/MadeUpArena/maps/one/level.dat"))
        write("world\nworld_nether\nworlds/arena\nplugins\nbluemap\nlogs\n", root.appendingPathComponent("mark-save-on"))
        let c = try await ServerController.adopt(root: root, name: "Made-up Pause")
        c.requiresEULA = false
        c.profile.software.flavor = .custom
        c.profile.software.jarName = "standin.jar"
        c.profile.software.mcVersion = "26.3"
        c.profile.software.requiredJava = jdk.major
        c.profile.launch.javaPath = jdk.path
        c.profile.launch.preset = .none
        c.profile.launch.maxMemoryMB = 128
        c.profile.launch.minMemoryMB = 64
        c.profile.launch.restartOnCrash = false
        c.profile.backup.enabled = false
        c.profile.backup.scope = .everything
        c.profile.lastPluginCheck = Date()
        c.profile.software.lastCheck = Date()
        await c.start()
        await checkUntil(30, "the stand-in reached running") { c.state == .running }
        defer { if c.state.isLive { c.stop(by: .app("for a check")) } }
        let clones = BackupClones.folder(besideServer: root)
        func archive(_ r: BackupRecord) async -> Set<String> {
            let path = Backups.folder(of: r, profile: c.profile).appendingPathComponent(r.fileName).path
            let out = (try? await Tool.run("/usr/bin/tar", ["-tzf", path]))?.out ?? ""
            return Set(out.split(whereSeparator: \.isNewline).map(String.init).filter { !$0.hasSuffix("/") })
        }
        func live(_ tops: [String]) -> Set<String> {
            var out: Set<String> = []
            for top in tops {
                let url = root.appendingPathComponent(top)
                if !FileOps.isDirectory(url) { out.insert(top); continue }
                let base = url.resolvingSymlinksInPath().path
                for case let f as URL in fm.enumerator(at: url, includingPropertiesForKeys: nil)! where !FileOps.isDirectory(f) && f.lastPathComponent != "session.lock" {
                    out.insert(top + "/" + String(f.resolvingSymlinksInPath().path.dropFirst(base.count + 1)))
                }
            }
            return out
        }
        func sinceLines(_ start: Int) -> [String] { c.console.dropFirst(start).map { $0.text.lowercased() } }

        section("Backup pause (K923): save-on comes before the other folders are copied")
        var start = c.console.count
        let whole = try await c.backupNow(trigger: "manual", scope: .everything)
        let got = await archive(whole)
        for held in ["world", "world_nether", "worlds/arena", "plugins"] {
            check(!got.contains("\(held)/late-save-on.txt"), "\(held) was copied while saving was paused")
        }
        for after in ["bluemap", "logs"] {
            check(got.contains("\(after)/late-save-on.txt"), "\(after) was copied after save-on was answered, so saving wasn't paused for it")
        }
        check(sinceLines(start).contains { $0.contains("automatic saving is now enabled") }, "saving was turned back on")
        // The same files as the folder itself, except the late files written into the worlds after they were copied.
        let tops = Backups.items(root, scope: .everything)
        let expected = live(tops).subtracting(["world/late-save-on.txt", "world_nether/late-save-on.txt", "worlds/arena/late-save-on.txt", "plugins/late-save-on.txt"])
        equal(got.subtracting(expected).sorted(), [], "the archive holds nothing the server folder doesn't")
        equal(expected.subtracting(got).sorted(), [], "and everything it does: the backup still holds every file it held before")
        check(FileOps.children(clones).allSatisfy { !BackupClones.isCloneName($0.lastPathComponent) && !$0.lastPathComponent.hasSuffix(".gilamonster-clone") }, "the clone and its mark are gone")
        let worldsOnly = try await c.backupNow(trigger: "manual", scope: .worlds)
        // The late files from the first backup are in the folder now, so this one holds them too.
        equal(await archive(worldsOnly), live(Backups.items(root, scope: .worlds)), "a worlds-only backup holds every world file")
        let pauseLine = c.console.last { $0.text.contains("Saving was paused for") }
        check(pauseLine != nil, "the log says how long saving was paused: \(c.console.suffix(8).map(\.text))")
        if let pauseLine { print("    \(pauseLine.text)") }

        section("Backup pause (K923): saving someone else turned off stays off")
        start = c.console.count
        c.send("save-off")
        await checkUntil(10, "the stand-in turned saving off") { sinceLines(start).contains { $0.contains("automatic saving is now disabled") } }
        start = c.console.count
        _ = try await c.backupNow(trigger: "manual", scope: .everything)
        check(!sinceLines(start).contains { $0.contains("automatic saving is now enabled") || $0.contains("saving is already turned on") }, "the backup didn't send save-on")
        check(c.issues.contains { $0.id == "wrapper:saving-left-off" }, "and it says saving is off, as an issue")
        start = c.console.count
        c.send("save-on")
        await checkUntil(10, "saving is back on") { sinceLines(start).contains { $0.contains("automatic saving is now enabled") } }

        section("Backup pause (K923): saving turned on by something else during the copy is noted")
        write("x", root.appendingPathComponent("turn-on-after-off"))
        let noted = try await c.backupNow(trigger: "manual", scope: .everything)
        try? fm.removeItem(at: root.appendingPathComponent("turn-on-after-off"))
        check(noted.warning?.contains("turned back on by something else") == true, "the backup carries a note: \(noted.warning ?? "none")")
        check(!c.issues.contains { $0.id == "wrapper:saving-left-off" }, "a confirmed save-on clears the saving-off issue")

        section("Backup pause (K923): a copy that fails after save-on makes no backup, and saving stays on")
        let locked = root.appendingPathComponent("bluemap/web/maps/world/tiles/0/x0/locked.png")
        write("unreadable", locked)
        chmod(locked.path, 0)
        let count = Backups.listAll(c.profile).count
        start = c.console.count
        var threw = false
        do { _ = try await c.backupNow(trigger: "manual", scope: .everything) } catch { threw = true; print("    \(error.localizedDescription)") }
        chmod(locked.path, 0o644)
        try? fm.removeItem(at: locked)
        check(threw, "an unreadable file fails the backup, never a quietly partial one")
        check(sinceLines(start).contains { $0.contains("automatic saving is now enabled") }, "saving was turned back on")
        equal(Backups.listAll(c.profile).count, count, "no backup was kept")
        check(!FileOps.children(Backups.destination(c.profile)).contains { $0.lastPathComponent.hasSuffix(".partial") }, "and no partial file")
        check(FileOps.children(clones).allSatisfy { !BackupClones.isCloneName($0.lastPathComponent) && !$0.lastPathComponent.hasSuffix(".gilamonster-clone") }, "the clone and its mark are gone")

        await backupPauseFailureChecks(c, root: root, clones: clones)
        c.stop(by: .app("for a check"))
        _ = await until(30) { !c.state.isLive }
    } catch { failures.append("backup pause lifecycle: \(error)") }
}

/// The paths only the K923 code has: a world copy that fails, and the pause limit.
@MainActor func backupPauseFailureChecks(_ c: ServerController, root: URL, clones: URL) async {
    func sinceLines(_ start: Int) -> [String] { c.console.dropFirst(start).map { $0.text.lowercased() } }
    func noClone() -> Bool { FileOps.children(clones).allSatisfy { !BackupClones.isCloneName($0.lastPathComponent) && !$0.lastPathComponent.hasSuffix(".gilamonster-clone") } }

    section("Backup pause (K923): a world that can't be copied makes no backup, and saving comes back on")
    let locked = root.appendingPathComponent("world/region/locked.mca")
    write("unreadable", locked)
    chmod(locked.path, 0)
    var start = c.console.count
    var threw = false
    do { _ = try await c.backupNow(trigger: "manual", scope: .everything) } catch { threw = true }
    chmod(locked.path, 0o644)
    try? FileManager.default.removeItem(at: locked)
    check(threw, "the backup failed")
    check(sinceLines(start).contains { $0.contains("automatic saving is now enabled") }, "saving was turned back on")
    check(!sinceLines(start).contains { $0.contains("saving stays paused") }, "it didn't fall back to archiving the live files with saving paused")
    check(noClone(), "the clone and its mark are gone")

    section("Backup pause (K923): the pause limit stops the backup and turns saving back on")
    ServerController.backupPauseLimit = 0
    start = c.console.count
    threw = false
    do { _ = try await c.backupNow(trigger: "manual", scope: .everything) } catch { threw = true }
    ServerController.backupPauseLimit = 600
    check(threw, "past the limit, no backup")
    check(sinceLines(start).contains { $0.contains("automatic saving is now enabled") }, "saving was turned back on")
    check(c.issues.contains { $0.id == ServerController.pauseLimitIssue }, "and it's raised as an issue")
    check(noClone(), "the clone and its mark are gone")
    _ = try? await c.backupNow(trigger: "manual", scope: .everything)
    check(!c.issues.contains { $0.id == ServerController.pauseLimitIssue }, "the next backup that fits clears it")
}
