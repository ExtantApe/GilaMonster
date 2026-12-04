import Foundation
@testable import GilaMonsterCore

/// Offline, made-up servers only: a restore never moves aside or replaces a folder that holds backups or the Shelf,
/// whichever folder it involves, and the rollback and part-way messages say what's true (K1023 sixth review).
@MainActor func restorePlaceChecks() async {
    func text(_ url: URL) -> String { (try? String(contentsOf: url, encoding: .utf8)) ?? "" }
    func noWork(_ root: URL) -> Bool { FileOps.children(ServerPaths(root: root).meta).allSatisfy { !$0.lastPathComponent.hasPrefix("restore-") } }

    section("Upgrade rollback (K1023 sixth review): a backup folder chosen inside the server after the upgrade survives the rollback")
    let root = folder("rollback-moved-server")
    let away = folder("rollback-moved-outside")
    defer { try? FileManager.default.removeItem(at: root); try? FileManager.default.removeItem(at: away) }
    write("level-name=world\nmotd=made up\n", root.appendingPathComponent("server.properties"))
    write("old world", root.appendingPathComponent("world/level.dat"))
    write("old jar", root.appendingPathComponent("paper-26.1-12.jar"))
    guard let c = try? await ServerController.adopt(root: root, name: "Made-up Moved") else { failures.append("the made-up server for the moved-folder rollback couldn't be adopted"); return }
    defer { c.stopTicker() }
    c.profile.lastPluginCheck = Date(); c.profile.software.lastCheck = Date()
    try? Backups.claim(away, for: c.profile.id)
    c.profile.backup.destination = away.path
    write("new jar", c.paths.staged.appendingPathComponent("jars/paper-26.3-9.jar"))
    let build = SoftwareBuild(flavor: .paper, mcVersion: "26.3", build: 9, channel: "STABLE", downloadURL: "https://x", fileName: "paper-26.3-9.jar", hashes: ExpectedHashes())
    c.enqueue(PendingChange(kind: .software(stagedFile: "jars/paper-26.3-9.jar", build: build, needsBackup: true), summary: "Up"))
    await c.applyPending()
    guard let upgrade = c.activeUpgrade else { failures.append("the upgrade for the moved-folder rollback didn't go ahead: \(c.pending.map { $0.conflict ?? "" })"); return }
    check(URL(fileURLWithPath: upgrade.backupFolder).standardizedFileURL == away.standardizedFileURL, "its restore point is in the folder outside the server")
    write("upgraded world", root.appendingPathComponent("world/level.dat"))

    // S1: the saved backup folder is the server folder itself, the restore point outside. The restore would refuse,
    // so the rollback has to refuse before the stop.
    c.profile.backup.destination = root.path
    let topBefore = Set(FileOps.children(root).map(\.lastPathComponent))
    var said: String?
    do { try await c.rollBackUpgrade() } catch { said = error.localizedDescription }
    check(said?.contains("The rollback wasn't started") == true && said?.contains("server folder itself") == true && said?.contains("wasn't stopped") == true, "a saved backup folder that's the server folder refuses before the stop: \(said ?? "it didn't fail")")
    equal(Set(FileOps.children(root).map(\.lastPathComponent)), topBefore, "nothing in the server folder moved, and no Shelf was made")
    check(c.activeUpgrade == upgrade && c.shelved.isEmpty, "the upgrade is still waiting for a decision")

    // M1: the owner picks a new folder at the top of the server, and it gets a newer backup.
    let inside = root.appendingPathComponent("backups", isDirectory: true)
    said = nil
    do { try c.chooseBackupFolder(inside) } catch { said = error.localizedDescription }
    check(said == nil && c.profile.backup.destination == inside.path, "a new folder at the top is taken as the backup folder: \(said ?? "")")
    let newer = (try? await c.backupNow(trigger: "manual", scope: .worlds))?.fileName
    check(newer != nil && FileOps.exists(inside.appendingPathComponent(newer ?? "-")), "a newer backup is made there")
    said = nil
    do { try await c.rollBackUpgrade() } catch { said = error.localizedDescription }
    check(said == nil, "the rollback works: \(said ?? "")")
    equal(text(root.appendingPathComponent("world/level.dat")), "old world", "the world from before the upgrade is back")
    check(FileOps.exists(inside.appendingPathComponent(newer ?? "-")), "the newer backup in the folder inside the server is still there")
    equal(c.shelved.count, 1, "the upgraded server is listed on the Shelf")
    let shelfFile = c.shelved.first?.fileName ?? "-"
    check(FileOps.exists(Backups.shelf(c.profile).appendingPathComponent(shelfFile)), "and its archive, the only copy of the upgraded server, is still in the Shelf")
    check(noWork(root), "the restore's work folder is gone")

    section("Rollback, resume, rename, merge and restore (K1023 eighth review): the second location as the server folder refuses before the stop")
    // The server here is stopped, so these show the check runs first and that nothing was made or changed; with the
    // check gone, each call goes on to stop, write and fail later, with other words.
    // A whole-folder backup to try the restore with, made before the second location is set.
    let whole8 = try? await c.backupNow(trigger: "manual", scope: .everything)
    check(whole8 != nil, "a whole-folder backup is made for the restore case")
    c.profile.backup.mirror = root.path
    let shelf8 = Backups.shelf(c.profile)
    let shelfFiles8 = Set(FileOps.children(shelf8).map(\.lastPathComponent))
    let made8 = Backups.list(c.profile).count
    let top8 = Set(FileOps.children(root).map(\.lastPathComponent))
    func mirrorRefusal(_ said: String?, lead: String, tail: String) -> Bool {
        guard let said else { return false }
        return said.hasPrefix(lead + ":") && said.contains("the second location (Also copy to) \(root.path) is the server folder itself")
            && said.contains("choose Stop next to Also copy to") && said.hasSuffix(tail)
    }
    func unchanged8(_ what: String) {
        equal(Set(FileOps.children(root).map(\.lastPathComponent)), top8, "\(what): nothing at the top of the server folder moved")
        equal(Backups.list(c.profile).count, made8, "\(what): no backup or restore point was made")
        equal(Set(FileOps.children(shelf8).map(\.lastPathComponent)), shelfFiles8, "\(what): nothing was written to the Shelf")
        check(noWork(root), "\(what): no restore work folder was made")
    }
    said = nil
    if !c.shelved.isEmpty { do { try await c.resumeShelved(c.shelved[0]) } catch { said = error.localizedDescription } }
    check(mirrorRefusal(said, lead: "The shelved upgrade wasn't brought back", tail: "Nothing was changed, and the server wasn't stopped."), "bringing back a shelved upgrade refuses first, naming the second location: \(said ?? "it didn't fail")")
    equal(c.shelved.count, 1, "and it's still on the Shelf")
    unchanged8("resume")
    said = nil
    do { try await c.applyRename(RenamePlan(title: "Made-up rename")) } catch { said = error.localizedDescription }
    check(mirrorRefusal(said, lead: "The rename wasn't started", tail: "Nothing was renamed, and the server wasn't stopped."), "a rename refuses first: \(said ?? "it didn't fail")")
    unchanged8("rename")
    said = nil
    let merge8 = MergePlan(from: PlayerRef(uuid: "00000000-0000-0000-0000-00000000000c", name: nil), to: PlayerRef(uuid: "00000000-0000-0000-0000-00000000000d", name: nil))
    do { try await c.mergePlayers(merge8) } catch { said = error.localizedDescription }
    check(mirrorRefusal(said, lead: "The merge wasn't started", tail: "Nothing was merged, and the server wasn't stopped."), "a merge refuses first: \(said ?? "it didn't fail")")
    unchanged8("merge")
    said = nil
    if let any = whole8 {
        // MF2 (ninth review): the restore is busy while the place check runs, so Start can't slip in.
        var busyDuring: String?, startableDuring = true
        c.placeCheckStandIn = { busyDuring = $0.busyWith; startableDuring = $0.canStartNow }
        do { try await c.restoreBackup(any) } catch { said = error.localizedDescription }
        c.placeCheckStandIn = nil
        check(mirrorRefusal(said, lead: "The restore wasn't started", tail: "No safety backup was made."), "a restore refuses before its safety backup: \(said ?? "it didn't fail")")
        equal(busyDuring, "Restoring a backup", "the restore holds the busy mark while its place check runs")
        check(!startableDuring, "so Start can't be pressed during the check")
        check(c.busyWith == nil, "and the refusal lets the busy mark go")
        unchanged8("restore")
    } else {
        failures.append("no whole-folder backup to try the restore refusal with")
    }
    c.profile.backup.mirror = nil
    said = nil
    if !c.shelved.isEmpty { do { try await c.resumeShelved(c.shelved[0]) } catch { said = error.localizedDescription } }
    check(said == nil && c.activeUpgrade != nil, "with the second location stopped, bringing it back works: \(said ?? "")")
    let waiting8 = c.activeUpgrade
    let shelfAfter8 = Set(FileOps.children(shelf8).map(\.lastPathComponent))
    let topAfter8 = Set(FileOps.children(root).map(\.lastPathComponent))
    c.profile.backup.mirror = root.path
    said = nil
    do { try await c.rollBackUpgrade() } catch { said = error.localizedDescription }
    check(mirrorRefusal(said, lead: "The rollback wasn't started", tail: "Nothing was rolled back, and the server wasn't stopped."), "a rollback refuses before the stop and the Shelf archive: \(said ?? "it didn't fail")")
    check(c.activeUpgrade == waiting8 && c.shelved.isEmpty, "the upgrade is still waiting, and nothing went on the Shelf list")
    equal(Set(FileOps.children(shelf8).map(\.lastPathComponent)), shelfAfter8, "no Shelf archive was written")
    equal(Set(FileOps.children(root).map(\.lastPathComponent)), topAfter8, "and nothing at the top moved")
    c.profile.backup.mirror = nil

    section("Restore (K1023 sixth review): an old archive's copy of a folder that now holds backups doesn't replace it")
    let old = folder("restore-named-server")
    let oldAway = folder("restore-named-outside")
    defer { try? FileManager.default.removeItem(at: old); try? FileManager.default.removeItem(at: oldAway) }
    write("old world", old.appendingPathComponent("world/level.dat"))
    write("an old note", old.appendingPathComponent("backups/old-note.txt"))
    write("old settings", old.appendingPathComponent("data/settings.txt"))
    var profile = ServerProfile(); profile.backup.destination = oldAway.path
    if let point = try? await Backups.create(profile, root: old, trigger: "manual") {
        try? FileManager.default.removeItem(at: old.appendingPathComponent("backups"))
        let liveFolder = old.appendingPathComponent("backups", isDirectory: true)
        try? Backups.claim(liveFolder, for: profile.id)
        write("a newer backup", liveFolder.appendingPathComponent("2026-03-01_00-00-00_manual.tar.gz"))
        write("changed world", old.appendingPathComponent("world/level.dat"))
        profile.backup.destination = liveFolder.path
        said = nil
        var kept: [String] = []
        do { kept = try await Backups.restore(point, profile: profile, root: old, from: oldAway) } catch { said = error.localizedDescription }
        check(said == nil, "the restore works: \(said ?? "")")
        equal(kept, ["backups"], "and it reports the folder it kept, for the log (K1023 seventh review)")
        check(ServerController.keptLiveNote(kept)?.contains("Kept backups as it is: it now holds only backups") == true, "the log line says so")
        equal(text(old.appendingPathComponent("world/level.dat")), "old world", "the world is back")
        equal(text(liveFolder.appendingPathComponent("2026-03-01_00-00-00_manual.tar.gz")), "a newer backup", "the live backup folder is still there with its newer backup")
        check(!FileOps.exists(liveFolder.appendingPathComponent("old-note.txt")), "and the archive's old copy of that folder wasn't put in its place")
        check(noWork(old), "the work folder is gone")

        // An item that now holds the backup folder next to server files can't be put back without replacing it.
        let nested = old.appendingPathComponent("data/backups", isDirectory: true)
        try? Backups.claim(nested, for: profile.id)
        write("a nested backup", nested.appendingPathComponent("2026-03-02_00-00-00_manual.tar.gz"))
        write("new settings", old.appendingPathComponent("data/settings.txt"))
        profile.backup.destination = nested.path
        let before = Set(FileOps.children(old).map(\.lastPathComponent))
        said = nil
        do { try await Backups.restore(point, profile: profile, root: old, from: oldAway) } catch { said = error.localizedDescription }
        check(said?.contains("The restore wasn't started") == true && said?.contains("own copy of data") == true && said?.contains("weren't touched") == true, "a backup folder inside an item the archive would replace refuses: \(said ?? "it didn't fail")")
        equal(text(nested.appendingPathComponent("2026-03-02_00-00-00_manual.tar.gz")), "a nested backup", "the nested backup is still there")
        equal(text(old.appendingPathComponent("data/settings.txt")), "new settings", "and the server's file beside it is unchanged")
        equal(Set(FileOps.children(old).map(\.lastPathComponent)), before, "nothing at the top moved")
        check(noWork(old), "and no work folder is left")

        // L3: a place whose real path can't be found refuses, as a backup does.
        profile.backup.destination = liveFolder.path
        Backups.unresolvableStandIn = { $0.hasSuffix("/backups") }
        said = nil
        do { try await Backups.restore(point, profile: profile, root: old, from: oldAway) } catch { said = error.localizedDescription }
        Backups.unresolvableStandIn = nil
        check(said?.contains("The restore wasn't started") == true && said?.contains("couldn't find where") == true, "a backup folder whose real place can't be found refuses: \(said ?? "it didn't fail")")
        equal(Set(FileOps.children(old).map(\.lastPathComponent)), before, "and nothing moved")
        check(noWork(old), "and no work folder was made")
    } else {
        failures.append("the made-up backup for the folder-name restore check couldn't be made")
    }

    section("Restore (K1023 sixth review): worlds, settings and plugins from the server folder itself refuses")
    let flat = folder("restore-flat-server")
    defer { try? FileManager.default.removeItem(at: flat) }
    write("old world", flat.appendingPathComponent("world/level.dat"))
    write("motd=made up\n", flat.appendingPathComponent("server.properties"))
    let flatAway = folder("restore-flat-outside")
    defer { try? FileManager.default.removeItem(at: flatAway) }
    var flatProfile = ServerProfile(); flatProfile.backup.destination = flatAway.path
    let standard = try? await Backups.create(flatProfile, root: flat, trigger: "manual", scope: .standard)
    let worldsOnly = try? await Backups.create(flatProfile, root: flat, trigger: "manual", scope: .worlds)
    if let standard, let worldsOnly {
        for record in [standard, worldsOnly] {
            let sidecar = record.fileName.replacingOccurrences(of: ".tar.gz", with: ".json")
            try? FileManager.default.copyItem(at: flatAway.appendingPathComponent(record.fileName), to: flat.appendingPathComponent(record.fileName))
            try? FileManager.default.copyItem(at: flatAway.appendingPathComponent(sidecar), to: flat.appendingPathComponent(sidecar))
        }
        flatProfile.backup.destination = flat.path
        let sidecar = standard.fileName.replacingOccurrences(of: ".tar.gz", with: ".json")
        let sidecarBefore = text(flat.appendingPathComponent(sidecar))
        check(!sidecarBefore.isEmpty, "the restore point's record is in the server folder")
        write("changed world", flat.appendingPathComponent("world/level.dat"))
        said = nil
        do { try await Backups.restore(standard, profile: flatProfile, root: flat, from: flat) } catch { said = error.localizedDescription }
        check(said?.contains("The restore wasn't started") == true && said?.contains("server folder itself") == true, "it refuses: \(said ?? "it didn't fail")")
        check(said?.contains("The server's files weren't touched") == true && said?.contains("Nothing was changed") == false, "saying exactly what wasn't touched")
        equal(text(flat.appendingPathComponent("world/level.dat")), "changed world", "the world is unchanged")
        equal(text(flat.appendingPathComponent(sidecar)), sidecarBefore, "and so is the restore point's record")
        said = nil
        do { try await Backups.restore(worldsOnly, profile: flatProfile, root: flat, from: flat) } catch { said = error.localizedDescription }
        check(said == nil && text(flat.appendingPathComponent("world/level.dat")) == "old world", "a worlds-only restore from there still works: \(said ?? "")")
    } else {
        failures.append("the made-up backups in the server folder couldn't be made")
    }

    section("Restore (K1023 seventh review): a mirror inside the server folder is never moved aside or replaced")
    let mirrored = folder("restore-mirror-server")
    let mirroredAway = folder("restore-mirror-outside")
    defer { try? FileManager.default.removeItem(at: mirrored); try? FileManager.default.removeItem(at: mirroredAway) }
    write("old world", mirrored.appendingPathComponent("world/level.dat"))
    write("an old note", mirrored.appendingPathComponent("mirror/old-note.txt"))
    var mirrorProfile = ServerProfile(); mirrorProfile.backup.destination = mirroredAway.path
    if let point = try? await Backups.create(mirrorProfile, root: mirrored, trigger: "manual") {
        // The archive holds an old `mirror` folder; since then it became the mirror, with a newer backup in it.
        let mirror = mirrored.appendingPathComponent("mirror", isDirectory: true)
        try? FileManager.default.removeItem(at: mirror)
        write("a mirrored backup", mirror.appendingPathComponent("2026-03-03_00-00-00_manual.tar.gz"))
        mirrorProfile.backup.mirror = mirror.path
        write("changed world", mirrored.appendingPathComponent("world/level.dat"))
        said = nil
        var kept: [String] = []
        do { kept = try await Backups.restore(point, profile: mirrorProfile, root: mirrored) } catch { said = error.localizedDescription }
        check(said == nil, "the restore works: \(said ?? "")")
        equal(text(mirrored.appendingPathComponent("world/level.dat")), "old world", "the world is back")
        equal(text(mirror.appendingPathComponent("2026-03-03_00-00-00_manual.tar.gz")), "a mirrored backup", "the mirror and its backup are still there")
        check(!FileOps.exists(mirror.appendingPathComponent("old-note.txt")), "and the archive's old copy wasn't put in its place")
        equal(kept, ["mirror"], "the kept folder is reported")
        // Added since and not in the archive: phase 1 would move it aside, and the work folder would delete it.
        let point2 = try? await Backups.create(mirrorProfile, root: mirrored, trigger: "manual")
        let late = mirrored.appendingPathComponent("late-mirror", isDirectory: true)
        write("a later mirrored backup", late.appendingPathComponent("2026-03-04_00-00-00_manual.tar.gz"))
        mirrorProfile.backup.mirror = late.path
        said = nil
        if let point2 { do { try await Backups.restore(point2, profile: mirrorProfile, root: mirrored) } catch { said = error.localizedDescription } }
        check(point2 != nil && said == nil, "a restore with a mirror added since works: \(said ?? "")")
        equal(text(late.appendingPathComponent("2026-03-04_00-00-00_manual.tar.gz")), "a later mirrored backup", "and the mirror added since wasn't moved aside")
        check(noWork(mirrored), "the work folder is gone")
    } else {
        failures.append("the made-up backup for the mirror check couldn't be made")
    }

    section("Restore (K1023 seventh review): an archive's item in other letter case doesn't replace the live backup folder")
    let cased = folder("restore-case-server")
    let casedAway = folder("restore-case-outside")
    defer { try? FileManager.default.removeItem(at: cased); try? FileManager.default.removeItem(at: casedAway) }
    write("old world", cased.appendingPathComponent("world/level.dat"))
    write("an old note", cased.appendingPathComponent("Backups/old-note.txt"))
    var casedProfile = ServerProfile(); casedProfile.backup.destination = casedAway.path
    if let point = try? await Backups.create(casedProfile, root: cased, trigger: "manual") {
        try? FileManager.default.removeItem(at: cased.appendingPathComponent("Backups"))
        let live = cased.appendingPathComponent("backups", isDirectory: true)
        try? Backups.claim(live, for: casedProfile.id)
        write("a newer backup", live.appendingPathComponent("2026-03-05_00-00-00_manual.tar.gz"))
        casedProfile.backup.destination = live.path
        said = nil
        var kept: [String] = []
        do { kept = try await Backups.restore(point, profile: casedProfile, root: cased, from: casedAway) } catch { said = error.localizedDescription }
        check(said == nil, "the restore works: \(said ?? "")")
        equal(text(live.appendingPathComponent("2026-03-05_00-00-00_manual.tar.gz")), "a newer backup", "the live backup folder keeps its newer backup")
        check(!FileOps.exists(live.appendingPathComponent("old-note.txt")), "and the archive's Backups wasn't put in its place")
        equal(kept, ["Backups"], "the archive's item is reported as kept out")
        check(noWork(cased), "the work folder is gone")
    } else {
        failures.append("the made-up backup for the letter-case check couldn't be made")
    }

    section("Restore (K1023 sixth review): moving aside goes in name order, so a failure names the same item each time")
    let order = folder("restore-order-server")
    let orderAway = folder("restore-order-outside")
    defer {
        for n in 0..<8 { chmod(order.appendingPathComponent("l0\(n)-added").path, 0o755) }
        // If a restore ever got past them, the locked folders sit in its work folder (D226: leave nothing behind).
        for work in FileOps.children(ServerPaths(root: order).meta) where work.lastPathComponent.hasPrefix("restore-") {
            for item in FileOps.children(work.appendingPathComponent("old")) { chmod(item.path, 0o755) }
        }
        try? FileManager.default.removeItem(at: order); try? FileManager.default.removeItem(at: orderAway)
    }
    write("old world", order.appendingPathComponent("world/level.dat"))
    var orderProfile = ServerProfile(); orderProfile.backup.destination = orderAway.path
    if getuid() == 0 {
        print("  note: the name-order check was skipped, since root can move a locked folder")
    } else if let point = try? await Backups.create(orderProfile, root: order, trigger: "manual") {
        for n in (0..<8).reversed() {
            write("added since", order.appendingPathComponent("l0\(n)-added/x.txt"))
            chmod(order.appendingPathComponent("l0\(n)-added").path, 0o555)
        }
        said = nil
        do { try await Backups.restore(point, profile: orderProfile, root: order) } catch { said = error.localizedDescription }
        check(said?.contains("was undone") == true && said?.contains("l00-added") == true, "the first item by name is the one that fails: \(said ?? "it didn't fail")")
    } else {
        failures.append("the made-up backup for the order check couldn't be made")
    }

    section("Restore (K1023 eighth review): a storage folder or fallback folder inside a server item refuses, naming which")
    for (label, item, liveItem, kindName, advice) in [
        ("storage", "data", "data", "the storage folder", "Remove that folder from Storage"),
        ("fallback, archive in other letter case", "Extras", "extras", "the fallback backup folder", "Turn off Back up only to \(DriveCheck.name(URL(fileURLWithPath: NSTemporaryDirectory())))"),
    ] {
        let server = folder("restore-\(label.prefix(8))-server")
        let outside = folder("restore-\(label.prefix(8))-outside")
        defer { try? FileManager.default.removeItem(at: server); try? FileManager.default.removeItem(at: outside) }
        write("old world", server.appendingPathComponent("world/level.dat"))
        write("old settings", server.appendingPathComponent("\(item)/settings.txt"))
        var p = ServerProfile(); p.name = "Made-up Kinds"; p.backup.destination = outside.path
        guard let point = try? await Backups.create(p, root: server, trigger: "manual") else { failures.append("the made-up backup for the \(label) check couldn't be made"); continue }
        if item != liveItem {
            try? FileOps.move(server.appendingPathComponent(item), to: server.appendingPathComponent("renaming"))
            try? FileOps.move(server.appendingPathComponent("renaming"), to: server.appendingPathComponent(liveItem))
        }
        let holder = server.appendingPathComponent(liveItem, isDirectory: true)
        if label == "storage" { p.backup.smart.targets = [holder.path] } else { p.backup.fallback = BackupFallback(path: holder.path) }
        let kept = label == "storage" ? Backups.targetFolder(holder.path, for: p) : Backups.fallbackFolders(p)[0]
        write("a kept backup", kept.appendingPathComponent("2026-03-06_00-00-00_manual.tar.gz"))
        write("new settings", holder.appendingPathComponent("settings.txt"))
        let before = Set(FileOps.children(server).map(\.lastPathComponent))
        said = nil
        do { try await Backups.restore(point, profile: p, root: server, from: outside) } catch { said = error.localizedDescription }
        check(said?.contains("own copy of \(item)") == true && said?.contains("now holds \(kindName) next to other files") == true && said?.contains(advice) == true, "\(label): the restore refuses, naming the kind of folder: \(said ?? "it didn't fail")")
        equal(text(kept.appendingPathComponent("2026-03-06_00-00-00_manual.tar.gz")), "a kept backup", "\(label): its backup is still there")
        equal(text(holder.appendingPathComponent("settings.txt")), "new settings", "\(label): and the file beside it is unchanged")
        equal(Set(FileOps.children(server).map(\.lastPathComponent)), before, "\(label): nothing at the top moved")
        check(noWork(server), "\(label): no work folder is left")
        said = nil
        do { try await Backups.checkRestore(scope: point.scope, profile: p, root: server, archive: outside.appendingPathComponent(point.fileName), from: outside) } catch { said = error.localizedDescription }
        check(said?.contains("own copy of \(item)") == true, "\(label): the check before the stop finds the same, from the archive's listing: \(said ?? "it didn't fail")")
    }

    section("Restore (K1023 eighth review): folders of backups the settings no longer name are kept")
    let left = folder("restore-left-server")
    let leftAway = folder("restore-left-outside")
    defer { try? FileManager.default.removeItem(at: left); try? FileManager.default.removeItem(at: leftAway) }
    write("old world", left.appendingPathComponent("world/level.dat"))
    write("an old note", left.appendingPathComponent("mirror/old-note.txt"))
    var leftProfile = ServerProfile(); leftProfile.backup.destination = leftAway.path
    if let point = try? await Backups.create(leftProfile, root: left, trigger: "manual") {
        // An old backup folder in the server, claimed, from before the owner chose the outside one; it isn't in the archive.
        let oldFolder = left.appendingPathComponent("backups", isDirectory: true)
        try? Backups.claim(oldFolder, for: leftProfile.id)
        write("an old in-server backup", oldFolder.appendingPathComponent("2026-02-01_00-00-00_manual.tar.gz"))
        // A mirror stopped since (the setting is nil now), holding its copies; the archive has an older `mirror`.
        let oldMirror = left.appendingPathComponent("mirror", isDirectory: true)
        try? FileManager.default.removeItem(at: oldMirror)
        write("a stopped mirror's copy", oldMirror.appendingPathComponent("2026-02-02_00-00-00_manual.tar.gz"))
        write("changed world", left.appendingPathComponent("world/level.dat"))
        said = nil
        var kept: [String] = []
        do { kept = try await Backups.restore(point, profile: leftProfile, root: left, from: leftAway) } catch { said = error.localizedDescription }
        check(said == nil, "the restore works: \(said ?? "")")
        equal(text(left.appendingPathComponent("world/level.dat")), "old world", "the world is back")
        equal(text(oldFolder.appendingPathComponent("2026-02-01_00-00-00_manual.tar.gz")), "an old in-server backup", "the old backup folder wasn't moved aside and deleted with the work folder")
        equal(text(oldMirror.appendingPathComponent("2026-02-02_00-00-00_manual.tar.gz")), "a stopped mirror's copy", "the stopped mirror keeps its copy")
        check(!FileOps.exists(oldMirror.appendingPathComponent("old-note.txt")), "and the archive's older mirror wasn't put in its place")
        equal(kept, ["mirror"], "the kept folder is reported")
        check(noWork(left), "the work folder is gone")
    } else {
        failures.append("the made-up backup for the folders-left-behind check couldn't be made")
    }

    section("Restore (K1023 ninth review): storage, mirror and backup folders laid out as the app makes them are kept after the settings change")
    // The app puts a storage target's folder at <picked>/<server name>, claimed, and the mirror at
    // <picked>/<server folder name>, unclaimed. Picked inside the server folder and then dropped from the settings,
    // the top-level folder holds them one level down.
    let lay = folder("restore-layout-server")
    let layAway = folder("restore-layout-outside")
    defer { try? FileManager.default.removeItem(at: lay); try? FileManager.default.removeItem(at: layAway) }
    write("old world", lay.appendingPathComponent("world/level.dat"))
    var layProfile = ServerProfile(); layProfile.name = "Made-up Layout"; layProfile.backup.destination = layAway.path
    if let point = try? await Backups.create(layProfile, root: lay, trigger: "manual") {
        // A storage target at server/Storage, then removed from Storage.
        layProfile.backup.smart.targets = [lay.appendingPathComponent("Storage").path]
        let storageFolder = Backups.targetFolder(layProfile.backup.smart.targets[0], for: layProfile)
        try? Backups.claim(storageFolder, for: layProfile.id)
        write("a storage copy", storageFolder.appendingPathComponent("2026-03-01_00-00-00_manual.tar.gz"))
        layProfile.backup.smart.targets = []
        // A backup folder chosen as server/Copies/Inner, then another one chosen outside.
        let inner = lay.appendingPathComponent("Copies/Inner", isDirectory: true)
        try? Backups.claim(inner, for: layProfile.id)
        write("an inner backup", inner.appendingPathComponent("2026-03-02_00-00-00_manual.tar.gz"))
        // The mirror under a picked folder, server/Mirror, filled by the app's own copy, then Stop.
        let mirrorAt = lay.appendingPathComponent("Mirror", isDirectory: true).appendingPathComponent(lay.lastPathComponent, isDirectory: true)
        try? FileOps.ensureDir(mirrorAt)
        layProfile.backup.mirror = mirrorAt.path
        try? await Backups.mirror(point, profile: layProfile, to: mirrorAt)
        // The server folder itself picked for Also copy to, which makes server/<server folder name>, then Stop.
        let selfMirror = lay.appendingPathComponent(lay.lastPathComponent, isDirectory: true)
        try? FileOps.ensureDir(selfMirror)
        try? await Backups.mirror(point, profile: layProfile, to: selfMirror)
        layProfile.backup.mirror = nil
        check(FileOps.exists(mirrorAt.appendingPathComponent(point.fileName)) && FileOps.exists(selfMirror.appendingPathComponent(point.fileName)), "the app's mirror copy made both layouts")
        write("changed world", lay.appendingPathComponent("world/level.dat"))
        said = nil
        do { try await Backups.restore(point, profile: layProfile, root: lay, from: layAway) } catch { said = error.localizedDescription }
        check(said == nil, "a whole-folder restore without them in the archive works: \(said ?? "")")
        equal(text(lay.appendingPathComponent("world/level.dat")), "old world", "the world is back")
        equal(text(storageFolder.appendingPathComponent("2026-03-01_00-00-00_manual.tar.gz")), "a storage copy", "the removed storage target's folder keeps its backup")
        equal(text(inner.appendingPathComponent("2026-03-02_00-00-00_manual.tar.gz")), "an inner backup", "server/Copies/Inner keeps its backup")
        check(FileOps.exists(mirrorAt.appendingPathComponent(point.fileName)), "the stopped mirror under server/Mirror keeps its copy")
        check(FileOps.exists(selfMirror.appendingPathComponent(point.fileName)), "the stopped mirror at server/<server folder name> keeps its copy")
        check(noWork(lay), "the work folder is gone")
    } else {
        failures.append("the made-up backup for the layout check couldn't be made")
    }

    section("Restore (K1023 tenth review): backups any depth down are kept, and a folder too deep or too big to check refuses")
    // The folder picked for a storage target or the mirror can be any folder, so their folders can sit deeper than
    // one level: server/backups/drive2/<server name>, server/a/b/<server folder name>, or an old backup folder
    // chosen as server/Saves/Old/Inner.
    let deep = folder("restore-deep-server")
    let deepAway = folder("restore-deep-outside")
    defer { try? FileManager.default.removeItem(at: deep); try? FileManager.default.removeItem(at: deepAway) }
    write("level-name=world\n", deep.appendingPathComponent("server.properties"))
    write("old world", deep.appendingPathComponent("world/level.dat"))
    // A plugins-like tree with many files and no backups: 40 plugins with 50 files each, some two folders down.
    let plugins = deep.appendingPathComponent("plugins", isDirectory: true)
    for p in 0..<40 {
        for f in 0..<50 { write("x", plugins.appendingPathComponent("Plugin\(p)/\(f % 2 == 0 ? "data/cache" : "config")/file\(f).yml")) }
    }
    var deepProfile = ServerProfile(); deepProfile.name = "Made-up Deep"; deepProfile.backup.destination = deepAway.path
    let deepStandard = try? await Backups.create(deepProfile, root: deep, trigger: "manual", scope: .standard)
    if let point = try? await Backups.create(deepProfile, root: deep, trigger: "manual") {
        let started = Date()
        let pluginsHeld = Backups.backupsLeftBehind(plugins)
        let took = Date().timeIntervalSince(started)
        check(pluginsHeld == nil, "a plugins-like tree of 2,000 files with no backups holds none: \(String(describing: pluginsHeld))")
        check(took < 2, "and checking it is quick: \(String(format: "%.2f", took)) s")
        // A storage target two levels deep, then removed.
        deepProfile.backup.smart.targets = [deep.appendingPathComponent("backups/drive2").path]
        let storageFolder = Backups.targetFolder(deepProfile.backup.smart.targets[0], for: deepProfile)
        try? Backups.claim(storageFolder, for: deepProfile.id)
        write("a deep storage copy", storageFolder.appendingPathComponent("2026-04-01_00-00-00_manual.tar.gz"))
        deepProfile.backup.smart.targets = []
        // The mirror picked at server/a/b, filled by the app's own copy, then Stop.
        let mirrorAt = deep.appendingPathComponent("a/b", isDirectory: true).appendingPathComponent(deep.lastPathComponent, isDirectory: true)
        try? FileOps.ensureDir(mirrorAt)
        deepProfile.backup.mirror = mirrorAt.path
        try? await Backups.mirror(point, profile: deepProfile, to: mirrorAt)
        deepProfile.backup.mirror = nil
        // An old backup folder chosen three folders in, then another one chosen outside.
        let oldInner = deep.appendingPathComponent("Saves/Old/Inner", isDirectory: true)
        try? Backups.claim(oldInner, for: deepProfile.id)
        write("an old deep backup", oldInner.appendingPathComponent("2026-04-02_00-00-00_manual.tar.gz"))
        check(FileOps.exists(mirrorAt.appendingPathComponent(point.fileName)), "the app's mirror copy made server/a/b/<server folder name>")
        equal(Backups.backupsLeftBehind(deep.appendingPathComponent("backups")), .onlyBackups, "server/backups holding only the storage folder two levels down counts as backups")
        write("changed world", deep.appendingPathComponent("world/level.dat"))
        write("changed plugin", plugins.appendingPathComponent("Plugin0/config/file1.yml"))
        said = nil
        var kept: [String] = []
        do { kept = try await Backups.restore(point, profile: deepProfile, root: deep, from: deepAway) } catch { said = error.localizedDescription }
        check(said == nil, "a whole-folder restore with the plugins tree and without the deep backups in the archive works: \(said ?? "")")
        equal(text(deep.appendingPathComponent("world/level.dat")), "old world", "the world is back")
        equal(text(plugins.appendingPathComponent("Plugin0/config/file1.yml")), "x", "and so are the plugins")
        equal(text(storageFolder.appendingPathComponent("2026-04-01_00-00-00_manual.tar.gz")), "a deep storage copy", "the removed storage target two levels deep keeps its backup")
        check(FileOps.exists(mirrorAt.appendingPathComponent(point.fileName)), "the stopped mirror at server/a/b keeps its copy")
        equal(text(oldInner.appendingPathComponent("2026-04-02_00-00-00_manual.tar.gz")), "an old deep backup", "the old backup folder three folders in keeps its backup")
        equal(kept, [], "none of them is in the archive, so no kept folder is reported")
        check(noWork(deep), "the work folder is gone")

        // A listing cut short by a read error (a failing or external disk) is unreadable, never a shorter clean list
        // (K1023 eleventh review): server/backups, holding the storage folder, gets an error before any entry.
        let backupsPath = deep.appendingPathComponent("backups").path
        Backups.readErrorStandIn = { $0 == backupsPath }
        let topBefore = Set(FileOps.children(deep).map(\.lastPathComponent))
        said = nil
        do { try await Backups.restore(point, profile: deepProfile, root: deep, from: deepAway) } catch { said = error.localizedDescription }
        Backups.readErrorStandIn = nil
        check(said?.contains("couldn't read \(backupsPath)") == true && said?.contains("Make it readable") == true, "a read error part-way through a listing refuses a whole-folder restore: \(said ?? "it didn't fail")")
        equal(text(storageFolder.appendingPathComponent("2026-04-01_00-00-00_manual.tar.gz")), "a deep storage copy", "and the storage backup in it is still there")
        equal(Set(FileOps.children(deep).map(\.lastPathComponent)), topBefore, "nothing at the top moved")
        check(noWork(deep), "no work folder is left")

        // A folder more than 32 folders deep can't be checked to the bottom, so a whole-folder restore refuses.
        var deepPath = deep.appendingPathComponent("tall", isDirectory: true)
        for _ in 0..<34 { deepPath = deepPath.appendingPathComponent("d", isDirectory: true) }
        write("deep note", deepPath.appendingPathComponent("note.txt"))
        let topDeep = Set(FileOps.children(deep).map(\.lastPathComponent))
        said = nil
        do { try await Backups.restore(point, profile: deepProfile, root: deep, from: deepAway) } catch { said = error.localizedDescription }
        check(said?.contains("stopped checking \(deep.appendingPathComponent("tall").path)") == true && said?.contains("more than 32 folders down") == true && said?.contains("Move it out of the server folder") == true, "a folder too deep to check refuses a whole-folder restore: \(said ?? "it didn't fail")")
        equal(Set(FileOps.children(deep).map(\.lastPathComponent)), topDeep, "nothing at the top moved")
        equal(text(deepPath.appendingPathComponent("note.txt")), "deep note", "and the deep folder is untouched")
        check(noWork(deep), "no work folder is left")
        if let deepStandard {
            said = nil
            do { try await Backups.restore(deepStandard, profile: deepProfile, root: deep, from: deepAway) } catch { said = error.localizedDescription }
            check(said == nil, "a worlds, settings and plugins restore without it in the archive goes ahead: \(said ?? "")")
        } else {
            failures.append("the made-up standard backup for the deep check couldn't be made")
        }
        try? FileManager.default.removeItem(at: deep.appendingPathComponent("tall"))

        // Past the name bound (lowered here to 100) the walk stops and refuses, never taking the folder as clean.
        let saved = Backups.leftBehindLimits
        Backups.leftBehindLimits = (depth: saved.depth, names: 100)
        for f in 0..<150 { write("x", deep.appendingPathComponent("bulky/tile\(f).png")) }
        equal(Backups.backupsLeftBehind(deep.appendingPathComponent("bulky")).map { if case .tooLarge = $0 { true } else { false } }, true, "a folder past the name bound is too large to check")
        said = nil
        do { try await Backups.restore(point, profile: deepProfile, root: deep, from: deepAway) } catch { said = error.localizedDescription }
        Backups.leftBehindLimits = saved
        check(said?.contains("after 100 files and folders") == true && said?.contains("Move it out of the server folder") == true, "and a whole-folder restore refuses: \(said ?? "it didn't fail")")
        check(FileOps.exists(deep.appendingPathComponent("bulky/tile0.png")), "the big folder is untouched")
        check(noWork(deep), "no work folder is left")
    } else {
        failures.append("the made-up backup for the deep-backups check couldn't be made")
    }

    section("Restore (K1023 ninth review): an archive's older copy of a folder holding a stopped mirror, or of a world holding backups, refuses")
    let nest = folder("restore-nested-server")
    let nestAway = folder("restore-nested-outside")
    defer { try? FileManager.default.removeItem(at: nest); try? FileManager.default.removeItem(at: nestAway) }
    write("old world", nest.appendingPathComponent("world/level.dat"))
    write("an old note", nest.appendingPathComponent("Copies/old-note.txt"))
    var nestProfile = ServerProfile(); nestProfile.backup.destination = nestAway.path
    let nestWorlds = try? await Backups.create(nestProfile, root: nest, trigger: "manual", scope: .worlds)
    if let point = try? await Backups.create(nestProfile, root: nest, trigger: "manual") {
        try? FileManager.default.removeItem(at: nest.appendingPathComponent("Copies/old-note.txt"))
        let copiesAt = nest.appendingPathComponent("Copies", isDirectory: true).appendingPathComponent(nest.lastPathComponent, isDirectory: true)
        try? FileOps.ensureDir(copiesAt)
        nestProfile.backup.mirror = copiesAt.path
        try? await Backups.mirror(point, profile: nestProfile, to: copiesAt)
        nestProfile.backup.mirror = nil
        // A live file beside the mirror, so Copies holds backups next to other files (on its own it would be kept).
        write("a live note", nest.appendingPathComponent("Copies/live-note.txt"))
        let topNest = Set(FileOps.children(nest).map(\.lastPathComponent))
        said = nil
        do { try await Backups.restore(point, profile: nestProfile, root: nest, from: nestAway) } catch { said = error.localizedDescription }
        check(said?.contains("own copy of Copies") == true && said?.contains("now holds GilaMonster backups next to other files") == true && said?.contains("Move those backups") == true, "a stopped mirror one level down, unclaimed, beside a live file, refuses a restore that would replace it: \(said ?? "it didn't fail")")
        check(FileOps.exists(copiesAt.appendingPathComponent(point.fileName)), "the mirror's copy is still there")
        equal(Set(FileOps.children(nest).map(\.lastPathComponent)), topNest, "nothing at the top moved")
        check(noWork(nest), "no work folder is left")
        said = nil
        do { try await Backups.checkRestore(scope: .everything, profile: nestProfile, root: nest, archive: nestAway.appendingPathComponent(point.fileName), from: nestAway) } catch { said = error.localizedDescription }
        check(said?.contains("own copy of Copies") == true, "the check before the stop finds the same: \(said ?? "it didn't fail")")
        // L1: a world with a GilaMonster archive in it is never replaced, and the advice doesn't say to move the world.
        try? FileManager.default.removeItem(at: nest.appendingPathComponent("Copies"))
        write("an archive in the world", nest.appendingPathComponent("world/2026-03-03_00-00-00_manual.tar.gz"))
        said = nil
        do { try await Backups.restore(point, profile: nestProfile, root: nest, from: nestAway) } catch { said = error.localizedDescription }
        check(said?.contains("own copy of world") == true && said?.contains("Move those backups") == true && said?.contains("Move that folder out") == false, "a world holding a backup refuses, telling the owner to move the backups: \(said ?? "it didn't fail")")
        equal(text(nest.appendingPathComponent("world/2026-03-03_00-00-00_manual.tar.gz")), "an archive in the world", "the archive in the world is still there")
        // A worlds-only restore replaces worlds by design and doesn't scan the top level (ninth review SF1), so the
        // same world is put back. Through the app, the safety backup made first holds the world as it was.
        if let nestWorlds {
            write("changed world", nest.appendingPathComponent("world/level.dat"))
            said = nil
            do { try await Backups.restore(nestWorlds, profile: nestProfile, root: nest, from: nestAway) } catch { said = error.localizedDescription }
            check(said == nil, "a worlds-only restore doesn't scan the top level, so the world is put back: \(said ?? "")")
            equal(text(nest.appendingPathComponent("world/level.dat")), "old world", "the world is the archive's copy")
        } else {
            failures.append("the made-up worlds backup for the nested check couldn't be made")
        }
    } else {
        failures.append("the made-up backup for the nested-mirror check couldn't be made")
    }

    section("Restore and resume (K1023 ninth review): a refusal for the Shelf names the Shelf")
    var shelfProfile = ServerProfile(); shelfProfile.backup.destination = folder("restore-shelf-parent").path
    let shelfAsServer = Backups.shelf(shelfProfile)
    defer { try? FileManager.default.removeItem(at: URL(fileURLWithPath: shelfProfile.backup.destination ?? "/nonexistent")) }
    try? FileOps.ensureDir(shelfAsServer)
    write("a world", shelfAsServer.appendingPathComponent("world/level.dat"))
    equal(Backups.restorePlaces(shelfProfile, archiveFolder: shelfAsServer, from: shelfAsServer).first?.kind, .shelf, "reading from the Shelf, the first place is the Shelf")
    said = nil
    do { try await Backups.checkRestore(scope: .everything, profile: shelfProfile, root: shelfAsServer, archive: nil, from: shelfAsServer) } catch { said = error.localizedDescription }
    check(said?.contains("the Shelf \(shelfAsServer.path) is the server folder itself") == true && said?.contains("restore it from the Backups list") == false, "a Shelf that is the server folder is named as the Shelf, without the read folder's advice: \(said ?? "it didn't fail")")

    section("Restore and rename (K1023 ninth review): a top-level folder that can't be read")
    if getuid() == 0 {
        print("  note: the unreadable-folder check was skipped, since root can read a locked folder")
    } else {
        let locked = folder("restore-locked-server")
        let lockedAway = folder("restore-locked-outside")
        let shut = locked.appendingPathComponent("shut", isDirectory: true)
        defer {
            chmod(shut.path, 0o755)
            try? FileManager.default.removeItem(at: locked); try? FileManager.default.removeItem(at: lockedAway)
        }
        write("level-name=world\n", locked.appendingPathComponent("server.properties"))
        write("old world", locked.appendingPathComponent("world/level.dat"))
        var lockedProfile = ServerProfile(); lockedProfile.backup.destination = lockedAway.path
        let worldsPoint = try? await Backups.create(lockedProfile, root: locked, trigger: "manual", scope: .worlds)
        let standardPoint = try? await Backups.create(lockedProfile, root: locked, trigger: "manual", scope: .standard)
        let wholePoint = try? await Backups.create(lockedProfile, root: locked, trigger: "manual", scope: .everything)
        // A folder left unreadable after the backups were made, like one a sudo run left behind.
        write("unknown", shut.appendingPathComponent("inside.txt"))
        chmod(shut.path, 0o000)
        write("changed world", locked.appendingPathComponent("world/level.dat"))
        if let worldsPoint, let standardPoint, let wholePoint {
            said = nil
            do { try await Backups.restore(worldsPoint, profile: lockedProfile, root: locked, from: lockedAway) } catch { said = error.localizedDescription }
            check(said == nil, "a worlds-only restore doesn't look at it: \(said ?? "")")
            equal(text(locked.appendingPathComponent("world/level.dat")), "old world", "and puts the world back")
            write("changed world", locked.appendingPathComponent("world/level.dat"))
            said = nil
            do { try await Backups.restore(standardPoint, profile: lockedProfile, root: locked, from: lockedAway) } catch { said = error.localizedDescription }
            check(said == nil, "a worlds, settings and plugins restore without it in the archive goes ahead: \(said ?? "")")
            said = nil
            do { try await Backups.restore(wholePoint, profile: lockedProfile, root: locked, from: lockedAway) } catch { said = error.localizedDescription }
            check(said?.contains("couldn't read \(shut.path)") == true && said?.contains("Make it readable") == true, "a whole-folder restore, which would move it, refuses: \(said ?? "it didn't fail")")
            check(FileOps.exists(shut), "and it's still there")
        } else {
            failures.append("the made-up backups for the unreadable-folder check couldn't be made")
        }
        // A rename's restore point is a whole-folder backup, which can't read it either, and putting it back would move
        // it, so a rename refuses before the stop with nothing written.
        if let lc = try? await ServerController.adopt(root: locked, name: "Made-up Locked") {
            lc.profile.backup.destination = lockedAway.path
            let made = Backups.list(lc.profile).count
            said = nil
            do { try await lc.applyRename(RenamePlan(title: "Made-up rename")) } catch { said = error.localizedDescription }
            check(said?.hasPrefix("The rename wasn't started:") == true && said?.contains("couldn't read") == true && said?.hasSuffix("Nothing was renamed, and the server wasn't stopped.") == true, "a rename refuses before the stop: \(said ?? "it didn't fail")")
            equal(Backups.list(lc.profile).count, made, "and no restore point was made")
            lc.stopTicker()
        } else {
            failures.append("the made-up server for the unreadable-folder rename couldn't be adopted")
        }
    }

    section("Rename and merge (K1023 sixth review): a restore point that can't be put back says so, and where")
    let worked = await ServerController.partWay("rename", error: AppError("made-up failure"), point: "2026-01-01_00-00-00_before-rename.tar.gz") {}
    check(worked.localizedDescription.contains("so everything was put back") && worked.localizedDescription.contains("made-up failure"), "a restore that worked says everything was put back: \(worked.localizedDescription)")
    let failed = await ServerController.partWay("merge", error: AppError("made-up failure"), point: "2026-01-01_00-00-00_before-merge.tar.gz") {
        throw AppError("The restore failed part-way and couldn't all be undone: world may not be as they were. The server's own copies that weren't put back are in /made-up/old.")
    }
    let failedSaid = failed.localizedDescription
    check(!failedSaid.contains("everything was put back"), "a restore that failed doesn't say everything was put back: \(failedSaid)")
    check(failedSaid.contains("/made-up/old") && failedSaid.contains("before-merge") && failedSaid.contains("made-up failure"), "it names where the server's copies are, the restore point and what stopped the merge")
    let refused = await ServerController.partWay("rename", error: AppError("made-up failure"), point: "2026-01-01_00-00-00_before-rename.tar.gz") {
        throw AppError("The restore wasn't started: made-up reason. \(Backups.untouchedNote)")
    }.localizedDescription
    check(!refused.contains("weren't touched"), "a restore refusal passed on from a rename doesn't say the server's files weren't touched (K1023 seventh review): \(refused)")
    check(refused.contains("made-up reason") && refused.contains("as the rename left them, part-way, and the server is stopped"), "it says they're as the rename left them, and the server is stopped")
}
