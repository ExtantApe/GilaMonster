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
    check(PluginArchiveGuard.blocker([], paths: paths) == nil, "nothing stranded, nothing blocks")
    let two = PluginArchiveGuard.blocker([StrandedPlugin(key: "a", name: "MadeUpA", fileName: "A.jar", enabled: true, archivedAs: "A.jar", copies: ["A.jar"]),
                                          StrandedPlugin(key: "b", name: "MadeUpB", fileName: "B.jar.disabled", enabled: false, archivedAs: "B (2).jar.disabled", copies: ["B (2).jar.disabled"])], paths: paths)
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

        // Review follow-ups (PR 67). Each starts from empty plugins and archive folders and no list.
        func reset() throws {
            for dir in [paths.plugins, paths.pluginArchive] {
                for f in (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? [] { try FileManager.default.removeItem(at: f) }
            }
            if FileOps.exists(PluginArchiveGuard.file(paths)) { try FileManager.default.removeItem(at: PluginArchiveGuard.file(paths)) }
        }
        func update(_ name: String, from old: String, to new: String) -> PendingChange {
            makeJar(stagedFolder.appendingPathComponent("staged-\(name.lowercased()).jar"), yaml: yaml(name, new))
            return PendingChange(kind: .pluginInstall(name: name, stagedFile: "plugins/staged-\(name.lowercased()).jar", finalName: "\(name)-\(new).jar",
                                                      replaces: "\(name)-\(old).jar", upstreamID: new), summary: "Update \(name) to \(new)")
        }
        func failBoth(_ newName: String, _ oldName: String) -> (URL, URL) throws -> Void {
            { _, to in
                guard to.deletingLastPathComponent().lastPathComponent == "plugins" else { return }
                if to.lastPathComponent == newName { throw madeUpError }
                if to.lastPathComponent == oldName { throw AppError("Made-up second error.") }
            }
        }

        // 11. A plugin that was on counts as back only when a jar that's on answers to it: a switched-off copy beside it
        // doesn't. An update is refused while two copies sit in the folder, so a restore whose put-back fails is the way in.
        try reset()
        let r = controller()
        makeJar(paths.plugins.appendingPathComponent("MadeUpGuard-2.0.jar"), yaml: yaml("MadeUpGuard", "2.0"))
        makeJar(paths.plugins.appendingPathComponent("MadeUpGuard-1.0.jar.disabled"), yaml: yaml("MadeUpGuard", "1.0"))
        makeJar(paths.pluginArchive.appendingPathComponent("MadeUpGuard-1.5.jar"), yaml: yaml("MadeUpGuard", "1.5"))
        await r.refreshPlugins()
        r.pluginMoveFault = failBoth("MadeUpGuard-1.5.jar", "MadeUpGuard-2.0.jar")
        do { try await r.restorePlugin(fileName: "MadeUpGuard-1.5.jar") } catch {}
        r.pluginMoveFault = nil
        equal(names(paths.plugins), ["MadeUpGuard-1.0.jar.disabled"], "the restore replaced the jar that was on, and only the switched-off copy is left")
        do { let b = await r.pluginArchiveBlocker(); equal(b?.title, "MadeUpGuard is only in the plugin archive", "Start is refused although a switched-off copy is there") }
        let offCopy = InstalledPlugin(fileName: "MadeUpGuard-1.0.jar.disabled", enabled: false, descriptor: PluginDescriptor(name: "MadeUpGuard"), digests: nil, size: 1)
        let onCopy = InstalledPlugin(fileName: "MadeUpGuard-2.0.jar", enabled: true, descriptor: PluginDescriptor(name: "MadeUpGuard"), digests: nil, size: 1)
        let fromApply = PluginArchiveGuard.stranded(before: [onCopy, offCopy], after: [offCopy], removedOnPurpose: [],
                                                    archive: [(name: "MadeUpGuard-2.0.jar", sha1: nil, isNew: true)])
        equal(fromApply.map(\.fileName), ["MadeUpGuard-2.0.jar"], "an apply records the jar that was on although a switched-off copy is left")
        let onEntry = StrandedPlugin(key: "madeupguard", name: "MadeUpGuard", fileName: "MadeUpGuard-2.0.jar", enabled: true, archivedAs: "MadeUpGuard-2.0.jar", copies: ["MadeUpGuard-2.0.jar"])
        equal(PluginArchiveGuard.outstanding([onEntry], plugins: [offCopy], archive: ["MadeUpGuard-2.0.jar"]).count, 1, "a switched-off copy doesn't clear an entry for a plugin that was on")
        equal(PluginArchiveGuard.outstanding([onEntry], plugins: [onCopy], archive: ["MadeUpGuard-2.0.jar"]).count, 0, "a copy that's on does")

        // 12. A switched-off copy is never restored over a jar that's on.
        do { try await r.restorePlugin(fileName: "MadeUpGuard-2.0.jar") } catch { failures.append("restoring MadeUpGuard-2.0.jar threw: \(error)") }
        do { let b = await r.pluginArchiveBlocker(); check(b == nil, "restoring the jar that was on clears it") }
        if !FileOps.exists(paths.pluginArchive.appendingPathComponent("MadeUpGuard-1.0.jar.disabled")) {
            makeJar(paths.pluginArchive.appendingPathComponent("MadeUpGuard-1.0.jar.disabled"), yaml: yaml("MadeUpGuard", "1.0"))
        }
        await r.refreshPlugins()
        let pluginsBeforeRefusal = names(paths.plugins)
        check(pluginsBeforeRefusal.contains("MadeUpGuard-2.0.jar"), "the jar that's on is back in the plugins folder")
        var refusal = ""
        do { try await r.restorePlugin(fileName: "MadeUpGuard-1.0.jar.disabled") } catch { refusal = error.localizedDescription }
        check(refusal.contains("Restoring it would turn the plugin off"), "restoring a switched-off copy over a jar that's on is refused in plain words: \(refusal)")
        equal(names(paths.plugins), pluginsBeforeRefusal, "and the plugins folder is left as it was")

        // 13. An archive folder that can't be read keeps every entry, and an apply then records the plugin with no copy.
        try reset()
        let well = StrandedPlugin(key: "madeupwell", name: "MadeUpWell", fileName: "MadeUpWell-1.0.jar", enabled: true, archivedAs: "MadeUpWell-1.0.jar", copies: ["MadeUpWell-1.0.jar"])
        makeJar(paths.pluginArchive.appendingPathComponent("MadeUpWell-1.0.jar"), yaml: yaml("MadeUpWell", "1.0"))
        try PluginArchiveGuard.save([well], paths)
        makeJar(paths.plugins.appendingPathComponent("MadeUpVane-1.0.jar"), yaml: yaml("MadeUpVane", "1.0"))
        await r.refreshPlugins()
        do {
            try FileManager.default.setAttributes([.posixPermissions: 0o300], ofItemAtPath: paths.pluginArchive.path)
            defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: paths.pluginArchive.path) }
            check((try? PluginArchiveGuard.archived(paths)) == nil, "an unreadable archive folder is an error, never an empty list")
            do { let b = await r.pluginArchiveBlocker(); equal(b?.title, "MadeUpWell is only in the plugin archive", "an unreadable archive keeps the entry and refuses Start") }
            r.clearConsole()
            r.pluginMoveFault = failBoth("MadeUpVane-1.1.jar", "MadeUpVane-1.0.jar")
            r.enqueue(update("MadeUpVane", from: "1.0", to: "1.1"))
            await r.applyPending()
            r.pluginMoveFault = nil
            for p in r.pending { r.discard(p) }
            check(logged(r, "MadeUpVane (no copy in the archive)"), "an apply while the archive can't be read still records the missing plugin")
        }
        check(PluginArchiveGuard.load(paths).contains { $0.key == "madeupvane" }, "and writes it down")

        // 14. A plugin that vanished with no copy in the archive is recorded by name and refuses Start.
        try reset()
        makeJar(paths.plugins.appendingPathComponent("MadeUpReed-1.0.jar"), yaml: yaml("MadeUpReed", "1.0"))
        await r.refreshPlugins()
        r.pluginMoveFault = { from, to in
            guard to.deletingLastPathComponent().lastPathComponent == "plugins" else { return }
            if to.lastPathComponent == "MadeUpReed-1.1.jar" { throw madeUpError }
            if to.lastPathComponent == "MadeUpReed-1.0.jar" { try? FileManager.default.removeItem(at: from); throw AppError("Made-up second error.") }
        }
        r.enqueue(update("MadeUpReed", from: "1.0", to: "1.1"))
        await r.applyPending()
        r.pluginMoveFault = nil
        for p in r.pending { r.discard(p) }
        do {
            let b = await r.pluginArchiveBlocker()
            equal(b?.title, "MadeUpReed is missing from the plugins folder", "a plugin with no copy anywhere refuses Start")
            check(b?.detail.contains("no copy of it was found in the plugin archive") == true, "and says no copy was found")
        }
        let reed = InstalledPlugin(fileName: "MadeUpReed-1.0.jar", enabled: true, descriptor: PluginDescriptor(name: "MadeUpReed"), digests: Hashing.Digests(sha1: "aaa", sha256: "bbb", sha512: "ccc", md5: "ddd"), size: 1)
        let unmatched = PluginArchiveGuard.stranded(before: [reed], after: [], removedOnPurpose: [], archive: [(name: "Other.jar", sha1: "zzz", isNew: true)])
        equal(unmatched.map(\.copies), [[]], "bytes that match nothing in the archive are still recorded, with no copy")

        // 15. Identical copies: all are recorded, the one this apply added is named, and the entry ends only when none is left.
        let copies = PluginArchiveGuard.stranded(before: [reed], after: [], removedOnPurpose: [],
                                                 archive: [(name: "MadeUpReed-1.0.jar", sha1: "aaa", isNew: false), (name: "MadeUpReed-1.0 (2).jar", sha1: "aaa", isNew: true)])
        equal(copies.first?.archivedAs, "MadeUpReed-1.0 (2).jar", "the copy this apply added is the one named")
        equal(copies.first?.copies.count, 2, "both identical copies are recorded")
        let oneLeft = PluginArchiveGuard.outstanding(copies, plugins: [], archive: ["MadeUpReed-1.0.jar"])
        equal(oneLeft.first?.archivedAs, "MadeUpReed-1.0.jar", "with one copy taken out, the entry stands and names the other")
        equal(PluginArchiveGuard.outstanding(copies, plugins: [], archive: []).count, 0, "with both taken out, it ends")

        // 16. An unreadable list isn't written over when a later entry can't be saved; the entry is kept in memory.
        try reset()
        makeJar(paths.plugins.appendingPathComponent("MadeUpLoom-2.0.jar"), yaml: yaml("MadeUpLoom", "2.0"))
        makeJar(paths.pluginArchive.appendingPathComponent("MadeUpLoom-1.0.jar"), yaml: yaml("MadeUpLoom", "1.0"))
        write("{ not a list", PluginArchiveGuard.file(paths))
        await r.refreshPlugins()
        r.pluginMoveFault = failBoth("MadeUpLoom-1.0.jar", "MadeUpLoom-2.0.jar")
        do { try await r.restorePlugin(fileName: "MadeUpLoom-1.0.jar") } catch {}
        r.pluginMoveFault = nil
        equal(try? String(contentsOf: PluginArchiveGuard.file(paths), encoding: .utf8), "{ not a list", "an unreadable list is left as it was")
        try FileManager.default.removeItem(at: PluginArchiveGuard.file(paths))
        do { let b = await r.pluginArchiveBlocker(); equal(b?.title, "MadeUpLoom is only in the plugin archive", "and the entry kept in memory still refuses Start") }

        // 17. Switching a plugin off on purpose isn't a plugin left behind.
        try reset()
        makeJar(paths.plugins.appendingPathComponent("MadeUpBell-1.0.jar"), yaml: yaml("MadeUpBell", "1.0"))
        await r.refreshPlugins()
        r.enqueue(PendingChange(kind: .pluginToggle(fileName: "MadeUpBell-1.0.jar", enable: false), summary: "Switch off MadeUpBell"))
        await r.applyPending()
        equal(names(paths.plugins), ["MadeUpBell-1.0.jar.disabled"], "the plugin is switched off")
        do { let b = await r.pluginArchiveBlocker(); check(b == nil, "and Start isn't refused for it") }

        // 18. Names from inside a jar can't reorder or break the refusal and log lines.
        let odd = StrandedPlugin(key: "x", name: "Made\u{202E}Up\nOdd\u{200B}", fileName: "Odd\u{2066}.jar", enabled: true, archivedAs: "Odd\r.jar", copies: ["Odd\r.jar"])
        let oddText = (PluginArchiveGuard.blocker([odd], paths: paths).map { $0.title + $0.detail } ?? "") + PluginArchiveGuard.logLine([odd])
        check(!oddText.unicodeScalars.contains { [0x202E, 0x0A, 0x0D, 0x200B, 0x2066].contains($0.value) }, "control and bidi characters are taken out of the names shown")
        check(oddText.contains("MadeUpOdd"), "and the rest of the name is kept")

        // K1004 (PR 67 review lows). Each starts from empty folders and no list or note.
        func resetAll() throws {
            try reset()
            try PluginApplyNote.remove(paths)
        }
        let note = PluginArchiveGuard.applyNoteFile(paths)

        // 19. The note is written before any plugin moves and removed when the apply ends.
        try resetAll()
        makeJar(paths.plugins.appendingPathComponent("MadeUpPost-1.0.jar"), yaml: yaml("MadeUpPost", "1.0"))
        await r.refreshPlugins()
        var noteDuringMove = false
        r.pluginMoveFault = { _, _ in if FileOps.exists(note) { noteDuringMove = true } }
        r.enqueue(PendingChange(kind: .pluginToggle(fileName: "MadeUpPost-1.0.jar", enable: false), summary: "Switch off MadeUpPost"))
        await r.applyPending()
        r.pluginMoveFault = nil
        check(noteDuringMove, "the in-progress note is there while plugins move")
        check(!FileOps.exists(note), "and removed when the apply ends")

        // 20. An apply cut off part way: a note left behind, and a jar that went to the archive and never came back.
        try resetAll()
        makeJar(paths.plugins.appendingPathComponent("MadeUpLamp-1.0.jar"), yaml: yaml("MadeUpLamp", "1.0"))
        makeJar(paths.plugins.appendingPathComponent("MadeUpRope-1.0.jar"), yaml: yaml("MadeUpRope", "1.0"))
        try PluginApplyNote.save(PluginApplyNote(before: await PluginScanner.scan(paths), archiveBefore: [], removedOnPurpose: []), paths)
        try FileOps.ensureDir(paths.pluginArchive)
        try FileManager.default.moveItem(at: paths.plugins.appendingPathComponent("MadeUpLamp-1.0.jar"), to: paths.pluginArchive.appendingPathComponent("MadeUpLamp-1.0.jar"))
        let afterCrash = controller()
        await afterCrash.refreshPlugins()
        do {
            let b = await afterCrash.pluginArchiveBlocker()
            equal(b?.title, "MadeUpLamp is only in the plugin archive", "after a cut-off apply, a relaunch refuses Start for the plugin left in the archive")
        }
        check(logged(afterCrash, "An earlier plugin change was cut off before it finished. Only in the plugin archive now: MadeUpLamp (kept as MadeUpLamp-1.0.jar)"), "and the log says why")
        check(!FileOps.exists(note), "the note goes once the entry is written down")
        check(PluginArchiveGuard.load(paths).contains { $0.key == "madeuplamp" } && !PluginArchiveGuard.load(paths).contains { $0.key == "madeuprope" }, "only the missing plugin is written down")

        // 21. A plugin removed on purpose before the cut is noted as such and doesn't refuse Start.
        try resetAll()
        makeJar(paths.plugins.appendingPathComponent("MadeUpRope-1.0.jar"), yaml: yaml("MadeUpRope", "1.0"))
        try PluginApplyNote.save(PluginApplyNote(before: await PluginScanner.scan(paths), archiveBefore: [], removedOnPurpose: ["MadeUpRope-1.0.jar"]), paths)
        try FileManager.default.moveItem(at: paths.plugins.appendingPathComponent("MadeUpRope-1.0.jar"), to: paths.pluginArchive.appendingPathComponent("MadeUpRope-1.0.jar"))
        do { let b = await afterCrash.pluginArchiveBlocker(); check(b == nil, "a plugin the cut-off apply removed on purpose doesn't refuse Start") }
        check(!FileOps.exists(note), "and the note is gone")

        // 22. A note that can't be read refuses Start and holds plugin changes back, and is left as it was.
        try resetAll()
        makeJar(paths.plugins.appendingPathComponent("MadeUpRope-1.0.jar"), yaml: yaml("MadeUpRope", "1.0"))
        write("{ not a note", note)
        await afterCrash.refreshPlugins()
        do { let b = await afterCrash.pluginArchiveBlocker(); equal(b?.title, "An unfinished plugin change can't be checked", "an unreadable note refuses Start") }
        afterCrash.enqueue(PendingChange(kind: .pluginRemove(fileName: "MadeUpRope-1.0.jar"), summary: "Remove MadeUpRope"))
        await afterCrash.applyPending()
        equal(names(paths.plugins), ["MadeUpRope-1.0.jar"], "and a plugin change is held back while it stands")
        check(afterCrash.pending.first?.conflict?.contains("Plugin changes were held back") == true, "with the reason on the change")
        equal(try? String(contentsOf: note, encoding: .utf8), "{ not a note", "the unreadable note is left as it was")
        for p in afterCrash.pending { afterCrash.discard(p) }

        // 23. A note that can't be written holds plugin changes back: nothing moves without one.
        try resetAll()
        makeJar(paths.plugins.appendingPathComponent("MadeUpRope-1.0.jar"), yaml: yaml("MadeUpRope", "1.0"))
        await afterCrash.refreshPlugins()
        do {
            try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: paths.meta.path)
            defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: paths.meta.path) }
            afterCrash.enqueue(PendingChange(kind: .pluginRemove(fileName: "MadeUpRope-1.0.jar"), summary: "Remove MadeUpRope"))
            await afterCrash.applyPending()
        }
        equal(names(paths.plugins), ["MadeUpRope-1.0.jar"], "a plugin change is held back when the note can't be written")
        for p in afterCrash.pending { afterCrash.discard(p) }

        // 23b. K1004 review: the note can't be updated after an on-purpose remove (its folder turns read-only during
        // the move). The failure is logged, the stale note keeps the safe direction, and a relaunch refuses Start.
        let jsonStore = (try? String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("GilaMonsterCore/Support.swift"), encoding: .utf8)) ?? ""
        let guardSource = (try? String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("GilaMonsterCore/PluginArchiveGuard.swift"), encoding: .utf8)) ?? ""
        check(jsonStore.contains("try encoder.encode(value).write(to: url, options: .atomic)"), "JSONStore writes through a temp file and a rename")
        check(guardSource.contains("try JSONStore.save(note, to: PluginArchiveGuard.applyNoteFile(paths))"), "and the apply note is saved through JSONStore")
        try resetAll()
        makeJar(paths.plugins.appendingPathComponent("MadeUpRope-1.0.jar"), yaml: yaml("MadeUpRope", "1.0"))
        await afterCrash.refreshPlugins()
        do {
            afterCrash.pluginMoveFault = { _, _ in try? FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: paths.meta.path) }
            defer {
                afterCrash.pluginMoveFault = nil
                try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: paths.meta.path)
            }
            afterCrash.enqueue(PendingChange(kind: .pluginRemove(fileName: "MadeUpRope-1.0.jar"), summary: "Remove MadeUpRope"))
            await afterCrash.applyPending()
        }
        if getuid() != 0 {
            equal(names(paths.plugins), [], "the plugin is removed though its note can't be updated")
            check(logged(afterCrash, "GilaMonster couldn't note that MadeUpRope-1.0.jar was removed on purpose"), "the failed note update is logged")
            check(logged(afterCrash, "GilaMonster couldn't clear its note of this plugin change"), "and so is the note that couldn't be cleared")
            let stale = try? PluginApplyNote.load(paths)
            equal(stale?.removedOnPurpose, [], "the note left behind still lists nothing as on purpose")
            let relaunched = controller()
            await relaunched.refreshPlugins()
            do {
                let b = await relaunched.pluginArchiveBlocker()
                equal(b?.title, "MadeUpRope is only in the plugin archive", "so a relaunch refuses Start, the safe direction")
            }
        }
        for p in afterCrash.pending { afterCrash.discard(p) }

        // 24. A switch that found no file isn't counted as on purpose: an update that left the jar in the archive,
        // followed by a switch of that same jar, still refuses Start.
        try resetAll()
        makeJar(paths.plugins.appendingPathComponent("MadeUpGate-1.0.jar"), yaml: yaml("MadeUpGate", "1.0"))
        await r.refreshPlugins()
        r.pluginMoveFault = failBoth("MadeUpGate-1.1.jar", "MadeUpGate-1.0.jar")
        r.enqueue(update("MadeUpGate", from: "1.0", to: "1.1"))
        r.enqueue(PendingChange(kind: .pluginToggle(fileName: "MadeUpGate-1.0.jar", enable: false), summary: "Switch off MadeUpGate"))
        await r.applyPending()
        r.pluginMoveFault = nil
        for p in r.pending { r.discard(p) }
        do { let b = await r.pluginArchiveBlocker(); equal(b?.title, "MadeUpGate is only in the plugin archive", "a switch that found no file doesn't hide the plugin left in the archive") }

        // 25. Restore reads the folder again: a jar that's on, added since the last scan, isn't replaced by a switched-off copy.
        try resetAll()
        await r.refreshPlugins()
        makeJar(paths.plugins.appendingPathComponent("MadeUpHorn-2.0.jar"), yaml: yaml("MadeUpHorn", "2.0"))
        makeJar(paths.pluginArchive.appendingPathComponent("MadeUpHorn-1.0.jar.disabled"), yaml: yaml("MadeUpHorn", "1.0"))
        var stale = ""
        do { try await r.restorePlugin(fileName: "MadeUpHorn-1.0.jar.disabled") } catch { stale = error.localizedDescription }
        check(stale.contains("Restoring it would turn the plugin off"), "a restore checks the folder as it is now, not the last scan: \(stale)")
        equal(names(paths.plugins), ["MadeUpHorn-2.0.jar"], "and the jar that's on stays")

        // 26. A restore of a jar that's on over a switched-off copy says it turns the plugin on.
        try resetAll()
        makeJar(paths.plugins.appendingPathComponent("MadeUpHorn-1.0.jar.disabled"), yaml: yaml("MadeUpHorn", "1.0"))
        makeJar(paths.pluginArchive.appendingPathComponent("MadeUpHorn-2.0.jar"), yaml: yaml("MadeUpHorn", "2.0"))
        r.clearConsole()
        do { try await r.restorePlugin(fileName: "MadeUpHorn-2.0.jar") } catch { failures.append("restoring MadeUpHorn-2.0.jar threw: \(error)") }
        equal(names(paths.plugins), ["MadeUpHorn-2.0.jar"], "the restored jar took the switched-off copy's place")
        check(logged(r, "MadeUpHorn was switched off (MadeUpHorn-1.0.jar.disabled). MadeUpHorn-2.0.jar was restored in its place, so it's on now."), "and the log says the plugin is on now")
        check(PluginArchiveGuard.restoreTurnsOnLine(name: "MadeUpHorn", replaced: "MadeUpHorn-1.0.jar", restored: "MadeUpHorn-2.0.jar") == nil, "a restore over a jar that was on says nothing extra")
        check(PluginArchiveGuard.restoreTurnsOnLine(name: "MadeUpHorn", replaced: nil, restored: "MadeUpHorn-2.0.jar") == nil, "nor does one with nothing to replace")

        // 27. Names from inside a jar are cleaned in restore and put-back messages.
        try resetAll()
        makeJar(paths.plugins.appendingPathComponent("MadeUpOdd-2.0.jar"), yaml: yaml("Made\u{202E}UpOdd", "2.0"))
        makeJar(paths.pluginArchive.appendingPathComponent("MadeUpOdd-1.0.jar"), yaml: yaml("Made\u{202E}UpOdd", "1.0"))
        r.pluginMoveFault = { _, to in
            if to.deletingLastPathComponent().lastPathComponent == "plugins", to.lastPathComponent == "MadeUpOdd-1.0.jar" { throw madeUpError }
        }
        var oddRestore = ""
        do { try await r.restorePlugin(fileName: "MadeUpOdd-1.0.jar") } catch { oddRestore = error.localizedDescription }
        r.pluginMoveFault = nil
        check(oddRestore.contains("MadeUpOdd's jar was put back") && !oddRestore.unicodeScalars.contains { $0.value == 0x202E },
              "a restore message shows the plugin's name with its bidi marks taken out: \(oddRestore)")
        try resetAll()

        // 9. Start and the start checks both ask the guard, after the waiting changes as well as before them, and Start stops there.
        let core = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("GilaMonsterCore/ServerController.swift")
        let text = (try? String(contentsOf: core, encoding: .utf8)) ?? ""
        check(text.contains("if let stranded = await pluginArchiveBlocker() { out.append(stranded) }"), "the start checks include the archive guard")
        let pinned = "await applyPendingHoldingBusy()\n        // A plugin that was there before the changes and is now only in the archive stops Start (K1006).\n"
            + "        if let stranded = await pluginArchiveBlocker() {\n            blockers = [stranded]\n            return\n        }\n"
        check(text.contains(pinned), "Start asks the guard straight after applying the waiting changes, sets the refusal and returns")
    } catch {
        failures.append("plugin archive guard checks threw: \(error)")
    }
}
