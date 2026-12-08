import Foundation
@testable import GilaMonsterCore

/// A plugin left only in the plugin archive stops Start (K1006, from the K1003 review). Switched-off jars show in the
/// archive list, an apply that strands a plugin writes it down, and the update that turns a switched-off plugin on
/// says so. Failures are injected through `pluginMoveFault`, in the suite's own temp folder, with made-up plugins.
/// No network, no ports, no Java: Start's guard is asked directly, since a whole Start would probe the server port.
@MainActor func pluginArchiveGuardChecks() async {
    section("Plugins left only in the archive stop Start (K1006)")
    let root = folder("k1006-server")
    let paths = ServerPaths(root: root)
    let stagedFolder = paths.staged.appendingPathComponent("plugins", isDirectory: true)
    var controllers: [ServerController] = []
    defer {
        for c in controllers { c.pluginMoveFault = nil; c.stopTicker() }
        try? FileManager.default.removeItem(at: root)
    }
    func yaml(_ name: String, _ version: String) -> String { "name: \(name)\nversion: \(version)\nmain: com.acme.\(name.lowercased()).Main\napi-version: 1.21\n" }
    func names(_ dir: URL) -> [String] { ((try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []).filter { $0.contains(".jar") }.sorted() }
    func logged(_ c: ServerController, _ text: String) -> Bool { c.console.contains { $0.text.contains(text) } }
    func controller() -> ServerController {
        let c = ServerController(root: root, profile: ServerProfile())
        c.profile.backup.beforeUpdates = false
        controllers.append(c)
        return c
    }

    // The pure parts first.
    equal(PluginArchiveGuard.sameArchivedName("MadeUpMill-1.0 (2).jar.disabled", "MadeUpMill-1.0.jar.disabled"), true, "a numbered switched-off name is the same jar")
    equal(PluginArchiveGuard.sameArchivedName("MadeUpMill-1.0 (3).jar", "MadeUpMill-1.0.jar"), true, "so is a numbered jar name")
    equal(PluginArchiveGuard.sameArchivedName("MadeUpMill-1.0 (x).jar", "MadeUpMill-1.0.jar"), false, "a word in brackets isn't a number")
    equal(PluginArchiveGuard.sameArchivedName("MadeUpMill-1.0.jar", "MadeUpMill-1.0.jar.disabled"), false, "the on and off names aren't the same file")
    check(PluginArchiveGuard.turnsOnLine(name: "MadeUpMill", replaces: "MadeUpMill-1.0.jar", finalName: "MadeUpMill-1.1.jar") == nil, "an update of a plugin that's on says nothing extra")
    check(PluginArchiveGuard.turnsOnLine(name: "MadeUpMill", replaces: "MadeUpMill-1.0.jar.disabled", finalName: "MadeUpMill-1.1.jar")?.contains("so it's on now") == true,
          "an update over a switched-off jar says it turns the plugin on")
    check(PluginArchiveGuard.blocker([]) == nil, "nothing stranded, nothing blocks")
    let two = PluginArchiveGuard.blocker([StrandedPlugin(key: "a", name: "MadeUpA", fileName: "A.jar", archivedAs: "A.jar"),
                                          StrandedPlugin(key: "b", name: "MadeUpB", fileName: "B.jar.disabled", archivedAs: "B (2).jar.disabled")])
    equal(two?.title, "2 plugins are only in the plugin archive", "two stranded plugins are counted")
    check(two?.detail.contains("kept in the plugin archive as B (2).jar.disabled") == true, "and each says where it's kept")

    let millOff = paths.plugins.appendingPathComponent("MadeUpMill-1.0.jar.disabled")
    let millStaged = stagedFolder.appendingPathComponent("staged-mill.jar")
    let guardJar = paths.plugins.appendingPathComponent("MadeUpGuard-1.0.jar")
    let madeUpError = AppError("Made-up disk error.")
    func millUpdate() -> PendingChange {
        PendingChange(kind: .pluginInstall(name: "MadeUpMill", stagedFile: "plugins/staged-mill.jar", finalName: "MadeUpMill-1.1.jar",
                                           replaces: "MadeUpMill-1.0.jar.disabled", upstreamID: "1.1"), summary: "Update MadeUpMill to 1.1")
    }
    /// The new jar can't go in, and the old switched-off jar can't go back either.
    let bothFail: (URL, URL) throws -> Void = { _, to in
        guard to.deletingLastPathComponent().lastPathComponent == "plugins" else { return }
        if to.lastPathComponent == "MadeUpMill-1.1.jar" { throw madeUpError }
        if to.lastPathComponent == "MadeUpMill-1.0.jar.disabled" { throw AppError("Made-up second error.") }
    }
    do {
        try FileOps.ensureDir(paths.plugins)
        try FileOps.ensureDir(stagedFolder)
        makeJar(millOff, yaml: yaml("MadeUpMill", "1.0"))
        makeJar(guardJar, yaml: yaml("MadeUpGuard", "1.0"))
        makeJar(millStaged, yaml: yaml("MadeUpMill", "1.1"))
        // A stray file in the archive that isn't a jar stays out of the list.
        try FileOps.ensureDir(paths.pluginArchive)
        write("not a jar\n", paths.pluginArchive.appendingPathComponent("notes.txt"))

        let c = controller()
        await c.refreshPlugins()
        do { let b = await c.pluginArchiveBlocker(); check(b == nil, "a server with every plugin in place isn't blocked") }

        // 1. An update of a switched-off plugin whose new jar can't go in and whose old jar can't go back.
        c.pluginMoveFault = bothFail
        c.enqueue(millUpdate())
        await c.applyPending()
        equal(names(paths.plugins), ["MadeUpGuard-1.0.jar"], "the switched-off jar is gone from the plugins folder, and nothing took its place")
        equal(c.archivedPlugins, ["MadeUpMill-1.0.jar.disabled"], "the archive list shows the switched-off jar, so it can be restored")
        check(FileOps.exists(PluginArchiveGuard.file(paths)), "the stranded plugin is written down")
        let blocked = await c.pluginArchiveBlocker()
        equal(blocked?.title, "MadeUpMill is only in the plugin archive", "Start is refused, naming the plugin")
        check(blocked?.detail.contains("kept in the plugin archive as MadeUpMill-1.0.jar.disabled") == true, "and saying where it's kept: \(blocked?.detail ?? "nil")")
        check(logged(c, "Only in the plugin archive now: MadeUpMill (kept as MadeUpMill-1.0.jar.disabled)"), "the log says so too")

        // 2. A second apply, and a fresh controller on the same folder (a relaunch), still refuse.
        await c.applyPending()
        do { let b = await c.pluginArchiveBlocker(); check(b != nil, "a second apply doesn't clear the refusal") }
        let relaunched = controller()
        await relaunched.refreshPlugins()
        do { let b = await relaunched.pluginArchiveBlocker(); check(b != nil, "nor does a relaunch") }

        // 3. Restoring the jar from the archive ends it, and puts it back switched off.
        c.pluginMoveFault = nil
        for p in c.pending { c.discard(p) }
        await c.refreshPlugins()
        do { try await c.restorePlugin(fileName: "MadeUpMill-1.0.jar.disabled") } catch { failures.append("restoring the switched-off jar threw: \(error)") }
        equal(names(paths.plugins), ["MadeUpGuard-1.0.jar", "MadeUpMill-1.0.jar.disabled"], "the restore puts it back switched off")
        do { let b = await c.pluginArchiveBlocker(); check(b == nil, "and Start is no longer refused") }
        check(!FileOps.exists(PluginArchiveGuard.file(paths)), "the list is removed once nothing stands")

        // 4. A plugin removed on purpose goes to the archive and doesn't stop Start.
        c.enqueue(PendingChange(kind: .pluginRemove(fileName: "MadeUpGuard-1.0.jar"), summary: "Remove MadeUpGuard"))
        await c.applyPending()
        check(c.archivedPlugins.contains("MadeUpGuard-1.0.jar"), "a removed plugin is in the archive")
        do { let b = await c.pluginArchiveBlocker(); check(b == nil, "and Start isn't refused for it") }
        check(!FileOps.exists(PluginArchiveGuard.file(paths)), "nothing was written down")

        // 5. A clean update of the switched-off plugin installs it on, and the log says so.
        c.clearConsole()
        if !FileOps.exists(millStaged) { makeJar(millStaged, yaml: yaml("MadeUpMill", "1.1")) }
        c.enqueue(millUpdate())
        await c.applyPending()
        equal(names(paths.plugins), ["MadeUpMill-1.1.jar"], "the update is installed")
        check(logged(c, "MadeUpMill was switched off (MadeUpMill-1.0.jar.disabled). Its update was installed as MadeUpMill-1.1.jar, so it's on now."),
              "the log says the update turned a switched-off plugin on")
        do { let b = await c.pluginArchiveBlocker(); check(b == nil, "a clean update doesn't stop Start") }
        c.clearConsole()

        // 6. An entry ends when its archived jar is taken out of the archive by hand: the owner chose to go without it.
        makeJar(millStaged, yaml: yaml("MadeUpMill", "1.2"))
        c.pluginMoveFault = { _, to in
            guard to.deletingLastPathComponent().lastPathComponent == "plugins" else { return }
            if to.lastPathComponent == "MadeUpMill-1.2.jar" { throw madeUpError }
            if to.lastPathComponent == "MadeUpMill-1.1.jar" { throw AppError("Made-up second error.") }
        }
        c.enqueue(PendingChange(kind: .pluginInstall(name: "MadeUpMill", stagedFile: "plugins/staged-mill.jar", finalName: "MadeUpMill-1.2.jar",
                                                     replaces: "MadeUpMill-1.1.jar", upstreamID: "1.2"), summary: "Update MadeUpMill to 1.2"))
        await c.applyPending()
        do { let b = await c.pluginArchiveBlocker(); check(b?.title == "MadeUpMill is only in the plugin archive", "an enabled jar left in the archive stops Start as well") }
        c.pluginMoveFault = nil
        for p in c.pending { c.discard(p) }
        try FileManager.default.removeItem(at: paths.pluginArchive.appendingPathComponent("MadeUpMill-1.1.jar"))
        do { let b = await c.pluginArchiveBlocker(); check(b == nil, "once its archived jar is taken out by hand, Start goes ahead") }

        // 7. A list that can't be read says no.
        write("{ not a list", PluginArchiveGuard.file(paths))
        do { let b = await c.pluginArchiveBlocker(); check(b?.title == "The plugin archive list can't be read", "an unreadable list refuses Start") }
        try FileManager.default.removeItem(at: PluginArchiveGuard.file(paths))

        // 8. A restore whose put-back fails leaves the jar in use only in the archive, and that stops Start too.
        makeJar(paths.plugins.appendingPathComponent("MadeUpMill-1.1.jar"), yaml: yaml("MadeUpMill", "1.1"))
        makeJar(paths.pluginArchive.appendingPathComponent("MadeUpMill-0.9.jar"), yaml: yaml("MadeUpMill", "0.9"))
        await c.refreshPlugins()
        c.pluginMoveFault = { _, to in
            guard to.deletingLastPathComponent().lastPathComponent == "plugins" else { return }
            if to.lastPathComponent == "MadeUpMill-0.9.jar" { throw madeUpError }
            if to.lastPathComponent == "MadeUpMill-1.1.jar" { throw AppError("Made-up second error.") }
        }
        do { try await c.restorePlugin(fileName: "MadeUpMill-0.9.jar") } catch {}
        c.pluginMoveFault = nil
        equal(names(paths.plugins), [], "the restore left the plugins folder without MadeUpMill")
        do { let b = await c.pluginArchiveBlocker(); check(b?.detail.contains("was MadeUpMill-1.1.jar in the plugins folder") == true, "and Start is refused for it") }

        // 10. A list that can't be written still refuses Start: the entry is kept in memory, and written once it can be.
        do {
            try FileManager.default.removeItem(at: PluginArchiveGuard.file(paths))
            makeJar(paths.plugins.appendingPathComponent("MadeUpKiln-2.0.jar"), yaml: yaml("MadeUpKiln", "2.0"))
            makeJar(paths.pluginArchive.appendingPathComponent("MadeUpKiln-1.0.jar"), yaml: yaml("MadeUpKiln", "1.0"))
            await c.refreshPlugins()
            try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: paths.meta.path)
            defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: paths.meta.path) }
            c.pluginMoveFault = { _, to in
                guard to.deletingLastPathComponent().lastPathComponent == "plugins" else { return }
                if to.lastPathComponent == "MadeUpKiln-1.0.jar" { throw madeUpError }
                if to.lastPathComponent == "MadeUpKiln-2.0.jar" { throw AppError("Made-up second error.") }
            }
            do { try await c.restorePlugin(fileName: "MadeUpKiln-1.0.jar") } catch {}
            c.pluginMoveFault = nil
            check(!FileOps.exists(PluginArchiveGuard.file(paths)), "the list couldn't be written in a read-only folder")
            do { let b = await c.pluginArchiveBlocker(); check(b?.title == "MadeUpKiln is only in the plugin archive", "an entry that couldn't be written still refuses Start") }
            check(logged(c, "Start stays refused until GilaMonster quits"), "and the log says it couldn't be written down")
        }
        do { let b = await c.pluginArchiveBlocker(); check(b?.title == "MadeUpKiln is only in the plugin archive", "once the folder can be written, Start is still refused") }
        check(PluginArchiveGuard.load(paths).contains { $0.key == "madeupkiln" }, "and the entry is written down then")

        // 9. Start and the start checks both ask the guard, after the waiting changes as well as before them.
        let core = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("GilaMonsterCore/ServerController.swift")
        let text = (try? String(contentsOf: core, encoding: .utf8)) ?? ""
        check(text.contains("if let stranded = await pluginArchiveBlocker() { out.append(stranded) }"), "the start checks include the archive guard")
        let afterApply = text.range(of: "await applyPendingHoldingBusy()\n        // A plugin that was there before the changes")
        check(afterApply != nil, "Start asks the guard again straight after applying the waiting changes")
    } catch {
        failures.append("plugin archive guard checks threw: \(error)")
    }
}
