import Darwin
import Foundation
@testable import GilaMonsterCore

// K935: test copies (Test First and the upgrade check) are made the way backups are. Planned with saving on, the fixed
// skip list only, a room check before anything is paused, only the worlds copied with saving paused, and saving always
// back on. All on made-up folders in the suite's own temp folder, and the stand-in server.

/// A copy tool for the checks: logs each call as `<paused|on> <flags> <source>` (paused while the save-off note is
/// there), then runs `body`, or the real cp.
@MainActor func trialTool(_ name: String, log: URL, note: URL, body: String = "exec /bin/cp \"$@\"") -> String {
    let url = folder("trial-tools").appendingPathComponent(name)
    write("#!/bin/sh\nif [ -e '\(note.path)' ]; then s=paused; else s=on; fi\necho \"$s $1 $2\" >> '\(log.path)'\n\(body)\n", url)
    chmod(url.path, 0o755)
    return url.path
}

func trialLog(_ log: URL) -> [String] {
    ((try? String(contentsOf: log, encoding: .utf8)) ?? "").split(whereSeparator: \.isNewline).map(String.init)
}

/// The offline half: the plan, the skip list's exceptions, the room check, the marks and the sweep, a copy of a stopped
/// server (no pause), and a source scan.
@MainActor func trialCopyChecks() async {
    let fm = FileManager.default
    let savedProbe = TrialCopyPlan.spaceProbe
    let savedTool = BackupPause.copyTool
    defer { TrialCopyPlan.spaceProbe = savedProbe; BackupPause.copyTool = savedTool; TrialCopies.reopen() }

    section("Test copy (K935): only folders on the fixed list are left out")
    let base = folder("trial-plan/servers")
    let root = base.appendingPathComponent("made-up-server", isDirectory: true)
    func file(_ path: String, _ text: String = "made up", in r: URL? = nil) { write(text, (r ?? root).appendingPathComponent(path)) }
    file("world/level.dat"); file("world/region/r.0.0.mca")
    file("logs/latest.log", String(repeating: "x", count: 4000))
    file("crash-reports/crash-1.txt")
    file("plugins/MadeUp.jar")
    file("plugins/dynmap/configuration.txt"); file("plugins/dynmap/web/index.html"); file("plugins/dynmap/web/tiles/world/t.png")
    file("bluemap/web/maps/world/tiles/0.png"); file("bluemap/web/settings.json"); file("bluemap/config.conf")
    file("cache/mojang.jar")                                                         // not on the list: copied
    file("big-old-folder/a.bin", String(repeating: "y", count: 9000))                // big, not on the list: copied
    file("server.properties", "level-name=world\n")
    let clones = TrialCopies.folder(besideServer: root)
    try? FileOps.ensureDir(clones)
    let made = TrialCopyPlan.make(root, clones: clones)
    equal(Set(made.skipped.map(\.path)), ["logs", "crash-reports", "plugins/dynmap/web/tiles", "bluemap/web/maps"], "the four listed folders are left out")
    check((made.skipped.first { $0.path == "logs" }?.bytes ?? 0) >= 4000, "each with its size, for the log")
    check(made.skipped.allSatisfy { !$0.reason.isEmpty }, "and its reason")
    for kept in ["world", "cache", "big-old-folder", "server.properties", "plugins/MadeUp.jar", "plugins/dynmap/configuration.txt", "plugins/dynmap/web/index.html", "bluemap/web/settings.json", "bluemap/config.conf"] {
        check(made.items.contains(kept), "\(kept) is copied")
    }
    check(!made.items.contains { ["logs", "crash-reports"].contains($0) || $0.hasPrefix("plugins/dynmap/web/tiles") || $0.hasPrefix("bluemap/web/maps") || $0 == "plugins" || $0 == "bluemap" },
          "nothing above or inside a left-out folder is copied whole: \(made.items)")
    equal(Set(made.plan.held + made.plan.after), Set(made.items), "every copied item is copied once, either paused or with saving on")
    equal(Set(made.plan.held).intersection(made.plan.after), [], "and none twice")
    check(made.plan.held.contains("world"), "the world is copied with saving paused")
    for on in ["cache", "big-old-folder", "plugins/MadeUp.jar", "plugins/dynmap/configuration.txt", "bluemap/config.conf"] {
        check(made.plan.after.contains(on), "\(on) is copied with saving on")
    }
    check(made.fullCopyWhy == nil, "on one APFS disk the copy is clones: \(made.fullCopyWhy ?? "")")
    check(made.bytes >= 9000, "the size counts what's copied: \(made.bytes)")
    check(made.bytes < 9000 + 4000 + 2000, "and leaves out what isn't: \(made.bytes)")

    section("Test copy (K935): a listed folder that might hold a world, or isn't a plain folder, is copied after all")
    let odd = base.appendingPathComponent("odd-server", isDirectory: true)
    file("world/level.dat", in: odd)
    file("logs/old-world/level.dat", in: odd)                                        // a world where logs are
    file("crash-reports/a/b/c/d/e/session.lock", in: odd)                            // an open world past four levels
    file("bluemap/web/maps/world/locked/t.png", in: odd)
    chmod(odd.appendingPathComponent("bluemap/web/maps/world/locked").path, 0)
    defer { chmod(odd.appendingPathComponent("bluemap/web/maps/world/locked").path, 0o755) }
    file("elsewhere/tiles/t.png", in: odd)
    try? FileOps.ensureDir(odd.appendingPathComponent("plugins/dynmap/web"))
    try? fm.createSymbolicLink(at: odd.appendingPathComponent("plugins/dynmap/web/tiles"), withDestinationURL: odd.appendingPathComponent("elsewhere/tiles"))
    let oddPlan = TrialCopyPlan.make(odd, clones: clones)
    equal(oddPlan.skipped.map(\.path), [], "none of the odd ones is left out")
    check(oddPlan.kept["logs"]?.contains("level.dat") == true, "a level.dat keeps logs in: \(oddPlan.kept["logs"] ?? "")")
    check(oddPlan.kept["crash-reports"]?.contains("session.lock") == true, "a deep session.lock keeps crash-reports in: \(oddPlan.kept["crash-reports"] ?? "")")
    check(oddPlan.kept["bluemap/web/maps"]?.contains("couldn't be checked") == true, "a folder that can't be read through is kept: \(oddPlan.kept["bluemap/web/maps"] ?? "")")
    check(oddPlan.kept["plugins/dynmap/web/tiles"]?.contains("is a link") == true, "a link is kept: \(oddPlan.kept["plugins/dynmap/web/tiles"] ?? "")")
    let fileAt = base.appendingPathComponent("file-server", isDirectory: true)
    file("logs", "a file where the folder was", in: fileAt)
    check(TrialCopyPlan.make(fileAt, clones: clones).kept["logs"]?.contains("isn't a folder") == true, "a file at a listed name is kept")
    check(TrialCopyPlan.whyKept(odd, "nothing-here") == "it isn't there", "a missing folder is simply not there")

    section("Test copy (K935): the room check, with a floor of 5 GB or 5% of the disk")
    equal(TrialCopyPlan.floor(total: 50_000_000_000), 5_000_000_000, "a small disk keeps 5 GB")
    equal(TrialCopyPlan.floor(total: 1_000_000_000_000), 50_000_000_000, "a big one keeps 5%")
    var clonePlan = TrialCopyPlan(); clonePlan.bytes = 80_000_000_000
    check(clonePlan.roomRefusal(free: nil, total: nil)?.contains("couldn't read how much free space") == true, "unknown free space is refused")
    check(clonePlan.roomRefusal(free: 10, total: 0) != nil, "a disk with no size is refused")
    check(clonePlan.roomRefusal(free: 6_000_000_000, total: 100_000_000_000) == nil, "clones need only the floor free, whatever the copy's size")
    let short = clonePlan.roomRefusal(free: 4_000_000_000, total: 100_000_000_000) ?? ""
    check(short.contains("4 GB free") && short.contains("5 GB free to start"), "under the floor is refused, saying what's free and what's needed: \(short)")
    var fullPlan = TrialCopyPlan(); fullPlan.bytes = 20_000_000_000; fullPlan.fullCopyWhy = "linked is a link"
    let tooFull = fullPlan.roomRefusal(free: 24_000_000_000, total: 100_000_000_000) ?? ""
    check(tooFull.contains("full copy is needed (linked is a link)") && tooFull.contains("25 GB free") && tooFull.contains("The disk has 24 GB free"),
          "a full copy needs its size plus the floor, and the refusal says so: \(tooFull)")
    check(fullPlan.roomRefusal(free: 25_000_000_000, total: 100_000_000_000) == nil, "with room for both, a full copy goes ahead")

    section("Test copy (K935): marks, names and the folder rules")
    let copies = folder("trial-marks/GilaMonster").appendingPathComponent(DrillCopies.usualFolderName, isDirectory: true)
    check(TrialCopies.isTrialName("trial-made-up-server-1764000000") && TrialCopies.isTrialName("upgrade-check-a-12"), "GilaMonster's names are known")
    check(!TrialCopies.isTrialName("trial-") && !TrialCopies.isTrialName("trial-x-1a") && !TrialCopies.isTrialName("world"), "others aren't")
    check(TrialCopies.newName(TrialCopies.trialPrefix, forServer: root, date: Date(timeIntervalSince1970: 7)) == "trial-made-up-server-7", "a new name is the prefix, the server and the time")
    let one = copies.appendingPathComponent("trial-made-up-1", isDirectory: true)
    check(TrialCopies.begin(one), "a test copy's folder is made")
    check(fm.fileExists(atPath: TrialCopies.markURL(one).path) && TrialCopies.isMarked(one), "with its mark beside it")
    check(!TrialCopies.begin(one), "a folder that's already there isn't reused")
    check(!TrialCopies.begin(copies.appendingPathComponent("my-world")), "a name that isn't a test copy's is refused")
    check(!TrialCopies.begin(folder("trial-marks/elsewhere").appendingPathComponent("trial-made-up-2")), "outside a test-copies folder is refused")
    check(TrialCopies.markedFolder(holding: one.appendingPathComponent("copy")) == one, "a copy inside a marked folder counts as marked")
    TrialCopies.finish(one)
    check(!fm.fileExists(atPath: one.path) && !fm.fileExists(atPath: TrialCopies.markURL(one).path), "finishing removes the folder and its mark")
    let plain = copies.appendingPathComponent("trial-made-up-3", isDirectory: true)
    try? FileOps.ensureDir(plain)
    write("keep me", plain.appendingPathComponent("note.txt"))
    TrialCopies.finish(plain)
    check(fm.fileExists(atPath: plain.appendingPathComponent("note.txt").path), "a folder without the mark is never removed")
    // Fails closed: a mark that can't be written means no copy.
    let blocked = copies.appendingPathComponent("trial-made-up-4", isDirectory: true)
    try? FileOps.ensureDir(TrialCopies.markURL(blocked))
    check(!TrialCopies.begin(blocked), "something already at the mark's name stops the copy")
    check(!fm.fileExists(atPath: blocked.path), "and no folder is made")
    try? fm.removeItem(at: TrialCopies.markURL(blocked))
    chmod(copies.path, 0o500)
    check(!TrialCopies.begin(copies.appendingPathComponent("trial-made-up-5")), "a folder the mark can't be written in stops the copy")
    chmod(copies.path, 0o755)

    section("Test copy (K935): the launch sweep removes only marked copies")
    let left = copies.appendingPathComponent("trial-made-up-6", isDirectory: true)
    check(TrialCopies.begin(left), "a copy is begun")
    write("level", left.appendingPathComponent("world/level.dat"))
    TrialCopies.reopen()                                                              // as if the app went away and opened again
    let orphan = copies.appendingPathComponent("trial-made-up-7")
    write("mark", TrialCopies.markURL(orphan))
    write("not ours", copies.appendingPathComponent("notes.txt"))
    var swept = TrialCopies.sweep(copies, busy: true)
    check(swept.removed.isEmpty && swept.skipped != nil && fm.fileExists(atPath: left.path), "while a copy is being made or another GilaMonster runs, nothing is touched")
    let mine = copies.appendingPathComponent("trial-made-up-8", isDirectory: true)
    check(TrialCopies.begin(mine), "this GilaMonster's own copy is begun")
    swept = TrialCopies.sweep(copies, busy: false)
    equal(swept.removed, ["trial-made-up-6"], "the marked leftover is removed")
    check(!fm.fileExists(atPath: TrialCopies.markURL(left).path), "with its mark")
    check(!fm.fileExists(atPath: TrialCopies.markURL(orphan).path), "a mark whose copy is gone goes too")
    equal(swept.unmarked, ["trial-made-up-3"], "an unmarked folder with a test copy's name is left and reported")
    check(fm.fileExists(atPath: plain.appendingPathComponent("note.txt").path) && fm.fileExists(atPath: copies.appendingPathComponent("notes.txt").path), "unmarked and other files are untouched")
    check(fm.fileExists(atPath: mine.path), "a copy this GilaMonster is using now is left alone")
    check(swept.line(copies)?.contains("Removed 1 leftover test copy") == true, "and the log says what was removed: \(swept.line(copies) ?? "")")
    TrialCopies.finish(mine)
    check(TrialCopies.sweep(folder("trial-marks/not-copies"), busy: false).skipped != nil, "a folder that isn't a test-copies folder is left alone")

    section("Test copy (K935): a copy of a stopped server, and the refusals before anything is copied")
    do {
        let servers = folder("trial-stopped/servers")
        let sroot = servers.appendingPathComponent("made-up-stopped", isDirectory: true)
        file("world/level.dat", in: sroot); file("world/region/r.0.0.mca", in: sroot)
        file("logs/latest.log", in: sroot); file("plugins/MadeUp.jar", in: sroot)
        file("server.properties", "level-name=world\nserver-port=25601\n", in: sroot)
        let c = try await ServerController.adopt(root: sroot, name: "Made-up Stopped")
        let sclones = TrialCopies.folder(besideServer: sroot)
        let log = folder("trial-stopped").appendingPathComponent("tool.log")
        BackupPause.copyTool = trialTool("logging-cp", log: log, note: c.savingPausedMark)
        var n = 0
        func next() -> URL { n += 1; let u = sclones.appendingPathComponent("trial-made-up-stopped-\(n)", isDirectory: true); _ = TrialCopies.begin(u); return u }

        let unmarked = sclones.appendingPathComponent("trial-made-up-stopped-99", isDirectory: true)
        try? FileOps.ensureDir(unmarked)
        var msg = ""
        do { try await c.copyServerForTrial(to: unmarked) } catch { msg = error.localizedDescription }
        check(msg.contains("no mark"), "a folder without the mark is refused: \(msg)")
        check(FileOps.exists(unmarked) && trialLog(log).isEmpty, "and nothing is copied or removed")
        try? fm.removeItem(at: unmarked)

        TrialCopyPlan.spaceProbe = { _ in (free: 1_000_000_000, total: 100_000_000_000) }
        var copy = next()
        msg = ""
        do { try await c.copyServerForTrial(to: copy) } catch { msg = error.localizedDescription }
        check(msg.contains("1 GB free") && msg.contains("Nothing was copied"), "too little room is refused, saying how much: \(msg)")
        check(trialLog(log).isEmpty, "before anything is copied")
        check(!FileOps.exists(copy) && !FileOps.exists(TrialCopies.markURL(copy)), "and the folder and mark are gone")
        TrialCopyPlan.spaceProbe = { _ in nil }
        copy = next()
        msg = ""
        do { try await c.copyServerForTrial(to: copy) } catch { msg = error.localizedDescription }
        check(msg.contains("couldn't read how much free space"), "free space that can't be read is refused: \(msg)")

        TrialCopyPlan.spaceProbe = { _ in (free: 900_000_000_000, total: 1_000_000_000_000) }
        copy = next()
        try? fm.removeItem(at: log)
        do { try await c.copyServerForTrial(to: copy) } catch { check(false, "the copy of a stopped server failed: \(error)") }
        check(FileOps.exists(copy.appendingPathComponent("world/level.dat")) && FileOps.exists(copy.appendingPathComponent("plugins/MadeUp.jar")), "a stopped server is copied")
        check(!FileOps.exists(copy.appendingPathComponent("logs")), "without its logs")
        check(trialLog(log).allSatisfy { $0.hasPrefix("on -cRL ") }, "as clones, following links, with nothing paused: \(trialLog(log))")
        check(c.console.contains { $0.text.contains("Left out of the test copy: logs") }, "the log names what was left out")
        check(!TrialCopies.copying, "and it no longer counts as copying")
        TrialCopies.finish(copy)

        section("Test copy (K935): a link means a full copy, only with room for it, logged, and never retried")
        try? fm.createSymbolicLink(at: sroot.appendingPathComponent("linked"), withDestinationURL: sroot.appendingPathComponent("plugins"))
        TrialCopyPlan.spaceProbe = { _ in (free: 5_000_000_000, total: 100_000_000_000) }
        try? fm.removeItem(at: log)
        copy = next()
        msg = ""
        do { try await c.copyServerForTrial(to: copy) } catch { msg = error.localizedDescription }
        check(msg.contains("A full copy is needed (linked is a link)"), "short of room for the full copy plus the floor, it's refused: \(msg)")
        check(trialLog(log).isEmpty && !FileOps.exists(copy), "before anything is copied")
        TrialCopyPlan.spaceProbe = { _ in (free: 900_000_000_000, total: 1_000_000_000_000) }
        copy = next()
        do { try await c.copyServerForTrial(to: copy) } catch { check(false, "the full copy failed: \(error)") }
        let calls = trialLog(log)
        check(!calls.isEmpty && calls.allSatisfy { $0.hasPrefix("on -RL ") }, "with room, it's a full copy (cp -RL), never clones: \(calls)")
        check(c.console.contains { $0.text.contains("full byte-for-byte copy") && $0.text.contains("linked is a link") }, "and the log says so, and why")
        check(FileOps.exists(copy.appendingPathComponent("linked/MadeUp.jar")) && DrillCopies.kind(copy.appendingPathComponent("linked")) == S_IFDIR, "the link became a real folder")
        TrialCopies.finish(copy)
        unlink(sroot.appendingPathComponent("linked").path)

        section("Test copy (K935): a copy that fails is removed, and nothing is tried another way")
        try? fm.removeItem(at: log)
        BackupPause.copyTool = trialTool("failing-cp", log: log, note: c.savingPausedMark, body: "case \"$2\" in */world) echo 'cp: made-up failure' >&2; exit 1;; esac\nexec /bin/cp \"$@\"")
        copy = next()
        msg = ""
        do { try await c.copyServerForTrial(to: copy) } catch { msg = error.localizedDescription }
        check(msg.contains("world couldn't be copied") && msg.contains("made-up failure"), "the failure is reported: \(msg)")
        equal(trialLog(log).filter { $0.hasSuffix("/world") }.count, 1, "the failed item was tried once")
        check(trialLog(log).allSatisfy { $0.contains(" -cRL ") }, "and never with other flags: \(trialLog(log))")
        check(!FileOps.exists(copy) && !FileOps.exists(TrialCopies.markURL(copy)), "the partial copy and its mark are gone")
        BackupPause.copyTool = savedTool

        section("Test copy (K935): the save-off note")
        check(c.writeSavingPausedMark(pid: 4242), "the note is written")
        equal(c.readSavingPausedMark(), .pid(4242), "and read back")
        write("not json", c.savingPausedMark)
        equal(c.readSavingPausedMark(), .unreadable, "a note that can't be read counts as GilaMonster's (fails closed)")
        await c.resumeSavingIfMarked()
        check(!FileOps.exists(c.savingPausedMark), "a stopped server needs nothing: the note is removed at launch")
    } catch { failures.append("test copy, stopped server: \(error)") }

    section("Test copy (K935): Test First and the upgrade check go through the test copy, and nothing retries with cp -RL")
    let core = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("GilaMonsterCore")
    for name in ["UpgradePlugins.swift", "ServerController+Deep.swift"] {
        let text = (try? String(contentsOf: core.appendingPathComponent(name), encoding: .utf8)) ?? ""
        check(!text.isEmpty && text.contains("copyServerForTrial(to:"), "\(name) copies through copyServerForTrial")
        check(!text.contains("Trial.clone(") && !text.contains("copyWithSavingPaused"), "\(name) has no other way to copy the server")
        check(text.contains("TrialCopies.begin("), "\(name) makes its folder with a mark")
    }
    let maintenance = (try? String(contentsOf: core.appendingPathComponent("Maintenance.swift"), encoding: .utf8)) ?? ""
    check(!maintenance.isEmpty && !maintenance.contains("\"-RL\""), "Trial.clone has no plain-copy retry")
    let trial = (try? String(contentsOf: core.appendingPathComponent("TrialCopy.swift"), encoding: .utf8)) ?? ""
    check(trial.contains("copyAfter(clone)") && trial.contains("beginSavingPause(for: what)") && trial.contains("copyHeld(clone"), "the test copy uses the backup's own pieces")
    let app = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("GilaMonster")
    let model = (try? String(contentsOf: app.appendingPathComponent("AppModel.swift"), encoding: .utf8)) ?? ""
    check(model.contains("if Backups.writing || TrialCopies.copying, !Self.quitApproved {"), "Quit asks first while a test copy is being made")
    check(model.contains("if reason.unattended, Backups.writing || TrialCopies.copying, !Self.quitApproved {"), "and so does a shutdown, restart or log out")
    check(model.contains("TrialCopies.sweep(besideServers:") && model.contains("resumeSavingIfMarked()"), "the launch sweep and the save-off note are acted on at launch")
}

/// The stand-in half: order, refusal before save-off, failures, Quit, the pause limit, and the note at launch.
@MainActor func trialCopyLifecycle(jar: URL, jdk: JavaRuntime) async {
    let fm = FileManager.default
    let savedProbe = TrialCopyPlan.spaceProbe
    let savedTool = BackupPause.copyTool
    defer { TrialCopyPlan.spaceProbe = savedProbe; BackupPause.copyTool = savedTool; ServerController.backupPauseLimit = 600 }
    TrialCopyPlan.spaceProbe = { _ in (free: 900_000_000_000, total: 1_000_000_000_000) }
    do {
        let servers = folder("trial-live/servers")
        let root = servers.appendingPathComponent("made-up-trial", isDirectory: true)
        try FileOps.ensureDir(root.appendingPathComponent("plugins"))
        try fm.copyItem(at: jar, to: root.appendingPathComponent("standin.jar"))
        write("server-port=25602\nmotd=made up\nlevel-name=world\n", root.appendingPathComponent("server.properties"))
        write("x", root.appendingPathComponent("logs/latest.log"))
        write("x", root.appendingPathComponent("cache/made-up.jar"))
        let c = try await ServerController.adopt(root: root, name: "Made-up Trial")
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
        c.profile.lastPluginCheck = Date()
        c.profile.software.lastCheck = Date()
        await c.start()
        await checkUntil(30, "the stand-in reached running") { c.state == .running }
        defer { if c.state.isLive { c.stop(by: .app("for a check")) } }
        func sinceLines(_ start: Int) -> [String] { c.console.dropFirst(start).map { $0.text.lowercased() } }
        func saveOns(_ start: Int) -> Int { sinceLines(start).filter { $0.contains("automatic saving is now enabled") }.count }
        let clones = TrialCopies.folder(besideServer: root)
        var n = 0
        func next() -> URL { n += 1; let u = clones.appendingPathComponent("trial-made-up-trial-\(n)", isDirectory: true); check(TrialCopies.begin(u), "test copy \(n) begun"); return u }
        let log = folder("trial-live").appendingPathComponent("tool.log")
        func gone(_ copy: URL) -> Bool { !FileOps.exists(copy) && !FileOps.exists(TrialCopies.markURL(copy)) }

        section("Test copy (K935): folders with no world are copied before save-off; save-on comes before it returns")
        BackupPause.copyTool = trialTool("order-cp", log: log, note: c.savingPausedMark)
        var copy = next()
        var start = c.console.count
        do { try await c.copyServerForTrial(to: copy) } catch { check(false, "the test copy failed: \(error)") }
        let calls = trialLog(log)
        let firstPaused = calls.firstIndex { $0.hasPrefix("paused") } ?? calls.count
        check(calls[..<firstPaused].contains { $0.hasSuffix("/cache") } && calls[..<firstPaused].contains { $0.hasSuffix("/plugins") }, "folders with no world were copied first, with saving on: \(calls)")
        check(calls[firstPaused...].allSatisfy { $0.hasPrefix("paused") } && calls[firstPaused...].contains { $0.hasSuffix("/world") }, "then the worlds, with saving paused and the note written")
        check(calls[firstPaused...].contains { $0.hasSuffix("/server.properties") } && calls[firstPaused...].contains { $0.hasSuffix("/standin.jar") }, "and the loose files with them, as a backup does")
        check(!calls.contains { $0.hasSuffix("/logs") }, "logs weren't copied")
        equal(saveOns(start), 1, "saving was turned back on once")
        check(c.savingGroup == nil && !FileOps.exists(c.savingPausedMark), "before it returned: no pause held, and the note is gone")
        check(FileOps.exists(copy.appendingPathComponent("world/level.dat")), "the copy has the world")
        TrialCopies.finish(copy)

        section("Test copy (K935): too little room is refused before save-off")
        TrialCopyPlan.spaceProbe = { _ in (free: 2_000_000_000, total: 100_000_000_000) }
        try? fm.removeItem(at: log)
        copy = next()
        start = c.console.count
        var msg = ""
        do { try await c.copyServerForTrial(to: copy) } catch { msg = error.localizedDescription }
        TrialCopyPlan.spaceProbe = { _ in (free: 900_000_000_000, total: 1_000_000_000_000) }
        check(msg.contains("2 GB free"), "refused, with the free space: \(msg)")
        check(!sinceLines(start).contains { $0.contains("automatic saving is now disabled") }, "saving was never paused")
        check(trialLog(log).isEmpty && gone(copy), "nothing was copied, and the folder is gone")

        section("Test copy (K935): a world that fails to copy turns saving back on once, and leaves nothing")
        try? fm.removeItem(at: log)
        BackupPause.copyTool = trialTool("failing-cp", log: log, note: c.savingPausedMark, body: "case \"$2\" in */world) echo 'cp: made-up failure' >&2; exit 1;; esac\nexec /bin/cp \"$@\"")
        copy = next()
        start = c.console.count
        msg = ""
        do { try await c.copyServerForTrial(to: copy) } catch { msg = error.localizedDescription }
        check(msg.contains("made-up failure"), "the failure is reported: \(msg)")
        equal(saveOns(start), 1, "saving was turned back on once")
        check(c.savingGroup == nil && c.pauseLock == nil && !FileOps.exists(c.savingPausedMark), "no pause, lock or note is left")
        check(gone(copy), "the partial copy is gone")
        equal(trialLog(log).filter { $0.hasSuffix("/world") }.count, 1, "and it wasn't retried")

        section("Test copy (K935): Quit during the world copy stops it and turns saving back on")
        try? fm.removeItem(at: log)
        BackupPause.copyTool = trialTool("slow-cp", log: log, note: c.savingPausedMark, body: "case \"$2\" in */world) sleep 20;; esac\nexec /bin/cp \"$@\"")
        copy = next()
        start = c.console.count
        final class Result: @unchecked Sendable { var message: String?; var at: Date? }
        let quit = Result()
        let quitCopy = copy
        let run = Task { @MainActor in
            do { try await c.copyServerForTrial(to: quitCopy) } catch { quit.message = error.localizedDescription }
            quit.at = Date()
        }
        await checkUntil(15, "the world copy began") { trialLog(log).contains { $0.hasPrefix("paused") && $0.hasSuffix("/world") } }
        check(TrialCopies.copying, "while it runs, Quit knows a test copy is being made")
        let asked = Date()
        _ = Backups.cancelInFlight(wait: 0)
        await run.value
        check(quit.message?.contains("GilaMonster is quitting") == true, "the copy stopped for Quit: \(quit.message ?? "it finished")")
        check((quit.at ?? .distantFuture).timeIntervalSince(asked) < 15, "well before the slow copy would have ended")
        equal(saveOns(start), 1, "saving was turned back on once")
        check(c.savingGroup == nil && !FileOps.exists(c.savingPausedMark) && gone(copy) && !TrialCopies.copying, "nothing is left")

        section("Test copy (K935): the pause limit stops a slow world copy and turns saving back on")
        try? fm.removeItem(at: log)
        BackupPause.copyTool = trialTool("slow-cp-2", log: log, note: c.savingPausedMark, body: "case \"$2\" in */world) sleep 8;; esac\nexec /bin/cp \"$@\"")
        ServerController.backupPauseLimit = 1
        copy = next()
        start = c.console.count
        msg = ""
        let limited = Date()
        do { try await c.copyServerForTrial(to: copy) } catch { msg = error.localizedDescription }
        ServerController.backupPauseLimit = 600
        check(msg.contains("paused for 1 second, the most GilaMonster allows"), "stopped at the limit, saying so: \(msg)")
        check(Date().timeIntervalSince(limited) < 25, "without waiting for the slow copy")
        equal(saveOns(start), 1, "saving was turned back on once: \(sinceLines(start))")
        check(c.savingGroup == nil && !FileOps.exists(c.savingPausedMark) && gone(copy), "nothing is left: group \(c.savingGroup == nil), note \(FileOps.exists(c.savingPausedMark)), copy \(gone(copy))")
        BackupPause.copyTool = savedTool

        section("Test copy (K935): the save-off note left behind is acted on at launch")
        start = c.console.count
        c.send("save-off")
        await checkUntil(10, "the stand-in turned saving off") { sinceLines(start).contains { $0.contains("automatic saving is now disabled") } }
        check(c.writeSavingPausedMark(pid: c.process?.pid ?? 0), "a note from a GilaMonster that went away")
        start = c.console.count
        await c.resumeSavingIfMarked()
        await checkUntil(10, "save-on was sent and answered") { saveOns(start) == 1 }
        check(!FileOps.exists(c.savingPausedMark) && c.savingGroup == nil, "and the note is gone")
        check(c.writeSavingPausedMark(pid: 1), "a note naming another, older server process")
        start = c.console.count
        await c.resumeSavingIfMarked()
        check(!FileOps.exists(c.savingPausedMark) && !sinceLines(start).contains { $0.contains("saving") }, "is removed without a word to this server, which started with saving on")

        section("Test copy (K935): a note that can't be written means no pause")
        let meta = c.paths.meta
        chmod(meta.path, 0o500)
        start = c.console.count
        var refused = ""
        do { _ = try await c.beginSavingPause(for: "a check") } catch { refused = error.localizedDescription }
        chmod(meta.path, 0o755)
        check(!refused.isEmpty, "the pause is refused: \(refused)")
        check(!sinceLines(start).contains { $0.contains("automatic saving is now disabled") }, "save-off was never sent")
        check(c.savingGroup == nil && c.pauseLock == nil, "and nothing is held")

        c.stop(by: .app("for a check"))
        _ = await until(30) { !c.state.isLive }
        check(FileOps.children(clones).allSatisfy { !TrialCopies.isTrialName($0.lastPathComponent) && !$0.lastPathComponent.hasSuffix(TrialCopies.markSuffix) }, "every test copy and mark the checks made is gone")
    } catch { failures.append("test copy lifecycle: \(error)") }
}
