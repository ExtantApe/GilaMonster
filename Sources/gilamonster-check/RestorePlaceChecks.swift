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
