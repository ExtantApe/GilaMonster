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
        // One dash and more than one letter may be read as any long option, so it goes, whatever it says (K1009 re-review).
        ("-world-dir=/made-up/worlds", "-world-dir=/made-up/worlds"), ("-world=/made-up/world", "-world=/made-up/world"),
        ("-world-container=/made-up/worlds", "-world-container=/made-up/worlds"), ("-world-d=/made-up/worlds", "-world-d=/made-up/worlds"),
        ("-world-dir=../made-up-real", "-world-dir=../made-up-real"), ("-bukkit-settings=/made-up/bukkit.yml", "-bukkit-settings=/made-up/bukkit.yml"),
        ("-plugins /made-up/plugins", "-plugins /made-up/plugins"), ("-port 25565", "-port 25565"), ("-host 192.0.2.1", "-host 192.0.2.1"),
        ("-config /made-up/server.properties", "-config /made-up/server.properties"), ("-add-plugin /made-up/extra.jar", "-add-plugin /made-up/extra.jar"),
        ("-server-ip=192.0.2.1", "-server-ip=192.0.2.1"), ("-spigot-settings=/made-up/spigot.yml", "-spigot-settings=/made-up/spigot.yml"),
        ("-W=worlds", "-W=worlds"), ("-noconsole", "-noconsole"),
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
        // An allow-list: anything not named as safe goes, even when nothing in it looks like a path (K1009 re-review).
        ("-XX:OnError=madeup-command", "-XX:OnError=madeup-command"), ("-XX:OnOutOfMemoryError=madeup", "-XX:OnOutOfMemoryError=madeup"),
        ("-Xrunmadeup", "-Xrunmadeup"), ("-Dmadeup.colour=green", "-Dmadeup.colour=green"), ("-XX:+MadeUpSwitch", "-XX:+MadeUpSwitch"),
        ("-XX:MaxGCPauseMillis=lots", "-XX:MaxGCPauseMillis=lots"), ("-Xmxlots", "-Xmxlots"), ("--made-up-option value", "--made-up-option value"),
        ("-Dfile.encoding=/made-up/x", "-Dfile.encoding=/made-up/x"), ("-agentpath:/made-up/agent.dylib", "-agentpath:/made-up/agent.dylib"),
        ("--limit-modules java.base", "--limit-modules java.base"), ("-XX:CompileCommandFile=/made-up/c", "-XX:CompileCommandFile=/made-up/c"),
    ] {
        let r = jvm(args)
        equal(r.removed, [gone], "java \(args): left out")
        equal(r.kept, [], "java \(args): nothing of it kept")
    }
    for args in ["-XX:+UseG1GC -XX:MaxGCPauseMillis=200", "-Dusing.aikars.flags=https://mcflags.emc.gs -Daikars.new.flags=true",
                 "-Xlog:gc*:file=logs/gc.log", "-Dfile.encoding=UTF-8", "--add-opens java.base/java.lang=ALL-UNNAMED",
                 // Aikar's flags, in full.
                 "-Xms4G -Xmx4G -XX:+UseG1GC -XX:+ParallelRefProcEnabled -XX:MaxGCPauseMillis=200 -XX:+UnlockExperimentalVMOptions -XX:+DisableExplicitGC -XX:+AlwaysPreTouch -XX:G1NewSizePercent=30 -XX:G1MaxNewSizePercent=40 -XX:G1HeapRegionSize=8M -XX:G1ReservePercent=20 -XX:G1HeapWastePercent=5 -XX:G1MixedGCCountTarget=4 -XX:InitiatingHeapOccupancyPercent=15 -XX:G1MixedGCLiveThresholdPercent=90 -XX:G1RSetUpdatingPauseTimePercent=5 -XX:SurvivorRatio=32 -XX:+PerfDisableSharedMem -XX:MaxTenuringThreshold=1 -Dusing.aikars.flags=https://mcflags.emc.gs -Daikars.new.flags=true",
                 "-XX:+UseZGC -XX:+ZGenerational -Xss1M --enable-native-access=ALL-UNNAMED -Xshare:off"] {
        let r = jvm(args)
        equal(r.removed, [], "java \(args): kept")
        equal(r.kept, ArgumentString.split(args), "java \(args): kept as written")
    }
    equal(CopyLaunchGuard.optionValue(["w", "world", "level-name"], in: { var l = LaunchConfig(); l.serverArgs = "--world a -w b --level-name=c"; return l }()), "c",
          "the start command's last world option wins, in any of its forms")

    section("server.properties is read the way Java reads it (K1009 re-review)")
    func prop(_ key: String, _ text: String) -> String?? { try? JavaProperties.value(key, in: text) }
    equal(prop("level-name", "level-name=one\nlevel-name=two\n"), .some("two"), "the last line for a key wins")
    equal(prop("level-name", "level-name=/made-up/\\\n    worlds\n"), .some("/made-up/worlds"), "a line ending in a backslash carries on")
    equal(prop("level-name", "level-name /made-up/world\n"), .some("/made-up/world"), "key value with a space is read")
    equal(prop("level-name", "  level-name : /made-up/world\n"), .some("/made-up/world"), "and key : value")
    equal(prop("level-name", "level\\-name=/made-up/world\n"), .some("/made-up/world"), "an escaped character in the key is read")
    equal(prop("level-name", "level\\u002dname=/made-up/world\n"), .some("/made-up/world"), "and a \\u escape")
    equal(prop("level-name", "# level-name=/made-up/world\n! level-name=/x\n"), .some(nil), "comments are skipped")
    check((try? JavaProperties.value("level-name", in: "level-name=\\u00zz\n")) == nil, "a broken \\u escape can't be read")
    equal(try? JavaProperties.pinned("a=1\nserver-ip=192.0.2.1\nb=2\nserver-ip\\\n =192.0.2.2\n", key: "server-ip", value: "127.0.0.1"),
          "a=1\nb=2\nserver-ip=127.0.0.1\n", "pinning removes every line for the key, continuations too, and adds one")

    section("bukkit.yml settings are read, or refused when GilaMonster can't be sure (K1009 re-review)")
    func bukkit(_ text: String) -> String {
        do { return try BukkitSettings.value(of: "update-folder", in: text) ?? "unset" } catch let e as BukkitSettings.Ambiguous { return "refused: \(e.why)" } catch { return "error" }
    }
    equal(bukkit("settings:\n  update-folder: waiting\n"), "waiting", "the plain form is read")
    equal(bukkit("settings:\n  \"update-folder\": /made-up/x\n"), "/made-up/x", "a quoted key is read")
    equal(bukkit("settings:\n  'update-folder': '../x' # note\n"), "../x", "with single quotes and a comment")
    equal(bukkit("settings:\n  allow-end: true\n"), "unset", "an unset setting is nil")
    equal(bukkit("other:\n  update-folder: x\nsettings:\n  allow-end: true\n"), "unset", "the key under another section doesn't count")
    for (text, what) in [
        ("settings: {update-folder: ../../x}\n", "the settings section in flow style"),
        ("settings:\n  {update-folder: ../../x}\n", "the key in braces"),
        ("settings: &s\n  update-folder: x\n", "an anchor"),
        ("settings:\n  <<: *base\n", "a merge key"),
        ("settings:\n  update-folder: x\n  update-folder: y\n", "the key twice"),
        ("settings:\n  update-folder: x\nsettings:\n  allow-end: true\n", "settings twice"),
        ("settings:\n  update-folder: |\n    x\n", "a block value"),
        ("settings:\n  update-folder: \"x\\y\"\n", "an escape in quotes"),
        ("---\nsettings:\n  update-folder: x\n", "a document marker"),
        ("settings:\n  ? update-folder\n  : x\n", "a complex key"),
    ] {
        check(bukkit(text).hasPrefix("refused: "), "\(what) refuses: \(bukkit(text))")
    }

    section("A copy starts without Java's option settings from the environment (K1009 re-review)")
    let base = ["JAVA_TOOL_OPTIONS": "-javaagent:/made-up/a.jar", "JDK_JAVA_OPTIONS": "-Dx=y", "_JAVA_OPTIONS": "-Dz=1", "CLASSPATH": "/made-up/lib", "HOME": "/made-up/home"]
    let copyEnv = ServerProcess.environment(base, copy: true)
    check(ServerProcess.copyDroppedEnvironment.allSatisfy { copyEnv[$0] == nil }, "a copy's Java gets none of them: \(copyEnv)")
    check(copyEnv["HOME"] == "/made-up/home" && copyEnv["TERM"] == "dumb", "and keeps the rest")
    equal(ServerProcess.environment(base, copy: false)["JAVA_TOOL_OPTIONS"], "-javaagent:/made-up/a.jar", "the real server's start is left as it was")

    section("A copy only starts a program named java (K1009 re-review)")
    let javaHome = temp.appendingPathComponent("made-up-jdk/bin", isDirectory: true)
    write("#!/bin/sh\n", javaHome.appendingPathComponent("java"))
    chmod(javaHome.appendingPathComponent("java").path, 0o755)
    write("#!/bin/sh\n", javaHome.appendingPathComponent("tool"))
    chmod(javaHome.appendingPathComponent("tool").path, 0o755)
    write("#!/bin/sh\n", javaHome.appendingPathComponent("plain/java"))
    try? FileOps.ensureDir(javaHome.appendingPathComponent("link"))
    try? fm.createSymbolicLink(at: javaHome.appendingPathComponent("link/java"), withDestinationURL: javaHome.appendingPathComponent("tool"))
    try? FileOps.ensureDir(javaHome.appendingPathComponent("folder/java"))
    equal(ServerController.copyJavaProblem(javaHome.appendingPathComponent("java").path), nil, "an executable file named java is fine")
    for (path, what) in [(javaHome.appendingPathComponent("tool").path, "a program with another name"),
                         (javaHome.appendingPathComponent("link/java").path, "a link named java to another program"),
                         (javaHome.appendingPathComponent("plain/java").path, "a java that can't run"),
                         (javaHome.appendingPathComponent("folder/java").path, "a folder named java"),
                         ("made-up-jdk/bin/java", "a relative path"), ("/made-up/nowhere/java", "a missing file")] {
        check(ServerController.copyJavaProblem(path)?.contains("isn't a program named java") == true, "\(what) refuses")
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
    let java = temp.appendingPathComponent("stand-in/java")
    let envSeen = temp.appendingPathComponent("env-seen")
    write("""
    #!/bin/sh
    echo "${JAVA_TOOL_OPTIONS-unset}|${JDK_JAVA_OPTIONS-unset}|${_JAVA_OPTIONS-unset}|${CLASSPATH-unset}" > '\(envSeen.path)'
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

    section("A copy listens on 127.0.0.1 only, and starts without Java settings from the environment (K1009 re-review)")
    clear(direct)
    jar(direct.paths.plugins, "MadeUpFarm.jar")
    write("server-port=25565\nserver-ip=192.0.2.1\nlevel-name=world\nserver\\-ip=192.0.2.2\n", direct.paths.properties)
    await direct.refreshPlugins()
    let savedEnv = ServerProcess.copyDroppedEnvironment.map { ($0, getenv($0).map { String(cString: $0) }) }
    for name in ServerProcess.copyDroppedEnvironment { setenv(name, "-Dmadeup.from.env=1", 1) }
    try? fm.removeItem(at: envSeen)
    launches = []
    await direct.start()
    for _ in 0..<40 where !FileOps.exists(envSeen) { try? await Task.sleep(for: .milliseconds(100)) }
    for (name, value) in savedEnv { if let value { setenv(name, value, 1) } else { unsetenv(name) } }
    equal(direct.blockers.map(\.title), [], "the copy starts")
    equal(launches.count, 1, "once")
    let ip = (try? String(contentsOf: direct.paths.properties, encoding: .utf8)).flatMap { try? JavaProperties.entries($0).filter { $0.key == "server-ip" }.map(\.value) }
    equal(ip, ["127.0.0.1"], "its server.properties has one server-ip, 127.0.0.1, whatever it had before, escaped keys included")
    equal((try? String(contentsOf: envSeen, encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines), "unset|unset|unset|unset",
          "and its Java saw none of the environment's Java options")
    await waitStopped(direct)

    section("A copy whose worlds would be outside it doesn't start (K1009 re-review)")
    let realWorlds = temp.appendingPathComponent("servers/made-up-real-worlds", isDirectory: true)
    try? FileOps.ensureDir(realWorlds.appendingPathComponent("world"))
    try? fm.createSymbolicLink(at: direct.paths.root.appendingPathComponent("world-link"), withDestinationURL: realWorlds.appendingPathComponent("world"))
    try? fm.createSymbolicLink(at: direct.paths.root.appendingPathComponent("worlds-link"), withDestinationURL: realWorlds)
    let properties = "server-port=25565\nlevel-name=world\n"
    for (props, bukkitText, args, expect, what) in [
        ("server-port=25565\nlevel-name=\(realWorlds.path)/world\n", nil, "", "level-name is \"\(realWorlds.path)/world\", outside the copy", "an absolute level-name"),
        ("server-port=25565\nlevel-name=../made-up-real-worlds/world\n", nil, "", "level-name is \"../made-up-real-worlds/world\", outside the copy", "a level-name with .."),
        ("server-port=25565\nlevel-name=world-link\n", nil, "", "level-name is \"world-link\", outside the copy", "a level-name through a link"),
        ("server-port=25565\nlevel-name=world\nlevel-name=/made-up/world\n", nil, "", "level-name is \"/made-up/world\", outside the copy", "the last of two level-names"),
        ("server-port=25565\nlevel-name=\\u00zz\n", nil, "", "server.properties in the test copy has a broken escape", "an unreadable server.properties"),
        (properties, "settings:\n  world-container: \(realWorlds.path)\n", "", "world folder is set to \"\(realWorlds.path)\", outside the copy", "an absolute world-container"),
        (properties, "settings:\n  world-container: ../made-up-real-worlds\n", "", "world folder is set to \"../made-up-real-worlds\", outside the copy", "a world-container with .."),
        (properties, "settings:\n  world-container: worlds-link\n", "", "world folder is set to \"worlds-link\", outside the copy", "a world-container through a link"),
        (properties, "settings: {world-container: /made-up}\n", "", "can't be read for its world folder, because", "a world-container GilaMonster can't read"),
        // The start command guard is first to see this one.
        (properties, nil, "--world=world-link", "start command has --world=world-link (it points outside", "a --world through a link"),
    ] as [(String, String?, String, String, String)] {
        clear(direct)
        jar(direct.paths.plugins, "MadeUpFarm.jar")
        write(props, direct.paths.properties)
        if let bukkitText { write(bukkitText, direct.paths.root.appendingPathComponent("bukkit.yml")) }
        direct.profile.launch.serverArgs = args
        await direct.refreshPlugins()
        launches = []
        await direct.start()
        check(direct.blockers.first?.title.contains(expect) == true, "\(what) refuses the start, naming it: \(direct.blockers.map(\.title))")
        equal(launches.count, 0, "\(what): nothing started")
        await waitStopped(direct)
    }
    direct.profile.launch.serverArgs = ""
    write(properties, direct.paths.properties)
    check(FileOps.children(realWorlds).map(\.lastPathComponent) == ["world"] && FileOps.children(realWorlds.appendingPathComponent("world")).isEmpty,
          "nothing was made in the worlds outside the copy")
    try? fm.removeItem(at: direct.paths.root.appendingPathComponent("world-link"))
    try? fm.removeItem(at: direct.paths.root.appendingPathComponent("worlds-link"))

    section("An update setting GilaMonster can't read, or a folder that leads outside, refuses the start (K1009 re-review)")
    let outsidePlugins = temp.appendingPathComponent("servers/made-up-real-plugins", isDirectory: true)
    for (bukkitText, expect, what) in [
        // The world folder check reads the same file first, and refuses for the same reason.
        ("settings: {update-folder: ../../made-up-real-plugins}\n", "because its settings section is written on one line", "flow style"),
        ("settings:\n  {update-folder: ../../made-up-real-plugins}\n", "can't be read for its plugin update folder, because update-folder appears in a form", "the key in braces"),
        ("settings:\n  \"update-folder\": /made-up/update\n", "sets the plugin update folder to \"/made-up/update\", outside the plugins folder", "a quoted key"),
    ] {
        clear(direct)
        jar(direct.paths.plugins, "MadeUpFarm.jar")
        jar(outsidePlugins, "DiscordSRV.jar")
        write(bukkitText, direct.paths.root.appendingPathComponent("bukkit.yml"))
        await direct.refreshPlugins()
        launches = []
        await direct.start()
        check(direct.blockers.first?.title.contains(expect) == true, "\(what) refuses the start: \(direct.blockers.map(\.title))")
        equal(launches.count, 0, "\(what): nothing started")
        await waitStopped(direct)
    }
    clear(direct)
    jar(direct.paths.plugins, "MadeUpFarm.jar")
    try? fm.removeItem(at: update)
    try? fm.createSymbolicLink(at: update, withDestinationURL: outsidePlugins)
    await direct.refreshPlugins()
    launches = []
    await direct.start()
    check(direct.blockers.first?.title.hasPrefix("The plugin update folder in the test copy leads outside the copy") == true,
          "an update folder that's a link outside refuses the start: \(direct.blockers.map(\.title))")
    equal(launches.count, 0, "and nothing started")
    equal(names(outsidePlugins), ["DiscordSRV.jar"], "and nothing outside the copy was renamed")
    await waitStopped(direct)
    try? fm.removeItem(at: update)

    let savedPlugins = direct.paths.root.appendingPathComponent("plugins-saved", isDirectory: true)
    try? fm.moveItem(at: direct.paths.plugins, to: savedPlugins)
    try? fm.createSymbolicLink(at: direct.paths.plugins, withDestinationURL: outsidePlugins)
    await direct.refreshPlugins()
    launches = []
    await direct.start()
    check(direct.blockers.first?.title.hasPrefix("The plugins folder in the test copy leads outside the copy") == true,
          "a plugins folder that's a link outside refuses the start: \(direct.blockers.map(\.title))")
    equal(launches.count, 0, "and nothing started")
    equal(names(outsidePlugins), ["DiscordSRV.jar"], "and nothing outside the copy was renamed")
    await waitStopped(direct)
    try? fm.removeItem(at: direct.paths.plugins)
    try? fm.moveItem(at: savedPlugins, to: direct.paths.plugins)

    section("A copy set to start a program not named java doesn't start (K1009 re-review)")
    clear(direct)
    jar(direct.paths.plugins, "MadeUpFarm.jar")
    let notJava = temp.appendingPathComponent("stand-in/madeup-tool")
    try? fm.copyItem(at: java, to: notJava)
    direct.profile.launch.javaPath = notJava.path
    await direct.refreshPlugins()
    launches = []
    await direct.start()
    check(direct.blockers.first?.title.contains("isn't a program named java") == true, "it refuses the start: \(direct.blockers.map(\.title))")
    equal(launches.count, 0, "and nothing started")
    await waitStopped(direct)
    direct.profile.launch.javaPath = java.path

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
