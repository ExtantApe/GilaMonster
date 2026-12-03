import Foundation
@testable import GilaMonsterCore

/// A test copy checks its plugins again once the change is in it, before it starts (K1007). An update applied to the
/// copy can turn a switched-off plugin that reaches outside back on, or add a new one. Each case runs a whole test copy
/// of a made-up stopped server through `startTrial`, with the update stood in for by a custom change that moves jars the
/// way an install does. The made-up server has no server jar, so a copy that passes the check stops at the start's own
/// checks ("No server jar") and no Java runs. The port probe is stood in for, so no socket is opened. Everything is made under this check's own
/// temp root and removed at the end.
@MainActor func trialCopyOutwardChecks() async {
    section("A test copy keeps outward plugins off after the change is applied (K1007)")
    let fm = FileManager.default
    let temp = folder("k1007-trial")
    let root = temp.appendingPathComponent("servers/made-up-server", isDirectory: true)
    let copies = TrialCopies.folder(besideServer: root)
    let savedProbe = SystemInfo.portProbeStandIn
    SystemInfo.portProbeStandIn = { _ in false }
    let c = ServerController(root: root, profile: ServerProfile())
    defer {
        c.pluginMoveFault = nil
        c.stopTicker()
        SystemInfo.portProbeStandIn = savedProbe
        TrialCopies.reopen()
        try? fm.removeItem(at: temp)
    }
    func yaml(_ name: String, _ version: String) -> String { "name: \(name)\nversion: \(version)\nmain: com.acme.\(name.lowercased()).Main\napi-version: 1.21\n" }
    func names(_ dir: URL) -> [String] { ((try? fm.contentsOfDirectory(atPath: dir.path)) ?? []).filter { $0.contains(".jar") }.sorted() }
    let madeUpError = AppError("Made-up disk error.")

    write("server-port=25565\nlevel-name=world\n", root.appendingPathComponent("server.properties"))
    try? FileOps.ensureDir(c.paths.plugins)
    makeJar(c.paths.plugins.appendingPathComponent("DiscordSRV.jar"), yaml: yaml("DiscordSRV", "1.0"))
    makeJar(c.paths.plugins.appendingPathComponent("MadeUpFarm.jar"), yaml: yaml("MadeUpFarm", "1.0"))
    c.runtimes = [JavaRuntime(path: "/made-up/java", version: "25", major: 25, vendor: nil, managed: false)]
    c.isTrialFast = true
    await c.refreshPlugins()

    /// Stands in for an update of DiscordSRV in the copy: the switched-off jar goes to the archive and the new one
    /// comes in under its own name, switched on, as `installUpdate` leaves it.
    func updateDiscord(_ child: ServerController) throws {
        let off = child.paths.plugins.appendingPathComponent("DiscordSRV.jar.disabled")
        try FileOps.moveNew(off, to: child.paths.pluginArchive.appendingPathComponent("DiscordSRV.jar.disabled"))
        makeJar(child.paths.plugins.appendingPathComponent("DiscordSRV-2.0.jar"), yaml: yaml("DiscordSRV", "2.0"))
    }

    /// Runs one test copy, hands its plugins folder to `inspect` while it's still there, then removes it.
    func run(_ title: String, _ work: @escaping @MainActor (ServerController) async throws -> Void, inspect: (TrialReport, URL) -> Void) async {
        var plugins: URL?
        await c.startTrial(.custom(title: title, { child in
            plugins = child.paths.plugins
            try await work(child)
        }))
        if let report = c.trialReport, let plugins {
            inspect(report, plugins)
        } else {
            failures.append("\(title): the test copy didn't get as far as the change: \(String(describing: c.trialReport))")
        }
        await c.collapseTrial()
        check(FileOps.children(copies).isEmpty, "\(title): the copy is removed afterwards")
    }
    /// The made-up server has no jar, so a copy that got past the check stops there, before any Java runs.
    func wentOnToStart(_ report: TrialReport) -> Bool { report.failure == nil && report.blockers.contains("No server jar") }

    // 1. An update turns a switched-off plugin back on: it's switched off again and the copy goes on to start.
    await run("Update turns DiscordSRV on", { try updateDiscord($0) }) { report, plugins in
        equal(names(plugins), ["DiscordSRV-2.0.jar.disabled", "MadeUpFarm.jar"], "the updated DiscordSRV is off again in the copy")
        equal(report.failure, nil, "and the copy isn't stopped for it")
        check(wentOnToStart(report), "it went on to start: \(report.blockers)")
        equal(report.notes.filter { $0.contains("DiscordSRV") }.count, 1, "the report says DiscordSRV is off, once: \(report.notes)")
    }

    // 2. An update adds a new plugin that reaches outside, and one on the real server's database: both are off.
    await run("Update adds outward plugins", { child in
        makeJar(child.paths.plugins.appendingPathComponent("NuVotifier.jar"), yaml: yaml("NuVotifier", "1.0"))
        makeJar(child.paths.plugins.appendingPathComponent("MadeUpLedger.jar"), yaml: yaml("MadeUpLedger", "1.0"))
        write("storage-method: mysql\n", child.paths.plugins.appendingPathComponent("MadeUpLedger/config.yml"))
    }) { report, plugins in
        equal(names(plugins), ["DiscordSRV.jar.disabled", "MadeUpFarm.jar", "MadeUpLedger.jar.disabled", "NuVotifier.jar.disabled"],
              "a newly added outward plugin and a shared-database one are both off in the copy")
        equal(report.failure, nil, "and the copy isn't stopped for them")
        check(wentOnToStart(report), "it went on to start: \(report.blockers)")
        check(report.notes.contains("NuVotifier is off in the copy, so it can't reach anything outside."), "NuVotifier is said: \(report.notes)")
        check(report.notes.contains("MadeUpLedger uses an outside database that the real server also uses, so it's off in the copy."), "and MadeUpLedger")
    }

    // 3. The switch-off after the update fails: the copy stops before it starts, and says which plugin and why.
    c.pluginMoveFault = { _, to in if to.lastPathComponent == "DiscordSRV-2.0.jar.disabled" { throw madeUpError } }
    await run("Switch-off fails", { try updateDiscord($0) }) { report, plugins in
        check(report.failure?.contains("DiscordSRV (DiscordSRV-2.0.jar) couldn't be switched off in the test copy, so the test copy was stopped before it started. Made-up disk error.") == true,
              "a failed switch-off stops the copy: \(report.failure ?? "nil")")
        equal(report.blockers, [], "it never got to start")
        equal(report.booted, false, "and didn't boot")
        check(c.trialController?.state == .stopped, "the copy's server never ran: \(String(describing: c.trialController?.state))")
    }
    c.pluginMoveFault = nil

    // 4. A switched-off jar of the same name is already there: it isn't replaced, the new one is switched off under a
    // free name, and the copy goes on to start (K1009; it stopped here before).
    var oldBytes: Data?
    await run("Switched-off name taken", { child in
        let off = child.paths.plugins.appendingPathComponent("DiscordSRV.jar.disabled")
        oldBytes = try Data(contentsOf: off)
        makeJar(child.paths.plugins.appendingPathComponent("DiscordSRV.jar"), yaml: yaml("DiscordSRV", "2.0"))
    }) { report, plugins in
        equal(report.failure, nil, "a taken switched-off name doesn't stop the copy")
        check(wentOnToStart(report), "it went on to start: \(report.blockers)")
        equal(names(plugins), ["DiscordSRV (2).jar.disabled", "DiscordSRV.jar.disabled", "MadeUpFarm.jar"], "the new jar is off under a free name")
        equal(try? Data(contentsOf: plugins.appendingPathComponent("DiscordSRV.jar.disabled")), oldBytes, "the switched-off jar already there is untouched")
        check(oldBytes != nil, "the old switched-off jar was read")
    }

    // 5. Nothing outward changes: the copy starts as before.
    await run("Nothing outward", { child in write("marker", child.paths.root.appendingPathComponent("changed.txt")) }) { report, plugins in
        equal(report.failure, nil, "a change with nothing outward isn't stopped")
        check(wentOnToStart(report), "the copy goes on to start: \(report.blockers)")
        equal(names(plugins), ["DiscordSRV.jar.disabled", "MadeUpFarm.jar"], "DiscordSRV stays off and MadeUpFarm stays on")
        equal(report.notes.count, 1, "only DiscordSRV is said: \(report.notes)")
    }

    // 6. Still on after the switch-off (a stand-in leaves a second DiscordSRV jar behind): the copy stops.
    c.pluginMoveFault = { from, to in
        if to.lastPathComponent == "DiscordSRV-2.0.jar.disabled" {
            try FileManager.default.copyItem(at: from, to: from.deletingLastPathComponent().appendingPathComponent("MadeUpShadow.jar"))
        }
    }
    await run("Still on afterwards", { try updateDiscord($0) }) { report, _ in
        check(report.failure?.contains("DiscordSRV (MadeUpShadow.jar) is still on in the test copy and could reach outside it, so the test copy was stopped before it started.") == true,
              "an outward plugin still on after the switch-off stops the copy: \(report.failure ?? "nil")")
        equal(report.blockers, [], "it never got to start")
    }
    c.pluginMoveFault = nil

    // 7. A plugin change still waiting would apply as the copy starts, after the check: the copy stops.
    await run("Change still waiting", { child in
        child.enqueue(PendingChange(kind: .pluginToggle(fileName: "DiscordSRV.jar.disabled", enable: true), summary: "Turn on DiscordSRV"))
    }) { report, plugins in
        check(report.failure?.contains("A change in the test copy was still waiting to be made (Turn on DiscordSRV), and it could switch on a plugin that reaches outside or point one at the real server's database, so the test copy was stopped before it started.") == true,
              "a waiting plugin change stops the copy: \(report.failure ?? "nil")")
        equal(names(plugins), ["DiscordSRV.jar.disabled", "MadeUpFarm.jar"], "and DiscordSRV wasn't turned on")
    }

    check(c.trialController == nil && c.trialFolder == nil, "no test copy is left open")
    check(names(c.paths.plugins) == ["DiscordSRV.jar", "MadeUpFarm.jar"], "the real server's plugins were never touched: \(names(c.paths.plugins))")
}
