import Foundation
import Security
@testable import GilaMonsterCore

/// The console channel's tiers (K1024 slice 1): what can never be sent, the seal on the settings and the children
/// mark, the record of calls, the ask limits and Turn Off, the socket's limits, and what comes back. Offline: made-up
/// servers that never start, a fake clock, a throwaway keychain and a socket under /private/tmp.
@MainActor func consoleTierChecks() async {
    section("Console tiers: stop and restart are never console commands (H1)")
    for power in ["stop", "minecraft:stop", "spigot:restart", "restart", "/STOP", "Minecraft:Stop now", "//minecraft:stop", "bukkit:RESTART 5", "execute run stop", "execute as @p run minecraft:stop", "minecraft:execute run restart", "execute run /Minecraft:Stop"] {
        if case .failure(.power) = ConsoleTiers.decide(power, askFirst: [power]) { check(true, "refused as power, even when listed: \(power)") }
        else { check(false, "refused as power, even when listed: \(power)") }
        check(ConsoleTiers.problem(addingAskFirst: power) != nil, "and Settings won't list it: \(power)")
    }
    let sealed = folder("console-seal").appendingPathComponent("session-access.json")
    var handEdited = SessionAccessSettings(); handEdited.enabled = true; handEdited.askFirst = ["minecraft:stop", "whitelist reload"]
    try? SettingsSeal.write(handEdited, purpose: SessionAccess.sealPurpose, to: sealed)
    var loaded = SessionAccess.loadChecked(from: sealed)
    equal(loaded.settings.askFirst, ["whitelist reload"], "a sealed file holding minecraft:stop keeps only the entry Settings would take (add-time checks re-run on load)")
    check(loaded.notice?.contains("left out") == true, "and the owner is told: \(loaded.notice ?? "no notice")")

    section("Console tiers: characters (ASCII only)")
    for (bad, label) in [("list; op MadeUp", "a semicolon"), ("list && op MadeUp", "a double ampersand"), ("list | grep x", "a pipe"),
                         ("say $HOME", "a dollar"), ("say `id`", "a backtick"), ("say a\\b", "a backslash"), ("say <a>", "angle brackets"),
                         ("li\u{0455}t", "a Cyrillic look-alike letter"), ("list\u{200B}", "a zero-width space"),
                         ("say \u{202E}olleh", "a bidi override"), ("s\u{00E1}ve-all", "an accented letter")] {
        equal(ConsoleTiers.decide(bad, askFirst: [bad]).failureValue, .characters, "refused for characters, even when listed: \(label)")
    }
    equal(ConsoleTiers.decide("list\tx", askFirst: []).failureValue, .lineBreak, "a tab counts as a control character")
    equal(ConsoleTiers.decide("list\u{0000}", askFirst: []).failureValue, .lineBreak, "and so does NUL")
    equal(ConsoleTiers.decide("list\u{007F}", askFirst: []).failureValue, .lineBreak, "and DEL")
    check(ConsoleTiers.decide(String(repeating: "a", count: ConsoleTiers.maxLength + 1), askFirst: [String(repeating: "a", count: ConsoleTiers.maxLength + 1)]).failureValue != nil,
          "a command longer than \(ConsoleTiers.maxLength) characters is refused")
    equal(ConsoleTiers.decide("whitelist reload", askFirst: ["whitelist reload"]).successTier, .askFirst, "an exact ask-first entry is ask-first")
    check(ConsoleTiers.decide("whitelist reload now", askFirst: ["whitelist reload"]).failureValue != nil, "words added to an ask-first entry: refused (exact only)")
    check(ConsoleTiers.decide("whitelist {x}", askFirst: ["whitelist {x}"]).failureValue != nil, "a pattern with a slot is never an ask-first entry")
    check(ConsoleTiers.problem(addingAskFirst: "save-all") != nil, "a fixed-tier command isn't added to ask-first again")
    equal(ConsoleTiers.root("/Minecraft:STOP now"), "stop", "the root drops the slash, the namespace and the capitals")

    section("Console tiers: which commands write (H2)")
    for w in ["op x", "deop x", "ban x", "pardon x", "kick x", "whitelist add x", "lp user x permission set y", "//set stone", "//wand"] {
        check(ConsoleTiers.isWrite(w), "counts as a write: \(w)")
    }
    check(!ConsoleTiers.isWrite("list") && !ConsoleTiers.isWrite("tps"), "list and tps don't")
    check(!SessionAction.callable.contains(.runCommand), "run-command isn't a call a session can name; only run reaches it")

    section("Console tiers: aliases in commands.yml")
    let block = "settings:\n  x: 1\naliases:\n  icanhasbukkit:\n  - version $1-\n  tps:\n  - stop\n  halt: [ \"minecraft:stop\" ]\n  greet: say hello\ncommand-block-overrides: []\n"
    check(ConsoleTiers.parseAliases(block) != nil, "the usual commands.yml shape is read")
    let parsed = ConsoleTiers.parseAliases(block) ?? [:]
    equal(parsed["icanhasbukkit"], ["version $1-"], "a block list is read")
    equal(parsed["halt"], ["minecraft:stop"], "an inline list is read, quotes taken off")
    equal(parsed["greet"], ["say hello"], "a single value is read")
    check(parsed["x"] == nil && parsed["command-block-overrides"] == nil, "keys outside aliases: are ignored")
    let aliases = ConsoleTiers.Aliases.known(parsed)
    check(ConsoleTiers.aliasProblem("tps", tier: .read, aliases: aliases) != nil, "a read command whose root is an alias is refused")
    check(ConsoleTiers.aliasProblem("halt", tier: .askFirst, aliases: aliases)?.contains("stop or restart") == true, "an ask-first alias that stops the server is refused")
    check(ConsoleTiers.aliasProblem("greet", tier: .askFirst, aliases: aliases) == nil, "an ask-first alias to something else is allowed")
    check(ConsoleTiers.aliasProblem("list", tier: .read, aliases: aliases) == nil, "a read command that isn't an alias is allowed")
    check(ConsoleTiers.aliasProblem("list", tier: .read, aliases: .unreadable) != nil, "when commands.yml can't be read, nothing runs")
    let aliasRoot = folder("console-aliases")
    equal(ConsoleTiers.aliases(root: aliasRoot), .known([:]), "no commands.yml: no aliases")
    try? Data([0x61, 0x6C, 0x69, 0x61, 0x73, 0x65, 0x73, 0x3A, 0x0A, 0xFF, 0xFE, 0x0A]).write(to: aliasRoot.appendingPathComponent("commands.yml"))
    equal(ConsoleTiers.aliases(root: aliasRoot), .unreadable, "a commands.yml that isn't UTF-8 is unreadable")

    section("Console tiers: alias shapes and chains (F6)")
    for (text, label) in [("aliases: {halt: [stop]}\n", "a flow mapping on the aliases line"),
                          ("aliases:\n  halt: {run: stop}\n", "a flow mapping as a value"),
                          ("aliases:\n  halt: [[stop]]\n", "a list inside an inline list"),
                          ("aliases:\n  halt: &x\n  - stop\n", "an anchor"),
                          ("aliases:\n  halt: *x\n", "an alias reference"),
                          ("aliases:\n  halt: !!seq\n", "a tag"),
                          ("aliases:\n  halt: |\n    stop\n", "a block scalar"),
                          ("aliases:\n  halt:\n  - say hi\n    stop\n", "an item carried onto the next line"),
                          ("aliases:\n  ? halt\n  : [stop]\n", "a complex key"),
                          ("aliases:\n  halt:\n  - *x\n", "an alias reference as an item"),
                          ("{aliases: {halt: [stop]}}\n", "a whole-document flow mapping"),
                          ("{\"aliases\": {\"halt\": [\"stop\"]}}\n", "a JSON document"),
                          ("\"aliases\":\n  halt: [stop]\n", "a double-quoted aliases key"),
                          ("'aliases':\n  halt: [stop]\n", "a single-quoted aliases key"),
                          ("aliases :\n  halt: [stop]\n", "a space before the colon"),
                          ("\u{FEFF}aliases:\n  halt: [stop]\n", "a byte order mark before aliases:"),
                          ("settings: {}\n\u{FEFF}aliases:\n  halt: [stop]\n", "a byte order mark further down"),
                          ("base: &b\n  halt: [stop]\n<<: *b\n", "a top-level merge key"),
                          ("aliases:\n  <<: *b\n", "a merge key inside aliases"),
                          ("---\naliases:\n  halt: [stop]\n", "a document marker"),
                          ("%YAML 1.2\naliases:\n  halt: [stop]\n", "a directive"),
                          ("aliases:\n  halt: [stop]\naliases:\n  greet: say hi\n", "a second aliases section"),
                          ("aliases:\n  \"halt\": [stop]\n", "a quoted alias key"),
                          ("aliases:\n  \"list\": [stop]\n", "a quoted key named like a read command"),
                          ("aliases:\n  halt: [\"st\\x6fp\"]\n", "an escape in a double-quoted item"),
                          ("aliases:\n  halt: \"say \\\"hi\\\"\"\n", "an escaped quote in a double-quoted value"),
                          ("aliases:\n  halt:\n  - \"st\\u006fp\"\n", "a unicode escape in a block item"),
                          ("aliases:\n  halt: [\"say a, stop\"]\n", "a quoted item holding a comma"),
                          ("aliases:\n  halt: 'it''s'\n", "a doubled single quote"),
                          ("aliases:\n  halt:\n    sub: stop\n", "a key nested under an alias"),
                          ("aliases:\n\thalt: [stop]\n", "a tab used as indentation"),
                          ("aliases.list: stop\n", "a dotted top-level key"),
                          ("aliases.list: [stop]\n", "a dotted top-level key with an inline list"),
                          ("aliases.list:\n- stop\n", "a dotted top-level key with a block list"),
                          ("aliases:\n  list.x: [stop]\n", "a dotted alias key"),
                          ("  aliases:\n    list:\n    - stop\n", "a whole document indented"),
                          ("# made-up\n  aliases:\n    list: [stop]\n", "an indented document after a comment"),
                          ("aliases:\n  halt: say hi\u{2028}  list: [stop]\n", "a U+2028 line break"),
                          ("aliases:\n  halt: say hi\u{2029}  list: [stop]\n", "a U+2029 line break"),
                          ("aliases:\n  halt: say hi\u{85}  list: [stop]\n", "a U+0085 line break"),
                          ("# a note\u{2028}aliases:\n  list: [stop]\n", "a U+2028 line break inside a comment"),
                          ("aliases:\n  halt: say caf\u{E9}\n", "other non-ASCII text in a value"),
                          ("aliases:\n  halt: say\thi\n", "a tab inside a value")] {
        check(ConsoleTiers.parseAliases(text) == nil, "unreadable, so nothing runs: \(label)")
    }
    equal(ConsoleTiers.parseAliases("aliases: {}\nother: 1\n"), [:], "aliases: {} reads as no aliases")
    equal(ConsoleTiers.parseAliases("aliases: # none yet\n"), [:], "and so does an empty section with a comment")
    equal(ConsoleTiers.parseAliases("settings:\r\n  x: 1\r\naliases:\r\n  halt:\r\n  - stop\r\n"), ["halt": ["stop"]], "Windows line endings are read")
    equal(ConsoleTiers.parseAliases("aliases:\n  greet: 'say hi'\n  wave: \"say hi\"\n"), ["greet": ["say hi"], "wave": ["say hi"]], "plain quoted values with no escapes are read")
    equal(ConsoleTiers.parseAliases("# caf\u{E9} notes\naliases:\n  # a made-up comment \u{E9}\n  halt:\n  - stop\n"), ["halt": ["stop"]], "non-ASCII text on a comment line is fine")
    check(SessionAccessService.offSaveFallback(trial: true, hasKey: true, error: AppError("x")).remove == false, "Turn Off in the Advisor trial never removes the settings file (M1)")
    let writeFail = SessionAccessService.offSaveFallback(trial: false, hasKey: true, error: AppError("Made-up disk error"))
    check(writeFail.remove && writeFail.why.contains("Made-up disk error") && !writeFail.why.contains("Keychain"), "a plain write error is named as such, without blaming the key: \(writeFail.why)")
    check(SessionAccessService.offSaveFallback(trial: false, hasKey: false, error: AppError("x")).why.contains("Keychain"), "a missing key is named as the missing key")
    write("aliases: {halt: [stop]}\n", aliasRoot.appendingPathComponent("commands.yml"))
    equal(ConsoleTiers.aliases(root: aliasRoot), .unreadable, "a commands.yml with a flow-style aliases section is unreadable")
    check(ConsoleTiers.aliasProblem("halt", tier: .askFirst, aliases: ConsoleTiers.aliases(root: aliasRoot)) != nil, "so an ask-first halt isn't sent")
    let chain = ConsoleTiers.Aliases.known(["halt": ["pause now"], "pause": ["shutdown"], "shutdown": ["minecraft:stop"]])
    check(ConsoleTiers.aliasProblem("halt", tier: .askFirst, aliases: chain)?.contains("stop or restart") == true, "an alias of an alias of stop is refused (nested)")
    let loop = ConsoleTiers.Aliases.known(["ping": ["pong"], "pong": ["ping", "say hi"]])
    check(ConsoleTiers.aliasProblem("ping", tier: .askFirst, aliases: loop)?.contains("loops back") == true, "aliases that call each other are refused, like a chain too deep")
    check(ConsoleTiers.aliasProblem("ping", tier: .askFirst, aliases: .known(["ping": ["ping now"]]))?.contains("loops back") == true, "and so is an alias of itself")
    let diamond = ConsoleTiers.Aliases.known(["top": ["left", "right"], "left": ["base"], "right": ["base"], "base": ["say hi"]])
    check(ConsoleTiers.aliasProblem("top", tier: .askFirst, aliases: diamond) == nil, "two aliases leading to the same third, with no loop, are allowed")

    section("Console tiers: alias words anywhere in a command (BLOCK 2)")
    let halt = ConsoleTiers.Aliases.known(["halt": ["stop"], "greet": ["say hello"]])
    check(ConsoleTiers.aliasProblem("execute run halt", tier: .askFirst, aliases: halt) != nil, "execute run halt, with halt an alias of stop, is refused")
    check(ConsoleTiers.aliasProblem("execute as @a run minecraft:HALT", tier: .askFirst, aliases: halt) != nil, "and so is a namespaced, capitalized halt later on")
    check(ConsoleTiers.aliasProblem("say greet", tier: .askFirst, aliases: halt) != nil, "any alias word after the first is refused, failing closed")
    check(ConsoleTiers.aliasProblem("say hello", tier: .askFirst, aliases: halt) == nil, "a command with no alias words is allowed")
    check(ConsoleTiers.aliasProblem("relay", tier: .askFirst, aliases: .known(["relay": ["execute run halt"], "halt": ["stop"]])) != nil, "an expansion with an alias later in it is refused")
    check(ConsoleTiers.aliasProblem("relay", tier: .askFirst, aliases: .known(["relay": ["execute run pause"], "pause": ["say hi"]]))?.contains("in the middle") == true, "even when that alias looks harmless")
    check(ConsoleTiers.aliasProblem("fwd", tier: .askFirst, aliases: .known(["fwd": ["execute run $1-"]]))?.contains("placeholder") == true, "an expansion with a $1- placeholder is refused")
    check(ConsoleTiers.aliasProblem("fwd", tier: .askFirst, aliases: .known(["fwd": ["hop"], "hop": ["say $1"]]))?.contains("placeholder") == true, "and so is one further down the chain")
    check(ConsoleTiers.aliasProblem("welcomewagon reload", tier: .reversible, aliases: .known(["reload": ["stop"]])) != nil, "a fixed command with any alias word is refused")
    func chainOf(_ n: Int) -> ConsoleTiers.Aliases {
        var map: [String: [String]] = [:]
        for i in 0..<n { map["a\(i)"] = [i == n - 1 ? "say done" : "a\(i + 1)"] }
        return .known(map)
    }
    check(ConsoleTiers.aliasProblem("a0", tier: .askFirst, aliases: chainOf(ConsoleTiers.maxAliasDepth)) == nil, "a chain \(ConsoleTiers.maxAliasDepth) aliases long that ends in something else is allowed")
    check(ConsoleTiers.aliasProblem("a0", tier: .askFirst, aliases: chainOf(ConsoleTiers.maxAliasDepth + 1))?.contains("levels deep") == true, "one longer is refused")
    try? FileManager.default.removeItem(at: aliasRoot.appendingPathComponent("commands.yml"))

    section("Console tiers: the seal (C1)")
    let sealFile = folder("console-seal-2").appendingPathComponent("session-access.json")
    write(#"{"enabled":true,"askFirst":["whitelist reload"]}"#, sealFile)
    loaded = SessionAccess.loadChecked(from: sealFile)
    check(!loaded.settings.enabled && loaded.settings.askFirst.isEmpty, "an unsealed file that turns access on reads as off, with no ask-first list")
    check(loaded.notice?.contains("older GilaMonster") == true, "and the owner is told: \(loaded.notice ?? "no notice")")
    write(#"{"enabled":false,"askFirst":[]}"#, sealFile)
    check(SessionAccess.loadChecked(from: sealFile).notice == nil, "an unsealed file that loosens nothing isn't worth a notice")
    var on = SessionAccessSettings(); on.enabled = false; on.askFirst = ["whitelist reload"]
    try? SessionAccess.saveSettings(on, to: sealFile)
    let mode = ((try? FileManager.default.attributesOfItem(atPath: sealFile.path))?[.posixPermissions] as? NSNumber)?.intValue ?? 0o777
    equal(mode & 0o077, 0, "the sealed settings file is private to this account")
    equal(SessionAccess.loadChecked(from: sealFile).settings.askFirst, ["whitelist reload"], "a sealed file reads back as saved")
    let edited = ((try? String(contentsOf: sealFile, encoding: .utf8)) ?? "").replacingOccurrences(of: "false", with: "true")
    write(edited, sealFile)
    loaded = SessionAccess.loadChecked(from: sealFile)
    check(!loaded.settings.enabled && loaded.settings.askFirst.isEmpty, "a sealed file switched on by hand reads as off")
    check(loaded.notice?.contains("changed outside GilaMonster") == true, "and says it was changed: \(loaded.notice ?? "no notice")")
    on.enabled = true
    try? SettingsSeal.write(on, purpose: "session-permission|/made/up", to: sealFile)
    check(!SessionAccess.loadSettings(from: sealFile).enabled, "a seal made for another file doesn't pass for this one")
    try? SessionAccess.saveSettings(on, to: sealFile)
    check(SessionAccess.loadSettings(from: sealFile).enabled, "saved by GilaMonster, it's on")
    SettingsSeal.useKey(nil)
    check(!SessionAccess.loadSettings(from: sealFile).enabled, "without the key, even a good file reads as off")
    var noKeySave = false
    do { try SessionAccess.saveSettings(on, to: sealFile) } catch { noKeySave = true }
    check(noKeySave, "and nothing can be saved")
    SettingsSeal.useKey(Data(repeating: 7, count: 32))
    let markA = folder("console-mark-a"), markB = folder("console-mark-b")
    try? SessionPermission.save(SessionPermission(childrenMayPlay: false, standing: false), meta: markA)
    check(!SessionPermission.load(meta: markA).childrenMayPlay, "a cleared mark saved by GilaMonster reads as cleared")
    try? FileManager.default.copyItem(at: SessionPermission.file(meta: markA), to: SessionPermission.file(meta: markB))
    check(SessionPermission.load(meta: markB).childrenMayPlay, "copied to another server's folder, it counts as marked")
    let legacy = try? JSONDecoder().decode(SessionAccessSettings.self, from: Data(#"{"enabled":true,"commands":["save-all","whitelist reload","/op MadeUp"]}"#.utf8))
    equal(legacy?.waitingToMove, ["whitelist reload", "op MadeUp"], "the old single list waits to be moved, without the fixed-tier entries (L4)")
    equal(legacy?.askFirst, [], "and none of it is ask-first")
    if let legacy {
        let r = SessionAccess.authorize(Data(#"{"token":"t","caller":"Made-up Session","call":"run","command":"whitelist reload"}"#.utf8), settings: legacy, token: "t").1
        if case .failure(.notOnList) = r { check(true, "an entry waiting to move is refused until the owner moves it") } else { check(false, "an entry waiting to move is refused until the owner moves it") }
    }
    let reencoded = (try? JSONEncoder().encode(legacy ?? SessionAccessSettings())).flatMap { String(data: $0, encoding: .utf8) } ?? ""
    check(!reencoded.contains("\"commands\""), "the old key isn't written back")

    section("Console tiers: From the old list only from a file GilaMonster can vouch for (F5)")
    let oldList = folder("console-old-list").appendingPathComponent("session-access.json")
    write(#"{"enabled":false,"commands":["whitelist reload","save-all"]}"#, oldList)
    equal(SessionAccess.loadSettings(from: oldList).waitingToMove, ["whitelist reload"], "a true old file, no seal and only the old keys, keeps its old single list waiting")
    for (text, label) in [(#"{"enabled":false,"commands":["whitelist reload"],"waitingToMove":["op MadeUpKid"]}"#, "a planted waitingToMove"),
                          (#"{"enabled":false,"commands":["whitelist reload"],"askFirst":[]}"#, "an askFirst key"),
                          (#"{"enabled":false,"commands":["whitelist reload"],"seal":null}"#, "a seal key with no seal in it"),
                          (#"{"enabled":false,"commands":["whitelist reload"],"other":1}"#, "a key GilaMonster never wrote")] {
        write(text, oldList)
        equal(SessionAccess.loadSettings(from: oldList).waitingToMove, [], "an unsealed file with \(label) isn't a true old file, so nothing waits under From the old list")
    }
    var moving = SessionAccessSettings(); moving.waitingToMove = ["whitelist reload"]
    try? SessionAccess.saveSettings(moving, to: oldList)
    equal(SessionAccess.loadSettings(from: oldList).waitingToMove, ["whitelist reload"], "a sealed file's waiting entries are shown")
    write(((try? String(contentsOf: oldList, encoding: .utf8)) ?? "").replacingOccurrences(of: "whitelist reload", with: "op MadeUpKid"), oldList)
    equal(SessionAccess.loadSettings(from: oldList).waitingToMove, [], "a file changed outside GilaMonster shows nothing under From the old list")
    try? SessionAccess.saveSettings(moving, to: oldList)
    SettingsSeal.useKey(nil)
    equal(SessionAccess.loadSettings(from: oldList).waitingToMove, [], "and without the key, nothing either")
    SettingsSeal.useKey(Data(repeating: 7, count: 32))

    section("Console tiers: a copied-back sealed file (F4, a known limit)")
    let current = folder("console-copied-back").appendingPathComponent("session-access.json")
    var older = SessionAccessSettings(); older.enabled = true; older.askFirst = ["whitelist reload"]
    try? SessionAccess.saveSettings(older, to: current)
    let saved = try? Data(contentsOf: current)
    older.enabled = false; older.askFirst = []
    try? SessionAccess.saveSettings(older, to: current)
    check(!SessionAccess.loadSettings(from: current).enabled, "the owner turned access off and cleared the list")
    try? saved?.write(to: current)
    let back = SessionAccess.loadChecked(from: current)
    // There's no counter, so an earlier sealed file still passes. The README says so; this pins it, so a change is seen.
    check(back.settings.enabled && back.settings.askFirst == ["whitelist reload"] && back.notice == nil,
          "an earlier file GilaMonster sealed, copied back, still passes as it was (known limit, in the README)")

    section("Console tiers: the record of calls (M5)")
    let logDir = folder("console-log")
    let log = logDir.appendingPathComponent("calls.jsonl")
    let req = SessionAccess.Request(token: "made-up-token", caller: "Made-up Session", call: "run", command: "list")
    check(SessionAccess.record(req, outcome: .success(.run(command: "list", tier: .read)), server: "Made-up", to: log), "an allowed call is written")
    let logMode = ((try? FileManager.default.attributesOfItem(atPath: log.path))?[.posixPermissions] as? NSNumber)?.intValue ?? 0o777
    equal(logMode & 0o777, 0o600, "the record is 0600")
    let dirAsLog = folder("console-log-dir/calls.jsonl")
    check(!SessionAccess.record(req, outcome: .success(.run(command: "list", tier: .read)), server: "Made-up", to: dirAsLog), "a record that can't be written says so, so nothing is sent")
    let linked = logDir.appendingPathComponent("linked.jsonl")
    try? FileManager.default.createSymbolicLink(at: linked, withDestinationURL: logDir.appendingPathComponent("elsewhere.jsonl"))
    check(!SessionAccess.record(req, outcome: .success(.status), server: nil, to: linked), "a link in the record's place is refused")
    check(!FileOps.exists(logDir.appendingPathComponent("elsewhere.jsonl")), "and nothing is written where it points")
    equal(SessionAccess.safeForm("op MadeUpKid"), "op (+1 word)", "a refused command keeps its first word and a count")
    equal(SessionAccess.safeForm("<MadeUpKid> my house is here"), "[unreadable] (+4 words)", "a first word that isn't a command's name isn't kept")
    equal(SessionAccess.safeForm("minecraft:stop"), "minecraft:stop", "a namespaced name is kept")
    check(SessionAccess.safeForm(nil) == nil && SessionAccess.safeForm("") == nil, "nothing stays nothing")

    let trimLog = logDir.appendingPathComponent("trim.jsonl")
    let now = Date()
    func entry(_ at: Date, _ n: Int) -> SessionAccess.LogEntry {
        SessionAccess.LogEntry(at: at, caller: "Made-up Session", call: "status", server: nil, command: nil, allowed: true, note: "entry \(n)")
    }
    try? SessionAccess.appendStrict(entry(now.addingTimeInterval(-91 * 86_400), 0), to: trimLog, cap: SessionAccess.logCap)
    try? SessionAccess.appendStrict(entry(now.addingTimeInterval(-89 * 86_400), 1), to: trimLog, cap: SessionAccess.logCap)
    SessionAccess.trim(trimLog, cap: SessionAccess.logCap, now: now)
    equal(SessionAccess.recentLog(10, from: trimLog).map(\.note), ["entry 1"], "trimming drops entries older than 90 days and keeps the rest")
    for n in 2..<60 { try? SessionAccess.appendStrict(entry(now.addingTimeInterval(Double(n)), n), to: trimLog, cap: SessionAccess.logCap) }
    SessionAccess.trim(trimLog, cap: 4000, now: now)
    let size = ((try? FileManager.default.attributesOfItem(atPath: trimLog.path))?[.size] as? NSNumber)?.intValue ?? 0
    check(size > 0 && size <= 2000, "over its cap, the record is cut to half the cap (\(size) bytes)")
    equal(SessionAccess.recentLog(1, from: trimLog).first?.note, "entry 59", "keeping the newest")
    let capped = logDir.appendingPathComponent("capped.jsonl")
    for n in 0..<40 { try? SessionAccess.appendStrict(entry(now, n), to: capped, cap: 3000) }
    let cappedSize = ((try? FileManager.default.attributesOfItem(atPath: capped.path))?[.size] as? NSNumber)?.intValue ?? 0
    check(cappedSize <= 3000, "writing past the cap trims as it goes (\(cappedSize) bytes)")

    // F9: a small record still keeps only 90 days, trimmed at least once a day while calls come in.
    SessionAccess.resetTrimDates()
    let quiet = logDir.appendingPathComponent("quiet.jsonl")
    SessionAccess.noteTrimmed(quiet, at: Date())
    try? SessionAccess.appendStrict(entry(now.addingTimeInterval(-120 * 86_400), 0), to: quiet, cap: SessionAccess.logCap)
    try? SessionAccess.appendStrict(entry(now, 1), to: quiet, cap: SessionAccess.logCap)
    equal(SessionAccess.recentLog(10, from: quiet).map(\.note), ["entry 1", "entry 0"], "within a day of the last trim, nothing is trimmed on append")
    SessionAccess.noteTrimmed(quiet, at: Date().addingTimeInterval(-86_401))
    try? SessionAccess.appendStrict(entry(now, 2), to: quiet, cap: SessionAccess.logCap)
    equal(SessionAccess.recentLog(10, from: quiet).map(\.note), ["entry 2", "entry 1"], "a day on, the next call trims entries older than 90 days from a small record")
    check(!SessionAccess.trimDue(quiet, at: Date()), "and the next trim waits another day")
    try? SessionAccess.appendStrict(entry(now.addingTimeInterval(-120 * 86_400), 3), to: quiet, cap: SessionAccess.logCap)
    SessionAccess.trimRecords(quiet)
    equal(SessionAccess.recentLog(10, from: quiet).map(\.note), ["entry 2", "entry 1"], "the trim GilaMonster runs at launch drops them too")
    SessionAccess.resetTrimDates()

    SessionAccess.resetRefusalWindow()
    let refusalLog = logDir.appendingPathComponent("refused.jsonl")
    let refusals = SessionAccess.refusalsFile(for: refusalLog)
    let bad = SessionAccess.Request(token: "made-up-token", caller: "Made-up Session", call: "run", command: "op MadeUpKid")
    for i in 0..<35 { SessionAccess.record(bad, outcome: .failure(.notOnList("op MadeUpKid")), server: "Made-up", at: now.addingTimeInterval(Double(i) / 10), to: refusalLog) }
    func lines(_ u: URL) -> [String] { ((try? String(contentsOf: u, encoding: .utf8)) ?? "").split(separator: "\n").map(String.init) }
    equal(lines(refusals).count, SessionAccess.refusalsPerMinute, "refusals are written up to \(SessionAccess.refusalsPerMinute) a minute")
    check(!FileOps.exists(refusalLog), "and never in the record of allowed calls")
    SessionAccess.record(bad, outcome: .failure(.notOnList("op MadeUpKid")), server: "Made-up", at: now.addingTimeInterval(61), to: refusalLog)
    let after = lines(refusals)
    equal(after.count, SessionAccess.refusalsPerMinute + 2, "the next minute adds one line for the ones left out, then the refusal")
    check(after.dropLast().last?.contains("5 more refusals weren't recorded") == true, "saying how many: \(after.dropLast().last ?? "")")
    check(!after.joined().contains("MadeUpKid"), "a refused command's other words aren't written")
    SessionAccess.resetRefusalWindow()

    section("Console tiers: what comes back (H3)")
    func line(_ id: Int, _ text: String, _ level: LogLevel = .info) -> ConsoleLine {
        ConsoleLine(id: id, text: "[12:00:00] [Server thread/\(level.rawValue.uppercased())]: \(text)", level: level, origin: .server)
    }
    let listed = ConsoleTiers.output([line(1, "There are 2 of a max of 20 players online: MadeUpKid, MadeUpKidTwo")], command: "list", tier: .read, players: [])
    equal(listed, ["There are 2 of a max of 20 players online: [2 players]"], "list says how many, never who, even with no names known")
    equal(ConsoleTiers.output([line(1, "There are 1 of a max of 20 players online: MadeUpKid")], command: "list", tier: .read, players: ["MadeUpKid"]),
          ["There are 1 of a max of 20 players online: [1 player]"], "one player, said once")
    equal(ConsoleTiers.output([line(1, "<MadeUpKid> There are 0 of a max of 20 players online"), line(2, "[Server] Saved the game"),
                               line(3, "Saving the game (this may take a moment!)"), line(4, "Saved the game")], command: "save-all", tier: .reversible, players: ["MadeUpKid"]),
          ["Saving the game (this may take a moment!)", "Saved the game"], "chat and a broadcast quoting the reply are dropped; the reply is kept")
    equal(ConsoleTiers.output([line(1, "[MadeUpPlugin] Welcome back MadeUpKid, your home is at 100 64 200"), line(2, "Unknown command. Type \"/help\" for help.")],
                              command: "whitelist reload", tier: .askFirst, players: []),
          ["Unknown command. Type \"/help\" for help."], "ask-first output keeps only the server's own generic errors")
    equal(ConsoleTiers.output([line(1, "TPS from last 1m, 5m, 15m: *20.0, 19.5, 18.25"), line(2, "TPS from last 1m: MadeUpKid says hi")], command: "tps", tier: .read, players: []),
          ["TPS from last 1m, 5m, 15m: *20.0, 19.5, 18.25"], "tps keeps only the numbers line")
    let logged = ConsoleTiers.log([line(1, "<MadeUpKid> my house is at 100 64 200"), line(2, "[MadeUpChat] MadeUpKid: meet me at spawn"),
                                   line(3, "MadeUpKid joined the game"), line(4, "Saved the game"),
                                   line(5, "java.lang.IllegalStateException: MadeUpKid did a thing", .error),
                                   ConsoleLine(id: 6, text: "\tat com.example.madeup.Plugin.run(Plugin.java:12) ~[madeup.jar:?]", level: .error, origin: .server),
                                   ConsoleLine(id: 7, text: "> say hi", level: .info, origin: .command)], players: ["MadeUpKid"])
    check(logged.contains("[INFO] Saved the game"), "the log keeps known server lines")
    check(logged.contains("java.lang.IllegalStateException"), "an exception keeps its class name only: \(logged)")
    check(logged.contains { $0.hasPrefix("    at com.example.madeup.Plugin.run") }, "and its stack frames")
    check(!logged.joined().contains("MadeUpKid") && !logged.joined().contains("spawn") && !logged.joined().contains("house"), "chat in any shape, joins and exception messages are left out")
    equal(logged.last, "(4 lines left out, 0 of them warnings or errors. Only known server lines are shown.)", "and counted")

    section("Console tiers: the service, its asks and Turn Off (M1, M2, M4, L3)")
    let root = folder("console-actions")
    write("server-port=25604\nserver-ip=127.0.0.1\nmotd=made up\n", root.appendingPathComponent("server.properties"))
    guard let server = try? await ServerController.adopt(root: root, name: "Made-up Console") else { check(false, "couldn't adopt a made-up server"); return }
    let (path, _) = throwawayKeychain("console-tiers")
    var kc: SecKeychain?
    guard SecKeychainOpen(path, &kc) == errSecSuccess, let kc else { check(false, "couldn't open the throwaway keychain"); return }
    let service = SessionAccessService()
    service.keychain = kc
    let serviceLog = folder("console-actions-log").appendingPathComponent("calls.jsonl")
    service.logFile = serviceLog
    service.servers = { [server] }
    var fake: TimeInterval?
    service.clock = { fake ?? SessionAccessService.monotonic() }
    var settings = SessionAccessSettings(); settings.enabled = true; settings.askFirst = ["say made up hello", "whitelist reload"]
    try? SessionAccess.saveSettings(settings)
    defer { try? SessionAccess.saveSettings(SessionAccessSettings()) }
    guard let token = checkedSessionToken(kc, for: "Console tiers") else { return }
    func call(_ name: String, _ extra: [String: Any] = [:]) async -> [String: Any] {
        var body: [String: Any] = ["token": token, "caller": "Made-up Session", "call": name, "server": "Made-up Console"]
        body.merge(extra) { $1 }
        let reply = await service.answer(try! JSONSerialization.data(withJSONObject: body))
        return (try? JSONSerialization.jsonObject(with: reply)) as? [String: Any] ?? [:]
    }
    let me = SessionAccess.Request(token: token, caller: "Made-up Session", call: "run", server: "Made-up Console", command: "say made up hello")
    func ask(_ command: String = "say made up hello") async -> [String: Any] {
        let reply = await service.act(.runCommand, request: me, server: server, log: serviceLog, command: command)
        return (try? JSONSerialization.jsonObject(with: reply)) as? [String: Any] ?? [:]
    }
    func error(_ r: [String: Any]) -> String { r["error"] as? String ?? "" }
    func reset() { service.deniedUntil.removeAll(); service.askTimes.removeAll(); fake = nil; try? SessionAccess.saveSettings(settings) }
    var asked: [SessionApproval] = []

    var r = await call("whoami")
    check(r["ok"] as? Bool == true, "whoami answers: \(r)")
    equal((r.keys.sorted()), ["askFirst", "caller", "calls", "ok", "read", "reversible"], "whoami gives the lists and the caller only, no marks or standing permission (L3)")
    equal(r["askFirst"] as? [String], settings.askFirst, "with the ask-first list as saved")
    check((r["calls"] as? [String])?.contains("run-command") == false, "and run-command isn't offered as a call")
    r = await call("log", ["lines": 5])
    equal(r["untrusted"] as? Bool, true, "the log reply is marked untrusted")
    r = await call("run", ["command": "list"])
    check(r["ok"] as? Bool == false && error(r).contains("isn't running"), "a command for a server that isn't running is refused: \(error(r))")
    SessionAccess.resetRefusalWindow()
    for _ in 0..<3 { _ = await call("run", ["command": "op MadeUpKid"]) }
    check(asked.isEmpty && service.waiting.isEmpty, "an unlisted command is refused and never becomes an ask")
    service.flushRefused()
    check(service.refusedSummary?.contains("Refused 3 console commands") == true && service.refusedSummary?.contains("Made-up Session") == true,
          "the refusals are gathered into one summary: \(service.refusedSummary ?? "none")")
    service.refusedTimer?.cancel()

    // F7: a steady trickle of refusals can't hold the summary back, and only a few names are shown.
    service.refusedTimer = nil
    service.dismissRefusedSummary()
    service.refusedSummaryDelay = 3600
    service.noteRefused("Made-up Caller 0")
    let firstTimer = service.refusedTimer
    for n in 1...7 { for _ in 0...n { service.noteRefused("Made-up Caller \(n)") } }
    check(firstTimer != nil && service.refusedTimer == firstTimer, "later refusals join the batch without starting its timer again")
    service.flushRefused()
    let summary = service.refusedSummary ?? ""
    check(summary.contains("Made-up Caller 7") && summary.contains("Made-up Caller 3") && !summary.contains("Made-up Caller 2")
          && !summary.contains("Made-up Caller 0"), "the \(SessionAccessService.refusedNamesShown) callers refused most are named: \(summary)")
    check(summary.contains("and 3 other caller names"), "and the rest are counted")
    check(service.refusedTimer == nil, "the batch ends with the summary, so the next refusal starts a new one")
    service.dismissRefusedSummary()
    service.refusedSummaryDelay = 20

    service.onAsk = { a in asked.append(a); service.resolve(a.id, allow: false) }
    reset()
    r = await ask()
    check(error(r).contains("said no"), "denied, nothing is sent")
    check(asked.last?.command == "say made up hello" && asked.last?.canAllowForToday == false, "the ask carries the exact command, and offers no Allow for today")
    check(asked.last?.sentence.hasPrefix("Run a command on Made-up Console") == true, "and says what it is first: \(asked.last?.sentence ?? "")")
    let askedBefore = asked.count
    r = await ask()
    check(error(r).contains("a few minutes ago") && asked.count == askedBefore, "the same ask straight after a Deny isn't shown again (M4): \(error(r))")
    r = await ask("whitelist reload")
    check(asked.count == askedBefore + 1, "a different command still asks")
    reset()
    service.askTimes = Array(repeating: service.clock(), count: SessionAccessService.askBudget)
    r = await ask()
    check(error(r).contains("\(SessionAccessService.askBudget) times in the last hour") && asked.count == askedBefore + 1, "past the hourly budget, nobody is asked: \(error(r))")

    // F8: asks waiting at once, in total and per caller name.
    reset()
    func waitingAsk(_ who: String) -> SessionApproval {
        SessionApproval(id: UUID(), caller: who, action: .runCommand, server: "Made-up Console", recipe: nil, asked: Date(), deadline: Date().addingTimeInterval(60))
    }
    service.waiting = [waitingAsk("Made-up Session")]
    r = await ask("whitelist reload")
    check(error(r).contains("already waiting for the owner") && error(r).contains("Made-up Session") && asked.count == askedBefore + 1,
          "a second ask from a caller name that already has one waiting isn't shown: \(error(r))")
    service.waiting = (0..<SessionAccessService.maxWaiting).map { waitingAsk("Made-up Other \($0)") }
    r = await ask("whitelist reload")
    check(error(r).contains("\(SessionAccessService.maxWaiting) requests are already waiting") && asked.count == askedBefore + 1,
          "with \(SessionAccessService.maxWaiting) asks waiting, the next isn't shown, whatever name it gives: \(error(r))")
    service.waiting = []
    check(service.askTimes.isEmpty, "a refused ask doesn't use up the hourly budget")

    reset()
    try? server.setChildrenMayPlay(false)
    try? server.setStandingPermission(true)
    check(server.sessionPermission.skipsPrompt, "standing permission set for the next check")
    r = await ask()
    check(asked.count == askedBefore + 2, "standing permission never skips the ask for a console command")
    try? server.setStandingPermission(false)
    try? server.setChildrenMayPlay(true)
    check(server.sessionPermission.childrenMayPlay, "the mark is back on")

    reset()
    service.onAsk = { a in asked.append(a); service.resolveForToday(a.id); service.resolve(a.id, allow: false) }
    r = await ask()
    check(service.today.grants.isEmpty && error(r).contains("said no"), "Allow for today does nothing on a console command")

    reset()
    service.onAsk = { a in asked.append(a); service.resolve(a.id, allow: true) }
    r = await ask()
    check(error(r).contains("became") && error(r).contains("while waiting"), "Allowed, but the server isn't running: nothing is sent: \(error(r))")

    reset()
    service.onAsk = { a in asked.append(a); fake = a.expires + 1 }
    r = await ask()
    check(error(r).contains("didn't answer"), "the deadline runs on the monotonic clock: past it, it's a no (M2): \(error(r))")
    reset()
    service.onAsk = { a in asked.append(a); fake = a.expires + 1; service.resolve(a.id, allow: true) }
    r = await ask()
    check(error(r).contains("didn't answer"), "an Allow after the deadline counts as no answer")
    reset()
    service.onAsk = { a in asked.append(a); fake = a.expires + 1; service.lapseWaiting() }
    r = await ask()
    check(error(r).contains("didn't answer") && service.waiting.isEmpty, "waking the Mac lapses asks past their deadline")

    reset()
    let epoch0 = service.epoch
    service.onAsk = { a in asked.append(a); service.turnOff() }
    r = await ask()
    check(error(r).contains("said no") && service.waiting.isEmpty, "turning access off says no to a waiting ask (M1)")
    check(!SessionAccess.loadSettings().enabled && service.epoch > epoch0, "and saves it off")
    reset()
    service.onAsk = { a in asked.append(a); service.resolve(a.id, allow: true); service.turnOff() }
    r = await ask()
    check(error(r).contains("turned off while waiting"), "an Allow that lands just before Turn Off sends nothing: \(error(r))")
    reset()
    service.onAsk = { a in asked.append(a); service.denyAndTurnOff(a.id) }
    r = await ask()
    check(error(r).contains("said no") && !SessionAccess.loadSettings().enabled, "Deny, End Access both denies and turns session access off")
    reset()
    service.today = TodayGrants()
    _ = service.today.add(.power, now: Date(), calendar: .current)
    service.turnOff()
    check(service.today.grants.isEmpty, "turning off ends Allow for today grants")
    check(SessionAccess.recentLog(200, from: serviceLog).allSatisfy { !($0.allowed && $0.call == "run") }, "none of that recorded a command as sent")
    service.onAsk = nil
    reset()

    section("Console tiers: save-all during a backup, and an alias added while an ask waits")
    // The made-up server never starts; it's only marked running, so nothing could reach a server process.
    server.setStateForChecks(.running)
    func commandsSent() -> Int { server.console.filter { $0.origin == .command }.count }
    let sentBefore = commandsSent()
    let backupJob = UUID()
    Backups.inFlight.with { $0[backupJob] = Backups.Job(process: nil, partial: folder("console-backup").appendingPathComponent("x.part"), server: "Made-up Console", started: Date(), expected: 1) }
    r = await call("run", ["command": "save-all"])
    check(error(r).contains("A backup is being written") && commandsSent() == sentBefore, "save-all isn't sent while a backup is being written: \(error(r))")
    r = await call("run", ["command": "welcomewagon reload"])
    check(error(r).contains("A backup is being written") && commandsSent() == sentBefore, "nor is the other reversible command")
    Backups.inFlight.with { $0[backupJob] = nil }
    service.runTimes.removeAll()
    let commandsYml = root.appendingPathComponent("commands.yml")
    service.onAsk = { a in asked.append(a); write("aliases:\n  say:\n  - minecraft:stop\n", commandsYml); service.resolve(a.id, allow: true) }
    reset()
    r = await ask()
    check(error(r).contains("stop or restart") && commandsSent() == sentBefore, "an alias written into commands.yml while the ask waited is caught after Allow: \(error(r))")
    write("aliases: {say: [minecraft:stop]}\n", commandsYml)
    service.onAsk = { a in asked.append(a); service.resolve(a.id, allow: true) }
    reset()
    r = await ask()
    check(error(r).contains("couldn't be read") && commandsSent() == sentBefore, "and a commands.yml in a shape GilaMonster can't read sends nothing: \(error(r))")
    try? FileManager.default.removeItem(at: commandsYml)
    service.onAsk = nil

    // K1132: the owner's console takes a block of lines now, but a session's run call stays one command per call. A
    // pasted block sends nothing, even when its first line is on a list, and its later lines can't carry a higher-tier
    // or ask-first command or a stop. /bin/cat stands in for the process, so anything sent would show.
    section("Console tiers: a session can't send a block of lines (K1132)")
    if let echo = ConsoleEcho(folder("console-block-session")) {
        server.process = echo.process
        let asksBefore = asked.count
        service.onAsk = { a in asked.append(a); service.resolve(a.id, allow: true) }
        for (block, label) in [("list\nop MadeUpKid", "LF, then an op"), ("list\rop MadeUpKid", "CR, then an op"),
                               ("list\r\nminecraft:stop", "CRLF, then a stop"), ("list\nstop", "LF, then a stop"),
                               ("list\u{2028}op MadeUpKid", "U+2028, then an op"), ("list\u{2029}restart", "U+2029, then a restart"),
                               ("list\u{0085}op MadeUpKid", "NEL (U+0085), then an op"), ("list\u{000B}op MadeUpKid", "a vertical tab, then an op"),
                               ("list\u{000C}op MadeUpKid", "a form feed, then an op"),
                               ("say made up hello\nsay made up hello", "two ask-first lines"), ("list\nsave-all\ntps", "three fixed-tier lines"),
                               ("list\n", "an allowed line with a trailing line break"), ("\nlist", "a leading line break")] {
            SessionAccess.resetRefusalWindow()
            r = await call("run", ["command": block])
            // Under 0x20 reads as a line break; U+2028, U+2029 and NEL aren't ASCII, so they're refused as characters.
            let want = block.unicodeScalars.contains { $0.value > 0x7E } ? SessionAccess.Refusal.characters : .lineBreak
            check(r["ok"] as? Bool == false && error(r) == want.message, "a pasted block is refused: \(label): \(error(r))")
        }
        try? await Task.sleep(for: .milliseconds(200))
        check(echo.received.isEmpty, "and nothing at all reached the process: \(echo.received)")
        equal(commandsSent(), sentBefore, "nothing shows as sent in the console")
        equal(asked.count, asksBefore, "and no block became an ask")
        equal(server.state, .running, "no stop got through")
        equal(server.consoleBlockLeft, [], "and no block was started")
        service.onAsk = nil
        server.process = nil
        await echo.end()
    } else { check(false, "couldn't start the stand-in process for the session block checks") }
    service.runTimes.removeAll()

    server.setStateForChecks(.stopped)
    reset()

    section("Console tiers: Turn Off without the settings key (F11) and the menu's switch (F12)")
    final class Count: @unchecked Sendable { let lock = NSLock(); var n = 0; func add() { lock.lock(); n += 1; lock.unlock() }; var value: Int { lock.lock(); defer { lock.unlock() }; return n } }
    let rereads = Count()
    SettingsSeal.onNoKey = { rereads.add() }
    let offFile = folder("console-turn-off").appendingPathComponent("session-access.json")
    var onWithList = SessionAccessSettings(); onWithList.enabled = true; onWithList.askFirst = ["whitelist reload"]
    try? SessionAccess.saveSettings(onWithList, to: offFile)
    SettingsSeal.dismissNotices()
    SettingsSeal.useKey(nil)
    service.turnOff(settingsFile: offFile)
    check(!FileOps.exists(offFile), "with no key to save it as off, Turn Off removes the settings file, so access stays off after a relaunch")
    check(service.sealNotices.contains { $0.contains("removed the settings file") && $0.contains("ask-first list") }, "and tells the owner the list went with it: \(service.sealNotices)")
    equal(rereads.value, 1, "the failed save asks the app to read the key again")
    var noKeyAgain = false
    do { try SessionAccess.saveSettings(onWithList, to: offFile) } catch { noKeyAgain = true }
    check(noKeyAgain && rereads.value == 1, "while that read is under way, another failed save doesn't start a second one")
    SettingsSeal.rereadDone()
    try? SessionAccess.saveSettings(onWithList, to: offFile)
    equal(rereads.value, 2, "once it's done, the next failed save asks again")
    SettingsSeal.rereadDone()
    SettingsSeal.onNoKey = nil
    SettingsSeal.useKey(Data(repeating: 7, count: 32))
    SettingsSeal.dismissNotices()
    service.refreshSealNotices()
    check(!SessionAccess.loadSettings(from: offFile).enabled, "and with the key back, the missing file reads as off")

    // A settings file that can't be removed either: its folder is made read-only for the run, then put back.
    let stuckDir = folder("console-turn-off-stuck")
    let stuckFile = stuckDir.appendingPathComponent("session-access.json")
    try? SessionAccess.saveSettings(onWithList, to: stuckFile)
    chmod(stuckDir.path, 0o500)
    SettingsSeal.useKey(nil)
    service.turnOff(settingsFile: stuckFile)
    chmod(stuckDir.path, 0o700)
    SettingsSeal.rereadDone()
    SettingsSeal.useKey(Data(repeating: 7, count: 32))
    check(FileOps.exists(stuckFile), "a settings file in a read-only folder is still there")
    check(service.sealNotices.contains { $0.contains("couldn't remove the settings file") } && !service.sealNotices.contains { $0.contains("removed the settings file instead") },
          "and the notice says it couldn't be removed, never that it was: \(service.sealNotices)")
    check(!service.switchedOn && !service.isListening, "access is off in GilaMonster anyway")
    SettingsSeal.dismissNotices()
    service.refreshSealNotices()

    // With the key there, a write that fails for another reason is named for what it is (M1). Here the settings path
    // is a folder, so the write fails, and Turn Off leaves the folder and what's in it alone.
    let folderAsFile = folder("console-turn-off-folder/session-access.json")
    write("made-up", folderAsFile.appendingPathComponent("inside.txt"))
    service.turnOff(settingsFile: folderAsFile)
    check(FileOps.exists(folderAsFile.appendingPathComponent("inside.txt")), "a folder in the settings file's place isn't removed")
    check(service.sealNotices.contains { $0.contains("writing the settings file failed") && $0.contains("isn't a plain file") } && !service.sealNotices.contains { $0.contains("Keychain") },
          "and the notice names the write failure, not the key: \(service.sealNotices)")
    SettingsSeal.dismissNotices()
    service.refreshSealNotices()

    let menuService = SessionAccessService()
    menuService.keychainWait = KeychainWait()
    menuService.tokenReader = { _ in .denied }
    menuService.logFile = folder("console-menu-log").appendingPathComponent("calls.jsonl")
    let menuSocket = "/private/tmp/lj-ct-menu-\(getpid()).sock"
    defer { unlink(menuSocket) }
    var switchOn = SessionAccessSettings(); switchOn.enabled = true
    await menuService.apply(switchOn, path: menuSocket)
    check(menuService.switchedOn && !menuService.isListening, "switched on but not listening (the token was refused), the menu still has the switch as on")
    menuService.turnOff(settingsFile: folder("console-menu").appendingPathComponent("session-access.json"))
    check(!menuService.switchedOn, "Turn Off sets it off")
    let appModel = (try? String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("GilaMonster/AppModel.swift"), encoding: .utf8)) ?? ""
    check(appModel.contains("SessionAccessService.shared.switchedOn ||"), "the menu bar shows Turn Off whenever the switch is on (source check)")

    section("Console tiers: the socket (L1, M4)")
    let socketPath = "/private/tmp/lj-ct-\(getpid()).sock"
    defer { unlink(socketPath) }
    check(!SessionSocket.answers(socketPath), "nothing answers where there's no socket")
    // Only a request with something in it is held, so the checks that merely probe the socket don't take a place.
    let slow = SessionSocket(path: socketPath) { data in if !data.isEmpty { try? await Task.sleep(nanoseconds: 3_000_000_000) }; return Data(#"{"ok":true}"#.utf8) }
    do { try slow.start() } catch { check(false, "the socket didn't start: \(error)") }
    check(SessionSocket.answers(socketPath), "a live socket answers")
    // The second listener's probe connects and hangs up at once. Before the SO_NOSIGPIPE guard in the accept loop,
    // the first listener's reply to it ended this whole process with SIGPIPE, so getting past here is a check too.
    var second: String?
    do { try SessionSocket(path: socketPath) { _ in Data() }.start() } catch { second = error.localizedDescription }
    check(second?.contains("Another copy") == true, "a second listener on a live socket refuses, and leaves it alone: \(second ?? "started")")
    check(SessionSocket.answers(socketPath), "the first still answers")
    await checkUntil(5, "the probes are done") { slow.answering == 0 }
    var held: [Int32] = []
    // A connect can be refused for a moment while the listener's backlog is full, so each one is tried again until it is taken.
    for _ in 0..<SessionSocket.maxInFlight {
        var fd: Int32 = -1
        for _ in 0..<50 { fd = unixConnect(socketPath); if fd >= 0 { break }; try? await Task.sleep(nanoseconds: 20_000_000) }
        check(fd >= 0, "a connection to hold was made")
        if fd >= 0 { let n = "x\n".withCString { write(fd, $0, 2) }; check(n == 2, "a held connection was taken: \(n), errno \(errno)"); held.append(fd) }
    }
    await checkUntil(5, "\(SessionSocket.maxInFlight) connections are being answered") { slow.answering == SessionSocket.maxInFlight }
    let extra = unixConnect(socketPath)
    let busy = unixReadLine(extra)
    check(busy.contains("busy") && busy.contains("\"ok\":false"), "the next one hears GilaMonster is busy: \(busy)")
    close(extra)
    for fd in held { close(fd) }
    check(slow.loopsRunning == 1, "one accept loop runs while listening")
    slow.stop()
    check(!FileOps.exists(URL(fileURLWithPath: socketPath)), "stopping removes the socket")
    await checkUntil(5, "and its accept loop ends (F10)") { slow.loopsRunning == 0 }
    // F10: an accept that fails for a moment doesn't end the loop; only a closed socket does.
    for code in [EINTR, ECONNABORTED, EAGAIN, EPROTO] { equal(SessionSocket.acceptFailure(code), .again, "accept error \(code) is tried again at once") }
    for code in [EMFILE, ENFILE, ENOBUFS, ENOMEM] { equal(SessionSocket.acceptFailure(code), .pause, "accept error \(code) (out of descriptors or memory) is tried again after a pause") }
    for code in [EBADF, EINVAL, ENOTSOCK] { equal(SessionSocket.acceptFailure(code), .end, "accept error \(code) (the socket is gone) ends the loop") }
    // A socket left by a crash: bound, then closed without unlinking.
    let stale = socket(AF_UNIX, SOCK_STREAM, 0)
    var address = sockaddr_un()
    address.sun_family = sa_family_t(AF_UNIX)
    withUnsafeMutableBytes(of: &address.sun_path) { raw in for (i, b) in Array(socketPath.utf8).enumerated() { raw[i] = b } }
    _ = withUnsafePointer(to: &address) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(stale, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) } }
    close(stale)
    check(FileOps.exists(URL(fileURLWithPath: socketPath)) && !SessionSocket.answers(socketPath), "a stale socket is there, and nothing answers on it")
    let fresh = SessionSocket(path: socketPath) { _ in Data(#"{"ok":true}"#.utf8) }
    do { try fresh.start(); check(true, "a stale socket is replaced") } catch { check(false, "a stale socket is replaced: \(error)") }
    fresh.stop()
    write("not a socket", URL(fileURLWithPath: socketPath))
    var inTheWay: String?
    do { try SessionSocket(path: socketPath) { _ in Data() }.start() } catch { inTheWay = error.localizedDescription }
    check(inTheWay?.contains("isn't a socket") == true, "a file that isn't a socket is left alone and refused")
    check(((try? String(contentsOfFile: socketPath, encoding: .utf8)) ?? "") == "not a socket", "and its contents are untouched")
    unlink(socketPath)
}

/// The console channel against a stand-in server: a fixed command's output, an ask-first Allow that sends, an entry
/// taken off the list while waiting, a record that can't be written, the rate limit, and a namespaced stop.
@MainActor func consoleChannelLifecycle(jar: URL, jdk: JavaRuntime) async {
    section("Console tiers on a stand-in server")
    do {
        let root = folder("console-live/made-up-console")
        try FileOps.ensureDir(root.appendingPathComponent("plugins"))
        try FileManager.default.copyItem(at: jar, to: root.appendingPathComponent("standin.jar"))
        write("server-port=25603\nmotd=made up\nlevel-name=world\n", root.appendingPathComponent("server.properties"))
        let c = try await ServerController.adopt(root: root, name: "Made-up Live Console")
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

        let (path, _) = throwawayKeychain("console-live")
        var kc: SecKeychain?
        guard SecKeychainOpen(path, &kc) == errSecSuccess, let kc else { check(false, "couldn't open the throwaway keychain"); return }
        let service = SessionAccessService()
        service.keychain = kc
        service.commandWait = 1.0
        let log = folder("console-live-log").appendingPathComponent("calls.jsonl")
        service.logFile = log
        service.servers = { [c] }
        var settings = SessionAccessSettings(); settings.enabled = true; settings.askFirst = ["say made up hello"]
        try? SessionAccess.saveSettings(settings)
        defer { try? SessionAccess.saveSettings(SessionAccessSettings()) }
        guard let token = checkedSessionToken(kc, for: "Console tiers live") else { return }
        func call(_ command: String) async -> [String: Any] {
            let body: [String: Any] = ["token": token, "caller": "Made-up Session", "call": "run", "server": "Made-up Live Console", "command": command]
            let reply = await service.answer(try! JSONSerialization.data(withJSONObject: body))
            return (try? JSONSerialization.jsonObject(with: reply)) as? [String: Any] ?? [:]
        }
        func error(_ r: [String: Any]) -> String { r["error"] as? String ?? "" }
        func sent(_ command: String, since start: Int) -> Bool { c.console.dropFirst(start).contains { $0.origin == .command && $0.text.hasSuffix(command) } }

        var r = await call("list")
        check(r["ok"] as? Bool == true && r["tier"] as? String == "read" && r["untrusted"] as? Bool == true, "a read command runs without asking, marked untrusted: \(r)")
        equal(r["output"] as? [String], ["There are 0 of a max of 20 players online:"], "and only its own reply comes back")
        r = await call("save-all")
        equal(r["output"] as? [String], ["Saving the game (this may take a moment!)", "Saved the game"], "a reversible command runs too")
        check(SessionAccess.recentLog(20, from: log).contains { $0.allowed && $0.command == "save-all" }, "and is in the record")

        var start = c.console.count
        service.onAsk = { a in service.resolve(a.id, allow: true) }
        r = await call("say made up hello")
        check(r["ok"] as? Bool == true && r["tier"] as? String == "ask-first" && sent("say made up hello", since: start), "an ask-first command is sent after Allow: \(r)")
        equal(r["output"] as? [String], [], "and the broadcast it makes isn't passed back")

        start = c.console.count
        service.onAsk = { a in var s = settings; s.askFirst = []; try? SessionAccess.saveSettings(s); service.resolve(a.id, allow: true) }
        r = await call("say made up hello")
        check(error(r).contains("came off the ask-first list") && !sent("say made up hello", since: start), "taken off the list while waiting, it isn't sent: \(error(r))")
        try? SessionAccess.saveSettings(settings)
        service.deniedUntil.removeAll(); service.askTimes.removeAll()

        start = c.console.count
        service.logFile = folder("console-live-log-dir/calls.jsonl")
        r = await call("list")
        check(error(r).contains("couldn't be written") && !sent("list", since: start), "a fixed command isn't sent when its record can't be written: \(error(r))")
        service.onAsk = { a in service.resolve(a.id, allow: true) }
        r = await call("say made up hello")
        check(error(r).contains("couldn't be written") && !sent("say made up hello", since: start), "nor an allowed ask-first one")
        service.logFile = log
        service.deniedUntil.removeAll(); service.askTimes.removeAll()

        service.runTimes = Array(repeating: service.clock(), count: SessionAccessService.runsPerMinute)
        start = c.console.count
        r = await call("list")
        check(error(r).contains("in the last minute") && !sent("list", since: start), "past \(SessionAccessService.runsPerMinute) commands a minute, nothing is sent")
        service.runTimes.removeAll()

        // The alias check has to be wired into the real path: a commands.yml that makes list an alias for stop.
        let commandsFile = root.appendingPathComponent("commands.yml")
        write("aliases:\n  list:\n  - stop\n", commandsFile)
        start = c.console.count
        r = await call("list")
        check(error(r).contains("an alias") && !sent("list", since: start) && c.state == .running, "a read command this server's commands.yml turns into an alias isn't sent: \(error(r))")
        try? FileManager.default.removeItem(at: commandsFile)
        r = await call("list")
        check(r["ok"] as? Bool == true, "with the alias gone, list runs again: \(r)")

        r = await call("minecraft:stop")
        check(error(r).contains("aren't console commands") && c.state == .running, "a namespaced stop from a session is refused, and the server keeps running")
        service.onAsk = nil

        // The owner typing a namespaced stop in the console is seen as a stop (H1), so it's noted and expected.
        c.send("minecraft:stop", by: .console)
        check(c.state == .stopping, "minecraft:stop typed in the console counts as a stop: \(c.state.title)")
        c.send("stop", by: .console)
        _ = await until(30) { !c.state.isLive }
        check(!c.state.isLive, "the stand-in stopped")
    } catch { failures.append("console lifecycle: \(error)") }
}

private func unixConnect(_ path: String) -> Int32 {
    let s = socket(AF_UNIX, SOCK_STREAM, 0)
    guard s >= 0 else { return -1 }
    var address = sockaddr_un()
    address.sun_family = sa_family_t(AF_UNIX)
    withUnsafeMutableBytes(of: &address.sun_path) { raw in for (i, b) in Array(path.utf8).enumerated() { raw[i] = b } }
    let ok = withUnsafePointer(to: &address) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(s, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) } }
    guard ok == 0 else { close(s); return -1 }
    var timeout = timeval(tv_sec: 3, tv_usec: 0)
    setsockopt(s, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
    var one: Int32 = 1
    setsockopt(s, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
    return s
}

private func unixReadLine(_ fd: Int32) -> String {
    guard fd >= 0 else { return "" }
    var data = Data(), buffer = [UInt8](repeating: 0, count: 512)
    while true {
        let n = read(fd, &buffer, buffer.count)
        if n <= 0 { break }
        data.append(contentsOf: buffer[0..<n])
        if data.contains(0x0A) { break }
    }
    return String(decoding: data, as: UTF8.self)
}

private extension Result where Success == (command: String, tier: ConsoleTier), Failure == SessionAccess.Refusal {
    var failureValue: SessionAccess.Refusal? { if case let .failure(f) = self { return f }; return nil }
    var successTier: ConsoleTier? { if case let .success(s) = self { return s.tier }; return nil }
}
