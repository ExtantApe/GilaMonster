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
    equal(CopyLaunchGuard.optionValue(["w", "world", "level-name"], in: { var l = LaunchConfig(); l.serverArgs = "--world a -w b --level-name=c"; return l }(), root: inside), "c",
          "the start command's last world option wins, in any of its forms")

    section("Options are read the way the cleaner reads them, and -Xlog file names are checked (K1009 third review)")
    // A value that looks like another option goes with its option, so it can't hide the world folder.
    let hidden = server("--server-name -W --log-append x")
    check(hidden.removed.contains("--server-name -W"), "an option whose value looks like another option is left out: \(hidden.removed)")
    equal(CopyLaunchGuard.optionValue(["W", "universe", "world-dir", "world-container"],
                                      in: { var l = LaunchConfig(); l.serverArgs = "--server-name -W --log-append x"; return l }(), root: inside), nil,
          "and the world folder isn't read out of it")
    equal(CopyLaunchGuard.optionValue(["b", "bukkit-settings"],
                                      in: { var l = LaunchConfig(); l.serverArgs = "--server-name -b /made-up/bukkit.yml"; return l }(), root: inside), nil,
          "nor the bukkit.yml path")
    // Single quotes keep the double quotes in the argument, as the review wrote them.
    for arg in ["-Xlog:gc:file=\"/made-up/real/world/level.dat\"", "-Xlog:gc:\"../made-up-real/x\"", "-Xlog:gc:file=\"logs/gc.log\""] {
        equal(jvm("'\(arg)'").removed, [arg], "java \(arg): a quoted log file name is left out")
    }
    let logLink = inside.appendingPathComponent("log-link")
    try? fm.createSymbolicLink(at: logLink, withDestinationURL: temp.appendingPathComponent("made-up-elsewhere", isDirectory: true))
    equal(jvm("-Xlog:gc:file=log-link/new.log").removed, ["-Xlog:gc:file=log-link/new.log"], "a log file through a link that leaves the copy is left out")
    equal(jvm("-Xlog:gc:log-link/new.log").removed, ["-Xlog:gc:log-link/new.log"], "with or without file=")
    equal(jvm("-Xlog:gc:stdout").removed, [], "a log to the console is kept")
    equal(jvm("-Xlog:gc*:file=logs/gc.log:time").removed, [], "a log file inside the copy is kept")

    section("Paths are followed one part at a time (K1009 third review)")
    equal(ServerController.staysInside("log-link/new-folder/new.txt", base: inside, root: inside), false,
          "a path that doesn't exist yet, under a link that leaves the copy, is outside")
    try? fm.createSymbolicLink(at: inside.appendingPathComponent("dangling"), withDestinationURL: temp.appendingPathComponent("made-up-missing/x"))
    equal(ServerController.staysInside("dangling", base: inside, root: inside), false, "a link to nothing is refused")
    equal(ServerController.staysInside("dangling/new.txt", base: inside, root: inside), false, "and so is a path under it")
    try? fm.createSymbolicLink(at: inside.appendingPathComponent("dangling-in"), withDestinationURL: inside.appendingPathComponent("made-up-missing-inside"))
    equal(ServerController.staysInside("dangling-in", base: inside, root: inside), false, "a link to nothing is refused even when it names a place inside")
    equal(ServerController.staysInside("dangling-in/new.txt", base: inside, root: inside), false, "and so is a path under that one")
    equal(ServerController.staysInside("new-folder/new.txt", base: inside, root: inside), true, "a new path inside the copy is inside")
    let privateInside = URL(fileURLWithPath: PathWalk.real(inside.path) ?? inside.path, isDirectory: true)
    equal(ServerController.resolvesInside(privateInside.appendingPathComponent("x"), root: inside), true,
          "the copy's own path written through /private is inside")
    equal(ServerController.resolvesInside(inside.appendingPathComponent("x"), root: privateInside), true, "and the other way round")
    equal(jvm("-Duser.timezone=log-link/x").removed, ["-Duser.timezone=log-link/x"], "a known -D whose value is a path through a link that leaves the copy is left out")
    equal(jvm("-Duser.timezone=America/Phoenix").removed, [], "and one that stays inside is kept")

    section("A copy's jar must be a jar inside the copy (K1009 third review)")
    equal(ServerController.copyJarProblem("paper.jar", root: inside), nil, "a jar in the copy is fine")
    for name in ["-version", "../made-up-other.jar", "/made-up/paper.jar", "plugins/x.jar", "log-link"] {
        check(ServerController.copyJarProblem(name, root: inside)?.contains("isn't a jar inside the copy") == true, "jar \(name) refuses")
    }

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
    let afterBackslash = try? JavaProperties.pinned("a=1\\\n", key: "server-ip", value: "127.0.0.1")
    equal(afterBackslash.flatMap { try? JavaProperties.value("server-ip", in: $0) }, "127.0.0.1",
          "a pin after a last line ending in a backslash is still read as its own line")
    equal(afterBackslash.flatMap { try? JavaProperties.value("a", in: $0) }, "1", "and the line before it keeps its value")

    section("bukkit.yml settings are read, or refused when GilaMonster can't be sure (K1009 re-review)")
    func bukkit(_ text: String) -> String {
        do { return try BukkitSettings.value(of: "update-folder", in: text) ?? "unset" } catch let e as BukkitSettings.Ambiguous { return "refused: \(e.why)" } catch { return "error" }
    }
    equal(bukkit("settings:\n  update-folder: waiting\n"), "waiting", "the plain form is read")
    // A quoted key was read until the fifth review, which refuses every quoted key.
    check(bukkit("settings:\n  \"update-folder\": /made-up/x\n").hasPrefix("refused: "), "a quoted key refuses (K1009 fifth review)")
    check(bukkit("settings:\n  'update-folder': '../x' # note\n").hasPrefix("refused: "), "with single quotes too")
    equal(bukkit("settings:\n  update-folder: '../x' # note\n"), "../x", "a single-quoted value with a comment is read")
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
        // The third review: forms SnakeYAML reads differently from a line reader.
        ("settings:\n  \"update\\x2dfolder\": \"../../real/plugins\"\n", "an escaped key"),
        ("settings:\n  \"world\\x2dcontainer\": \"../../real\"\n", "an escaped world-container key"),
        ("\"setting\\x73\":\n  update-folder: ../../real/plugins\n", "an escaped section name"),
        ("settings:\n  world-container: worlds\n    /../../real\n", "a plain value carried on to the next line"),
        ("settings:\n  update-folder: up\n    /../../real\n", "an update folder carried on to the next line"),
        ("settings:\n  update-folder: \"up\n    date\"\n", "a quoted value carried on to the next line"),
        ("settings:\n\tupdate-folder: x\n", "a tab indent"),
        ("settings:\n  update-folder: x\n settings-two: y\n", "a line at another indent"),
    ] {
        check(bukkit(text).hasPrefix("refused: "), "\(what) refuses: \(bukkit(text))")
    }
    func worldContainer(_ text: String) -> String {
        do { return try BukkitSettings.value(of: "world-container", in: text) ?? "unset" } catch let e as BukkitSettings.Ambiguous { return "refused: \(e.why)" } catch { return "error" }
    }
    check(worldContainer("settings:\n  \"world\\x2dcontainer\": \"../../real\"\n").hasPrefix("refused: "), "an escaped world-container key refuses when world-container is asked for")
    check(worldContainer("settings:\n  world-container: worlds\n    /../../real\n").hasPrefix("refused: "), "a carried-on world-container refuses")
    // A tab before a comment and a byte-order mark were read until the fifth review, which refuses both.
    check(bukkit("settings:\n  update-folder: waiting\t# a note\n").hasPrefix("refused: "), "a tab before a comment refuses (K1009 fifth review)")
    equal(bukkit("settings: # the main settings\n  update-folder: waiting\n"), "waiting", "a comment after settings: is fine")
    check(bukkit("\u{FEFF}settings:\n  update-folder: waiting\n").hasPrefix("refused: "), "a leading byte-order mark refuses (K1009 fifth review)")

    section("A copy's bukkit.yml is rewritten with its folders pinned (K1009 third review)")
    func pin(_ text: String, _ wc: String?) -> String? { (try? BukkitSettings.parse(text)).map { BukkitSettings.pinned($0, worldContainer: wc) } }
    let pinnedOnce = pin("settings:\n  allow-end: true\n  update-folder: ../../made-up-elsewhere\n  world-container: old\nother:\n  x: 1\n", "worlds")
    equal(pinnedOnce.flatMap { try? BukkitSettings.value(of: "update-folder", in: $0) }, "update", "update-folder is pinned to update")
    equal(pinnedOnce.flatMap { try? BukkitSettings.value(of: "world-container", in: $0) }, "worlds", "world-container is written as checked")
    equal(pinnedOnce.flatMap { try? BukkitSettings.value(of: "allow-end", in: $0) }, "true", "other settings are kept")
    check(pinnedOnce?.contains("other:\n  x: 1") == true, "and so are other sections")
    equal(pinnedOnce.flatMap { pin($0, "worlds") }, pinnedOnce, "pinning twice changes nothing")
    let pinnedEmpty = pin("other:\n  x: 1\n", nil)
    equal(pinnedEmpty.flatMap { try? BukkitSettings.value(of: "update-folder", in: $0) }, "update", "a file without settings gets a settings section")
    check(pinnedEmpty?.contains("world-container") == false, "and no world-container")
    // `{}` is an empty map: it's rewritten as a plain settings section, without the braces.
    equal(pin("# made-up\n{}\n", nil), "# made-up\n\nsettings:\n  update-folder: update\n", "a file that is only {} gets a settings section in its place")
    check((try? BukkitSettings.parse("{}\nsettings:\n  a: 1\n")) == nil, "but {} with anything else is still refused")
    equal(pin("settings:\n  world-container: x\n", "it's here")
            .flatMap { try? BukkitSettings.value(of: "world-container", in: $0) }, "it's here", "a quote in world-container is written safely")

    section("Dotted keys, nested settings and quotes in plain values (K1009 fourth review)")
    // Paper splits a key at its dots, so each of these would set settings.update-folder or settings.world-container.
    for (text, what) in [
        ("settings.update-folder: ../made-up-outside\n", "a dotted update-folder at the top"),
        ("settings.world-container: /made-up/real\n", "a dotted world-container at the top"),
        ("'settings.world-container': /made-up/real\n", "a single-quoted dotted key at the top"),
        ("\"settings.world-container\": /made-up/real\n", "a double-quoted dotted key at the top"),
        ("settings:\n  allow-end: true\nsettings.update-folder: ../x\n", "a dotted key at the top after settings"),
        ("other.thing: 1\n", "any dotted key at the top"),
        ("settings:\n  update.folder: x\n", "a dotted key under settings"),
        ("settings:\n  'a.b': x\n", "a quoted dotted key under settings"),
        ("settings:\n  spawn-limits:\n    a.b: 1\n", "a dotted key inside a settings section"),
        ("settings:\n  spawn-limits:\n    - a.b: 1\n", "a dotted key in a list inside settings"),
        ("settings:\n  allow-end: true\n    monsters: 70\n", "a deeper line after a setting with a value"),
        ("settings:\n  spawn-limits:\n    monsters\n", "a deeper line that isn't a key or a list item"),
        ("settings:\n  spawn-limits:\n    - |\n      x\n", "a block value in a settings list"),
        ("settings:\n  allow-end: true\n  - x\n", "a list item after a setting with a value"),
        ("other:\n  - - {a: 1,\n    b: 2}\n", "a flow map after two dashes in another section"),
        ("settings:\n  shutdown-message: 'unclosed\n", "a value that starts with a quote it doesn't close"),
        ("settings:\n  shutdown-message: \"unclosed\n", "the same with a double quote"),
        ("settings:\n  update-folder:\n    - /made-up/real\n", "an update folder written as a list"),
        ("settings:\n  update-folder: # nothing\n", "an update folder with only a comment"),
    ] {
        check(bukkit(text).hasPrefix("refused: "), "\(what) refuses: \(bukkit(text))")
    }
    check(worldContainer("settings:\n  world-container:\n    a: /made-up/real\n").hasPrefix("refused: "), "a world-container written as a section refuses")
    check(worldContainer("settings:\n  world-container:\n").hasPrefix("refused: "), "and one with no value")
    func setting(_ key: String, _ text: String) -> String {
        do { return try BukkitSettings.value(of: key, in: text) ?? "unset" } catch let e as BukkitSettings.Ambiguous { return "refused: \(e.why)" } catch { return "error" }
    }
    equal(setting("shutdown-message", "settings:\n  shutdown-message: Server's closed\n"), "Server's closed", "a quote inside a plain value is read as part of it")
    equal(setting("shutdown-message", "settings:\n  shutdown-message: Say \"bye\" # note\n"), "Say \"bye\"", "and a double quote too")
    let nested = "settings:\n  allow-end: true\n  spawn-limits:\n    monsters: 70\n    animals: 10\n  aliases:\n  - made-up\n  update-folder: waiting\nother:\n  x: 1\n"
    equal(setting("update-folder", nested), "waiting", "a settings section with a section and a list in it is read")
    let pinnedNested = (try? BukkitSettings.parse(nested)).map { BukkitSettings.pinned($0, pins: [("spawn-limits", "none"), ("update-folder", "update")]) }
    equal(pinnedNested, "settings:\n  spawn-limits: none\n  update-folder: update\n  allow-end: true\n  aliases:\n  - made-up\nother:\n  x: 1\n",
          "pinning a setting written as a section drops the lines under it too, and keeps the rest")
    // A spigot.yml laid out the way Paper writes it reads, and pins.
    let spigot = """
    settings:
      debug: false
      restart-on-crash: true
      restart-script: ./start.sh
      attribute:
        maxHealth:
          max: 1024.0
    messages:
      unknown-command: Unknown command. Type "/help" for help.
      outdated-server: Outdated server! I'm still on {0}
    advancements:
      disabled:
      - minecraft:story/disabled
    config-version: 12

    """
    let spigotPinned = (try? BukkitSettings.parse(spigot)).map {
        BukkitSettings.pinned($0, pins: [("restart-on-crash", "false"), ("restart-script", ServerController.noRestartScript)])
    }
    equal(spigotPinned.flatMap { try? BukkitSettings.value(of: "restart-on-crash", in: $0) }, "false", "a spigot.yml as Paper writes it pins restart-on-crash off")
    equal(spigotPinned.flatMap { try? BukkitSettings.value(of: "restart-script", in: $0) }, ServerController.noRestartScript, "and the restart script to one that can't exist")
    check(spigotPinned?.contains("    maxHealth:\n      max: 1024.0") == true && spigotPinned?.contains("- minecraft:story/disabled") == true, "and keeps the rest")

    section("Settings files refuse anything SnakeYAML might read differently, naming the line (K1009 fifth review)")
    // Each would let SnakeYAML read spigot.yml or bukkit.yml with its pins under another key, or not at all, so
    // Spigot falls back to its defaults (a restart script on a crash). The number is the line that must be named.
    let proven = "messages:\n  ? ['x\nsettings:\n  restart-on-crash: true\nzz: y']\n  : v\n"
    for (text, line, found, what) in [
        ("\u{00A0}settings:\n  restart-on-crash: false\n", 1, "U+00A0", "a no-break space before settings"),
        ("settings\u{00A0}:\n  restart-on-crash: false\n", 1, "U+00A0", "a no-break space after settings"),
        ("\u{3000}settings:\n  restart-on-crash: false\n", 1, "U+3000", "an ideographic space before settings"),
        ("settings\u{3000}:\n  restart-on-crash: false\n", 1, "U+3000", "an ideographic space after settings"),
        ("settings:\n\u{00A0} restart-on-crash: false\n", 2, "U+00A0", "a no-break space in a settings indent"),
        ("settings:\n  restart-on-crash\u{00A0}: false\n", 2, "U+00A0", "a no-break space after a setting's key"),
        ("settings:\n  restart-on-crash: false\n# caf\u{00E9}\n", 3, "U+00E9", "a non-ASCII letter in a comment"),
        ("settings:\n  a: 1\u{0085}b: 2\n", 2, "U+0085", "a NEL"),
        ("settings:\n  a: 1\u{2028}b: 2\n", 2, "U+2028", "a line separator"),
        ("settings:\n  a: 1\u{2029}b: 2\n", 2, "U+2029", "a paragraph separator"),
        ("\u{FEFF}settings:\n  a: 1\n", 1, "byte-order mark", "a byte-order mark"),
        ("settings:\n  restart\u{200B}-on-crash: false\n", 2, "U+200B", "a zero-width space in a key"),
        ("settings:\n  a.\u{200D}b: 1\n", 2, "U+200D", "a dot joined to a zero-width joiner"),
        ("settings:\n  \u{0600}.b: 1\n", 2, "U+0600", "a dot after an Arabic number mark"),
        ("settings:\n  a: 1\u{7}\n", 2, "U+0007", "a control character"),
        ("settings:\n\trestart-on-crash: false\n", 2, "a tab", "a tab indent"),
        ("settings:\n  restart-on-crash: false\t# note\n", 2, "a tab", "a tab before a comment"),
        ("messages:\n  restart: a\tb\n", 2, "a tab", "a tab inside a value in another section"),
        (proven, 2, "complex key", "a ? ['x quote running into settings (the proven file)"),
        ("messages:\n  - ? ['x\nsettings:\n  restart-on-crash: true\nzz: y']\n  : v\n", 2, "complex key", "the same after a list dash"),
        ("messages:\n  - ? ['x\nsettings:\n  restart-on-crash: true\nzz: y']\n    : v\n", 2, "complex key", "with : v deeper"),
        ("messages:\n  - - ? x\n", 2, "complex key", "a complex key after two dashes"),
        ("messages:\n  ?\n", 2, "complex key", "a bare ?"),
        ("messages:\n  : v\n", 2, "complex key", "a bare : value line"),
        ("messages:\n  - : v\n", 2, "complex key", "a : value line after a dash"),
        ("messages:\n  a: ['x\nsettings:\n  restart-on-crash: true\n", 2, "flow", "a flow list opened in a value"),
        ("messages:\n  a: {b: 1}\n", 2, "flow", "a flow map value"),
        ("messages:\n  a: [1, 2]\n", 2, "flow", "a closed flow list value"),
        ("messages:\n  - [x]\n", 2, "flow", "a flow list item"),
        ("messages:\n  - {a: 1}\n", 2, "flow", "a flow map item"),
        ("messages:\n  a: ]x\n", 2, "flow", "a closing bracket at the start of a value"),
        ("settings:\n  restart-script: {}\n", 2, "flow", "an empty map as a setting's value"),
        ("'settings':\n  restart-on-crash: false\n", 1, "quotes", "a single-quoted settings key"),
        ("\"settings\":\n  restart-on-crash: false\n", 1, "quotes", "a double-quoted settings key"),
        ("settings:\n  'restart-on-crash': false\n", 2, "quotes", "a quoted setting key"),
        ("messages:\n  'a': b\n", 2, "quotes", "a quoted key in another section"),
        ("messages:\n  - \"a\": b\n", 2, "quotes", "a quoted key in a list"),
        ("settings:\n  restart-script: &a ./start.sh\n", 2, "anchors", "an anchor"),
        ("messages:\n  a: *a\n", 2, "anchors", "an alias"),
        ("messages:\n  a: !!str x\n", 2, "anchors", "a tag"),
        ("messages:\n  - &a x\n", 2, "anchors", "an anchor on a list item"),
        ("---\nsettings:\n  a: 1\n", 1, "document", "a document start"),
        ("settings:\n  a: 1\n...\n", 3, "document", "a document end"),
        ("%YAML 1.1\nsettings:\n  a: 1\n", 1, "directive", "a directive"),
        ("messages:\n  a: |\n    settings:\n", 2, "block", "a block value in another section"),
        ("messages:\n  a: b: c\n", 2, "colon", "a second key on one line in another section"),
        ("messages:\n  a: b:\n", 2, "colon", "a value ending in a colon"),
        ("messages:\n  a: - b\n", 2, "specially", "a list dash after a key"),
        ("messages:\n  a: @b\n", 2, "specially", "a reserved @ at the start of a value"),
    ] {
        let got = setting("restart-on-crash", text)
        check(got.hasPrefix("refused: ") && got.contains("line \(line)") && got.contains(found), "\(what) refuses at line \(line), naming \(found): \(got)")
    }
    // What stays readable: brackets and quotes inside a value, an empty map or list on its own, the default '@'.
    for (text, value, what) in [
        ("messages:\n  restart: Use [brackets] {and braces}\nsettings:\n  restart-on-crash: false\n", "false", "brackets inside a plain value"),
        ("commands:\n  spam-exclusions:\n  - '@'\n  - \"[x]\"\nsettings:\n  restart-on-crash: false\n", "false", "quoted list items holding @ and brackets"),
        ("stats:\n  forced-stats: {}\n  none: [] # empty\nsettings:\n  restart-on-crash: false\n", "false", "an empty map and an empty list"),
        ("messages:\n  q: Why? Because: no\nsettings:\n  restart-on-crash: false\n", "refused", "a value with a colon and space still refuses"),
        ("messages:\n  q: Is it on? yes!\nsettings:\n  restart-on-crash: false\n", "false", "a ? and ! inside a value"),
        ("settings:\n  restart-on-crash: false\n  moved-wrongly-threshold: -0.0625\n", "false", "a negative number"),
    ] {
        let got = setting("restart-on-crash", text)
        if value == "refused" { check(got.hasPrefix("refused: "), "\(what): \(got)") } else { equal(got, value, "\(what) is read") }
    }
    // Default-shaped files, laid out the way Paper writes them, read and pin with nothing refused.
    for (name, text, keys) in [("bukkit.yml", defaultShapedBukkit, ["update-folder", "world-container"]), ("spigot.yml", defaultShapedSpigot, ["restart-on-crash", "restart-script"])] {
        var why = "read"
        do { _ = try BukkitSettings.parse(text) } catch let e as BukkitSettings.Ambiguous { why = e.why } catch { why = "error" }
        equal(why, "read", "a default-shaped \(name) is read")
        let pins: [(key: String, line: String?)] = name == "bukkit.yml" ? [("update-folder", "update"), ("world-container", nil)]
            : [("restart-on-crash", "false"), ("restart-script", ServerController.noRestartScript)]
        let out = (try? BukkitSettings.parse(text)).map { BukkitSettings.pinned($0, pins: pins) }
        let reread = out.flatMap { try? BukkitSettings.parse($0) }
        check(reread != nil, "and the pinned \(name) reads again")
        check(keys.allSatisfy { k in (reread?.entries.filter { $0.key == k }.count ?? 9) <= 1 }, "with each pinned key at most once")
        let kept = text.split(separator: "\n").filter { line in !keys.contains { line.hasPrefix("  \($0):") } }
        check(kept.allSatisfy { out?.contains($0) == true }, "and every other line of \(name) kept")
    }

    section("Option files named with @ are kept out of a copy (K1009 fourth review)")
    for args in ["--add-modules @/made-up/opts.txt", "--add-modules=@/made-up/opts.txt", "--add-opens @made-up-opts", "--add-exports=@made-up-opts", "@/made-up/opts.txt"] {
        let r = jvm(args)
        equal(r.kept, [], "java \(args): nothing kept")
        check(!r.removed.isEmpty && r.removed.allSatisfy { $0.contains("@") }, "java \(args): left out: \(r.removed)")
    }
    equal(jvm("--add-modules jdk.incubator.vector").removed, [], "a plain module name is still kept")
    for args in ["--server-name @made-up", "--server-name=@made-up", "-b @bukkit.yml"] {
        check(server(args).kept.isEmpty, "paper \(args): left out: \(server(args).removed)")
    }
    for args in ["--log-pattern %h/made-up.log", "--log-pattern=%t/made-up.log", "--log-pattern %T/x.log"] {
        check(server(args).kept.isEmpty, "paper \(args): a log pattern naming the home or temp folder is left out")
    }
    equal(server("--log-pattern logs/made-up-%g.log").removed, [], "a log pattern inside the copy is kept")
    check(ServerController.copyJarProblem("@made-up.jar", root: inside)?.contains("isn't a jar inside the copy") == true, "a jar named with @ refuses")

    section("A copy starts without Java's option settings from the environment (K1009 re-review)")
    let base = ["JAVA_TOOL_OPTIONS": "-javaagent:/made-up/a.jar", "JDK_JAVA_OPTIONS": "-Dx=y", "_JAVA_OPTIONS": "-Dz=1", "CLASSPATH": "/made-up/lib", "HOME": "/made-up/home"]
    let copyEnv = ServerProcess.environment(base, copy: true)
    check(ServerProcess.copyDroppedEnvironment.allSatisfy { copyEnv[$0] == nil }, "a copy's Java gets none of them: \(copyEnv)")
    check(copyEnv["HOME"] == "/made-up/home" && copyEnv["TERM"] == "dumb", "and keeps the rest")
    equal(ServerProcess.environment(base, copy: false)["JAVA_TOOL_OPTIONS"], "-javaagent:/made-up/a.jar", "the real server's start is left as it was")
    let dyld = ServerProcess.environment(["DYLD_INSERT_LIBRARIES": "/made-up/x.dylib", "DYLD_LIBRARY_PATH": "/made-up/lib", "HOME": "/made-up/home"], copy: true)
    check(dyld["DYLD_INSERT_LIBRARIES"] == nil && dyld["DYLD_LIBRARY_PATH"] == nil && dyld["HOME"] == "/made-up/home", "a copy's Java gets no DYLD_ settings: \(dyld)")
    let prefixed = ServerProcess.environment(["JDK_AOT_VM_OPTIONS": "-javaagent:/made-up/a.jar", "JAVA_HOME": "/made-up/jdk", "JDK_MADE_UP": "x",
                                              "_JAVA_MADE_UP": "x", "java_options": "x", "MADEUP_JAVA_OPTIONS": "kept", "HOME": "/made-up/home"], copy: true)
    equal(prefixed.keys.filter { $0 != "TERM" }.sorted(), ["HOME", "MADEUP_JAVA_OPTIONS"], "a copy's Java gets no JAVA_, _JAVA_ or JDK_ variable, in any case")
    equal(ServerProcess.environment(["JDK_AOT_VM_OPTIONS": "x"], copy: false)["JDK_AOT_VM_OPTIONS"], "x", "the real server's start keeps them")

    section("A copy's server.properties has no chat filter service (K1009 fourth review)")
    let propsCopy = ServerPaths(root: inside)
    write("server-port=25565\ntext-filtering-config={\"apiServer\":\"https://made-up.example\"}\n", propsCopy.properties)
    try? ServerController.pinCopyAddress(propsCopy)
    let pinnedProps = try? String(contentsOf: propsCopy.properties, encoding: .utf8)
    equal(pinnedProps.flatMap { try? JavaProperties.value("text-filtering-config", in: $0) }, "", "text-filtering-config is cleared")
    equal(pinnedProps.flatMap { try? JavaProperties.value("server-ip", in: $0) }, "127.0.0.1", "and server-ip pinned")
    let propsDate = (try? fm.attributesOfItem(atPath: propsCopy.properties.path))?[.modificationDate] as? Date
    chmod(propsCopy.properties.path, 0o444)
    var secondPin: Error?
    do { try ServerController.pinCopyAddress(propsCopy) } catch { secondPin = error }
    chmod(propsCopy.properties.path, 0o644)
    check(secondPin == nil, "pinning again writes nothing, so a read-only file that's already pinned is fine: \(String(describing: secondPin))")
    equal((try? fm.attributesOfItem(atPath: propsCopy.properties.path))?[.modificationDate] as? Date, propsDate, "and the file is untouched")
    try? fm.removeItem(at: propsCopy.properties)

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
    // Since the third review the copy's bukkit.yml is rewritten with update-folder pinned, so this one starts.
    equal(direct.blockers.map(\.title), [], "an update folder outside the plugins folder is pinned back inside, and the copy starts")
    equal(launches.count, 1, "once")
    equal((try? String(contentsOf: direct.paths.root.appendingPathComponent("bukkit.yml"), encoding: .utf8)).flatMap { try? BukkitSettings.value(of: "update-folder", in: $0) },
          "update", "its bukkit.yml now says update-folder: update")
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
    equal(direct.blockers.map(\.title), [], "a renamed update folder inside plugins starts")
    equal((try? String(contentsOf: direct.paths.root.appendingPathComponent("bukkit.yml"), encoding: .utf8)).flatMap { try? BukkitSettings.value(of: "update-folder", in: $0) },
          "update", "with update-folder pinned back to update, so Paper never reads the renamed folder")
    equal(names(renamed), ["DiscordSRV.jar"], "and what's in the renamed folder is left as it was")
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

    section("A marked copy opened again from disk gets every copy check (K1009 third review)")
    let copiesFolder = temp.appendingPathComponent("servers/\(DrillCopies.usualFolderName)", isDirectory: true)
    let markedTrial = copiesFolder.appendingPathComponent(TrialCopies.newName(TrialCopies.trialPrefix, forServer: URL(fileURLWithPath: "/made-up/survival")), isDirectory: true)
    let unmarkedTrial = copiesFolder.appendingPathComponent(TrialCopies.newName(TrialCopies.trialPrefix, forServer: URL(fileURLWithPath: "/made-up/creative")), isDirectory: true)
    for folder in [markedTrial, unmarkedTrial] {
        try? FileOps.ensureDir(folder)
        try? JSONStore.save(ServerProfile(), to: ServerPaths(root: folder).profile)
    }
    write("", TrialCopies.markURL(markedTrial))
    equal(ServerController.open(root: markedTrial)?.isTrialCopy, true, "a marked test copy is opened as a copy")
    equal(ServerController.open(root: unmarkedTrial)?.isTrialCopy, false, "a folder without the mark isn't")
    try? fm.removeItem(at: copiesFolder)

    section("A copy's recommended flags and jar go through the same checks (K1009 third review)")
    let savedPreset = direct.profile.launch.preset, savedFlags = direct.profile.software.recommendedFlags, savedJar = direct.profile.software.jarName
    clear(direct)
    jar(direct.paths.plugins, "MadeUpFarm.jar")
    direct.profile.launch.preset = .recommended
    direct.profile.software.recommendedFlags = ["-XX:+UseG1GC", "-javaagent:/made-up/agent.jar"]
    await direct.refreshPlugins()
    launches = []
    await direct.start()
    check(direct.blockers.first?.title.contains("-javaagent:/made-up/agent.jar") == true, "a recommended flag the allow-list leaves out refuses the start: \(direct.blockers.map(\.title))")
    equal(launches.count, 0, "and nothing started")
    await waitStopped(direct)
    direct.profile.software.recommendedFlags = savedFlags
    direct.profile.launch.preset = savedPreset
    // Each file is there, so the missing-jar check passes and this check is the one that refuses.
    for name in ["-version", "../made-up-other.jar"] {
        clear(direct)
        jar(direct.paths.plugins, "MadeUpFarm.jar")
        write("made up\n", direct.paths.root.appendingPathComponent(name))
        direct.profile.software.jarName = name
        await direct.refreshPlugins()
        launches = []
        await direct.start()
        check(direct.blockers.first?.title.contains("isn't a jar inside the copy") == true, "a jar named \(name) refuses the start: \(direct.blockers.map(\.title))")
        equal(launches.count, 0, "\(name): nothing started")
        await waitStopped(direct)
        try? fm.removeItem(at: direct.paths.root.appendingPathComponent(name))
    }
    direct.profile.software.jarName = savedJar

    section("A bukkit.yml that can't be checked is left as it was (K1009 third review)")
    clear(direct)
    jar(direct.paths.plugins, "MadeUpFarm.jar")
    let refusedText = "settings:\n  world-container: worlds\n    /../../made-up-real\n"
    write(refusedText, direct.paths.root.appendingPathComponent("bukkit.yml"))
    await direct.refreshPlugins()
    launches = []
    await direct.start()
    check(direct.blockers.first?.title.contains("can't be checked, because") == true, "it refuses the start: \(direct.blockers.map(\.title))")
    equal(try? String(contentsOf: direct.paths.root.appendingPathComponent("bukkit.yml"), encoding: .utf8), refusedText, "and the file is untouched")
    await waitStopped(direct)
    try? fm.removeItem(at: direct.paths.root.appendingPathComponent("bukkit.yml"))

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
        (properties, "settings: {world-container: /made-up}\n", "", "can't be checked, because", "a world-container GilaMonster can't read"),
        (properties, "settings:\n  world-container: worlds\n    /../../made-up-real-worlds\n", "", "can't be checked, because", "a world-container carried onto the next line"),
        (properties, "settings:\n  \"world\\x2dcontainer\": \"../made-up-real-worlds\"\n", "", "can't be checked, because", "an escaped world-container key"),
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
        ("settings: {update-folder: ../../made-up-real-plugins}\n", "can't be checked, because its settings section is written on one line", "flow style"),
        ("settings:\n  {update-folder: ../../made-up-real-plugins}\n", "can't be checked, because", "the key in braces"),
        // The third review's three forms that SnakeYAML reads differently from a line reader.
        ("settings:\n  \"update\\x2dfolder\": \"../../made-up-real-plugins\"\n", "can't be checked, because", "an escaped key"),
        ("\"setting\\x73\":\n  update-folder: ../../made-up-real-plugins\n", "can't be checked, because", "an escaped section name"),
        ("settings:\n  update-folder: up\n    /../../made-up-real-plugins\n", "can't be checked, because", "a value carried onto the next line"),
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

    section("A copy's settings with dotted keys refuse, and spigot.yml never runs a restart script (K1009 fourth review)")
    let spigotFile = direct.paths.root.appendingPathComponent("spigot.yml")
    let startScript = direct.paths.root.appendingPathComponent("start.sh")
    for (bukkitText, what) in [
        ("settings.update-folder: ../made-up-outside\n", "a dotted update-folder at the top of bukkit.yml"),
        ("settings.world-container: /made-up/real\n", "a dotted world-container at the top of bukkit.yml"),
        ("'settings.world-container': /made-up/real\n", "a quoted dotted key at the top of bukkit.yml"),
        ("settings:\n  world-container:\n    a: /made-up/real\n", "a world-container written as a section"),
        ("\u{00A0}settings:\n  update-folder: ../made-up-outside\n", "a no-break space before settings in bukkit.yml"),
        ("settings\u{3000}:\n  update-folder: ../made-up-outside\n", "an ideographic space after settings in bukkit.yml"),
    ] {
        clear(direct)
        jar(direct.paths.plugins, "MadeUpFarm.jar")
        write(bukkitText, direct.paths.root.appendingPathComponent("bukkit.yml"))
        await direct.refreshPlugins()
        launches = []
        await direct.start()
        check(direct.blockers.first?.title.contains("can't be") == true, "\(what) refuses the start: \(direct.blockers.map(\.title))")
        equal(launches.count, 0, "\(what): nothing started")
        equal(try? String(contentsOf: direct.paths.root.appendingPathComponent("bukkit.yml"), encoding: .utf8), bukkitText, "\(what): the file is untouched")
        await waitStopped(direct)
    }
    func spigotValue(_ key: String, _ file: URL) -> String? { (try? String(contentsOf: file, encoding: .utf8)).flatMap { try? BukkitSettings.value(of: key, in: $0) } }

    clear(direct)
    jar(direct.paths.plugins, "MadeUpFarm.jar")
    let scriptText = "#!/bin/sh\necho made-up restart\n"
    write(scriptText, startScript)
    chmod(startScript.path, 0o755)
    write("settings:\n  restart-on-crash: true\n  restart-script: \(startScript.path)\n  timeout-time: 60\nmessages:\n  restart: Server's restarting\n", spigotFile)
    await direct.refreshPlugins()
    launches = []
    await direct.start()
    equal(direct.blockers.map(\.title), [], "a copy whose spigot.yml runs its start.sh on a crash starts")
    equal(launches.count, 1, "once")
    equal(spigotValue("restart-on-crash", spigotFile), "false", "with restart-on-crash pinned off")
    equal(spigotValue("restart-script", spigotFile), ServerController.noRestartScript, "and the restart script pinned to one that can't exist")
    check(!FileOps.exists(direct.paths.root.appendingPathComponent(ServerController.noRestartScript)), "which doesn't")
    equal(spigotValue("timeout-time", spigotFile), "60", "other settings are kept")
    equal(try? String(contentsOf: startScript, encoding: .utf8), scriptText, "and start.sh is untouched")
    await waitStopped(direct)

    clear(direct)
    jar(direct.paths.plugins, "MadeUpFarm.jar")
    try? fm.removeItem(at: spigotFile)
    await direct.refreshPlugins()
    launches = []
    await direct.start()
    equal(direct.blockers.map(\.title), [], "a copy without spigot.yml starts")
    equal(spigotValue("restart-on-crash", spigotFile), "false", "and gets one with restart-on-crash off")
    equal(spigotValue("restart-script", spigotFile), ServerController.noRestartScript, "and the restart script pinned")
    await waitStopped(direct)

    clear(direct)
    jar(direct.paths.plugins, "MadeUpFarm.jar")
    let customSpigot = direct.paths.root.appendingPathComponent("made-up-spigot.yml")
    write("settings:\n  restart-on-crash: true\n  restart-script: ./start.sh\n", customSpigot)
    direct.profile.launch.serverArgs = "-S made-up-spigot.yml"
    await direct.refreshPlugins()
    launches = []
    await direct.start()
    equal(direct.blockers.map(\.title), [], "a copy started with -S starts")
    equal(spigotValue("restart-on-crash", customSpigot), "false", "with the spigot file it names pinned")
    equal(spigotValue("restart-script", customSpigot), ServerController.noRestartScript, "restart script too")
    await waitStopped(direct)
    direct.profile.launch.serverArgs = ""
    try? fm.removeItem(at: customSpigot)

    for (spigotText, what) in [
        ("settings:\n  restart-script: ./start.sh\n  restart-script: ./start.sh\n", "a restart script set twice"),
        ("settings.restart-script: /made-up/real/start.sh\n", "a dotted restart script at the top"),
        ("settings: {restart-on-crash: true}\n", "spigot settings in flow style"),
        ("settings:\n  restart-script: ./start\n    .sh\n", "a restart script carried onto the next line"),
        // The fifth review: forms SnakeYAML reads with the pins under another key, so Spigot's defaults apply.
        ("\u{00A0}settings:\n  restart-on-crash: true\n", "a no-break space before settings"),
        ("settings\u{00A0}:\n  restart-on-crash: true\n", "a no-break space after settings"),
        ("\u{3000}settings:\n  restart-on-crash: true\n", "an ideographic space before settings"),
        ("settings\u{3000}:\n  restart-on-crash: true\n", "an ideographic space after settings"),
        ("messages:\n  ? ['x\nsettings:\n  restart-on-crash: true\nzz: y']\n  : v\n", "a ? ['x quote running into settings"),
        ("messages:\n  - ? ['x\nsettings:\n  restart-on-crash: true\nzz: y']\n  : v\n", "the same after a list dash"),
        ("'settings':\n  restart-on-crash: true\n", "a quoted settings key"),
        ("settings:\n\trestart-on-crash: true\n", "a tab"),
    ] {
        clear(direct)
        jar(direct.paths.plugins, "MadeUpFarm.jar")
        write(spigotText, spigotFile)
        await direct.refreshPlugins()
        launches = []
        await direct.start()
        check(direct.blockers.first?.title.contains("spigot.yml in the test copy can't be checked") == true && direct.blockers.first?.title.contains("line ") == true,
              "\(what) refuses the start, naming the line: \(direct.blockers.map(\.title))")
        equal(launches.count, 0, "\(what): nothing started")
        equal(try? String(contentsOf: spigotFile, encoding: .utf8), spigotText, "\(what): the file is untouched")
        await waitStopped(direct)
    }

    // A -S spigot file is held to the same rules (K1009 fifth review).
    clear(direct)
    jar(direct.paths.plugins, "MadeUpFarm.jar")
    let customBad = "settings\u{00A0}:\n  restart-on-crash: true\n"
    write(customBad, customSpigot)
    direct.profile.launch.serverArgs = "-S made-up-spigot.yml"
    await direct.refreshPlugins()
    launches = []
    await direct.start()
    check(direct.blockers.first?.title.contains("made-up-spigot.yml in the test copy can't be checked") == true && direct.blockers.first?.title.contains("U+00A0") == true,
          "a -S spigot file with a no-break space refuses the start, naming it: \(direct.blockers.map(\.title))")
    equal(launches.count, 0, "and nothing started")
    equal(try? String(contentsOf: customSpigot, encoding: .utf8), customBad, "and the file is untouched")
    await waitStopped(direct)
    direct.profile.launch.serverArgs = ""
    try? fm.removeItem(at: customSpigot)

    // Default-shaped bukkit.yml and spigot.yml start, pinned (K1009 fifth review).
    clear(direct)
    jar(direct.paths.plugins, "MadeUpFarm.jar")
    let bukkitFile = direct.paths.root.appendingPathComponent("bukkit.yml")
    write(defaultShapedBukkit, bukkitFile)
    write(defaultShapedSpigot, spigotFile)
    await direct.refreshPlugins()
    launches = []
    await direct.start()
    equal(direct.blockers.map(\.title), [], "a copy with default-shaped bukkit.yml and spigot.yml starts")
    equal(launches.count, 1, "once")
    equal(spigotValue("restart-on-crash", spigotFile), "false", "with restart-on-crash pinned off")
    equal(spigotValue("restart-script", spigotFile), ServerController.noRestartScript, "and the restart script pinned")
    equal(spigotValue("update-folder", bukkitFile), "update", "and update-folder pinned")
    check((try? String(contentsOf: spigotFile, encoding: .utf8))?.contains("  forced-stats: {}\n") == true, "and the rest of spigot.yml kept")
    await waitStopped(direct)
    try? fm.removeItem(at: bukkitFile)
    try? fm.removeItem(at: spigotFile)

    // A file that can't be written refuses the start; one already pinned that can't be written is read back and starts.
    clear(direct)
    jar(direct.paths.plugins, "MadeUpFarm.jar")
    write("settings:\n  restart-on-crash: true\n", spigotFile)
    chmod(direct.paths.root.path, 0o555)
    await direct.refreshPlugins()
    launches = []
    await direct.start()
    chmod(direct.paths.root.path, 0o755)
    check(direct.blockers.first.map { $0.title.contains("couldn't be rewritten") || $0.title.contains("couldn't") } == true,
          "a spigot.yml that can't be rewritten refuses the start: \(direct.blockers.map(\.title))")
    equal(launches.count, 0, "and nothing started")
    await waitStopped(direct)

    // Read back: a pin whose written line doesn't read back as one plain setting is caught by reading what's on disk.
    clear(direct)
    try? fm.removeItem(at: spigotFile)
    var readBack: String?
    do {
        try ServerController.pinSettingsFile(spigotFile, root: direct.paths.root, why: "a check", createIfMissing: true) { _ in [("restart-script", "{made-up: 1}")] }
    } catch { readBack = error.localizedDescription }
    check(readBack?.contains("didn't read back as written") == true, "a pin that doesn't read back as written refuses: \(readBack ?? "no refusal")")
    // This one parses, but its key reads back without the trailing space, so the pinned key isn't found as written.
    try? fm.removeItem(at: spigotFile)
    var keyBack: String?
    do {
        try ServerController.pinSettingsFile(spigotFile, root: direct.paths.root, why: "a check", createIfMissing: true) { _ in [("restart-script ", "made-up")] }
    } catch { keyBack = error.localizedDescription }
    check(keyBack?.contains("didn't read back as written") == true, "a pin that parses but doesn't read back as the key written refuses: \(keyBack ?? "no refusal")")
    try? fm.removeItem(at: spigotFile)

    clear(direct)
    jar(direct.paths.plugins, "MadeUpFarm.jar")
    write("made up\n", direct.paths.root.appendingPathComponent("@made-up.jar"))
    direct.profile.software.jarName = "@made-up.jar"
    await direct.refreshPlugins()
    launches = []
    await direct.start()
    check(direct.blockers.first?.title.contains("isn't a jar inside the copy") == true, "a jar named with @ refuses the start: \(direct.blockers.map(\.title))")
    equal(launches.count, 0, "and nothing started")
    await waitStopped(direct)
    direct.profile.software.jarName = "server.jar"
    try? fm.removeItem(at: direct.paths.root.appendingPathComponent("@made-up.jar"))

    clear(direct)
    jar(direct.paths.plugins, "MadeUpFarm.jar")
    direct.profile.launch.preset = .recommended
    let flagsBefore = direct.profile.software.recommendedFlags
    direct.profile.software.recommendedFlags = ["-XX:+UseG1GC", "--add-modules", "@/made-up/opts.txt"]
    await direct.refreshPlugins()
    launches = []
    await direct.start()
    check(direct.blockers.first?.title.contains("@/made-up/opts.txt") == true, "a recommended flag with an @ value refuses the start: \(direct.blockers.map(\.title))")
    equal(launches.count, 0, "and nothing started")
    await waitStopped(direct)
    direct.profile.software.recommendedFlags = flagsBefore
    direct.profile.launch.preset = savedPreset
    try? fm.removeItem(at: startScript)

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
    let realSpigot = "settings:\n  restart-on-crash: true\n  restart-script: ./start.sh\n"
    write(realSpigot, c.paths.root.appendingPathComponent("spigot.yml"))
    await c.refreshPlugins()
    launches = []
    await c.startTrial(.custom(title: "Two jars of one plugin", { _ in }))
    if let child = c.trialController {
        let copySpigot = child.paths.root.appendingPathComponent("spigot.yml")
        equal(spigotValue("restart-on-crash", copySpigot), "false", "a test copy made from a server gets restart-on-crash off")
        equal(spigotValue("restart-script", copySpigot), ServerController.noRestartScript, "and the restart script pinned")
        equal(try? String(contentsOf: c.paths.root.appendingPathComponent("spigot.yml"), encoding: .utf8), realSpigot, "while the server's own spigot.yml is untouched")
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

/// A bukkit.yml laid out the way Paper writes its defaults, with made-up comments (K1009 fifth review).
private let defaultShapedBukkit = """
# This is the main configuration file for Bukkit.
# As you can see, there's actually not that much to configure without any plugins.
# For a reference for any variable inside this file, check out the Bukkit wiki.

settings:
  allow-end: true
  warn-on-overload: true
  permissions-file: permissions.yml
  update-folder: update
  plugin-profiling: false
  connection-throttle: 4000
  query-plugins: true
  deprecated-verbose: default
  shutdown-message: Server closed
  minimum-api: none
  use-map-color-cache: true
spawn-limits:
  monsters: 70
  animals: 10
  water-animals: 5
  water-ambient: 20
  water-underground-creature: 5
  axolotls: 5
  ambient: 15
chunk-gc:
  period-in-ticks: 600
ticks-per:
  animal-spawns: 400
  monster-spawns: 1
  water-spawns: 1
  water-ambient-spawns: 1
  water-underground-creature-spawns: 1
  axolotl-spawns: 1
  ambient-spawns: 1
  autosave: 6000
aliases: now-in-commands.yml

"""

/// A spigot.yml laid out the way Paper writes its defaults, with made-up comments (K1009 fifth review).
private let defaultShapedSpigot = """
# This is the main configuration file for Spigot.
# As you can see, there's tons to configure. Some options may impact gameplay, so use
# with caution, and make sure you know what each option does before configuring.

settings:
  debug: false
  bungeecord: false
  sample-count: 12
  player-shuffle: 0
  user-cache-size: 1000
  save-user-cache-on-stop-only: false
  moved-wrongly-threshold: 0.0625
  moved-too-quickly-multiplier: 10.0
  timeout-time: 60
  restart-on-crash: true
  restart-script: ./start.sh
  netty-threads: 4
  attribute:
    maxAbsorption:
      max: 2048.0
    maxHealth:
      max: 1024.0
    movementSpeed:
      max: 1024.0
    attackDamage:
      max: 2048.0
  log-villager-deaths: true
  log-named-deaths: true
messages:
  whitelist: You are not whitelisted on this server!
  unknown-command: Unknown command. Type "/help" for help.
  server-full: The server is full!
  outdated-client: Outdated client! Please use {0}
  outdated-server: Outdated server! I'm still on {0}
  restart: Server is restarting
advancements:
  disable-saving: false
  disabled:
  - minecraft:story/disabled
players:
  disable-saving: false
stats:
  disable-saving: false
  forced-stats: {}
commands:
  spam-exclusions:
  - /skill
  - '@'
  silent-commandblock-console: false
  replace-commands:
  - setblock
  - summon
  - testforblock
  - tellraw
  log: true
  tab-complete: 0
  send-namespaced: true
world-settings:
  default:
    below-zero-generation-in-existing-chunks: true
    verbose: false
    merge-radius:
      item: 0.5
      exp: -1.0
    growth:
      cactus-modifier: 100
      cane-modifier: 100
    entity-activation-range:
      animals: 32
      monsters: 32
      wake-up-inactive:
        animals-max-per-tick: 4
    ticks-per:
      hopper-transfer: 8
      hopper-check: 1
    hunger:
      jump-walk-exhaustion: 0.05
      sprint-exhaustion: 0.1
    max-tnt-per-tick: 100
    seed-village: 10387312
    view-distance: default
    simulation-distance: default
    item-despawn-rate: 6000
    hanging-tick-frequency: 100
config-version: 12

"""
