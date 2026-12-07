import Foundation
@testable import GilaMonsterCore

/// Away pass model (K1024 slice 2; owner decisions, 2026-12-06): caps and bounds, what it covers, every end reason,
/// a clock set back, the jar print and what changes it, unreadable files counting as changed, memory only, and the new
/// record fields reading old lines. Model level only: no server, no session, no port. Made-up data in temp folders
/// under the run's own scratch root, each removed at the end.
@MainActor func awayPassCoreChecks() async {
    let now = Date(timeIntervalSince1970: 1_796_000_000)
    let tick: UInt64 = 5_000_000_000_000
    let serverID = UUID()
    let goodPrint = JarPrint(server: "aa", plugins: ["MadeUpPlugin.jar": "bb"], pending: [])
    func make(ends: TimeInterval = 3600, cap: Int = AwayPass.defaultCap, unreadable: Bool = false, isLab: Bool = false,
              isTrialCopy: Bool = false, epoch: Int = 3) -> Result<AwayPass, AwayPassRefusal> {
        let p: JarPrint? = unreadable ? nil : goodPrint
        do {
            return .success(try AwayPass.make(serverID: serverID, serverName: "Made-up Away Server", isLab: isLab, isTrialCopy: isTrialCopy,
                                              ends: now.addingTimeInterval(ends), cap: cap, print: p, epoch: epoch, now: now, tick: tick))
        } catch let r as AwayPassRefusal { return .failure(r) } catch { return .failure(AwayPassRefusal("\(error)")) }
    }
    func refused(_ r: Result<AwayPass, AwayPassRefusal>) -> String? { if case let .failure(f) = r { f.message } else { nil } }
    func pass(_ r: Result<AwayPass, AwayPassRefusal>) -> AwayPass? { if case let .success(p) = r { p } else { nil } }

    section("Away pass: caps and bounds")
    equal(AwayPass.caps, 1...10, "the cap stepper runs 1 to 10")
    equal(AwayPass.defaultCap, 4, "and starts at 4")
    equal(AwayPass.shortest, 300, "the shortest pass is 5 minutes")
    equal(AwayPass.longest, 43_200, "the longest is 12 hours")
    check(pass(make(ends: 300)) != nil && pass(make(ends: 43_200)) != nil, "exactly 5 minutes and exactly 12 hours are allowed")
    check(refused(make(ends: 299))?.contains("5 minutes") == true, "a second under 5 minutes is refused in plain words")
    check(refused(make(ends: 43_201))?.contains("12 hours") == true, "a second over 12 hours is refused")
    check(refused(make(ends: -60)) != nil, "an end in the past is refused")
    check(pass(make(cap: 1)) != nil && pass(make(cap: 10)) != nil, "caps of 1 and 10 are allowed")
    check(refused(make(cap: 0)) != nil && refused(make(cap: 11)) != nil && refused(make(cap: -1)) != nil, "0, 11 and -1 actions are refused")
    check(refused(make(isLab: true))?.contains("Lab") == true, "the Lab can't have a pass")
    check(refused(make(isTrialCopy: true)) != nil, "nor can a test copy")
    check(AwayPass.isOfferable(isLab: false, isTrialCopy: false) && !AwayPass.isOfferable(isLab: true, isTrialCopy: false)
          && !AwayPass.isOfferable(isLab: false, isTrialCopy: true), "only servers that are neither the Lab nor a test copy are offered")
    check(refused(make(unreadable: true)) != nil, "a jar print that couldn't be read refuses the pass")
    if let p = pass(make()) {
        check(p.id.count == 8 && p.id.allSatisfy(\.isHexDigit), "the pass id is 8 hex digits")
        equal(p.endsTick - p.madeTick, 3_600_000_000_000, "the tick end is the same length as the wall clock end")
        check(p.used == 0 && p.remaining == 4 && p.actions.isEmpty, "a new pass has used nothing")
    } else { check(false, "a one-hour pass with 4 actions couldn't be made") }

    section("Away pass: covers only start, stop and restart")
    for a in SessionAction.allCases {
        equal(AwayPass.covers(a), [.start, .stop, .restart].contains(a), "\(a.rawValue) \([.start, .stop, .restart].contains(a) ? "is" : "isn't") covered")
    }
    equal(SessionAction.allCases.filter(AwayPass.covers).count, 3, "exactly three actions")
    if var p = pass(make(cap: 2)) {
        check(!p.spend(.runCommand, at: now) && !p.spend(.publish, at: now) && p.used == 0, "spending on an uncovered action does nothing")
        check(p.spend(.restart, at: now) && p.used == 1 && p.remaining == 1, "a restart uses one slot")
        check(p.spend(.stop, at: now) && p.used == 2, "a stop uses the second")
        check(!p.spend(.start, at: now) && p.used == 2, "no slot past the cap")
        equal(p.live(tick: tick + 1, now: now, epoch: 3), .capReached, "and the pass ends with the cap reached")
    }
    if var p = pass(make(cap: 10)) {
        for _ in 0..<7 { _ = p.spend(.restart, at: now) }
        equal(p.actions.count, AwayPass.menuLines, "the menu keeps the last 5 actions")
    }

    section("Away pass: end reasons")
    if let p = pass(make()) {
        equal(p.live(tick: tick, now: now, epoch: 3), nil, "live at the moment it's made")
        equal(p.live(tick: p.endsTick - 1, now: p.ends.addingTimeInterval(-1), epoch: 3), nil, "live a moment before the end")
        equal(p.live(tick: tick + 60_000_000_000, now: now.addingTimeInterval(60), epoch: 4), .turnedOff, "a new session access epoch ends it")
        equal(p.live(tick: p.endsTick, now: now.addingTimeInterval(60), epoch: 3), .timeUp, "the tick reaching its end ends it, though the wall clock says a minute in")
        equal(p.live(tick: tick + 60_000_000_000, now: p.ends, epoch: 3), .timeUp, "the wall clock reaching the end ends it, though the tick says a minute in")
        equal(p.live(tick: tick + 60_000_000_000, now: now.addingTimeInterval(-1), epoch: 3), .clockBack, "a wall clock set back before the pass was made ends it")
        equal(p.live(tick: tick - 1, now: now, epoch: 3), .clockBack, "a tick before the pass was made ends it")
        equal(p.live(tick: tick + 60_000_000_000, now: now.addingTimeInterval(7200), epoch: 3), .timeUp, "a wall clock moved forward only shortens it")
        equal(p.live(tick: tick + 60_000_000_000, now: now.addingTimeInterval(60), epoch: 3), nil, "and a minute in, with both clocks agreeing, it's live")
    }
    equal(Set(AwayPassEnd.allCases.map(\.rawValue)).count, AwayPassEnd.allCases.count, "every end reason has its own record value")
    check(AwayPassEnd.allCases.allSatisfy { !$0.words.isEmpty && !$0.words.contains("\u{2014}") }, "every end reason has plain words")
    equal(Set(AwayPassEnd.allCases.filter(\.urgent)), [.jarChanged, .jarUnreadable, .clockBack], "a jar change, an unreadable jar and a clock set back are said urgently")
    if let p = pass(make()) {
        check(!(p as Any is Encodable) && !(p as Any is Decodable), "a pass can't be written to or read from a file")
    }
    let t1 = AwayPass.tickNow(), t2 = AwayPass.tickNow()
    check(t1 > 0 && t2 >= t1, "the tick moves forward")

    section("Away pass: jar print")
    let root = folder("away-pass-print")
    let jar = root.appendingPathComponent("paper-made-up.jar")
    try? Data("made-up server jar".utf8).write(to: jar)
    let plugins = ServerPaths(root: root).plugins
    try? FileOps.ensureDir(plugins)
    try? Data("made-up plugin one".utf8).write(to: plugins.appendingPathComponent("MadeUpOne.jar"))
    try? Data("not a jar".utf8).write(to: plugins.appendingPathComponent("notes.txt"))
    let change = UUID(), other = UUID()
    let first = JarPrint.read(root: root, jarName: jar.lastPathComponent, pending: [.init(id: change)])
    check(first != nil, "a readable server reads")
    if let first {
        equal(first.server, JarPrint.sha256(of: jar), "the server jar's sha256 is kept")
        check(first.server.count == 64 && first.server.allSatisfy(\.isHexDigit), "as 64 hex digits")
        equal(Array(first.plugins.keys), ["MadeUpOne.jar"], "only .jar files in plugins count")
        equal(first.end(comparedWith: JarPrint.read(root: root, jarName: jar.lastPathComponent, pending: [.init(id: change)])), nil, "reading it again matches")
        equal(JarPrint(server: "a", plugins: [:], pending: [other.uuidString, change.uuidString]),
              JarPrint(server: "a", plugins: [:], pending: [change.uuidString, other.uuidString]), "waiting changes match in any order")
        equal(first.end(comparedWith: JarPrint.read(root: root, jarName: jar.lastPathComponent, pending: [.init(id: change), .init(id: other)])), .jarChanged, "a new waiting change ends it")
        equal(first.end(comparedWith: JarPrint.read(root: root, jarName: jar.lastPathComponent, pending: [])), .jarChanged, "a waiting change gone ends it")
        try? Data("made-up plugin two".utf8).write(to: plugins.appendingPathComponent("MadeUpTwo.jar"))
        equal(first.end(comparedWith: JarPrint.read(root: root, jarName: jar.lastPathComponent, pending: [.init(id: change)])), .jarChanged, "a new plugin ends it")
        try? FileManager.default.removeItem(at: plugins.appendingPathComponent("MadeUpTwo.jar"))
        try? Data("made-up plugin one, changed".utf8).write(to: plugins.appendingPathComponent("MadeUpOne.jar"))
        equal(first.end(comparedWith: JarPrint.read(root: root, jarName: jar.lastPathComponent, pending: [.init(id: change)])), .jarChanged, "a plugin's bytes changing ends it")
        try? Data("made-up plugin one".utf8).write(to: plugins.appendingPathComponent("MadeUpOne.jar"))
        equal(first.end(comparedWith: JarPrint.read(root: root, jarName: jar.lastPathComponent, pending: [.init(id: change)])), nil, "put back, it matches again")
        try? Data("made-up server jar, updated".utf8).write(to: jar)
        equal(first.end(comparedWith: JarPrint.read(root: root, jarName: jar.lastPathComponent, pending: [.init(id: change)])), .jarChanged, "the server jar's bytes changing ends it")
        try? Data("made-up server jar".utf8).write(to: jar)
        equal(first.end(comparedWith: nil), .jarUnreadable, "a print that couldn't be read counts as changed")
        let detached = await JarPrint.readDetached(root: root, jarName: jar.lastPathComponent, pending: [.init(id: change)])
        equal(first.end(comparedWith: detached), nil, "the detached read gives the same print")
    }

    section("Away pass: jars waiting in plugins/update (K1024 review F1)")
    let update = plugins.appendingPathComponent("update", isDirectory: true)
    let base = JarPrint.read(root: root, jarName: jar.lastPathComponent, pending: [])
    check(base?.update.isEmpty == true, "with no update folder there are no update jars")
    try? FileOps.ensureDir(update)
    equal(base?.end(comparedWith: JarPrint.read(root: root, jarName: jar.lastPathComponent, pending: [])), nil, "an empty update folder matches")
    try? Data("made-up update jar".utf8).write(to: update.appendingPathComponent("MadeUpOne.jar"))
    let withUpdate = JarPrint.read(root: root, jarName: jar.lastPathComponent, pending: [])
    equal(withUpdate.map { Array($0.update.keys) }, ["MadeUpOne.jar"], "a jar in plugins/update is read")
    check(withUpdate?.plugins.keys.contains("update") == false, "and the update folder isn't taken for a plugin")
    equal(base?.end(comparedWith: withUpdate), .jarChanged, "a jar placed in plugins/update ends it")
    try? Data("made-up update jar, changed".utf8).write(to: update.appendingPathComponent("MadeUpOne.jar"))
    equal(withUpdate?.end(comparedWith: JarPrint.read(root: root, jarName: jar.lastPathComponent, pending: [])), .jarChanged, "an update jar's bytes changing ends it")
    chmod(update.appendingPathComponent("MadeUpOne.jar").path, 0)
    check(JarPrint.read(root: root, jarName: jar.lastPathComponent, pending: []) == nil, "an update jar that can't be read is unreadable")
    chmod(update.appendingPathComponent("MadeUpOne.jar").path, 0o600)
    chmod(update.path, 0)
    check(JarPrint.read(root: root, jarName: jar.lastPathComponent, pending: []) == nil, "an update folder that can't be listed is unreadable")
    chmod(update.path, 0o700)
    try? FileManager.default.removeItem(at: update)
    try? Data("not a folder".utf8).write(to: update)
    check(JarPrint.read(root: root, jarName: jar.lastPathComponent, pending: []) == nil, "a file in the update folder's place is unreadable")
    try? FileManager.default.removeItem(at: update)

    section("Away pass: staged files by their bytes (K1024 review F2)")
    let staged = ServerPaths(root: root).staged
    try? FileOps.ensureDir(staged)
    let stagedJar = staged.appendingPathComponent("MadeUpStaged.jar")
    try? Data("made-up staged jar".utf8).write(to: stagedJar)
    let stagedChange = PendingChange(kind: .pluginInstall(name: "MadeUpStaged", stagedFile: "MadeUpStaged.jar", finalName: "MadeUpStaged.jar", replaces: nil, upstreamID: nil), summary: "Install MadeUpStaged")
    equal(JarPrint.Waiting(stagedChange), JarPrint.Waiting(id: stagedChange.id, stagedFile: "MadeUpStaged.jar"), "a plugin install's staged file is named")
    let software = PendingChange(kind: .software(stagedFile: "paper-made-up-2.jar", build: SoftwareBuild(flavor: .paper, mcVersion: "26.3", build: 1, channel: "STABLE", downloadURL: "https://example.invalid/made-up.jar", fileName: "paper-made-up-2.jar", hashes: ExpectedHashes()), needsBackup: false), summary: "Made-up update")
    equal(JarPrint.Waiting(software).stagedFile, "paper-made-up-2.jar", "so is a software change's")
    equal(JarPrint.Waiting(PendingChange(kind: .config(path: "made-up.yml"), summary: "x")).stagedFile, nil, "a config change has none")
    let stagedPrint = JarPrint.read(root: root, jarName: jar.lastPathComponent, pending: [JarPrint.Waiting(stagedChange)])
    check(stagedPrint?.pending.first?.hasPrefix(stagedChange.id.uuidString + ":") == true, "the waiting change is kept with its staged file's sha256")
    try? Data("made-up staged jar, swapped".utf8).write(to: stagedJar)
    equal(stagedPrint?.end(comparedWith: JarPrint.read(root: root, jarName: jar.lastPathComponent, pending: [JarPrint.Waiting(stagedChange)])), .jarChanged,
          "a staged file overwritten in place, same id, ends it")
    try? FileManager.default.removeItem(at: stagedJar)
    check(JarPrint.read(root: root, jarName: jar.lastPathComponent, pending: [JarPrint.Waiting(stagedChange)]) == nil, "a staged file that's gone is unreadable")
    for bad in ["", "..", "../paper-made-up.jar"] {
        check(JarPrint.read(root: root, jarName: jar.lastPathComponent, pending: [.init(id: change, stagedFile: bad)]) == nil, "the staged name \"\(bad)\" isn't a plain file name")
    }
    try? FileManager.default.removeItem(at: ServerPaths(root: root).meta)

    section("Away pass: unreadable counts as changed")
    check(JarPrint.read(root: root, jarName: "missing.jar", pending: []) == nil, "a missing server jar is unreadable")
    for bad in ["", ".", "..", "../paper-made-up.jar", "plugins/MadeUpOne.jar"] {
        check(JarPrint.read(root: root, jarName: bad, pending: []) == nil, "the jar name \"\(bad)\" isn't a plain file name")
    }
    check(JarPrint.read(root: root, jarName: "plugins", pending: []) == nil, "a folder in the jar's place is unreadable")
    let locked = plugins.appendingPathComponent("MadeUpLocked.jar")
    try? Data("made-up locked plugin".utf8).write(to: locked)
    chmod(locked.path, 0o000)
    check(JarPrint.read(root: root, jarName: jar.lastPathComponent, pending: []) == nil, "a plugin jar that can't be read makes the whole print unreadable")
    chmod(locked.path, 0o600)
    try? FileManager.default.removeItem(at: locked)
    try? FileManager.default.createDirectory(at: plugins.appendingPathComponent("MadeUpFolder.jar"), withIntermediateDirectories: true)
    check(JarPrint.read(root: root, jarName: jar.lastPathComponent, pending: []) == nil, "a folder named like a plugin jar is unreadable")
    try? FileManager.default.removeItem(at: plugins.appendingPathComponent("MadeUpFolder.jar"))
    chmod(plugins.path, 0o000)
    check(JarPrint.read(root: root, jarName: jar.lastPathComponent, pending: []) == nil, "a plugins folder that can't be listed is unreadable")
    chmod(plugins.path, 0o700)
    let bare = folder("away-pass-bare")
    try? Data("made-up server jar".utf8).write(to: bare.appendingPathComponent("server.jar"))
    check(JarPrint.read(root: bare, jarName: "server.jar", pending: [])?.plugins.isEmpty == true, "a server with no plugins folder has no plugins")
    try? FileManager.default.createSymbolicLink(atPath: ServerPaths(root: bare).plugins.path, withDestinationPath: bare.appendingPathComponent("nowhere").path)
    check(JarPrint.read(root: bare, jarName: "server.jar", pending: []) == nil, "a broken link in the plugins folder's place is unreadable")

    section("Away pass: record fields and old lines")
    let old = #"{"allowed":true,"at":"2026-12-01T10:00:00Z","call":"restart","caller":"Made-up Session","note":"","server":"Made-up Away Server"}"#
    let decoded = try? JSONStore.decoder.decode(SessionAccess.LogEntry.self, from: Data(old.utf8))
    check(decoded != nil && decoded?.grant == nil && decoded?.pass == nil && decoded?.ended == nil && decoded?.passEnds == nil, "an old line reads, with no pass fields")
    let plain = SessionAccess.LogEntry(at: now, caller: "Made-up Session", call: "status", server: nil, command: nil, allowed: true, note: "")
    let plainText = (try? JSONStore.compactEncoder.encode(plain)).map { String(decoding: $0, as: UTF8.self) } ?? ""
    check(!["grant", "pass", "passUsed", "passCap", "passEnds", "ended"].contains { plainText.contains("\"\($0)\"") }, "an entry with no pass fields writes the old shape")
    var full = plain
    full.call = "away-pass-ended"; full.caller = "owner"; full.grant = .awayPass; full.pass = "0a1b2c3d"; full.passUsed = 2; full.passCap = 4
    full.passEnds = now.addingTimeInterval(3600); full.ended = AwayPassEnd.jarChanged.rawValue
    let back = (try? JSONStore.compactEncoder.encode(full)).flatMap { try? JSONStore.decoder.decode(SessionAccess.LogEntry.self, from: $0) }
    equal(back, full, "every pass field round-trips")
    equal(back?.endReason, .jarChanged, "and the end reason reads back")
    equal(SessionAccess.LogEntry.Grant.known.map(\.rawValue), ["owner", "allow-for-today", "away-pass", "standing"], "the grant values")
    let newer = #"{"allowed":true,"at":"2026-12-01T10:00:00Z","call":"restart","caller":"Made-up Session","ended":"future-reason","grant":"future-grant","note":""}"#
    let unknown = try? JSONStore.decoder.decode(SessionAccess.LogEntry.self, from: Data(newer.utf8))
    check(unknown?.grant?.rawValue == "future-grant" && unknown?.ended == "future-reason" && unknown?.endReason == nil, "a newer line with values this copy doesn't know still reads")
    let logDir = folder("away-pass-log")
    let logFile = logDir.appendingPathComponent("made-up-log.jsonl")
    let recent = #"{"allowed":true,"at":"\#(ISO8601DateFormatter().string(from: Date()))","call":"restart","caller":"Made-up Session","grant":"future-grant","note":""}"#
    try? Data((old.replacingOccurrences(of: "2026-12-01T10:00:00Z", with: ISO8601DateFormatter().string(from: Date())) + "\n" + recent + "\n").utf8).write(to: logFile)
    SessionAccess.trim(logFile, cap: 1 << 20)
    equal(SessionAccess.recentLog(10, from: logFile).count, 2, "trimming keeps both the old line and the newer one")

    for made in [root, bare, logDir] { try? FileManager.default.removeItem(at: made) }
    check(![root, bare, logDir].contains { FileManager.default.fileExists(atPath: $0.path) }, "the away pass checks left no folders behind")
}
