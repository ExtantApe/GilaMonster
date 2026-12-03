import Darwin
import Foundation
@testable import GilaMonsterCore

/// A copy of a server never runs a plugin that reaches outside or shares the real server's database, however it was
/// started (K1009). The culprit search leaves out a suspect that needs one, a start of a copy switches them off and
/// looks again, an unreadable jar counts as one, and a plugin move that fails stops the search instead of being
/// ignored. Each case runs whole copies of a made-up stopped server. Its "Java" is a small shell script that prints
/// what Paper prints when it enables a plugin and finishes starting, then waits for "stop". No Java runs, no port is
/// opened (the port check is stood in for), and no real Paper server is involved. Everything is made under this
/// check's own temp root and removed at the end, pass or fail.
@MainActor func culpritSearchOutwardChecks() async {
    section("A copy never runs an outward plugin, in the culprit search or at any start (K1009)")
    let fm = FileManager.default
    let temp = folder("k1009-culprit")
    let root = temp.appendingPathComponent("servers/made-up-server", isDirectory: true)
    let copies = TrialCopies.folder(besideServer: root)
    let madeUpError = AppError("Made-up disk error.")

    // The stand-in "Java": one "Enabling" line per enabled jar, except MadeUpBroken, which never enables, and
    // MadeUpMill, which doesn't enable alongside MadeUpFarm. Those are the made-up problems the search looks for.
    let java = temp.appendingPathComponent("stand-in-java")
    write("""
    #!/bin/sh
    for f in plugins/*.jar; do
      [ -e "$f" ] || continue
      n=$(basename "$f" .jar); n=${n%%-*}
      [ "$n" = MadeUpBroken ] && continue
      [ "$n" = MadeUpMill ] && [ -e plugins/MadeUpFarm.jar ] && continue
      echo "[12:00:01 INFO]: [$n] Enabling $n v1.0"
    done
    echo '[12:00:02 INFO]: Done (0.100s)! For help, type "help"'
    while read line; do [ "$line" = stop ] && exit 0; done
    exit 0

    """, java)
    chmod(java.path, 0o755)

    // Every launch is recorded with the enabled jars in its plugins folder at that moment.
    var launches: [[String]] = []
    let savedObserver = ServerProcess.launchObserver
    let savedProbe = SystemInfo.portProbeStandIn
    ServerProcess.launchObserver = { javaPath, arguments, directory in
        savedObserver?(javaPath, arguments, directory)
        let listed = (try? FileManager.default.contentsOfDirectory(atPath: directory.appendingPathComponent("plugins").path)) ?? []
        let on = listed.filter { $0.lowercased().hasSuffix(".jar") }.sorted()
        MainActor.assumeIsolated { launches.append(on) }
    }
    SystemInfo.portProbeStandIn = { _ in false }

    func yaml(_ name: String, depend: [String] = []) -> String {
        var text = "name: \(name)\nversion: 1.0\nmain: com.acme.\(name.lowercased()).Main\napi-version: 1.21\n"
        if !depend.isEmpty { text += "depend: [\(depend.joined(separator: ", "))]\n" }
        return text
    }
    func names(_ dir: URL) -> [String] { ((try? fm.contentsOfDirectory(atPath: dir.path)) ?? []).filter { $0.contains(".jar") }.sorted() }
    func makeServer(_ c: ServerController) {
        write("server-port=25565\nlevel-name=world\n", c.paths.root.appendingPathComponent("server.properties"))
        write("made-up server jar", c.paths.root.appendingPathComponent("server.jar"))
        try? FileOps.ensureDir(c.paths.plugins)
        c.profile.software.jarName = "server.jar"
        c.profile.launch.minMemoryMB = 64
        c.profile.launch.maxMemoryMB = 128
        // Named in the profile, so the Java search every controller runs when it's made can't swap in a real one.
        c.profile.launch.javaPath = java.path
        c.runtimes = [JavaRuntime(path: java.path, version: "25", major: 25, vendor: nil, managed: false)]
        c.requiresEULA = false
        c.isTrialFast = true
    }
    func jar(_ c: ServerController, _ name: String, depend: [String] = []) {
        makeJar(c.paths.plugins.appendingPathComponent("\(name).jar"), yaml: yaml(name, depend: depend))
    }
    func waitStopped(_ c: ServerController) async {
        if c.state.isLive { c.stop(by: .app("to end a check")) }
        for _ in 0..<(40 * 4) where c.state.isLive { try? await Task.sleep(for: .milliseconds(250)) }
        if c.state.isLive { c.forceStop(by: .app("to end a check")) }
        for _ in 0..<(10 * 4) where c.state.isLive { try? await Task.sleep(for: .milliseconds(250)) }
    }

    let c = ServerController(root: root, profile: ServerProfile())
    let direct = ServerController(root: temp.appendingPathComponent("servers/made-up-copy", isDirectory: true), profile: ServerProfile())
    defer {
        c.pluginMoveFault = nil
        direct.pluginMoveFault = nil
        c.stopTicker()
        direct.stopTicker()
        ServerProcess.launchObserver = savedObserver
        SystemInfo.portProbeStandIn = savedProbe
        TrialCopies.reopen()
        try? fm.removeItem(at: temp)
    }

    // The made-up server. DiscordSRV reaches outside; MadeUpLedger's settings point at an outside database.
    // MadeUpChat needs DiscordSRV, MadeUpBank needs MadeUpLedger, MadeUpRelay needs MadeUpChat (so DiscordSRV too).
    makeServer(c)
    jar(c, "DiscordSRV")
    jar(c, "MadeUpLedger")
    write("storage-method: mysql\n", c.paths.plugins.appendingPathComponent("MadeUpLedger/config.yml"))
    jar(c, "MadeUpChat", depend: ["DiscordSRV"])
    jar(c, "MadeUpBank", depend: ["MadeUpLedger"])
    jar(c, "MadeUpRelay", depend: ["MadeUpChat"])
    for name in ["MadeUpBroken", "MadeUpFarm", "MadeUpMill"] { jar(c, name) }
    await c.refreshPlugins()
    let realPlugins = names(c.paths.plugins)
    let outward: Set<String> = ["DiscordSRV.jar", "MadeUpLedger.jar"]
    let needsOutward: Set<String> = ["MadeUpChat.jar", "MadeUpBank.jar", "MadeUpRelay.jar"]

    /// Runs a test copy with `work` as its change, then the culprit search if `search` is set, and hands over the
    /// report and the launches the search made. The copy is removed afterwards.
    func run(_ title: String, search: Bool = true, _ work: @escaping @MainActor (ServerController) async throws -> Void = { _ in },
             beforeSearch: (ServerController) -> Void = { _ in }, inspect: (TrialReport, _ first: [[String]], _ search: [[String]]) -> Void) async {
        launches = []
        await c.startTrial(.custom(title: title, work))
        let first = launches
        if search, let child = c.trialController {
            beforeSearch(child)
            launches = []
            await c.findTrialCulprit()
        }
        let searched = search ? launches : []
        if let report = c.trialReport {
            inspect(report, first, searched)
        } else {
            failures.append("\(title): no report")
        }
        await c.collapseTrial()
        check(FileOps.children(copies).isEmpty, "\(title): the copy is removed afterwards")
    }

    // A. The search, with suspects that need an outward plugin, directly and through another plugin.
    await run("Search with outward needs") { report, first, search in
        equal(first.count, 1, "the test copy started once")
        check(first.allSatisfy { outward.isDisjoint(with: $0) }, "the test copy started with DiscordSRV and MadeUpLedger off: \(first)")
        equal(Set(report.failedPlugins), ["MadeUpBroken", "MadeUpMill"], "the made-up problems showed: \(report.failedPlugins)")
        equal(report.culprit, "MadeUpBroken causes it. It has the problem by itself, along with anything it depends on.", "the search finds MadeUpBroken")
        equal(search.count, 3, "with no plugins, one halving and the confirmation: \(search)")
        check(search.allSatisfy { outward.isDisjoint(with: $0) }, "no search boot ever switched on DiscordSRV or MadeUpLedger: \(search)")
        check(search.allSatisfy { needsOutward.isDisjoint(with: $0) }, "nor a suspect that needs one: \(search)")
        for line in ["MadeUpBank needs MadeUpLedger, which is off in copies, so it can't be tested in a copy. The search left it out.",
                     "MadeUpChat needs DiscordSRV, which is off in copies, so it can't be tested in a copy. The search left it out.",
                     "MadeUpRelay needs DiscordSRV, which is off in copies, so it can't be tested in a copy. The search left it out."] {
            check(report.notes.contains(line), "the report says: \(line) (\(report.notes))")
        }
        check(!report.notes.contains { $0.contains("MadeUpFarm needs") }, "a plugin that needs nothing outward isn't left out")
    }

    // B. A search that finds no single plugin (MadeUpFarm and MadeUpMill only fail together) says which suspects it
    // couldn't test.
    let brokenJar = c.paths.plugins.appendingPathComponent("MadeUpBroken.jar")
    try? fm.moveItem(at: brokenJar, to: brokenJar.appendingPathExtension("disabled"))
    await c.refreshPlugins()
    await run("Search with nothing found") { report, _, search in
        equal(report.culprit, "No single plugin causes it alone. MadeUpMill was the last suspect, so it may be a combination of plugins. The search couldn't test MadeUpBank, MadeUpChat, MadeUpRelay, so it may be one of those.",
              "the search names the suspects it couldn't test: \(report.culprit ?? "nil")")
        equal(search.count, 3, "with no plugins, one halving and the confirmation: \(search)")
        check(search.allSatisfy { outward.isDisjoint(with: $0) && needsOutward.isDisjoint(with: $0) }, "still nothing outward, nor anything that needs it: \(search)")
    }
    try? fm.moveItem(at: brokenJar.appendingPathExtension("disabled"), to: brokenJar)
    await c.refreshPlugins()

    // C. A plugin move fails during a search boot: the search stops and says so. Before K1009 the move was ignored and
    // the boot went on with the plugin in the wrong state.
    c.pluginMoveFault = { _, to in if to.lastPathComponent == "MadeUpFarm.jar.disabled" { throw madeUpError } }
    await run("Move fails in the search") { report, _, search in
        equal(report.culprit, "The search stopped part-way and found nothing. MadeUpFarm (MadeUpFarm.jar) couldn't be switched off in the copy. Made-up disk error.",
              "a failed move stops the search: \(report.culprit ?? "nil")")
        equal(search.count, 0, "and nothing was started after it")
    }
    c.pluginMoveFault = nil

    // D. The copy can't start during the search: the search stops. That isn't a failed boot, so it doesn't say the
    // problem shows with no plugins.
    await run("Copy can't start in the search", beforeSearch: { child in
        try? FileManager.default.removeItem(at: child.paths.root.appendingPathComponent("server.jar"))
    }) { report, _, search in
        equal(report.culprit, "The search stopped part-way and found nothing. The copy didn't start: No server jar",
              "a refused start stops the search: \(report.culprit ?? "nil")")
        equal(search.count, 0, "and nothing was started")
    }

    // E. An unreadable jar added by the change is off before the copy starts.
    await run("Unreadable jar added", search: false, { child in
        write("not a zip", child.paths.plugins.appendingPathComponent("MadeUpOdd.jar"))
    }) { report, first, _ in
        equal(report.failure, nil, "the copy isn't stopped for it")
        equal(first.count, 1, "it started")
        check(first.allSatisfy { !$0.contains("MadeUpOdd.jar") }, "without the unreadable jar: \(first)")
        check(report.notes.contains("MadeUpOdd.jar couldn't be read, so GilaMonster can't tell whether it reaches outside. It's off in the copy."), "the report says why: \(report.notes)")
    }

    // F. A settings change still waiting would apply as the copy starts, after the check: the copy stops.
    await run("Settings change waiting", search: false, { child in
        child.enqueue(PendingChange(kind: .config(path: "plugins/MadeUpFarm/config.yml"), summary: "Edit MadeUpFarm settings"))
    }) { report, first, _ in
        check(report.failure?.contains("A change in the test copy was still waiting to be made (Edit MadeUpFarm settings)") == true,
              "a waiting settings change stops the copy: \(report.failure ?? "nil")")
        equal(first.count, 0, "and it never started")
    }

    check(c.trialController == nil && c.trialFolder == nil, "no test copy is left open")
    equal(names(c.paths.plugins), realPlugins, "the real server's plugins were never touched")

    // G. start() itself, on a copy (as a backup drill or a copy left open would start it). It switches outward and
    // unreadable plugins off and looks again, whoever called it.
    section("Starting a copy switches outward plugins off first, or refuses (K1009)")
    direct.isTrialCopy = true
    makeServer(direct)
    func resetDirect() {
        for name in names(direct.paths.plugins) { try? fm.removeItem(at: direct.paths.plugins.appendingPathComponent(name)) }
        jar(direct, "DiscordSRV")
        jar(direct, "MadeUpLedger")
        write("storage-method: mysql\n", direct.paths.plugins.appendingPathComponent("MadeUpLedger/config.yml"))
        write("not a zip", direct.paths.plugins.appendingPathComponent("MadeUpOdd.jar"))
        jar(direct, "MadeUpFarm")
    }

    resetDirect()
    await direct.refreshPlugins()
    launches = []
    await direct.start()
    equal(direct.blockers.map(\.title), [], "the copy starts")
    equal(launches, [["MadeUpFarm.jar"]], "with DiscordSRV, MadeUpLedger and the unreadable jar off")
    equal(names(direct.paths.plugins), ["DiscordSRV.jar.disabled", "MadeUpFarm.jar", "MadeUpLedger.jar.disabled", "MadeUpOdd.jar.disabled"], "they're switched off in the copy's folder")
    check(direct.console.contains { $0.text.contains("Before starting: MadeUpOdd.jar couldn't be read") }, "the console says why the unreadable jar is off")
    await waitStopped(direct)

    resetDirect()
    await direct.refreshPlugins()
    direct.pluginMoveFault = { _, to in if to.lastPathComponent == "DiscordSRV.jar.disabled" { throw madeUpError } }
    launches = []
    await direct.start()
    check(direct.blockers.first?.title.contains("DiscordSRV (DiscordSRV.jar) couldn't be switched off in the test copy, so the test copy was stopped before it started. Made-up disk error.") == true,
          "a failed switch-off refuses the start, naming the file: \(direct.blockers.map(\.title))")
    check(!direct.state.isLive, "the copy isn't running")
    equal(launches, [], "and nothing started")
    await waitStopped(direct)   // a no-op when the guard held; stops what a broken one let start
    direct.pluginMoveFault = nil

    resetDirect()
    await direct.refreshPlugins()
    direct.pluginMoveFault = { from, to in
        if to.lastPathComponent == "DiscordSRV.jar.disabled" {
            try FileManager.default.copyItem(at: from, to: from.deletingLastPathComponent().appendingPathComponent("MadeUpShadow.jar"))
        }
    }
    launches = []
    await direct.start()
    equal(direct.blockers.map(\.title), ["DiscordSRV (MadeUpShadow.jar) is still on in the test copy and could reach outside it, so the test copy was stopped before it started."],
          "an outward plugin still on refuses the start, naming the file")
    equal(launches, [], "and nothing started")
    await waitStopped(direct)   // a no-op when the guard held; stops what a broken one let start
    direct.pluginMoveFault = nil

    resetDirect()
    await direct.refreshPlugins()
    direct.pluginMoveFault = { from, to in
        if to.lastPathComponent == "MadeUpOdd.jar.disabled" {
            try FileManager.default.copyItem(at: from, to: from.deletingLastPathComponent().appendingPathComponent("MadeUpOdd2.jar"))
        }
    }
    launches = []
    await direct.start()
    check(direct.blockers.first?.title.contains("(MadeUpOdd2.jar) is still on in the test copy") == true,
          "an unreadable jar still on refuses the start too: \(direct.blockers.map(\.title))")
    equal(launches, [], "and nothing started")
    await waitStopped(direct)   // a no-op when the guard held; stops what a broken one let start
    direct.pluginMoveFault = nil

    // The real server's own start is untouched by this: it isn't a copy.
    let plain = ServerController(root: temp.appendingPathComponent("servers/made-up-plain", isDirectory: true), profile: ServerProfile())
    makeServer(plain)
    jar(plain, "DiscordSRV")
    await plain.refreshPlugins()
    launches = []
    await plain.start()
    equal(launches, [["DiscordSRV.jar"]], "a server that isn't a copy starts with its plugins as they are")
    await waitStopped(plain)
    plain.stopTicker()

    check(!direct.state.isLive && !plain.state.isLive, "no stand-in server is left running")

    section("A switched-off name that's taken gets a number before .jar.disabled (K1009)")
    let dir = folder("k1009-free-name")
    write("x", dir.appendingPathComponent("MadeUpOld.jar.disabled"))
    equal(FileOps.freeName("MadeUpOld.jar.disabled", in: dir), "MadeUpOld (2).jar.disabled", "the number goes before .jar.disabled")
    write("x", dir.appendingPathComponent("MadeUpOld (2).jar.disabled"))
    equal(FileOps.freeName("MadeUpOld.jar.disabled", in: dir), "MadeUpOld (3).jar.disabled", "and the next one after that")
    equal(FileOps.freeName("MadeUpNew.jar.disabled", in: dir), "MadeUpNew.jar.disabled", "a free name stays as it is")
    try? fm.removeItem(at: dir)
}
