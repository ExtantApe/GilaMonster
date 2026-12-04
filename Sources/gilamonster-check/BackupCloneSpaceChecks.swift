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
    write("an old archive", inside.appendingPathComponent("old.tar.gz"))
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
