import Foundation
@testable import GilaMonsterCore

/// Plugin moves that fail part-way (K1003, from the K919 re-review): an install or restore whose last move fails puts
/// the archived jar back, apply archives only the exact jar it vetted, the on/off switch never replaces a file, and a
/// test copy whose plugin can't be switched off stops. Failures are injected through `pluginMoveFault` or a read-only
/// folder, all in the suite's own temp folder, with made-up plugins. No network, no ports, no real server.
@MainActor func pluginMoveRollbackChecks() async {
    section("Plugin moves that fail part-way leave every jar in place (K1003)")
    let root = folder("k1003-server")
    let copyRoot = folder("k1003-copy")
    let paths = ServerPaths(root: root)
    let stagedFolder = paths.staged.appendingPathComponent("plugins", isDirectory: true)
    let c = ServerController(root: root, profile: ServerProfile())
    defer {
        c.pluginMoveFault = nil
        c.stopTicker()
        try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: stagedFolder.path)
        try? FileManager.default.removeItem(at: root)
        try? FileManager.default.removeItem(at: copyRoot)
    }
    func yaml(_ name: String, _ version: String) -> String { "name: \(name)\nversion: \(version)\nmain: com.acme.\(name.lowercased()).Main\napi-version: 1.21\n" }
    func sha(_ url: URL) -> String? { try? Hashing.digests(of: url).sha1 }
    func names(_ dir: URL) -> [String] { ((try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []).filter { $0.contains(".jar") }.sorted() }
    func message(_ work: () throws -> Void) -> String? {
        do { try work(); return nil } catch { return error.localizedDescription }
    }
    let millOld = paths.plugins.appendingPathComponent("MadeUpMill-1.0.jar")
    let millNew = paths.plugins.appendingPathComponent("MadeUpMill-1.1.jar")
    let millStaged = stagedFolder.appendingPathComponent("staged-mill.jar")
    let madeUpError = AppError("Made-up disk error.")
    do {
        try FileOps.ensureDir(paths.plugins)
        try FileOps.ensureDir(stagedFolder)
        makeJar(millOld, yaml: yaml("MadeUpMill", "1.0"))
        makeJar(millStaged, yaml: yaml("MadeUpMill", "1.1"))
        let oldSHA = sha(millOld), stagedSHA = sha(millStaged)
        c.profile.backup.beforeUpdates = false
        await c.refreshPlugins()
        let update = PendingChange(kind: .pluginInstall(name: "MadeUpMill", stagedFile: "plugins/staged-mill.jar", finalName: "MadeUpMill-1.1.jar",
                                                        replaces: "MadeUpMill-1.0.jar", upstreamID: "1.1"), summary: "Update MadeUpMill to 1.1")
        c.enqueue(update)
        await c.vetQueuedPluginInstalls()
        equal(c.vettedReplaces[update.id], VettedJar(fileName: "MadeUpMill-1.0.jar", sha1: oldSHA ?? "?"), "the restart check records the jar it read: its name and bytes")
        func unchanged(_ label: String, line: Int = #line) {
            equal(names(paths.plugins), ["MadeUpMill-1.0.jar"], "\(label): the old jar is in the plugins folder and the new one isn't", line: line)
            equal(sha(millOld), oldSHA, "\(label): the old jar is byte for byte the same", line: line)
            equal(c.archivedPlugins, [], "\(label): nothing is left in the plugin archive", line: line)
            equal(sha(millStaged), stagedSHA, "\(label): the download is still staged", line: line)
        }

        // 1. The new jar's move fails after the old jar was archived: the old one goes back.
        c.pluginMoveFault = { _, to in if to.lastPathComponent == "MadeUpMill-1.1.jar" { throw madeUpError } }
        let failed = message { _ = try c.applyOne(update) }
        check(failed?.contains("MadeUpMill wasn't installed: Made-up disk error.") == true, "a failed install move says so: \(failed ?? "nil")")
        check(failed?.contains("Its old jar was put back as MadeUpMill-1.0.jar, so nothing was changed.") == true, "and says the old jar was put back")
        unchanged("after a failed install move")

        // 1. The same, from a real refusal by the disk: the staged folder is read-only, so the download can't leave it.
        if getuid() != 0 {
            c.pluginMoveFault = nil
            try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: stagedFolder.path)
            let denied = message { _ = try c.applyOne(update) }
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: stagedFolder.path)
            check(denied?.contains("Its old jar was put back as MadeUpMill-1.0.jar") == true, "a move the disk refuses also puts the old jar back: \(denied ?? "nil")")
            unchanged("after a move the disk refused")
        } else { print("  skipped the read-only folder check: running as root") }

        // 1. Putting it back fails too: nothing is overwritten or lost, and the message says where the jar is.
        c.pluginMoveFault = { _, to in
            if to.lastPathComponent == "MadeUpMill-1.1.jar" { throw madeUpError }
            if to.deletingLastPathComponent().lastPathComponent == "plugins", to.lastPathComponent == "MadeUpMill-1.0.jar" { throw AppError("Made-up second error.") }
        }
        let both = message { _ = try c.applyOne(update) }
        check(both?.contains("couldn't be put back as MadeUpMill-1.0.jar either (Made-up second error.)") == true, "when the old jar can't go back either, it says so: \(both ?? "nil")")
        check(both?.contains("kept in the plugin archive as MadeUpMill-1.0.jar") == true, "and names where the old jar is kept")
        let kept = paths.pluginArchive.appendingPathComponent("MadeUpMill-1.0.jar")
        equal(sha(kept), oldSHA, "the old jar is in the archive, byte for byte")
        check(!FileOps.exists(millNew), "the new jar wasn't put in its place")
        equal(sha(millStaged), stagedSHA, "and the download is still staged")
        c.pluginMoveFault = nil
        try FileOps.moveNew(kept, to: millOld)
        unchanged("once the check put it back by hand")

        // 2. The jar under the vetted name gets other bytes between the read and the move: it's put back, not replaced.
        var swapped = false
        c.pluginMoveFault = { from, to in
            if !swapped, from.lastPathComponent == "MadeUpMill-1.0.jar", to.deletingLastPathComponent().lastPathComponent != "plugins" {
                swapped = true
                try Data("other bytes under the same name".utf8).write(to: from)
            }
        }
        let changed = message { _ = try c.applyOne(update) }
        check(swapped, "the stand-in changed the jar just before it was archived")
        check(changed?.contains("MadeUpMill-1.0.jar changed while it was being archived, so it was put back and nothing was changed.") == true,
              "apply refuses a jar whose bytes changed after it was read: \(changed ?? "nil")")
        equal(names(paths.plugins), ["MadeUpMill-1.0.jar"], "the changed jar is back under its name, and the new one isn't installed")
        equal(try? String(contentsOf: millOld, encoding: .utf8), "other bytes under the same name", "with the bytes it had, not replaced")
        equal(c.archivedPlugins, [], "and nothing is left in the archive")
        c.pluginMoveFault = nil
        makeJar(millOld.deletingLastPathComponent().appendingPathComponent("rebuilt.jar"), yaml: yaml("MadeUpMill", "1.0"))
        try FileManager.default.removeItem(at: millOld)
        try FileOps.moveNew(paths.plugins.appendingPathComponent("rebuilt.jar"), to: millOld)
        let rebuiltSHA = sha(millOld)

        // 2. Apply archives only under the name that was vetted: the right bytes under another name don't count.
        c.vettedReplaces[update.id] = VettedJar(fileName: "MadeUpOther.jar", sha1: rebuiltSHA ?? "?")
        let otherName = message { _ = try c.applyOne(update) }
        check(otherName?.contains("couldn't be confirmed as MadeUpMill's jar") == true, "a vetted record for another file name doesn't let apply archive this one: \(otherName ?? "nil")")
        equal(names(paths.plugins), ["MadeUpMill-1.0.jar"], "nothing moved")
        // And with the right record it installs, archiving that jar.
        c.vettedReplaces[update.id] = VettedJar(fileName: "MadeUpMill-1.0.jar", sha1: rebuiltSHA ?? "?")
        check(message { _ = try c.applyOne(update) } == nil, "with the vetted name and bytes, the update installs")
        equal(names(paths.plugins), ["MadeUpMill-1.1.jar"], "the new jar is in place")
        equal(sha(paths.pluginArchive.appendingPathComponent("MadeUpMill-1.0.jar")), rebuiltSHA, "and the archived jar is the vetted one")
        c.discard(update)
        c.vettedReplaces = [:]

        // 3. The on/off switch never replaces a file that's already there.
        let offCopy = paths.plugins.appendingPathComponent("MadeUpMill-1.1.jar.disabled")
        try Data("an older switched-off copy".utf8).write(to: offCopy)
        let newSHA = sha(millNew)
        let off = message { _ = try c.applyOne(PendingChange(kind: .pluginToggle(fileName: "MadeUpMill-1.1.jar", enable: false), summary: "Disable MadeUpMill")) }
        check(off?.contains("already there, so it wasn't replaced") == true, "switching off onto an existing .disabled file fails: \(off ?? "nil")")
        equal(sha(millNew), newSHA, "the jar is still on, byte for byte")
        equal(try? String(contentsOf: offCopy, encoding: .utf8), "an older switched-off copy", "and the switched-off copy is untouched")
        let on = message { _ = try c.applyOne(PendingChange(kind: .pluginToggle(fileName: "MadeUpMill-1.1.jar.disabled", enable: true), summary: "Enable MadeUpMill")) }
        check(on?.contains("already there, so it wasn't replaced") == true, "switching on onto an existing jar fails too: \(on ?? "nil")")
        equal(sha(millNew), newSHA, "the jar is untouched")
        equal(try? String(contentsOf: offCopy, encoding: .utf8), "an older switched-off copy", "and so is the switched-off copy")
        try FileManager.default.removeItem(at: offCopy)

        // 4. A restore whose last move fails puts the jar in use back.
        let older = paths.pluginArchive.appendingPathComponent("MadeUpMill-0.9.jar")
        makeJar(older, yaml: yaml("MadeUpMill", "0.9"))
        let olderSHA = sha(older)
        await c.refreshPlugins()
        let archiveBefore = c.archivedPlugins
        c.pluginMoveFault = { _, to in if to.lastPathComponent == "MadeUpMill-0.9.jar", to.deletingLastPathComponent().lastPathComponent == "plugins" { throw madeUpError } }
        var restoreFailed: String?
        do { try await c.restorePlugin(fileName: "MadeUpMill-0.9.jar") } catch { restoreFailed = error.localizedDescription }
        check(restoreFailed?.contains("MadeUpMill-0.9.jar wasn't restored: Made-up disk error.") == true, "a failed restore move says so: \(restoreFailed ?? "nil")")
        check(restoreFailed?.contains("MadeUpMill's jar was put back as MadeUpMill-1.1.jar, so nothing was changed.") == true, "and that the jar in use went back")
        equal(names(paths.plugins), ["MadeUpMill-1.1.jar"], "the jar in use is in the plugins folder")
        equal(sha(millNew), newSHA, "byte for byte")
        equal(c.archivedPlugins, archiveBefore, "the archive holds what it held before")
        equal(sha(older), olderSHA, "including the jar that was to be restored")
        // Its put-back failing too says where the jar is.
        c.pluginMoveFault = { _, to in
            guard to.deletingLastPathComponent().lastPathComponent == "plugins" else { return }
            if to.lastPathComponent == "MadeUpMill-0.9.jar" { throw madeUpError }
            if to.lastPathComponent == "MadeUpMill-1.1.jar" { throw AppError("Made-up second error.") }
        }
        restoreFailed = nil
        do { try await c.restorePlugin(fileName: "MadeUpMill-0.9.jar") } catch { restoreFailed = error.localizedDescription }
        check(restoreFailed?.contains("kept in the plugin archive as MadeUpMill-1.1.jar") == true, "a restore whose put-back fails names where the jar is kept: \(restoreFailed ?? "nil")")
        let keptNew = paths.pluginArchive.appendingPathComponent("MadeUpMill-1.1.jar")
        equal(sha(keptNew), newSHA, "and it's there, byte for byte")
        c.pluginMoveFault = nil
        try FileOps.moveNew(keptNew, to: millNew)
        await c.refreshPlugins()
        do { try await c.restorePlugin(fileName: "MadeUpMill-0.9.jar") } catch { failures.append("a clean restore threw: \(error)") }
        equal(names(paths.plugins), ["MadeUpMill-0.9.jar"], "a clean restore still works")
        equal(sha(paths.pluginArchive.appendingPathComponent("MadeUpMill-1.1.jar")), newSHA, "and archives the jar it replaced")

        // 5. The source-check stand-in can't be set from outside the core and its checks.
        let core = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("GilaMonsterCore/Plugins.swift")
        let text = (try? String(contentsOf: core, encoding: .utf8)) ?? ""
        check(text.contains("static var checkOverride"), "the source-check stand-in was found in the source")
        check(!text.contains("public static var checkOverride"), "and it isn't public")

        // 6. A test copy whose plugin can't be switched off stops before it starts, and says which.
        let copyPaths = ServerPaths(root: copyRoot)
        try FileOps.ensureDir(copyPaths.plugins)
        let outward = copyPaths.plugins.appendingPathComponent("DiscordSRV.jar")
        makeJar(outward, yaml: yaml("DiscordSRV", "1.0"))
        c.pluginMoveFault = { _, _ in throw madeUpError }
        var report = TrialReport()
        var stopped: String?
        do { try await c.switchOffOutwardPlugins(in: copyPaths, report: &report) } catch { stopped = error.localizedDescription }
        check(stopped?.contains("DiscordSRV (DiscordSRV.jar) couldn't be switched off in the test copy, so the test copy was stopped before it started. Made-up disk error.") == true,
              "a plugin that reaches outside and can't be switched off stops the copy: \(stopped ?? "nil")")
        check(report.notes.isEmpty, "and the report doesn't claim it's off")
        try FileManager.default.removeItem(at: outward)
        let ledger = copyPaths.plugins.appendingPathComponent("MadeUpLedger.jar")
        makeJar(ledger, yaml: yaml("MadeUpLedger", "1.0"))
        write("storage-method: mysql\n", copyPaths.plugins.appendingPathComponent("MadeUpLedger/config.yml"))
        stopped = nil
        do { try await c.switchOffOutwardPlugins(in: copyPaths, report: &report) } catch { stopped = error.localizedDescription }
        check(stopped?.contains("MadeUpLedger (MadeUpLedger.jar) couldn't be switched off in the test copy, so the test copy was stopped") == true,
              "so does one on the real server's database: \(stopped ?? "nil")")
        check(report.notes.isEmpty, "with nothing claimed")
        makeJar(outward, yaml: yaml("DiscordSRV", "1.0"))
        c.pluginMoveFault = nil
        do { try await c.switchOffOutwardPlugins(in: copyPaths, report: &report) } catch { failures.append("a clean switch-off threw: \(error)") }
        equal(names(copyPaths.plugins), ["DiscordSRV.jar.disabled", "MadeUpLedger.jar.disabled"], "when the moves work, both are switched off")
        equal(report.notes.count, 2, "and both are said")
    } catch {
        failures.append("plugin move rollback checks threw: \(error)")
    }
}
