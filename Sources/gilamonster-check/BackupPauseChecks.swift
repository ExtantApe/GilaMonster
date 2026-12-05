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
    file("bukkit.yml", "settings:\n  world-container: \"./realms\" # made-up container\n")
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
    file("deeper/a/b/c/d/e/session.lock")                                      // past four levels, but a world Paper has open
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
    check(plan.after.contains("deep"), "a closed world more than four levels down isn't found: a stated limit")
    check(plan.held.contains("deeper"), "an open world (its session.lock) is found at any depth within the budget")
    for loose in ["server.properties", "usercache.json", "bukkit.yml"] { check(plan.held.contains(loose), "the loose file \(loose) is copied while paused") }
    equal(Array(plan.held.prefix(plan.worlds.count)), plan.worlds, "worlds are copied first")
    let tight = BackupPause.plan(root, items: ["crowded"], budget: 3)
    equal(tight.held, ["crowded"], "a folder with more to look at than the budget counts as a world (fails closed)")
    equal(BackupPause.plan(root, items: Backups.items(root, scope: .worlds)).after, [], "a worlds-only backup is copied entirely while paused")
    equal(BackupPause.worldContainer(root), "realms", "the world container is read from bukkit.yml, ./realms included")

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

    section("Backup pause (K923): only cp finishing on its own can mean files vanished")
    let tools = folder("pause-plan/tools")
    func tool(_ name: String, _ body: String) -> String {
        let url = tools.appendingPathComponent(name)
        write("#!/bin/sh\n" + body + "\n", url)
        chmod(url.path, 0o755)
        return url.path
    }
    let vanishSource = copyFrom.appendingPathComponent("tiles")
    let saved = BackupPause.copyTool
    defer { BackupPause.copyTool = saved }
    BackupPause.copyTool = tool("vanish-exit1", "echo \"cp: $2/x.png: No such file or directory\" >&2; exit 1")
    equal(await BackupPause.cloneItem(vanishSource, to: copyTo.appendingPathComponent("t1")), .copied(gone: [vanishSource.path + "/x.png"]), "exit 1 with only vanished files: those files are gone, the copy stands")
    BackupPause.copyTool = tool("vanish-exit2", "echo \"cp: $2/x.png: No such file or directory\" >&2; exit 2")
    let rt2 = await BackupPause.cloneItem(vanishSource, to: copyTo.appendingPathComponent("t2"))
    check({ if case .failed = rt2 { true } else { false } }(), "another exit status fails, whatever it said")
    BackupPause.copyTool = tool("vanish-killed", "echo \"cp: $2/x.png: No such file or directory\" >&2; kill -9 $$")
    let rt3 = await BackupPause.cloneItem(vanishSource, to: copyTo.appendingPathComponent("t3"))
    check({ if case .failed = rt3 { true } else { false } }(), "a killed cp fails, whatever it said")
    BackupPause.copyTool = saved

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

        section("BlueMap maps switch (K1023 part F): a running server's backup, made from a clone, leaves out only the maps")
        c.profile.backup.leavesOutMapTiles = true
        let tileBefore = try? String(contentsOf: root.appendingPathComponent("bluemap/web/maps/world/tiles/0/x0/z0.png"), encoding: .utf8)
        let noMaps = try await c.backupNow(trigger: "manual", scope: .everything)
        c.profile.backup.leavesOutMapTiles = false
        let gotNoMaps = await archive(noMaps)
        check(!gotNoMaps.contains { $0.hasPrefix("bluemap/web/maps") }, "nothing under bluemap/web/maps is in it: \(gotNoMaps.filter { $0.hasPrefix("bluemap") }.sorted())")
        check(gotNoMaps.contains("bluemap/late-save-on.txt") && gotNoMaps.contains("worlds/arena/level.dat") && gotNoMaps.contains("plugins/MadeUpArena/maps/one/level.dat"), "everything beside the maps is, including a plugin folder named maps")
        equal(noMaps.mapTilesLeftOut ?? [], ["bluemap/web/maps"], "the record names the folder left out")
        equal(try? String(contentsOf: root.appendingPathComponent("bluemap/web/maps/world/tiles/0/x0/z0.png"), encoding: .utf8), tileBefore, "the live tile is untouched")
        check(FileOps.children(clones).allSatisfy { !BackupClones.isCloneName($0.lastPathComponent) && !$0.lastPathComponent.hasSuffix(".gilamonster-clone") }, "the clone and its mark are gone")

        section("Backup pause (K923): saving someone else turned off stays off")
        start = c.console.count
        c.send("save-off")
        await checkUntil(10, "the stand-in turned saving off") { sinceLines(start).contains { $0.contains("automatic saving is now disabled") } }
        start = c.console.count
        let leftOffRecord = try await c.backupNow(trigger: "manual", scope: .everything)
        check(!sinceLines(start).contains { $0.contains("automatic saving is now enabled") || $0.contains("saving is already turned on") }, "the backup didn't send save-on")
        check(c.issues.contains { $0.id == "wrapper:saving-left-off" }, "and it says saving is off, as an issue")
        // K943: the backup says saving was already off, and that it can't tell whether the worlds match.
        check(leftOffRecord.warning?.contains("Saving was already off when this backup began. GilaMonster didn't turn it off and left it as it was. GilaMonster can't tell whether something turned saving back on while the worlds were copied, so they may not match each other exactly.") == true,
              "the backup carries the whole already-off note: \(leftOffRecord.warning ?? "none")")
        check(!sinceLines(start).contains { $0.contains("saving was paused for") }, "the log doesn't say saving was paused")
        check(sinceLines(start).contains { $0.contains("saving was already off, so gilamonster left it off while") }, "it says saving was already off and left off")
        check(c.issues.first { $0.id == "wrapper:saving-left-off" }?.explanation.map { $0.hasPrefix("Saving was already off when GilaMonster paused it (typed save-off, a plugin, or another backup tool), so it was left off after ") && $0.hasSuffix("backup. While it's off, nothing played since is saved if the server crashes.") } == true, "the issue gives the whole already-off sentence: \(c.issues.first { $0.id == "wrapper:saving-left-off" }?.explanation ?? "none")")

        section("Save-pause lock (K943): a backup that joins a pause on saving that was already off gets the note too")
        let ownerOffShare = try await c.beginSavingPause()
        let joinedOff = try await c.backupNow(trigger: "manual", scope: .worlds)
        check(joinedOff.warning?.contains("Saving was already off when this backup began") == true, "the joined backup carries the note: \(joinedOff.warning ?? "none")")
        start = c.console.count
        equal(await c.endSavingPause(ownerOffShare.hold, after: "a check"), .leftOff, "the last to end leaves saving off")
        check(!sinceLines(start).contains { $0.contains("automatic saving is now enabled") }, "and sends no save-on")

        section("Save-pause lock (K943): a backup with no clone on saving that was already off gets the note")
        let link = root.appendingPathComponent("linked")
        try fm.createSymbolicLink(at: link, withDestinationURL: root.appendingPathComponent("logs"))
        start = c.console.count
        let unclonedOff = try? await c.backupNow(trigger: "manual", scope: .everything)
        check(sinceLines(start).contains { $0.contains("can't be cloned") }, "the link means no clone")
        check(unclonedOff?.warning?.contains("Saving was already off when this backup began") == true, "the note is there without a clone too: \(unclonedOff?.warning ?? "none")")
        try? fm.removeItem(at: link)
        start = c.console.count
        c.send("save-on")
        await checkUntil(10, "saving is back on") { sinceLines(start).contains { $0.contains("automatic saving is now enabled") } }

        section("Save-pause lock (K943): with no clone, saving turned on by something else during the archive is noted")
        try fm.createSymbolicLink(at: link, withDestinationURL: root.appendingPathComponent("logs"))
        write("x", root.appendingPathComponent("turn-on-after-off"))
        let archivedOn = try? await c.backupNow(trigger: "manual", scope: .everything)
        try? fm.removeItem(at: root.appendingPathComponent("turn-on-after-off"))
        try? fm.removeItem(at: link)
        check(archivedOn?.warning?.contains("while the files were being archived") == true, "the backup carries the note: \(archivedOn?.warning ?? "none")")
        if let archivedOn {
            let listed = Backups.listAll(c.profile).first { $0.fileName == archivedOn.fileName }
            check(listed?.warning?.contains("while the files were being archived") == true, "and so does its file beside the archive, read back: \(listed?.warning ?? "none")")
        }

        section("Save-pause lock (K943): autosave turned on over the management connection counts as saving on")
        let savedTimeout = ServerController.saveOnTimeout, savedEvery = ServerController.recheckEvery, savedLimit = ServerController.recheckLimit
        ServerController.saveOnTimeout = .milliseconds(100)
        ServerController.recheckEvery = .milliseconds(500)
        write("x", root.appendingPathComponent("rpc-autosave-on"))
        start = c.console.count
        _ = try? await c.backupNow(trigger: "manual", scope: .worlds)
        check(c.pauseLock != nil, "save-on wasn't answered in time, so GilaMonster keeps the lock")
        check(sinceLines(start).contains { $0.contains("keeps other backup tools from copying while saving may be off") }, "and says why")
        // Only now may the stand-in send its autosave line. It used to follow a fixed 300 ms delay, which a busy run
        // could outlast before the check above, so the lock was already gone (K943 flake).
        write("x", root.appendingPathComponent("rpc-autosave-go"))
        await checkUntil(10, "the autosave line lets go of the lock") { c.pauseLock == nil }
        check(sinceLines(start).contains { $0.contains("the server says saving is on, so gilamonster let other backup tools copy again") }, "and the log says so")
        check(!c.issues.contains { $0.id == "wrapper:saving-off" }, "and the saving-off issue is cleared")
        try? fm.removeItem(at: root.appendingPathComponent("rpc-autosave-on"))
        try? fm.removeItem(at: root.appendingPathComponent("rpc-autosave-go"))

        section("Save-pause lock (K943): a server that never confirms saving on gets the lock back at the limit")
        ServerController.recheckLimit = 2
        write("x", root.appendingPathComponent("ignore-save-on"))
        start = c.console.count
        _ = try? await c.backupNow(trigger: "manual", scope: .worlds)
        check(c.pauseLock != nil, "the lock is kept while saving may be off")
        await checkUntil(10, "it lets go at the limit") { c.pauseLock == nil }
        check(sinceLines(start).contains { $0.contains("still hasn't confirmed saving is on after") }, "the log says why")
        check(c.issues.contains { $0.id == "wrapper:saving-off" }, "and the issue about saving stays")
        try? fm.removeItem(at: root.appendingPathComponent("ignore-save-on"))
        ServerController.saveOnTimeout = savedTimeout
        ServerController.recheckEvery = savedEvery
        ServerController.recheckLimit = savedLimit
        start = c.console.count
        c.send("save-on")
        await checkUntil(10, "saving is back on") { sinceLines(start).contains { $0.contains("saving is") } }
        check(!c.issues.contains { $0.id == "wrapper:saving-off" }, "the server's own answer clears it")

        section("Backup pause (K923): saving turned on by something else during the copy is noted")
        write("x", root.appendingPathComponent("turn-on-after-off"))
        let noted = try await c.backupNow(trigger: "manual", scope: .everything)
        try? fm.removeItem(at: root.appendingPathComponent("turn-on-after-off"))
        check(noted.warning?.contains("turned back on by something else") == true, "the backup carries a note: \(noted.warning ?? "none")")
        check(!c.issues.contains { $0.id == "wrapper:saving-left-off" }, "a confirmed save-on clears the saving-off issue")

        section("Backup pause (K923): a broadcast that quotes the reply doesn't count as saving back on")
        write("x", root.appendingPathComponent("echo-save-on"))
        _ = try? await c.backupNow(trigger: "manual", scope: .worlds)
        try? fm.removeItem(at: root.appendingPathComponent("echo-save-on"))
        check(c.issues.contains { $0.id == "wrapper:saving-off" }, "only \"[Server] Automatic saving is now enabled\" came back, so saving may still be off, and it says so")
        start = c.console.count
        c.send("save-on")
        await checkUntil(10, "saving is back on") { sinceLines(start).contains { $0.contains("saving is already turned on") || $0.contains("automatic saving is now enabled") } }

        section("Backup pause (K923): after a backup left saving off, the owner's save-on holds for later copies")
        start = c.console.count
        c.send("save-off")
        await checkUntil(10, "the stand-in turned saving off") { sinceLines(start).contains { $0.contains("automatic saving is now disabled") } }
        _ = try await c.backupNow(trigger: "manual", scope: .worlds)
        check(c.issues.contains { $0.id == "wrapper:saving-left-off" }, "the backup left it off, and said so")
        start = c.console.count
        c.send("save-on")
        await checkUntil(10, "the owner turned saving back on") { sinceLines(start).contains { $0.contains("automatic saving is now enabled") } }
        check(!c.issues.contains { $0.id == "wrapper:saving-left-off" }, "the server saying saving is on clears the Saving is off issue at once")
        // Test copies are made by copyServerForTrial since K935, in a marked folder; plenty of room is made up.
        let savedProbe = TrialCopyPlan.spaceProbe
        TrialCopyPlan.spaceProbe = { _ in (free: 900_000_000_000, total: 1_000_000_000_000) }
        defer { TrialCopyPlan.spaceProbe = savedProbe }
        var trialNumber = 0
        func trialFolder() -> URL {
            trialNumber += 1
            let copy = folder("pause-lab").appendingPathComponent(DrillCopies.usualFolderName).appendingPathComponent("trial-pause-\(trialNumber)", isDirectory: true)
            check(TrialCopies.begin(copy), "the test copy's folder was made, with its mark")
            return copy
        }
        func labCopy(_ name: String) async {
            let copy = trialFolder()
            let from = c.console.count
            do { try await c.copyServerForTrial(to: copy) } catch { check(false, "the Lab copy failed: \(error)") }
            let lines = sinceLines(from)
            check(lines.contains { $0.contains("automatic saving is now disabled") }, "\(name): the Lab copy paused saving")
            check(lines.contains { $0.contains("automatic saving is now enabled") }, "\(name): and turned it back on")
            TrialCopies.finish(copy)
        }
        await labCopy("before a restart")
        c.stop(by: .app("for a check"))
        await checkUntil(30, "the stand-in stopped") { !c.state.isLive }
        await c.start()
        await checkUntil(30, "the stand-in is running again") { c.state == .running }
        await labCopy("after a restart")

        section("Backup pause (K923): a backup that starts during a Lab copy leaves saving on after both")
        // In a world, so the test copy copies them with saving paused (K935: only worlds are).
        let many = root.appendingPathComponent("world/many", isDirectory: true)
        for d in 0..<60 {
            try FileOps.ensureDir(many.appendingPathComponent("d\(d)"))
            for f in 0..<500 { fm.createFile(atPath: many.appendingPathComponent("d\(d)/t\(f).png").path, contents: nil) }
        }
        start = c.console.count
        let labFolder = trialFolder()
        final class Done: @unchecked Sendable { var at: Date? }
        let labDone = Done()
        let lab = Task { @MainActor in
            defer { labDone.at = Date() }
            try await c.copyServerForTrial(to: labFolder)
        }
        await checkUntil(15, "the Lab copy paused saving and saved") { sinceLines(start).contains { $0.contains("saved the game") } }
        let backupBegan = Date()
        _ = try? await c.backupNow(trigger: "manual", scope: .worlds)
        _ = try? await lab.value
        check(labDone.at.map { $0 > backupBegan } ?? false, "the Lab copy was still running when the backup began, so they overlapped")
        start = c.console.count
        c.send("save-on")
        await checkUntil(10, "the stand-in answered save-on") { sinceLines(start).contains { $0.contains("saving is") } }
        check(sinceLines(start).contains { $0.contains("saving is already turned on") }, "saving was on after both ended")
        try? fm.removeItem(at: many)
        TrialCopies.finish(labFolder)

        section("Backup pause (K923): a copy that joins a pause waits for the flush, with its real result")
        write("x", root.appendingPathComponent("slow-flush"))
        start = c.console.count
        let firstShare = Task { @MainActor in try await c.beginSavingPause() }
        while c.savingGroup == nil { await Task.yield() }
        let joinedAt = Date()
        let joiner = try await c.beginSavingPause()
        let joinerWaited = Date().timeIntervalSince(joinedAt)
        let flushedBefore = sinceLines(start).contains { $0.contains("saved the game") }
        let firstResult = try await firstShare.value
        try? fm.removeItem(at: root.appendingPathComponent("slow-flush"))
        check(flushedBefore, "the joining copy returned only after \"Saved the game\" (waited \(String(format: "%.1f", joinerWaited)) s)")
        check(joiner.saved && firstResult.saved, "both copies see the flush confirmed")
        start = c.console.count
        await c.endSavingPause(joiner.hold, after: "a check")
        check(!sinceLines(start).contains { $0.contains("automatic saving is now enabled") }, "the first copy to end leaves saving paused for the other")
        await c.endSavingPause(firstResult.hold, after: "a check")
        check(sinceLines(start).contains { $0.contains("automatic saving is now enabled") }, "the last copy to end turns saving back on")

        section("Backup pause (K923): a copy that joins sees a flush that failed")
        write("x", root.appendingPathComponent("crash-on-flush"))
        let crashFirst = Task { @MainActor in try await c.beginSavingPause() }
        while c.savingGroup == nil { await Task.yield() }
        let crashJoiner = try await c.beginSavingPause()
        let crashResult = try await crashFirst.value
        try? fm.removeItem(at: root.appendingPathComponent("crash-on-flush"))
        check(!crashJoiner.saved, "the joining copy is told the flush wasn't confirmed")
        check(!crashResult.saved, "and so is the first")
        await c.endSavingPause(crashJoiner.hold, after: "a check")
        await c.endSavingPause(crashResult.hold, after: "a check")
        await checkUntil(30, "the stand-in that died during the flush has stopped") { !c.state.isLive }
        await c.start()
        await checkUntil(30, "the stand-in is running again") { c.state == .running }

        section("Backup pause (K923): a share from before a restart leaves the new process's issues alone")
        let oldShare = try await c.beginSavingPause()
        c.stop(by: .app("for a check"))
        await checkUntil(30, "the stand-in stopped") { !c.state.isLive }
        await c.start()
        await checkUntil(30, "the stand-in is running again") { c.state == .running }
        write("x", root.appendingPathComponent("ignore-save-on"))
        _ = try? await c.backupNow(trigger: "manual", scope: .worlds)
        try? fm.removeItem(at: root.appendingPathComponent("ignore-save-on"))
        check(c.issues.contains { $0.id == "wrapper:saving-off" }, "the new process's unconfirmed save-on is an issue")
        await c.endSavingPause(oldShare.hold, after: "a check")
        check(c.issues.contains { $0.id == "wrapper:saving-off" }, "ending the share from before the restart doesn't clear it")
        start = c.console.count
        c.send("save-on")
        await checkUntil(10, "saving is back on") { sinceLines(start).contains { $0.contains("saving is") } }

        section("Backup pause (K923): a backup that joined another copy's pause says so at its limit")
        let labShare = try await c.beginSavingPause()
        ServerController.backupPauseLimit = 0
        var limitMessage = ""
        do { _ = try await c.backupNow(trigger: "manual", scope: .worlds) } catch { limitMessage = error.localizedDescription }
        ServerController.backupPauseLimit = 600
        check(limitMessage.contains("other copy"), "the error says saving stays paused for the other copy: \(limitMessage)")
        start = c.console.count
        await c.endSavingPause(labShare.hold, after: "a check")
        check(sinceLines(start).contains { $0.contains("automatic saving is now enabled") }, "and the other copy turns it back on when it ends")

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
        await backupCloneSpaceLifecycle(c, root: root, clones: clones)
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

    section("Backup pause (K923): at the pause limit saving goes back on at once, even with cp ignoring the stop")
    let stubborn = folder("pause-tools").appendingPathComponent("stubborn-cp")
    write("#!/usr/bin/perl\n$SIG{TERM} = 'IGNORE';\nsleep 60;\n", stubborn)
    chmod(stubborn.path, 0o755)
    let savedTool = BackupPause.copyTool
    BackupPause.copyTool = stubborn.path
    ServerController.backupPauseLimit = 1
    ServerController.pauseKillGrace = 6
    let kept = Backups.listAll(c.profile).count
    start = c.console.count
    let began = Date()
    final class Ended: @unchecked Sendable { var at: Date?; var threw = false }
    let ended = Ended()
    let run = Task { @MainActor in
        do { _ = try await c.backupNow(trigger: "manual", scope: .everything) } catch { ended.threw = true }
        ended.at = Date()
    }
    await checkUntil(5, "save-on was answered within seconds of the limit") { sinceLines(start).contains { $0.contains("automatic saving is now enabled") } }
    check(ended.at == nil, "while the copy that ignores the stop was still running")
    await run.value
    BackupPause.copyTool = savedTool
    ServerController.backupPauseLimit = 600
    ServerController.pauseKillGrace = 10
    check(ended.threw, "the backup failed")
    check((ended.at ?? .distantFuture).timeIntervalSince(began) < 30, "cp was killed after the grace period, long before its 60 s: \(Int((ended.at ?? began).timeIntervalSince(began))) s")
    equal(Backups.listAll(c.profile).count, kept, "and no backup was kept")
    check(noClone(), "the clone and its mark are gone")
}
