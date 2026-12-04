import Darwin
import Foundation
@testable import GilaMonsterCore

// K1023: the Mac's disk holding a backup's clone is watched for the clone's whole life, a backup that can't be written
// is refused before anything is cloned or paused, and the drift between the clone and the live files is logged.
// Made-up folders in the suite's own temp folder, a stand-in for each disk's free space, and the stand-in server.

/// Offline: the watch's rule, that it sticks once tripped, and the drift count.
@MainActor func backupCloneSpaceChecks() async {
    section("Clone disk watch (K1023): under 20 GB or unknown stops the backup")
    check(CloneSpaceWatch.refusal(free: nil) != nil, "unknown free space stops it (fails closed)")
    check(CloneSpaceWatch.refusal(free: DiskGuard.minimumFree - 1) != nil, "one byte under the floor stops it")
    check(CloneSpaceWatch.refusal(free: DiskGuard.minimumFree) == nil, "exactly the floor is allowed")
    check(CloneSpaceWatch.refusal(free: 400 << 30) == nil, "a roomy disk is allowed")
    check(CloneSpaceWatch.stoppedMessage("Why.").contains("no backup was made"), "the message says plainly that no backup was made")

    final class Free: @unchecked Sendable { var bytes: Int64? = 10 << 30 }
    let free = Free()
    DiskGuard.standIn = { _ in (free.bytes, 1 << 40) }
    let watch = CloneSpaceWatch(URL(fileURLWithPath: "/made-up/clone"))
    DiskGuard.standIn = nil
    let first = watch.check()
    check(first != nil, "a low disk trips the watch")
    free.bytes = 500 << 30
    equal(watch.check(), first, "and it stays tripped when room comes back, with its first reason")
    equal(watch.freeAtStart, 10 << 30, "it keeps the first reading for the log")

    section("Clone drift (K1023): counts files the server changed or removed after the clone began")
    let base = folder("clone-drift")
    let live = base.appendingPathComponent("live"), clone = base.appendingPathComponent("clone")
    for name in ["kept.mca", "changed.mca", "removed.mca", "sub/kept.txt"] {
        write(String(repeating: "made up \(name) ", count: 2000), live.appendingPathComponent(name))
    }
    let made = try? await Tool.run("/bin/cp", ["-cR", live.path, clone.path])
    check(made?.ok == true, "the made-up live folder was cloned")
    let since = Date()
    usleep(20_000)
    write(String(repeating: "rewritten ", count: 3000), live.appendingPathComponent("changed.mca"))
    try? FileManager.default.removeItem(at: live.appendingPathComponent("removed.mca"))
    write("new after the clone", live.appendingPathComponent("new.txt"))
    let drift = CloneDivergence.measure(clone: clone, live: live, since: since)
    equal(drift.files, 2, "the changed and the removed file count, the untouched ones and the new one don't")
    equal(drift.looked, 4, "every clone file was looked at")
    check(drift.complete, "and the walk finished")
    var blocks: Int64 = 0
    for name in ["changed.mca", "removed.mca"] {
        var s = stat()
        if lstat(clone.appendingPathComponent(name).path, &s) == 0 { blocks += Int64(s.st_blocks) * 512 }
    }
    equal(drift.bytes, blocks, "the bytes are those two clone files' blocks")
    let said = CloneDivergence.line(drift, freeBefore: 30 << 30, freeAfter: 29 << 30)
    check(said.text.contains("2 files") && said.text.contains("up to") && !said.warn, "the log line gives the count as an upper bound: \(said.text)")
    let budget = CloneDivergence.fileBudget
    CloneDivergence.fileBudget = 1
    let cut = CloneDivergence.measure(clone: clone, live: live, since: since)
    CloneDivergence.fileBudget = budget
    check(!cut.complete && cut.looked == 1, "past its file budget the walk stops and says it didn't finish")
    check(CloneDivergence.line(cut, freeBefore: nil, freeAfter: nil).text.contains("first 1 files"), "and the line says only part was looked at")
    let quiet = CloneDivergence.measure(clone: clone, live: live, since: since, stopIf: { "GilaMonster is quitting." })
    check(!quiet.complete && quiet.looked == 0, "Quit stops the walk before it starts")
    final class Low: @unchecked Sendable { var bytes: Int64? = 1 << 30 }
    let low = Low()
    DiskGuard.standIn = { _ in (low.bytes, 1 << 40) }
    let lowWatch = CloneSpaceWatch(clone)
    DiskGuard.standIn = nil
    let stopped = CloneDivergence.measure(clone: clone, live: live, since: since, stopIf: { lowWatch.check() })
    check(!stopped.complete && stopped.looked == 0, "a clone disk under the floor stops the walk too")

    await backupDestinationPlaceChecks()
}

/// Offline: which top-level items a backup folder inside the server folder leaves out, and which refuse (K1023 review).
@MainActor func backupDestinationPlaceChecks() async {
    section("Backup folder inside the server folder (K1023 review): only items holding nothing but backups are left out")
    let base = folder("destination-place")
    let root = base.appendingPathComponent("server", isDirectory: true)
    write("made up", root.appendingPathComponent("world/level.dat"))
    write("made up", root.appendingPathComponent("world/region/r.0.0.mca"))
    write("made up", root.appendingPathComponent("plugins/MadeUp.jar"))
    write("an old archive", root.appendingPathComponent("old-backups/2025-11-01_00-00-00_manual.tar.gz"))
    let items = ["world", "plugins", "old-backups"]

    let top = root.appendingPathComponent("old-backups", isDirectory: true)
    equal(Backups.withoutDestination(items, root: root, destination: top), ["world", "plugins"], "a backup folder at the top of the server folder is still left out")
    check(Backups.nestedDestinationRefusal(items, root: root, destination: top) == nil, "and isn't refused")

    let nested = root.appendingPathComponent("world/backups", isDirectory: true)
    equal(Backups.withoutDestination(items, root: root, destination: nested), items, "a backup folder inside the world keeps the world in")
    let refusal = Backups.nestedDestinationRefusal(items, root: root, destination: nested)
    check(refusal?.contains("inside world") == true && refusal?.contains("wasn't started") == true, "and the backup is refused, naming the world: \(refusal ?? "not refused")")
    check(Backups.nestedDestinationRefusal(items, root: root, destination: root.appendingPathComponent("plugins/MadeUp/backups")) != nil, "the same inside plugins")
    // A stopped server's backup goes straight to create, which refuses the same, before writing anything.
    var profile = ServerProfile()
    profile.backup.destination = nested.path
    var said: String?
    do { _ = try await Backups.create(profile, root: root, trigger: "manual", scope: .everything) } catch { said = error.localizedDescription }
    check(said?.contains("inside world") == true, "a backup of the stopped server is refused the same: \(said ?? "it wasn't refused")")
    check(!FileOps.exists(nested), "and nothing was written inside the world")

    // A world whose folder is named like a backup folder, chosen as the backup folder, or with one inside it.
    write("made up", root.appendingPathComponent("backups/level.dat"))
    let worldLike = items + ["backups"]
    let asWorld = root.appendingPathComponent("backups", isDirectory: true)
    equal(Backups.withoutDestination(worldLike, root: root, destination: asWorld), worldLike, "a world named backups, chosen as the backup folder, stays in")
    check(Backups.nestedDestinationRefusal(worldLike, root: root, destination: asWorld) != nil, "and the backup is refused")
    check(Backups.nestedDestinationRefusal(worldLike, root: root, destination: asWorld.appendingPathComponent("made-up-server")) != nil, "a folder inside that world is refused too")

    // A folder that holds only backup folders GilaMonster claimed is backups all the way down.
    let shared = root.appendingPathComponent("all-backups", isDirectory: true)
    try? Backups.claim(shared.appendingPathComponent("other-server"), for: UUID())
    let mine = shared.appendingPathComponent("made-up-server", isDirectory: true)
    let withShared = items + ["all-backups"]
    equal(Backups.withoutDestination(withShared, root: root, destination: mine), items, "a folder of claimed backup folders is left out")
    check(Backups.nestedDestinationRefusal(withShared, root: root, destination: mine) == nil, "and isn't refused")
    write("a note", shared.appendingPathComponent("notes.txt"))
    check(Backups.nestedDestinationRefusal(withShared, root: root, destination: mine) != nil, "once it holds anything else, it's refused")

    // Links: a top-level link to the backup folder, and the server folder reached through a link.
    let elsewhere = base.appendingPathComponent("elsewhere/backups", isDirectory: true)
    try? FileManager.default.createDirectory(at: elsewhere, withIntermediateDirectories: true)
    try? FileManager.default.createSymbolicLink(at: root.appendingPathComponent("linked-backups"), withDestinationURL: elsewhere)
    let linked = items + ["linked-backups"]
    equal(Backups.withoutDestination(linked, root: root, destination: elsewhere), items, "a top-level link to the backup folder is left out, so its backups aren't archived through it")
    let viaLink = base.appendingPathComponent("server-link", isDirectory: true)
    try? FileManager.default.createSymbolicLink(at: viaLink, withDestinationURL: root)
    equal(Backups.withoutDestination(items, root: viaLink, destination: top), ["world", "plugins"], "a server folder reached through a link finds its backup folder the same")
    check(Backups.nestedDestinationRefusal(items, root: viaLink, destination: nested) != nil, "and refuses the one inside the world the same")

    section("Backup folder inside the server folder (K1023 second review): claimed folders count only when they hold backups")
    // A claim file goes into whatever folder is picked, so a claimed folder is looked inside, not trusted.
    let worlds = root.appendingPathComponent("worlds", isDirectory: true)
    write("made up", worlds.appendingPathComponent("arena/level.dat"))
    let picked = worlds.appendingPathComponent("backups", isDirectory: true)
    try? Backups.claim(picked, for: UUID())
    let withWorlds = items + ["worlds"]
    equal(Backups.withoutDestination(withWorlds, root: root, destination: picked), withWorlds, "a claimed backup folder inside a world container keeps the container in")
    let containerSaid = Backups.nestedDestinationRefusal(withWorlds, root: root, destination: picked)
    check(containerSaid?.contains("(arena)") == true, "and is refused, naming the world next to it: \(containerSaid ?? "not refused")")
    // A claimed sibling holding a world, or a region folder, is no backup folder.
    try? FileManager.default.removeItem(at: shared.appendingPathComponent("notes.txt"))
    let sibling = shared.appendingPathComponent("other-server", isDirectory: true)
    write("an archive", sibling.appendingPathComponent("2026-01-01_00-00-00_manual.tar.gz"))
    write("{}", sibling.appendingPathComponent("2026-01-01_00-00-00_manual.json"))
    write("a shelved archive", sibling.appendingPathComponent("Shelf/2026-01-02_00-00-00_shelved.tar.gz"))
    write("{}", sibling.appendingPathComponent("Shelf/2026-01-02_00-00-00_shelved.json"))
    write("made up", sibling.appendingPathComponent("MergedPlayers/2026-01-03_00-00-00/made-up.dat"))
    equal(Backups.withoutDestination(withShared, root: root, destination: mine), items, "a claimed sibling with archives, sidecars, a Shelf and merged players is backups only")
    write("made up", sibling.appendingPathComponent("level.dat"))
    check(Backups.nestedDestinationRefusal(withShared, root: root, destination: mine)?.contains("other-server") == true, "a claimed sibling holding level.dat is refused")
    equal(Backups.withoutDestination(withShared, root: root, destination: mine), withShared, "and kept in")
    try? FileManager.default.removeItem(at: sibling.appendingPathComponent("level.dat"))
    write("made up", sibling.appendingPathComponent("region/r.0.0.mca"))
    check(Backups.nestedDestinationRefusal(withShared, root: root, destination: mine) != nil, "a claimed sibling holding a region folder is refused")
    try? FileManager.default.removeItem(at: sibling.appendingPathComponent("region"))
    write("made up", sibling.appendingPathComponent("MergedPlayers/2026-01-03_00-00-00/level.dat"))
    check(Backups.nestedDestinationRefusal(withShared, root: root, destination: mine) != nil, "merged players holding a world are refused")
    try? FileManager.default.removeItem(at: sibling.appendingPathComponent("MergedPlayers"))
    write("{}", sibling.appendingPathComponent("loose.json"))
    check(Backups.nestedDestinationRefusal(withShared, root: root, destination: mine) != nil, "a JSON file without its archive is refused")
    try? FileManager.default.removeItem(at: sibling.appendingPathComponent("loose.json"))
    try? FileManager.default.createSymbolicLink(at: sibling.appendingPathComponent("made-up-link"), withDestinationURL: worlds)
    check(Backups.nestedDestinationRefusal(withShared, root: root, destination: mine) != nil, "a link inside a claimed sibling is refused")
    try? FileManager.default.removeItem(at: sibling.appendingPathComponent("made-up-link"))
    check(Backups.nestedDestinationRefusal(withShared, root: root, destination: mine) == nil, "with all of those gone, it's backups only again")

    section("Backup folder inside the server folder (K1023 second review): old archives are backups, unreadable folders refuse, the message says what's there")
    // Old archives and sidecars next to a server's own folder (root/backups/<server>) are backups: left out, not refused.
    write("an old archive", shared.appendingPathComponent("2025-12-01_00-00-00_manual.tar.gz"))
    write("{}", shared.appendingPathComponent("2025-12-01_00-00-00_manual.json"))
    check(Backups.nestedDestinationRefusal(withShared, root: root, destination: mine) == nil, "old archives next to the server's folder aren't refused")
    equal(Backups.withoutDestination(withShared, root: root, destination: mine), items, "and the folder is left out")
    write("a note", shared.appendingPathComponent("notes.txt"))
    let noteSaid = Backups.nestedDestinationRefusal(withShared, root: root, destination: mine) ?? ""
    check(noteSaid.contains("(notes.txt)") && !noteSaid.contains("server's own files"), "a note there refuses, naming it and not calling it server files: \(noteSaid)")
    try? FileManager.default.removeItem(at: shared.appendingPathComponent("notes.txt"))
    let worldSaid = Backups.nestedDestinationRefusal(worldLike, root: root, destination: asWorld) ?? ""
    check(worldSaid.contains("is a world"), "a backup folder that is a world says so: \(worldSaid)")
    // A folder on the way that can't be read counts as unknown, never as empty.
    chmod(shared.path, 0o311)
    let lockedSaid = Backups.nestedDestinationRefusal(withShared, root: root, destination: mine)
    equal(Backups.withoutDestination(withShared, root: root, destination: mine), withShared, "an unreadable folder on the way is kept in")
    chmod(shared.path, 0o755)
    check(lockedSaid?.contains("couldn't read") == true, "and refused, saying it couldn't be read: \(lockedSaid ?? "not refused")")
    // A claimed sibling that can't be read is no backup folder either.
    chmod(sibling.path, 0o311)
    let siblingSaid = Backups.nestedDestinationRefusal(withShared, root: root, destination: mine)
    chmod(sibling.path, 0o755)
    check(siblingSaid != nil, "an unreadable claimed sibling is refused: \(siblingSaid ?? "not refused")")

    section("Backup folder inside the server folder (K1023 second review): letter case and .. are read as they are on disk")
    let upper = root.appendingPathComponent("WORLD/backups", isDirectory: true)
    check(Backups.nestedDestinationRefusal(items, root: root, destination: upper)?.contains("inside world") == true, "WORLD/backups is the world's, and is refused")
    equal(Backups.withoutDestination(items, root: root, destination: upper), items, "and the world stays in")
    let dotted = root.appendingPathComponent("world/../old-backups", isDirectory: true)
    check(Backups.nestedDestinationRefusal(items, root: root, destination: dotted) == nil, "world/../old-backups is the top-level folder, and isn't refused")
    equal(Backups.withoutDestination(items, root: root, destination: dotted), ["world", "plugins"], "and is left out")
    let sneaky = root.appendingPathComponent("old-backups/../world/backups", isDirectory: true)
    check(Backups.nestedDestinationRefusal(items, root: root, destination: sneaky) != nil, "old-backups/../world/backups is inside the world, and is refused")
    let fresh = root.appendingPathComponent("not-there-yet/../world/backups", isDirectory: true)
    check(Backups.nestedDestinationRefusal(items, root: root, destination: fresh) != nil, "the same through a folder that doesn't exist yet")

    section("Backup folder inside the server folder (K1023 third review): what the backup folder itself holds is looked at too")
    let pluginsSaid = Backups.nestedDestinationRefusal(items, root: root, destination: root.appendingPathComponent("plugins", isDirectory: true)) ?? ""
    check(pluginsSaid.contains("(MadeUp.jar)") && pluginsSaid.contains("holds things"), "the plugins folder chosen as the backup folder is refused, naming what's in it: \(pluginsSaid)")
    equal(Backups.withoutDestination(items, root: root, destination: root.appendingPathComponent("plugins", isDirectory: true)), items, "and plugins stays in")
    let containerAsDest = Backups.nestedDestinationRefusal(withWorlds, root: root, destination: worlds) ?? ""
    check(containerAsDest.contains("arena"), "a world container chosen as the backup folder is refused, naming the world: \(containerAsDest)")
    equal(Backups.withoutDestination(withWorlds, root: root, destination: worlds), withWorlds, "and its worlds stay in")
    write("made up", root.appendingPathComponent("made-up-a/b/arena/level.dat"))
    let deeper = items + ["made-up-a"]
    check(Backups.nestedDestinationRefusal(deeper, root: root, destination: root.appendingPathComponent("made-up-a/b", isDirectory: true)) != nil, "a deeper backup folder holding a world is refused")
    equal(Backups.withoutDestination(deeper, root: root, destination: root.appendingPathComponent("made-up-a/b", isDirectory: true)), deeper, "and the folder holding it stays in")
    // A top-level backup folder holding only what GilaMonster puts there is still left out.
    let clean = root.appendingPathComponent("clean-backups", isDirectory: true)
    try? Backups.claim(clean, for: UUID())
    write("an archive", clean.appendingPathComponent("2026-01-01_00-00-00_manual.tar.gz"))
    write("{}", clean.appendingPathComponent("2026-01-01_00-00-00_manual.json"))
    write("a shelved archive", clean.appendingPathComponent("Shelf/2026-01-02_00-00-00_shelved.tar.gz"))
    write("made up", clean.appendingPathComponent("MergedPlayers/2026-01-03_00-00-00/made-up.dat"))
    // GilaMonster's other folders there (K1023 fourth review): player snapshots, Clean Up's holding area with a
    // plugin jar the owner moved out, and a drill copy with its mark.
    write("made up", clean.appendingPathComponent("PlayerSnapshots/00000000-0000-0000-0000-00000000000a/2026-01-04_00-00-00/player.dat"))
    write("{}", clean.appendingPathComponent("PlayerSnapshots/00000000-0000-0000-0000-00000000000a/2026-01-04_00-00-00/snapshot.json"))
    write("an old plugin", clean.appendingPathComponent("CleanedUp/2026-01-05_00-00-00/plugins/MadeUpOld.jar"))
    write("{}", clean.appendingPathComponent("CleanedUp/2026-01-05_00-00-00/cleanup.json"))
    write("an unpacked copy", clean.appendingPathComponent(".test-copies/drill-made-up-1/world/level.dat"))
    write("mark", clean.appendingPathComponent(".test-copies/drill-made-up-1" + DrillCopies.markSuffix))
    let withClean = items + ["clean-backups"]
    check(Backups.nestedDestinationRefusal(withClean, root: root, destination: clean) == nil, "a clean top-level backup folder isn't refused, with player snapshots, cleaned-up files and a marked drill copy in it: \(Backups.nestedDestinationRefusal(withClean, root: root, destination: clean) ?? "")")
    equal(Backups.withoutDestination(withClean, root: root, destination: clean), items, "and is left out")
    write("a moved-out world", clean.appendingPathComponent("CleanedUp/2026-01-05_00-00-00/old_world/level.dat"))
    let cleanedWorld = Backups.nestedDestinationRefusal(withClean, root: root, destination: clean) ?? ""
    check(cleanedWorld.contains("(CleanedUp)"), "a world in the Clean Up holding area refuses: \(cleanedWorld)")
    try? FileManager.default.removeItem(at: clean.appendingPathComponent("CleanedUp/2026-01-05_00-00-00/old_world"))
    write("made up", clean.appendingPathComponent("PlayerSnapshots/region/r.0.0.mca"))
    check(Backups.nestedDestinationRefusal(withClean, root: root, destination: clean)?.contains("(PlayerSnapshots)") == true, "so does a region folder in the player snapshots")
    try? FileManager.default.removeItem(at: clean.appendingPathComponent("PlayerSnapshots/region"))
    write("an unmarked copy", clean.appendingPathComponent(".test-copies/drill-made-up-2/world/level.dat"))
    let unmarkedSaid = Backups.nestedDestinationRefusal(withClean, root: root, destination: clean) ?? ""
    check(unmarkedSaid.contains("(.test-copies/drill-made-up-2)"), "and a drill copy without its mark, naming it: \(unmarkedSaid)")
    check(unmarkedSaid.contains("move it out of the backup folder or delete it"), "and saying what to do with it (K1023 fifth review)")
    try? FileManager.default.removeItem(at: clean.appendingPathComponent(".test-copies/drill-made-up-2"))
    // A marked folder whose name isn't a drill copy's (no number at the end) isn't one, as the sweep sees it too.
    write("a made-up folder", clean.appendingPathComponent(".test-copies/drill-made-up-x/notes.txt"))
    write("mark", clean.appendingPathComponent(".test-copies/drill-made-up-x" + DrillCopies.markSuffix))
    check(!DrillCopies.isDrillName("drill-made-up-x"), "drill-made-up-x isn't a drill copy's name")
    let otherSaid = Backups.nestedDestinationRefusal(withClean, root: root, destination: clean) ?? ""
    check(otherSaid.contains("(.test-copies/drill-made-up-x)"), "so a marked folder with that name refuses (K1023 fifth review)")
    check(!otherSaid.contains("looks like a test copy"), "without the test-copy hint, since it isn't one (K1023 sixth review): \(otherSaid)")
    try? FileManager.default.removeItem(at: clean.appendingPathComponent(".test-copies/drill-made-up-x" + DrillCopies.markSuffix))
    try? FileManager.default.removeItem(at: clean.appendingPathComponent(".test-copies/drill-made-up-x"))
    write("a stray file", clean.appendingPathComponent(".test-copies/drill-made-up-3"))
    let straySaid = Backups.nestedDestinationRefusal(withClean, root: root, destination: clean) ?? ""
    check(straySaid.contains("(.test-copies/drill-made-up-3)") && !straySaid.contains("looks like a test copy"), "a stray file with a drill copy's name refuses without the hint too: \(straySaid)")
    try? FileManager.default.removeItem(at: clean.appendingPathComponent(".test-copies/drill-made-up-3"))
    write("a made-up folder", clean.appendingPathComponent(".test-copies/drill-made-up-x/notes.txt"))
    write("mark", clean.appendingPathComponent(".test-copies/drill-made-up-x" + DrillCopies.markSuffix))
    try? FileManager.default.removeItem(at: clean.appendingPathComponent(".test-copies/drill-made-up-x"))
    try? FileManager.default.removeItem(at: clean.appendingPathComponent(".test-copies/drill-made-up-x" + DrillCopies.markSuffix))
    check(Backups.nestedDestinationRefusal(withClean, root: root, destination: clean) == nil, "with those gone it's accepted again")
    // The same folders in a claimed folder next to the backup folder, on the way down.
    let parent = root.appendingPathComponent("made-up-backup-parent", isDirectory: true)
    let olderClaimed = parent.appendingPathComponent("older", isDirectory: true)
    try? Backups.claim(olderClaimed, for: UUID())
    write("made up", olderClaimed.appendingPathComponent("PlayerSnapshots/00000000-0000-0000-0000-00000000000b/2026-01-04_00-00-00/player.dat"))
    write("an old config", olderClaimed.appendingPathComponent("CleanedUp/2026-01-05_00-00-00/paper.yml"))
    let withParent = items + ["made-up-backup-parent"]
    check(Backups.nestedDestinationRefusal(withParent, root: root, destination: parent.appendingPathComponent("new")) == nil, "a claimed folder with player snapshots and cleaned-up files next to the backup folder is accepted")
    write("a moved-out world", olderClaimed.appendingPathComponent("CleanedUp/2026-01-05_00-00-00/old_world/level.dat"))
    check(Backups.nestedDestinationRefusal(withParent, root: root, destination: parent.appendingPathComponent("new")) != nil, "and refused once its Clean Up holding area has a world")
    // An unmarked test copy in a claimed folder on the way down gets the hint too, found where it is (K1023 sixth review).
    let wayDown = root.appendingPathComponent("made-up-claimed-parent", isDirectory: true)
    try? Backups.claim(wayDown, for: UUID())
    write("an unmarked copy", wayDown.appendingPathComponent(".test-copies/drill-made-up-4/world/level.dat"))
    let wayDownSaid = Backups.nestedDestinationRefusal(items + ["made-up-claimed-parent"], root: root, destination: wayDown.appendingPathComponent("new")) ?? ""
    check(wayDownSaid.contains("(.test-copies/drill-made-up-4)") && wayDownSaid.contains("looks like a test copy"), "an unmarked test copy on the way down refuses with the hint: \(wayDownSaid)")
    try? FileManager.default.removeItem(at: wayDown)

    section("Backup folder (K1023 fourth review): the server folder itself is refused")
    let rootSaid = Backups.nestedDestinationRefusal(items, root: root, destination: root) ?? ""
    check(rootSaid.contains("is the server folder itself"), "the server folder as the backup folder is refused: \(rootSaid)")
    check(Backups.nestedDestinationRefusal(items, root: root, destination: root.appendingPathComponent("world/..", isDirectory: true))?.contains("server folder itself") == true, "and the same written with ..")
    var atRoot = ServerProfile(); atRoot.backup.destination = root.path
    var created: String?
    do { _ = try await Backups.create(atRoot, root: root, trigger: "manual"); created = "made" } catch { created = error.localizedDescription }
    check(created?.contains("server folder itself") == true, "a saved setting pointing at the server folder makes no backup: \(created ?? "")")
    check(!FileOps.children(root).contains { Backups.isStampedArchive($0.lastPathComponent) }, "and no archive lands in the server folder")
    // Reached through a link, and written in other letters (K1023 fifth review).
    let linkToRoot = base.appendingPathComponent("made-up-link-to-server")
    try? FileManager.default.createSymbolicLink(at: linkToRoot, withDestinationURL: root)
    check(Backups.nestedDestinationRefusal(items, root: root, destination: linkToRoot)?.contains("server folder itself") == true, "the server folder through a link is refused too")
    try? FileManager.default.removeItem(at: linkToRoot)
    let shouted = root.deletingLastPathComponent().appendingPathComponent(root.lastPathComponent.uppercased(), isDirectory: true)
    if shouted.lastPathComponent != root.lastPathComponent, FileOps.exists(shouted) {
        check(Backups.nestedDestinationRefusal(items, root: root, destination: shouted)?.contains("server folder itself") == true, "and so is the server folder written in capitals, on a disk that ignores case")
    } else {
        print("    (the disk here tells letter case apart, so the capitals case wasn't checked)")
    }
    chmod(clean.path, 0o311)
    let cleanLocked = Backups.nestedDestinationRefusal(withClean, root: root, destination: clean)
    chmod(clean.path, 0o755)
    check(cleanLocked?.contains("couldn't read") == true, "a backup folder that can't be read is refused: \(cleanLocked ?? "not refused")")

    section("Backup folder inside the server folder (K1023 third review): only archives with GilaMonster's names count as backups")
    for name in ["2026-01-01_00-00-00_manual.tar.gz", "2026-01-01_00-00-00_before-upgrade-2.tar.gz", "2026-01-01_00-00-00_manual.partial", "2026-01-01_00-00-00_manual.tar.gz.part"] {
        check(Backups.isStampedArchive(name), "\(name) is a GilaMonster archive name")
    }
    for name in ["SkyBlock.tar.gz", "2026-01-01_manual.tar.gz", "2026-01-01_00-00-00_manual.zip", "x2026-01-01_00-00-00_manual.tar.gz", "2026-01-01_00-00-00_.tar.gz"] {
        check(!Backups.isStampedArchive(name), "\(name) isn't")
    }
    write("a downloaded map", clean.appendingPathComponent("SkyBlock.tar.gz"))
    let downloadSaid = Backups.nestedDestinationRefusal(withClean, root: root, destination: clean) ?? ""
    check(downloadSaid.contains("(SkyBlock.tar.gz)"), "a downloaded archive in the backup folder is refused, naming it: \(downloadSaid)")
    equal(Backups.withoutDestination(withClean, root: root, destination: clean), withClean, "and the folder stays in")
    try? FileManager.default.removeItem(at: clean.appendingPathComponent("SkyBlock.tar.gz"))
    let downloads = root.appendingPathComponent("made-up-downloads", isDirectory: true)
    write("a hand-made export", downloads.appendingPathComponent("world-export.tar.gz"))
    let withDownloads = items + ["made-up-downloads"]
    let besideSaid = Backups.nestedDestinationRefusal(withDownloads, root: root, destination: downloads.appendingPathComponent("made-up-server")) ?? ""
    check(besideSaid.contains("(world-export.tar.gz)"), "a hand-made archive next to the backup folder in an unclaimed folder is refused: \(besideSaid)")
    equal(Backups.withoutDestination(withDownloads, root: root, destination: downloads.appendingPathComponent("made-up-server")), withDownloads, "and the folder stays in")
    write("{}", downloads.appendingPathComponent("world-export.json"))
    try? FileManager.default.removeItem(at: downloads.appendingPathComponent("world-export.tar.gz"))
    write("an old backup", downloads.appendingPathComponent("2025-10-01_00-00-00_manual.tar.gz"))
    check(Backups.nestedDestinationRefusal(withDownloads, root: root, destination: downloads.appendingPathComponent("made-up-server"))?.contains("world-export.json") == true, "a sidecar for an archive without GilaMonster's name is refused")
    try? FileManager.default.removeItem(at: downloads.appendingPathComponent("world-export.json"))
    check(Backups.nestedDestinationRefusal(withDownloads, root: root, destination: downloads.appendingPathComponent("made-up-server")) == nil, "an old archive with GilaMonster's name is still accepted")
    try? FileManager.default.removeItem(at: base)

    await backupShelfPlaceChecks()
}

/// Offline: rolling back an upgrade puts the upgraded server on the Shelf inside a top-level backup folder, and a
/// Shelf that can't be used refuses before the server is stopped (K1023 second review).
@MainActor func backupShelfPlaceChecks() async {
    section("Upgrade rollback (K1023 second review): the Shelf inside a top-level backup folder works")
    let root = folder("shelf-place-server")
    write("level-name=world\nmotd=made up\n", root.appendingPathComponent("server.properties"))
    write("old world", root.appendingPathComponent("world/level.dat"))
    write("old jar", root.appendingPathComponent("paper-1.21.4-232.jar"))
    guard let c = try? await ServerController.adopt(root: root, name: "Made-up Shelf") else { failures.append("the made-up server for the Shelf check couldn't be adopted"); return }
    defer { c.stopTicker(); try? FileManager.default.removeItem(at: root) }
    c.profile.lastPluginCheck = Date(); c.profile.software.lastCheck = Date()
    let top = root.appendingPathComponent("backups", isDirectory: true)
    try? Backups.claim(top, for: c.profile.id)
    c.profile.backup.destination = top.path
    write("new jar", c.paths.staged.appendingPathComponent("jars/paper-26.3-9.jar"))
    let build = SoftwareBuild(flavor: .paper, mcVersion: "26.3", build: 9, channel: "STABLE", downloadURL: "https://x", fileName: "paper-26.3-9.jar", hashes: ExpectedHashes())
    c.enqueue(PendingChange(kind: .software(stagedFile: "jars/paper-26.3-9.jar", build: build, needsBackup: true), summary: "Up"))
    await c.applyPending()
    check(c.activeUpgrade != nil, "the upgrade went ahead with its restore point in the top-level folder: \(c.pending.map { $0.conflict ?? "" })")
    let firstUpgrade = c.activeUpgrade
    write("upgraded world", root.appendingPathComponent("world/level.dat"))
    var said: String?
    do { try await c.rollBackUpgrade() } catch { said = error.localizedDescription }
    check(said == nil, "the rollback works: \(said ?? "")")
    equal((try? String(contentsOf: root.appendingPathComponent("world/level.dat"), encoding: .utf8)) ?? "", "old world", "the world from before the upgrade is back")
    equal(c.shelved.count, 1, "the upgraded server is on the Shelf")
    equal(Backups.list(c.profile, in: Backups.shelf(c.profile)).count, 1, "its archive is in the Shelf folder")
    said = nil
    do { try await c.resumeShelved(c.shelved[0]) } catch { said = error.localizedDescription }
    check(said == nil, "bringing it back works too: \(said ?? "")")
    equal((try? String(contentsOf: root.appendingPathComponent("world/level.dat"), encoding: .utf8)) ?? "", "upgraded world", "the upgraded world is back")

    section("Upgrade rollback (K1023 second review): a Shelf that can't be used refuses before the server is stopped")
    write("a made-up note", top.appendingPathComponent("notes.txt"))
    let before = c.activeUpgrade
    said = nil
    do { try await c.rollBackUpgrade() } catch { said = error.localizedDescription }
    check(said?.contains("wasn't stopped") == true && said?.contains("(notes.txt)") == true, "it refuses before the stop, naming what's in the way: \(said ?? "it didn't fail")")
    check(c.activeUpgrade == before && c.activeUpgrade != nil, "the upgrade is still waiting for a decision")
    equal((try? String(contentsOf: root.appendingPathComponent("world/level.dat"), encoding: .utf8)) ?? "", "upgraded world", "and the world is unchanged")
    equal(c.shelved.count, 0, "nothing went on the Shelf")

    section("Backup folder (K1023 third review): rename, merge and resume refuse before the server is stopped")
    // The server here is stopped, so these show the check runs first and that nothing was made or changed; with the
    // check gone, the same calls fail later, saying the server is stopped.
    let made = Backups.list(c.profile).count
    said = nil
    do { try await c.applyRename(RenamePlan(title: "Made-up rename")) } catch { said = error.localizedDescription }
    check(said?.contains("Nothing was renamed, and the server wasn't stopped") == true && said?.contains("(notes.txt)") == true, "a rename refuses first: \(said ?? "it didn't fail")")
    said = nil
    let made_up = MergePlan(from: PlayerRef(uuid: "00000000-0000-0000-0000-00000000000a", name: nil), to: PlayerRef(uuid: "00000000-0000-0000-0000-00000000000b", name: nil))
    do { try await c.mergePlayers(made_up) } catch { said = error.localizedDescription }
    check(said?.contains("Nothing was merged, and the server wasn't stopped") == true, "a merge refuses first: \(said ?? "it didn't fail")")
    equal(Backups.list(c.profile).count, made, "neither made a backup")
    try? FileManager.default.removeItem(at: top.appendingPathComponent("notes.txt"))
    said = nil
    do { try await c.rollBackUpgrade() } catch { said = error.localizedDescription }
    check(said == nil && c.shelved.count == 1, "with the note gone, rolling back works again: \(said ?? "")")
    write("a made-up note", top.appendingPathComponent("notes.txt"))
    let madeAfter = Backups.list(c.profile).count
    said = nil
    if !c.shelved.isEmpty { do { try await c.resumeShelved(c.shelved[0]) } catch { said = error.localizedDescription } }
    check(said?.contains("Nothing was changed, and the server wasn't stopped") == true, "bringing back a shelved upgrade refuses first: \(said ?? "it didn't fail")")
    equal(c.shelved.count, 1, "and it's still on the Shelf")
    equal(Backups.list(c.profile).count, madeAfter, "and no backup was made")
    try? FileManager.default.removeItem(at: top.appendingPathComponent("notes.txt"))

    section("Backup folder (K1023 third review): a step failing after the stop says the server is stopped")
    let worldNow = (try? String(contentsOf: root.appendingPathComponent("world/level.dat"), encoding: .utf8)) ?? ""
    DiskGuard.standIn = { _ in (1 << 30, 1 << 40) }
    said = nil
    if !c.shelved.isEmpty { do { try await c.resumeShelved(c.shelved[0]) } catch { said = error.localizedDescription } }
    check(said?.contains("restore point couldn't be made") == true && said?.contains("The server is stopped") == true, "bringing back a shelved upgrade with no room for its restore point says the server is stopped: \(said ?? "it didn't fail")")
    said = nil
    do { try await c.applyRename(RenamePlan(title: "Made-up rename")) } catch { said = error.localizedDescription }
    check(said?.contains("Nothing was renamed") == true && said?.contains("The server is stopped") == true, "a rename with no room for its restore point says the same: \(said ?? "it didn't fail")")
    DiskGuard.standIn = nil
    equal(c.shelved.count, 1, "the shelved upgrade is still there")
    equal((try? String(contentsOf: root.appendingPathComponent("world/level.dat"), encoding: .utf8)) ?? "", worldNow, "and the world is unchanged")

    section("Upgrade rollback (K1023 fifth review): a restore point in the server folder itself refuses before the stop")
    // An old setup: the backup folder was the server folder, and an upgrade's restore point is there. Restoring from it
    // would move the archives and the Shelf aside with the server's files and delete them.
    if let upgrade = firstUpgrade, FileOps.exists(top.appendingPathComponent(upgrade.backupFile)) {
        let sidecar = (upgrade.backupFile as NSString).deletingPathExtension.replacingOccurrences(of: ".tar", with: "") + ".json"
        try? FileManager.default.copyItem(at: top.appendingPathComponent(upgrade.backupFile), to: root.appendingPathComponent(upgrade.backupFile))
        try? FileManager.default.copyItem(at: top.appendingPathComponent(sidecar), to: root.appendingPathComponent(sidecar))
        var legacy = upgrade; legacy.backupFolder = root.path
        let destKeep = c.profile.backup.destination, activeKeep = c.activeUpgrade
        c.profile.backup.destination = root.path
        c.setActiveUpgrade(legacy)
        let topBefore = Set(FileOps.children(root).map(\.lastPathComponent))
        said = nil
        do { try await c.rollBackUpgrade() } catch { said = error.localizedDescription }
        check(said?.contains("The rollback wasn't started") == true && said?.contains("server folder itself") == true && said?.contains("wasn't stopped") == true, "it refuses before the stop: \(said ?? "it didn't fail")")
        check(said?.contains("restore it from the Backups list") == true && said?.contains(upgrade.backupFile) == true, "saying what does work, naming the restore point (K1023 sixth review)")
        check(said?.contains("Choose a backup folder outside the server folder") == false, "and not the advice for a backup, which can't lead to a rollback")
        equal(Set(FileOps.children(root).map(\.lastPathComponent)), topBefore, "nothing in the server folder moved, and no Shelf was made there")
        check(c.activeUpgrade == legacy, "the upgrade is still waiting for a decision")
        if let point = Backups.list(c.profile, in: root).first(where: { $0.fileName == upgrade.backupFile }) {
            check(point.scope == .everything, "the restore point is a whole-folder backup")
            said = nil
            do { try await Backups.restore(point, profile: c.profile, root: root, from: root) } catch { said = error.localizedDescription }
            check(said?.contains("The restore wasn't started") == true && said?.contains("server folder itself") == true, "a whole-folder restore from the server folder refuses on its own too: \(said ?? "it didn't fail")")
            equal(Set(FileOps.children(root).map(\.lastPathComponent)), topBefore, "and nothing moved")
            check(FileOps.children(c.paths.meta).allSatisfy { !$0.lastPathComponent.hasPrefix("restore-") }, "and no work folder was made")
        } else {
            failures.append("the copied restore point wasn't listed in the server folder")
        }
        try? FileManager.default.removeItem(at: root.appendingPathComponent(upgrade.backupFile))
        try? FileManager.default.removeItem(at: root.appendingPathComponent(sidecar))
        c.setActiveUpgrade(activeKeep)
        c.profile.backup.destination = destKeep
    } else {
        failures.append("the first upgrade's restore point wasn't there to copy for the server-folder rollback check")
    }

    section("Choosing a backup folder (K1023 third review): a folder of server files isn't taken, and nothing is written to it")
    let destBefore = c.profile.backup.destination
    let pluginsFolder = root.appendingPathComponent("plugins", isDirectory: true)
    write("made up", pluginsFolder.appendingPathComponent("MadeUp.jar"))
    said = nil
    do { try c.chooseBackupFolder(pluginsFolder) } catch { said = error.localizedDescription }
    check(said?.contains("wasn't chosen") == true && said?.contains("MadeUp.jar") == true, "the plugins folder is refused: \(said ?? "it was taken")")
    equal(c.profile.backup.destination, destBefore, "the backup folder didn't change")
    check(!FileOps.exists(pluginsFolder.appendingPathComponent(".gilamonster-server")), "and no claim file was written there")
    let fine = root.appendingPathComponent("made-up-new-backups", isDirectory: true)
    said = nil
    do { try c.chooseBackupFolder(fine) } catch { said = error.localizedDescription }
    check(said == nil && c.profile.backup.destination == fine.path, "a new folder at the top is taken: \(said ?? "")")
    check(FileOps.exists(fine.appendingPathComponent(".gilamonster-server")), "and claimed")

    section("Choosing a backup folder (K1023 fourth review): outside, an existing one, and the server folder itself")
    let outside = folder("made-up-outside-backups")
    said = nil
    do { try c.chooseBackupFolder(outside) } catch { said = error.localizedDescription }
    check(said == nil && c.profile.backup.destination == outside.path, "a folder outside the server is taken: \(said ?? "")")
    let older = root.appendingPathComponent("made-up-older-backups", isDirectory: true)
    write("an old backup", older.appendingPathComponent("2025-11-01_00-00-00_manual.tar.gz"))
    write("{}", older.appendingPathComponent("2025-11-01_00-00-00_manual.json"))
    write("a shelved one", older.appendingPathComponent("Shelf/2025-11-02_00-00-00_shelved.tar.gz"))
    said = nil
    do { try c.chooseBackupFolder(older) } catch { said = error.localizedDescription }
    check(said == nil && c.profile.backup.destination == older.path, "an existing folder holding old backups and a Shelf is taken: \(said ?? "")")
    let destNow = c.profile.backup.destination
    said = nil
    do { try c.chooseBackupFolder(root) } catch { said = error.localizedDescription }
    check(said?.contains("wasn't chosen") == true && said?.contains("server folder itself") == true, "the server folder itself is refused: \(said ?? "it was taken")")
    equal(c.profile.backup.destination, destNow, "the backup folder didn't change")
    check(!FileOps.exists(root.appendingPathComponent(".gilamonster-server")), "and no claim file was written in the server folder")
    c.profile.backup.destination = root.path
    said = nil
    do { _ = try await c.backupNow() } catch { said = error.localizedDescription }
    check(said?.contains("server folder itself") == true, "a saved setting pointing at the server folder makes no backup: \(said ?? "a backup was made")")
    c.profile.backup.destination = destBefore

    section("Restore (K1023 fourth review): a restore that fails part-way puts back what it moved")
    let undoRoot = folder("restore-undo-server")
    write("made-up world", undoRoot.appendingPathComponent("world/level.dat"))
    write("made-up z", undoRoot.appendingPathComponent("zz-locked/two.txt"))
    var undoProfile = ServerProfile(); undoProfile.backup.destination = folder("restore-undo-backups").path
    if let point = try? await Backups.create(undoProfile, root: undoRoot, trigger: "manual") {
        write("added since", undoRoot.appendingPathComponent("added-since/one.txt"))
        write("changed world", undoRoot.appendingPathComponent("world/level.dat"))
        chmod(undoRoot.appendingPathComponent("zz-locked").path, 0o555)
        said = nil
        do { try await Backups.restore(point, profile: undoProfile, root: undoRoot) } catch { said = error.localizedDescription }
        chmod(undoRoot.appendingPathComponent("zz-locked").path, 0o755)
        check(said?.contains("was undone") == true, "the restore fails and says it was undone: \(said ?? "it didn't fail")")
        equal((try? String(contentsOf: undoRoot.appendingPathComponent("added-since/one.txt"), encoding: .utf8)) ?? "", "added since", "what it had moved aside is back")
        equal((try? String(contentsOf: undoRoot.appendingPathComponent("world/level.dat"), encoding: .utf8)) ?? "", "changed world", "and the world is as it was before the restore")
        check(FileOps.children(ServerPaths(root: undoRoot).meta).allSatisfy { !$0.lastPathComponent.hasPrefix("restore-") }, "and the restore's work folder is gone")
    } else {
        failures.append("the made-up backup for the restore undo check couldn't be made")
    }
    try? FileManager.default.removeItem(at: undoRoot)

    section("Restore (K1023 fifth review): a step that can't be undone is named, and the server's own copy is kept")
    // The backup's world holds a locked folder with a file in it, so once it's put back it can't be removed again.
    // Running as root, locked folders don't lock, so the check can't fail the way it needs to.
    if getuid() == 0 {
        print("  skipped: running as root, so a locked folder can't make the undo fail")
        await restorePlaceChecks()
        return
    }
    let keepRoot = folder("restore-keep-server")
    let keepLocked = keepRoot.appendingPathComponent("world/locked")
    write("made-up world", keepRoot.appendingPathComponent("world/level.dat"))
    write("made up", keepLocked.appendingPathComponent("x.txt"))
    write("made-up z", keepRoot.appendingPathComponent("zz-locked/two.txt"))
    chmod(keepLocked.path, 0o555)
    var keepProfile = ServerProfile(); keepProfile.backup.destination = folder("restore-keep-backups").path
    let keepPoint = try? await Backups.create(keepProfile, root: keepRoot, trigger: "manual")
    chmod(keepLocked.path, 0o755)
    try? FileManager.default.removeItem(at: keepLocked)
    if let keepPoint {
        write("changed world", keepRoot.appendingPathComponent("world/level.dat"))
        chmod(keepRoot.appendingPathComponent("zz-locked").path, 0o555)
        said = nil
        do { try await Backups.restore(keepPoint, profile: keepProfile, root: keepRoot) } catch { said = error.localizedDescription }
        chmod(keepRoot.appendingPathComponent("zz-locked").path, 0o755)
        if FileOps.exists(keepLocked) { chmod(keepLocked.path, 0o755) }
        check(said?.contains("couldn't all be undone: world") == true, "the restore says which item may not be as it was: \(said ?? "it didn't fail")")
        let works = FileOps.children(ServerPaths(root: keepRoot).meta).filter { $0.lastPathComponent.hasPrefix("restore-") }
        equal(works.count, 1, "the restore's work folder is kept")
        equal((try? String(contentsOf: works.first?.appendingPathComponent("old/world/level.dat") ?? keepRoot, encoding: .utf8)) ?? "", "changed world", "and holds the server's own world")
        check(said?.contains("\(works.first?.lastPathComponent ?? "-")/old") == true, "and the message says where it is")
    } else {
        failures.append("the made-up backup for the kept-work restore check couldn't be made")
    }
    // Every folder unlocked first, wherever the restore left it, so nothing locked survives the removal (D226).
    if let walk = FileManager.default.enumerator(at: keepRoot, includingPropertiesForKeys: nil, options: [], errorHandler: { _, _ in true }) {
        chmod(keepRoot.path, 0o755)
        for case let url as URL in walk {
            var info = stat()
            if lstat(url.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR { chmod(url.path, 0o755) }
        }
    }
    try? FileManager.default.removeItem(at: keepRoot)
    check(!FileOps.exists(keepRoot), "and the made-up server for it is gone")

    await restorePlaceChecks()
}

/// Live, on the stand-in server from `backupPauseLifecycle`, with saving and clones working as they do in the app.
@MainActor func backupCloneSpaceLifecycle(_ c: ServerController, root: URL, clones: URL) async {
    func sinceLines(_ start: Int) -> [String] { c.console.dropFirst(start).map { $0.text.lowercased() } }
    func noClone() -> Bool { FileOps.children(clones).allSatisfy { !BackupClones.isCloneName($0.lastPathComponent) && !$0.lastPathComponent.hasSuffix(".gilamonster-clone") } }
    func noPartial() -> Bool { !FileOps.children(Backups.destination(c.profile)).contains { $0.lastPathComponent.hasSuffix(".partial") } }
    let roomy: (free: Int64?, capacity: Int64?) = (500 << 30, 1 << 40)
    let short: (free: Int64?, capacity: Int64?) = (12 << 30, 1 << 40)
    func isClone(_ url: URL) -> Bool { url.standardizedFileURL.path.hasPrefix(clones.standardizedFileURL.path) }
    defer { DiskGuard.standIn = nil }

    // Runs one backup that's meant to fail, and gives its message, or nil if it didn't fail.
    func failing() async -> String? {
        do { _ = try await c.backupNow(trigger: "manual", scope: .everything); return nil } catch { return error.localizedDescription }
    }

    section("Clone disk watch (K1023): a short disk refuses before saving is paused")
    var kept = Backups.listAll(c.profile).count
    var start = c.console.count
    DiskGuard.standIn = { isClone($0) ? short : roomy }
    var message = await failing()
    DiskGuard.standIn = nil
    check(message?.contains("working copy") == true && message?.contains("no backup was made") == true, "it says the Mac's disk was short and no backup was made: \(message ?? "it didn't fail")")
    check(!sinceLines(start).contains { $0.contains("automatic saving is now disabled") }, "saving was never paused")
    check(noClone(), "the clone and its mark are gone")
    check(noPartial(), "no partial file")
    equal(Backups.listAll(c.profile).count, kept, "no backup was made")

    section("Clone disk watch (K1023): the disk running short while the worlds are cloned stops the backup")
    final class Calls: @unchecked Sendable { let lock = NSLock(); var clone = 0; var armed = false }
    let calls = Calls()
    // The first reading (before the pause) is roomy; every reading after it, while copying, is short.
    DiskGuard.standIn = { url in
        guard isClone(url) else { return roomy }
        calls.lock.lock(); defer { calls.lock.unlock() }
        calls.clone += 1
        return calls.clone > 1 ? short : roomy
    }
    start = c.console.count
    message = await failing()
    DiskGuard.standIn = nil
    check(message?.contains("working copy") == true, "it stops, saying why: \(message ?? "it didn't fail")")
    check(!sinceLines(start).contains { $0.contains("saving was paused for") }, "while the worlds were being copied, before the archive")
    await checkUntil(10, "saving is back on") { sinceLines(start).contains { $0.contains("automatic saving is now enabled") } }
    check(noClone(), "the clone and its mark are gone")
    check(noPartial(), "no partial file")
    equal(Backups.listAll(c.profile).count, kept, "no backup was made")

    section("Clone disk watch (K1023): the disk running short while the archive is written stops the backup")
    // Roomy until create has checked the backup drive, then short: so it trips only once tar is running.
    let calls2 = Calls()
    DiskGuard.standIn = { url in
        calls2.lock.lock(); defer { calls2.lock.unlock() }
        if isClone(url) { calls2.clone += 1; return calls2.armed ? short : roomy }
        if calls2.clone > 0 { calls2.armed = true }
        return roomy
    }
    start = c.console.count
    message = await failing()
    DiskGuard.standIn = nil
    check(message?.contains("working copy") == true, "it stops, saying why: \(message ?? "it didn't fail")")
    check(sinceLines(start).contains { $0.contains("saving was paused for") }, "after the worlds were copied, so during the archive")
    check(noClone(), "the clone and its mark are gone")
    check(noPartial(), "and the partial archive")
    equal(Backups.listAll(c.profile).count, kept, "no backup was made")

    section("Backup order (K1023): a backup drive without room refuses before anything is cloned or paused")
    let dest = Backups.destination(c.profile)
    DiskGuard.standIn = { url in url.standardizedFileURL.path.hasPrefix(dest.standardizedFileURL.path) ? short : roomy }
    start = c.console.count
    message = await failing()
    DiskGuard.standIn = nil
    check(message?.contains("wasn't started") == true && message?.contains("Not enough room") == true, "it refuses for room: \(message ?? "it didn't fail")")
    check(!sinceLines(start).contains { $0.contains("automatic saving is now disabled") }, "saving was never paused")
    check(!sinceLines(start).contains { $0.contains("saving stays paused") || $0.contains("saving was paused for") }, "nothing was copied")
    check(noClone(), "no clone was left")
    equal(Backups.listAll(c.profile).count, kept, "no backup was made")

    section("Backup order (K1023): a backup folder inside the server folder stays out of the clone")
    let inside = root.appendingPathComponent("made-up-backups", isDirectory: true)
    write("an old archive", inside.appendingPathComponent("2025-11-01_00-00-00_manual.tar.gz"))
    let prepared = await c.prepareClone(scope: .everything, destination: inside)
    if let plan = prepared.clone {
        check(!(plan.plan.held + plan.plan.after).contains { $0 == "made-up-backups" || $0.hasPrefix("made-up-backups/") }, "the backup folder isn't copied: \(plan.plan.held + plan.plan.after)")
        ServerController.removeClone(plan.folder)
    } else {
        failures.append("the clone for the inside-folder check wasn't made: \(prepared.whyNot ?? "unknown")")
    }
    let plain = await c.prepareClone(scope: .everything)
    if let plan = plain.clone {
        check((plan.plan.held + plan.plan.after).contains { $0 == "made-up-backups" || $0.hasPrefix("made-up-backups/") }, "without a destination the same folder is copied, so the check above can tell")
        ServerController.removeClone(plan.folder)
    }
    try? FileManager.default.removeItem(at: inside)
    check(noClone(), "both clones are gone")

    section("Clone disk watch (K1023 review): the disk's free space becoming unreadable while the worlds are cloned stops the backup")
    let calls3 = Calls()
    DiskGuard.standIn = { url in
        guard isClone(url) else { return roomy }
        calls3.lock.lock(); defer { calls3.lock.unlock() }
        calls3.clone += 1
        return calls3.clone > 1 ? (nil, nil) : roomy
    }
    start = c.console.count
    message = await failing()
    DiskGuard.standIn = nil
    check(message?.contains("couldn't read how much room") == true && message?.contains("no backup was made") == true, "it stops, saying it couldn't read the room: \(message ?? "it didn't fail")")
    await checkUntil(10, "saving is back on") { sinceLines(start).contains { $0.contains("automatic saving is now enabled") } }
    check(noClone(), "the clone and its mark are gone")
    check(noPartial(), "no partial file")
    equal(Backups.listAll(c.profile).count, kept, "no backup was made")

    section("Backup order (K1023 review): a backup folder inside the world refuses before anything is cloned or paused, and the world is never dropped")
    let ownBefore = c.profile.backup.destination
    let world = root.appendingPathComponent("worlds", isDirectory: true)
    c.profile.backup.destination = world.appendingPathComponent("made-up-backups", isDirectory: true).path
    start = c.console.count
    message = await failing()
    c.profile.backup.destination = ownBefore
    check(message?.contains("inside worlds") == true, "it refuses, naming the folder that holds it: \(message ?? "it didn't fail")")
    check(!sinceLines(start).contains { $0.contains("automatic saving is now disabled") }, "saving was never paused")
    check(noClone(), "no clone was left")
    check(FileOps.exists(world.appendingPathComponent("arena/level.dat")), "the world is untouched")
    try? FileManager.default.removeItem(at: world.appendingPathComponent("made-up-backups"))
    equal(Backups.listAll(c.profile).count, kept, "no backup was made")

    section("Backup size (K1023 review): with a smart target, the server's own backup folder inside the server folder is counted, since it's archived")
    // The own folder holds a sparse made-up archive: 256 MB to the size count, no real disk. The smart target has room
    // for the rest of the server, not for that too, so the backup is refused only when it's counted.
    let own = root.appendingPathComponent("own-backups", isDirectory: true)
    let smart = root.deletingLastPathComponent().appendingPathComponent("made-up-smart", isDirectory: true)
    try? FileManager.default.createDirectory(at: own, withIntermediateDirectories: true)
    try? FileManager.default.createDirectory(at: smart, withIntermediateDirectories: true)
    FileManager.default.createFile(atPath: own.appendingPathComponent("2025-11-01_00-00-00_manual.tar.gz").path, contents: nil)
    if let h = FileHandle(forWritingAtPath: own.appendingPathComponent("2025-11-01_00-00-00_manual.tar.gz").path) { try? h.truncate(atOffset: 256 << 20); try? h.close() }
    let targetsBefore = c.profile.backup.smart.targets
    c.profile.backup.destination = own.path
    c.profile.backup.smart.targets = [smart.path]
    let tight: (free: Int64?, capacity: Int64?) = (DiskGuard.minimumFree + (128 << 20), 1 << 40)
    DiskGuard.standIn = { url in url.standardizedFileURL.path.hasPrefix(smart.standardizedFileURL.path) ? tight : roomy }
    let smartBefore = FileOps.children(smart).flatMap { FileOps.children($0) }.count
    start = c.console.count
    message = await failing()
    DiskGuard.standIn = nil
    c.profile.backup.destination = ownBefore
    c.profile.backup.smart.targets = targetsBefore
    check(message?.contains("Not enough room") == true, "the smart target is refused for room, counting the own folder: \(message ?? "it didn't fail")")
    equal(FileOps.children(smart).flatMap { FileOps.children($0) }.filter { $0.lastPathComponent.hasSuffix(".tar.gz") }.count, smartBefore, "nothing was written there")
    check(FileOps.children(smart).isEmpty, "not even the server's folder or its claim file: \(FileOps.children(smart).map(\.lastPathComponent))")
    check(!sinceLines(start).contains { $0.contains("automatic saving is now disabled") }, "saving was never paused")
    check(noClone(), "no clone was left")
    try? FileManager.default.removeItem(at: own)
    try? FileManager.default.removeItem(at: smart)

    section("Backup order (K1023 second review): a smart target inside a world container refuses with nothing written there")
    let container = root.appendingPathComponent("worlds/made-up-smart", isDirectory: true)
    try? FileManager.default.createDirectory(at: container, withIntermediateDirectories: true)
    c.profile.backup.smart.targets = [container.path]
    DiskGuard.standIn = { _ in roomy }
    start = c.console.count
    message = await failing()
    DiskGuard.standIn = nil
    c.profile.backup.smart.targets = targetsBefore
    check(message?.contains("inside worlds") == true, "it refuses, naming the folder that holds it: \(message ?? "it didn't fail")")
    check(FileOps.children(container).isEmpty, "no server folder or claim file was made there: \(FileOps.children(container).map(\.lastPathComponent))")
    check(!sinceLines(start).contains { $0.contains("automatic saving is now disabled") }, "saving was never paused")
    check(noClone(), "no clone was left")
    check(FileOps.exists(root.appendingPathComponent("worlds/arena/level.dat")), "the world is untouched")
    try? FileManager.default.removeItem(at: container)
    equal(Backups.listAll(c.profile).count, kept, "no backup was made")

    section("Clone drift (K1023 review): the drift walk after a backup stops when the clone disk runs short")
    let walk = root.deletingLastPathComponent().appendingPathComponent("made-up-drift-clone", isDirectory: true)
    for name in ["a.txt", "b.txt", "c/d.txt"] { write("made up", walk.appendingPathComponent(name)) }
    DiskGuard.standIn = { _ in short }
    let tripped = CloneSpaceWatch(walk)
    DiskGuard.standIn = nil
    start = c.console.count
    await c.logCloneDivergence(walk, since: Date(), watch: tripped)
    let cut = sinceLines(start).first { $0.contains("drift") }
    check(cut?.contains("first 0 files") == true, "the walk stopped before looking at any file: \(cut ?? "no drift line")")
    try? FileManager.default.removeItem(at: walk)

    section("Clone drift (K1023): a backup logs how far the clone and the live files drifted apart")
    start = c.console.count
    kept = Backups.listAll(c.profile).count
    do { _ = try await c.backupNow(trigger: "manual", scope: .everything) } catch { failures.append("the drift backup failed: \(error)") }
    let drift = sinceLines(start).first { $0.contains("drift apart") || $0.contains("changed or removed") || $0.contains("no drift found") }
    check(drift != nil, "the log has the drift line")
    if let drift { print("    \(drift)") }
    check(drift?.contains("free over the backup") == true, "with the clone disk's free space before and after")
    equal(Backups.listAll(c.profile).count, kept + 1, "and the backup was made")
    check(noClone(), "the clone is gone afterwards")
}
