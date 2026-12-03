import Darwin
import Foundation
@testable import GilaMonsterCore

/// The fixes from the K1009 security review. A copy's start command keeps nothing that points outside the copy or at
/// another port; a copy made from a server flagged as the Lab is still checked; the plugin update folder is checked
/// like the plugins folder; a folder that can't be read refuses the start; the culprit search turns on one jar per
/// plugin and follows `provides:`. The whole-copy cases run a made-up stopped server whose "Java" is a small shell
/// script, as in the other copy checks. No Java runs, no port is opened (the port check is stood in for) and no real
/// Paper server is involved. Everything is made under this check's own temp root and removed at the end, pass or fail.
@MainActor func copyLaunchGuardChecks() async {
    let fm = FileManager.default
    let temp = folder("k1009-review")
    defer { try? fm.removeItem(at: temp) }

    section("A copy's start command keeps nothing that points outside it (K1009 review)")
    let inside = temp.appendingPathComponent("made-up-copy", isDirectory: true)
    try? FileOps.ensureDir(inside)
    func server(_ text: String) -> (kept: [String], removed: [String]) {
        let r = CopyLaunchGuard.server(ArgumentString.split(text), root: inside)
        return (r.kept, r.removed.map(\.text))
    }
    func jvm(_ text: String) -> (kept: [String], removed: [String]) {
        let r = CopyLaunchGuard.jvm(ArgumentString.split(text), root: inside)
        return (r.kept, r.removed.map(\.text))
    }
    // Each option form Paper reads: --opt value, --opt=value, -o value, -ovalue and -o=value.
    for (args, gone) in [
        ("--port 25565", "--port 25565"), ("--port=25565", "--port=25565"), ("-p 25565", "-p 25565"), ("-p25565", "-p25565"),
        ("--server-port 25565", "--server-port 25565"),
        ("--host 192.0.2.1", "--host 192.0.2.1"), ("--server-ip=192.0.2.1", "--server-ip=192.0.2.1"), ("-h 192.0.2.1", "-h 192.0.2.1"),
        ("-P /made-up/plugins", "-P /made-up/plugins"), ("--plugins=/made-up/plugins", "--plugins=/made-up/plugins"),
        ("--plugins plugins", "--plugins plugins"),
        ("--add-plugin=/made-up/extra.jar", "--add-plugin=/made-up/extra.jar"), ("--add-plugin /made-up/extra.jar", "--add-plugin /made-up/extra.jar"),
        ("-c /made-up/server.properties", "-c /made-up/server.properties"), ("--config=other.properties", "--config=other.properties"),
        ("--world-dir /made-up/worlds", "--world-dir /made-up/worlds"), ("--universe=../worlds", "--universe=../worlds"),
        ("-W/made-up/worlds", "-W/made-up/worlds"),
        ("-b /made-up/bukkit.yml", "-b /made-up/bukkit.yml"), ("--spigot-settings=/made-up/spigot.yml", "--spigot-settings=/made-up/spigot.yml"),
        ("-S ~/spigot.yml", "-S '~/spigot.yml'"),
        ("--plug /made-up/plugins", "--plug /made-up/plugins"), ("--made-up-option value", "--made-up-option value"),
        ("--max-players lots", "--max-players lots"), ("stray", "stray"), ("-- --port 25565", "-- --port 25565"),
    ] {
        let r = server(args)
        equal(r.removed, [gone], "server \(args): left out")
        equal(r.kept, [], "server \(args): nothing of it kept")
    }
    for args in ["nogui", "--nogui", "--world-dir worlds", "-W worlds", "--world-dir=worlds", "--max-players 20", "-s 20", "-o false", "--bukkit-settings=bukkit.yml"] {
        let r = server(args)
        equal(r.removed, [], "server \(args): kept, it stays inside the copy")
        equal(r.kept, ArgumentString.split(args), "server \(args): kept as written")
    }
    let mixed = server("--max-players 20 --port 25565 nogui -P /made-up/plugins --world-dir worlds")
    equal(mixed.kept, ["--max-players", "20", "nogui", "--world-dir", "worlds"], "a mixed command keeps only its safe parts")
    equal(mixed.removed, ["--port 25565", "-P /made-up/plugins"], "and names each part left out")
    let linkTarget = temp.appendingPathComponent("made-up-elsewhere", isDirectory: true)
    try? FileOps.ensureDir(linkTarget)
    try? fm.createSymbolicLink(at: inside.appendingPathComponent("worlds-link"), withDestinationURL: linkTarget)
    equal(server("--world-dir worlds-link").removed, ["--world-dir worlds-link"], "a relative path through a link that leaves the copy is left out")

    for (args, gone) in [
        ("-javaagent:/made-up/agent.jar", "-javaagent:/made-up/agent.jar"),
        ("-agentlib:jdwp=transport=dt_socket,server=y,address=5005", "-agentlib:jdwp=transport=dt_socket,server=y,address=5005"),
        ("-Dcom.sun.management.jmxremote.port=9010", "-Dcom.sun.management.jmxremote.port=9010"),
        ("-Dmadeup.data.dir=/made-up/data", "-Dmadeup.data.dir=/made-up/data"),
        ("-Dmadeup.plugins=plugins", "-Dmadeup.plugins=plugins"),
        ("-Dmadeup.thing=/made-up/x", "-Dmadeup.thing=/made-up/x"),
        ("-Xlog:gc*:file=/made-up/gc.log", "-Xlog:gc*:file=/made-up/gc.log"),
        ("-jar /made-up/other.jar", "-jar /made-up/other.jar"), ("-cp /made-up/lib", "-cp /made-up/lib"),
        ("@/made-up/args.txt", "@/made-up/args.txt"), ("stray", "stray"),
        ("-XX:Flags=/made-up/flags", "-XX:Flags=/made-up/flags"), ("-Xbootclasspath/a:/made-up/x.jar", "-Xbootclasspath/a:/made-up/x.jar"),
    ] {
        let r = jvm(args)
        equal(r.removed, [gone], "java \(args): left out")
        equal(r.kept, [], "java \(args): nothing of it kept")
    }
    for args in ["-XX:+UseG1GC -XX:MaxGCPauseMillis=200", "-Dusing.aikars.flags=https://mcflags.emc.gs -Daikars.new.flags=true",
                 "-Xlog:gc*:file=logs/gc.log", "-Dfile.encoding=UTF-8", "--add-opens java.base/java.lang=ALL-UNNAMED", "-Dmadeup.colour=green"] {
        let r = jvm(args)
        equal(r.removed, [], "java \(args): kept")
        equal(r.kept, ArgumentString.split(args), "java \(args): kept as written")
    }
    var launch = LaunchConfig()
    launch.serverArgs = "--max-players 20"
    launch.extraJVMArgs = "-XX:+UseG1GC"
    let untouched = CopyLaunchGuard.clean(launch, root: inside)
    check(untouched.removed.isEmpty && untouched.launch.serverArgs == "--max-players 20" && untouched.launch.extraJVMArgs == "-XX:+UseG1GC",
          "a safe start command is left exactly as it was")

    section("Plugins that provide an outward plugin's name count as outward (K1009 review)")
    func plugin(_ name: String, enabled: Bool = true, depend: [String] = [], provides: [String] = []) -> InstalledPlugin {
        var d = PluginDescriptor(name: name)
        d.depend = depend
        d.provides = provides
        return InstalledPlugin(fileName: "\(name).jar\(enabled ? "" : ".disabled")", enabled: enabled, descriptor: d, digests: nil, size: 1)
    }
    let unreadable = InstalledPlugin(fileName: "MadeUpOdd.jar", enabled: true, descriptor: nil, digests: nil, size: 1)
    check(LabController.reachesOutside(unreadable), "the Lab counts a jar it can't read as reaching outside")
    check(LabController.reachesOutside(plugin("MadeUpBridge", provides: ["DiscordSRV"])), "and a plugin that provides DiscordSRV")
    check(LabController.reachesOutside(plugin("DiscordSRV")), "and DiscordSRV itself")
    check(!LabController.reachesOutside(plugin("MadeUpFarm")), "but not an ordinary readable plugin")
    let withAlias = [plugin("MadeUpTalk", depend: ["MadeUpApi"]), plugin("MadeUpProvider", provides: ["MadeUpApi"]), plugin("MadeUpFarm")]
    equal(ServerController.withDependencies(["madeuptalk"], all: withAlias), ["madeuptalk", "madeupapi", "madeupprovider"],
          "a need met through provides: brings the plugin that provides it")
    let bridged = [plugin("MadeUpTalk", depend: ["DiscordSRV"]), plugin("MadeUpBridge", provides: ["DiscordSRV"]), plugin("MadeUpFarm")]
    let found = ServerController.culpritSuspects(bridged, outward: Trial.disabledInCopies)
    equal(found.testable, ["madeupfarm"], "neither the bridge nor what needs it is a suspect")
    equal(found.untestable.map(\.name), ["MadeUpTalk"], "what needs the bridge is named as untestable")
    let dupes = [plugin("MadeUpFarm", enabled: false), InstalledPlugin(fileName: "MadeUpFarm-old.jar", enabled: true, descriptor: PluginDescriptor(name: "MadeUpFarm"), digests: nil, size: 1)]
    equal(ServerController.culpritJars(dupes), ["madeupfarm": "MadeUpFarm.jar.disabled"], "the search picks one jar per plugin, the same whatever is on")
    check(PluginYAML.parse("name: MadeUpBridge\nversion: 1\nmain: a.B\nprovides: [DiscordSRV, MadeUpApi]\n")?.provides == ["DiscordSRV", "MadeUpApi"],
          "provides: is read from plugin.yml")

    // MARK: Whole copies
    let root = temp.appendingPathComponent("servers/made-up-server", isDirectory: true)
    let copies = TrialCopies.folder(besideServer: root)
    let madeUpError = AppError("Made-up disk error.")
    // The stand-in "Java": one "Enabling" line per enabled jar, except MadeUpZed, which never enables.
    let java = temp.appendingPathComponent("stand-in-java")
    write("""
    #!/bin/sh
    for f in plugins/*.jar; do
      [ -e "$f" ] || continue
      n=$(basename "$f" .jar); n=${n%%-*}
      [ "$n" = MadeUpZed ] && continue
      echo "[12:00:01 INFO]: [$n] Enabling $n v1.0"
    done
    echo '[12:00:02 INFO]: Done (0.100s)! For help, type "help"'
    while read line; do [ "$line" = stop ] && exit 0; done
    exit 0

    """, java)
    chmod(java.path, 0o755)

    var launches: [(arguments: [String], jars: [String])] = []
    let savedObserver = ServerProcess.launchObserver
    let savedProbe = SystemInfo.portProbeStandIn
    ServerProcess.launchObserver = { javaPath, arguments, directory in
        savedObserver?(javaPath, arguments, directory)
        let listed = (try? FileManager.default.contentsOfDirectory(atPath: directory.appendingPathComponent("plugins").path)) ?? []
        let on = listed.filter { $0.lowercased().hasSuffix(".jar") }.sorted()
        MainActor.assumeIsolated { launches.append((arguments, on)) }
    }
    SystemInfo.portProbeStandIn = { _ in false }

    func yaml(_ name: String, provides: [String] = []) -> String {
        var text = "name: \(name)\nversion: 1.0\nmain: com.acme.\(name.lowercased()).Main\napi-version: 1.21\n"
        if !provides.isEmpty { text += "provides: [\(provides.joined(separator: ", "))]\n" }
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
        c.profile.launch.javaPath = java.path
        c.runtimes = [JavaRuntime(path: java.path, version: "25", major: 25, vendor: nil, managed: false)]
        c.requiresEULA = false
        c.isTrialFast = true
    }
    func jar(_ dir: URL, _ file: String, name: String? = nil, provides: [String] = []) {
        try? FileOps.ensureDir(dir)
        makeJar(dir.appendingPathComponent(file), yaml: yaml(name ?? String(file.prefix { $0 != "." && $0 != "-" }), provides: provides))
    }
    func clear(_ c: ServerController) {
        for name in ((try? fm.contentsOfDirectory(atPath: c.paths.plugins.path)) ?? []) { try? fm.removeItem(at: c.paths.plugins.appendingPathComponent(name)) }
        try? fm.removeItem(at: c.paths.root.appendingPathComponent("bukkit.yml"))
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
        chmod(direct.paths.plugins.path, 0o755)
        c.pluginMoveFault = nil
        direct.pluginMoveFault = nil
        c.stopTicker()
        direct.stopTicker()
        ServerProcess.launchObserver = savedObserver
        SystemInfo.portProbeStandIn = savedProbe
        TrialCopies.reopen()
    }
    makeServer(c)
    makeServer(direct)
    direct.isTrialCopy = true

    section("A test copy starts without the server's unsafe start options (K1009 review)")
    jar(c.paths.plugins, "MadeUpFarm.jar")
    c.profile.launch.serverArgs = "--max-players 20 --port 25565 -P /made-up/plugins --add-plugin=/made-up/extra.jar --world-dir /made-up/worlds -b /made-up/bukkit.yml"
    c.profile.launch.extraJVMArgs = "-XX:+UseG1GC -javaagent:/made-up/agent.jar -Dcom.sun.management.jmxremote.port=9010"
    await c.refreshPlugins()
    launches = []
    await c.startTrial(.custom(title: "Unsafe start options", { _ in }))
    if let report = c.trialReport {
        equal(report.failure, nil, "the copy runs, with the unsafe options left out")
        for gone in ["--port 25565", "-P /made-up/plugins", "--add-plugin=/made-up/extra.jar", "--world-dir /made-up/worlds", "-b /made-up/bukkit.yml",
                     "-javaagent:/made-up/agent.jar", "-Dcom.sun.management.jmxremote.port=9010"] {
            check(report.notes.contains { $0.hasPrefix("\(gone) was left out of the copy's start command, because ") }, "the report names \(gone): \(report.notes)")
        }
    } else {
        failures.append("unsafe start options: no report")
    }
    equal(launches.count, 1, "the copy started once")
    let used = launches.first?.arguments ?? []
    for bad in ["--port", "-P", "/made-up/plugins", "--add-plugin=/made-up/extra.jar", "--world-dir", "/made-up/worlds", "-b", "/made-up/bukkit.yml",
                "-javaagent:/made-up/agent.jar", "-Dcom.sun.management.jmxremote.port=9010"] {
        check(!used.contains(bad), "the copy's Java command has no \(bad): \(used)")
    }
    check(used.contains("--max-players") && used.contains("-XX:+UseG1GC"), "and keeps the safe ones: \(used)")
    check(c.trialController?.profile.launch.serverArgs == "--max-players 20", "the copy's own settings keep only the safe options")
    check(c.trialController?.isLab == false, "a copy is never the Lab")
    await c.collapseTrial()
    c.profile.launch.serverArgs = ""
    c.profile.launch.extraJVMArgs = ""

    section("A server flagged as the Lab outside the Lab's folder gets every copy check (K1009 review)")
    c.profile.isLab = true
    jar(c.paths.plugins, "DiscordSRV.jar")
    await c.refreshPlugins()
    check(!c.isLab, "a server flagged as the Lab, outside the Lab's folder, isn't the Lab")
    launches = []
    await c.startTrial(.custom(title: "Copy of a flagged server", { _ in }))
    equal(c.trialController?.profile.isLab, false, "its test copy isn't flagged as the Lab")
    check(launches.allSatisfy { !$0.jars.contains("DiscordSRV.jar") }, "and starts with DiscordSRV off: \(launches.map(\.jars))")
    await c.collapseTrial()
    c.profile.isLab = false
    clear(c)

    direct.profile.isLab = true
    jar(direct.paths.plugins, "DiscordSRV.jar")
    jar(direct.paths.plugins, "MadeUpFarm.jar")
    await direct.refreshPlugins()
    launches = []
    await direct.start()
    equal(launches.map(\.jars), [["MadeUpFarm.jar"]], "a copy flagged as the Lab still has DiscordSRV switched off before it starts")
    await waitStopped(direct)
    direct.profile.isLab = false

    section("A copy whose start command points outside doesn't start (K1009 review)")
    clear(direct)
    jar(direct.paths.plugins, "MadeUpFarm.jar")
    for (args, jvmArgs) in [("--port 25565", ""), ("--plugins=/made-up/plugins", ""), ("", "-Dmadeup.data.dir=/made-up/data")] {
        direct.profile.launch.serverArgs = args
        direct.profile.launch.extraJVMArgs = jvmArgs
        await direct.refreshPlugins()
        launches = []
        await direct.start()
        check(direct.blockers.first?.title.hasPrefix("The test copy's start command has \(args.isEmpty ? jvmArgs : args) (") == true,
              "\(args)\(jvmArgs) refuses the start, naming it: \(direct.blockers.map(\.title))")
        equal(launches.count, 0, "and nothing started")
        await waitStopped(direct)   // a no-op when the guard held
    }
    direct.profile.launch.serverArgs = ""
    direct.profile.launch.extraJVMArgs = ""

    section("The plugin update folder is checked like the plugins folder (K1009 review)")
    clear(direct)
    jar(direct.paths.plugins, "MadeUpFarm.jar")
    let update = direct.paths.plugins.appendingPathComponent("update", isDirectory: true)
    jar(update, "DiscordSRV.jar")
    jar(update, "MadeUpBridge.jar", provides: ["DiscordSRV"])
    jar(update, "MadeUpCrop.jar")
    write("not a zip", update.appendingPathComponent("MadeUpOdd.jar"))
    await direct.refreshPlugins()
    launches = []
    await direct.start()
    equal(direct.blockers.map(\.title), [], "the copy starts")
    equal(launches.count, 1, "once")
    equal(names(update), ["DiscordSRV.jar.disabled", "MadeUpBridge.jar.disabled", "MadeUpCrop.jar", "MadeUpOdd.jar.disabled"],
          "outward and unreadable updates are off; an ordinary one is left to Paper")
    check(direct.console.contains { $0.text.contains("update/DiscordSRV.jar is waiting in the plugin update folder") }, "the console says why")
    await waitStopped(direct)

    clear(direct)
    jar(direct.paths.plugins, "MadeUpFarm.jar")
    jar(update, "DiscordSRV.jar")
    await direct.refreshPlugins()
    direct.pluginMoveFault = { _, to in if to.lastPathComponent == "DiscordSRV.jar.disabled" { throw madeUpError } }
    launches = []
    await direct.start()
    check(direct.blockers.first?.title.contains("DiscordSRV (update/DiscordSRV.jar) couldn't be switched off in the test copy") == true,
          "an update that can't be switched off refuses the start: \(direct.blockers.map(\.title))")
    equal(launches.count, 0, "and nothing started")
    await waitStopped(direct)
    direct.pluginMoveFault = nil

    // The switch-off works, but a second copy of DiscordSRV turns up in the update folder: the look afterwards finds it.
    clear(direct)
    jar(direct.paths.plugins, "MadeUpFarm.jar")
    jar(update, "DiscordSRV.jar")
    await direct.refreshPlugins()
    direct.pluginMoveFault = { from, to in
        if to.lastPathComponent == "DiscordSRV.jar.disabled" {
            try FileManager.default.copyItem(at: from, to: from.deletingLastPathComponent().appendingPathComponent("MadeUpShadow.jar"))
        }
    }
    launches = []
    await direct.start()
    equal(direct.blockers.map(\.title), ["DiscordSRV (update/MadeUpShadow.jar) is still on in the test copy and could reach outside it, so the test copy was stopped before it started."],
          "an outward update still waiting after the switch-off refuses the start, naming the file")
    equal(launches.count, 0, "and nothing started")
    await waitStopped(direct)
    direct.pluginMoveFault = nil

    clear(direct)
    jar(direct.paths.plugins, "MadeUpFarm.jar")
    let elsewhere = temp.appendingPathComponent("servers/made-up-update-elsewhere", isDirectory: true)
    jar(elsewhere, "DiscordSRV.jar")
    write("settings:\n  update-folder: ../../made-up-update-elsewhere\n", direct.paths.root.appendingPathComponent("bukkit.yml"))
    await direct.refreshPlugins()
    launches = []
    await direct.start()
    check(direct.blockers.first?.title.contains("sets the plugin update folder to \"../../made-up-update-elsewhere\", outside the plugins folder") == true,
          "an update folder outside the plugins folder refuses the start: \(direct.blockers.map(\.title))")
    equal(launches.count, 0, "and nothing started")
    equal(names(elsewhere), ["DiscordSRV.jar"], "and nothing outside the copy was touched")
    await waitStopped(direct)

    clear(direct)
    jar(direct.paths.plugins, "MadeUpFarm.jar")
    let renamed = direct.paths.plugins.appendingPathComponent("waiting", isDirectory: true)
    jar(renamed, "DiscordSRV.jar")
    write("settings:\n  update-folder: waiting\n", direct.paths.root.appendingPathComponent("bukkit.yml"))
    await direct.refreshPlugins()
    launches = []
    await direct.start()
    equal(direct.blockers.map(\.title), [], "a renamed update folder inside plugins is fine")
    equal(names(renamed), ["DiscordSRV.jar.disabled"], "and what's waiting there is checked too")
    await waitStopped(direct)

    section("A plugins folder that can't be read refuses the start (K1009 review)")
    clear(direct)
    jar(direct.paths.plugins, "MadeUpFarm.jar")
    await direct.refreshPlugins()
    chmod(direct.paths.plugins.path, 0o000)
    launches = []
    await direct.start()
    chmod(direct.paths.plugins.path, 0o755)
    check(direct.blockers.first?.title.hasPrefix("The plugins folder in the test copy couldn't be read, so GilaMonster can't tell what would run") == true,
          "an unreadable plugins folder refuses the start: \(direct.blockers.map(\.title))")
    equal(launches.count, 0, "and nothing started")
    await waitStopped(direct)

    clear(direct)
    jar(direct.paths.plugins, "MadeUpFarm.jar")
    jar(update, "MadeUpCrop.jar")
    await direct.refreshPlugins()
    chmod(update.path, 0o000)
    launches = []
    await direct.start()
    chmod(update.path, 0o755)
    check(direct.blockers.first?.title.hasPrefix("The plugin update folder in the test copy couldn't be read") == true,
          "an unreadable update folder refuses the start: \(direct.blockers.map(\.title))")
    equal(launches.count, 0, "and nothing started")
    await waitStopped(direct)

    section("A plugin that provides an outward name is off in a copy (K1009 review)")
    clear(direct)
    jar(direct.paths.plugins, "MadeUpFarm.jar")
    jar(direct.paths.plugins, "MadeUpBridge.jar", provides: ["DiscordSRV"])
    await direct.refreshPlugins()
    launches = []
    await direct.start()
    equal(launches.map(\.jars), [["MadeUpFarm.jar"]], "the bridge is switched off before the copy starts")
    await waitStopped(direct)

    section("The culprit search turns on one jar per plugin (K1009 review)")
    clear(c)
    jar(c.paths.plugins, "MadeUpFarm.jar")
    jar(c.paths.plugins, "MadeUpFarm-old.jar", name: "MadeUpFarm")
    jar(c.paths.plugins, "MadeUpZed.jar")
    await c.refreshPlugins()
    launches = []
    await c.startTrial(.custom(title: "Two jars of one plugin", { _ in }))
    if c.trialController != nil {
        launches = []
        await c.findTrialCulprit()
        let search = launches.map(\.jars)
        check(search.allSatisfy { !($0.contains("MadeUpFarm.jar") && $0.contains("MadeUpFarm-old.jar")) }, "no boot ran both jars of MadeUpFarm: \(search)")
        check(search.contains { $0.contains("MadeUpFarm.jar") }, "a boot did try MadeUpFarm: \(search)")
        check(!search.contains { $0.contains("MadeUpFarm-old.jar") }, "always with the same jar: \(search)")
        if let report = c.trialReport {
            check(report.notes.contains("The copy has more than one jar of MadeUpFarm. The search only ever turned on MadeUpFarm.jar, and left MadeUpFarm-old.jar off."),
                  "the report names the jar left off: \(report.notes)")
            equal(report.culprit, "MadeUpZed causes it. It has the problem by itself, along with anything it depends on.", "and the search still finds the culprit")
        } else {
            failures.append("two jars of one plugin: no report")
        }
    } else {
        failures.append("two jars of one plugin: no test copy")
    }
    await c.collapseTrial()
    check(FileOps.children(copies).isEmpty, "the copies are removed afterwards")
    check(!direct.state.isLive && !c.state.isLive, "no stand-in server is left running")
}
