import Foundation
import Security
@testable import GilaMonsterCore

/// Away pass, the service and act() (K1024 slice 2, piece 3; owner decisions 2026-12-06). Made-up servers that never
/// launch Java (no EULA, so a start stops at its blockers), a throwaway keychain, and a record of calls in scratch.
/// The pass's clocks are stand-ins, so nothing here waits for real time to pass.
@MainActor func awayPassChecks() async {
    let rootA = folder("away-a"), rootB = folder("away-b")
    write("server-port=25584\nserver-ip=127.0.0.1\nmotd=made up\n", rootA.appendingPathComponent("server.properties"))
    write("server-port=25585\nserver-ip=127.0.0.1\nmotd=made up\n", rootB.appendingPathComponent("server.properties"))
    guard let a = try? await ServerController.adopt(root: rootA, name: "Made-up Away A"),
          let b = try? await ServerController.adopt(root: rootB, name: "Made-up Away B") else { check(false, "couldn't adopt the made-up away servers"); return }
    let jar = "paper-made-up.jar"
    for s in [a, b] {
        s.profile.software.jarName = jar
        write("made-up server jar for \(s.profile.name)", s.paths.root.appendingPathComponent(jar))
    }
    let (path, _) = throwawayKeychain("away-pass")
    var kc: SecKeychain?
    guard SecKeychainOpen(path, &kc) == errSecSuccess, let kc else { check(false, "couldn't open the throwaway keychain"); return }
    let service = SessionAccessService()
    service.keychain = kc
    let logDir = folder("away-log")
    let logFile = logDir.appendingPathComponent("calls.jsonl")
    service.logFile = logFile
    service.servers = { [a, b] }
    var clock = Date(timeIntervalSince1970: 1_796_000_000)
    var tick: UInt64 = 5_000_000_000_000
    service.now = { clock }
    service.tick = { tick }
    var on = SessionAccessSettings(); on.enabled = true
    try? SessionAccess.saveSettings(on)
    defer { try? SessionAccess.saveSettings(SessionAccessSettings()) }
    guard let token = checkedSessionToken(kc, for: "Away pass") else { return }
    func call(_ name: String, _ server: String, _ extra: [String: Any] = [:]) async -> [String: Any] {
        service.deniedUntil.removeAll(); service.askTimes.removeAll(); SessionAccess.resetRefusalWindow()
        var body: [String: Any] = ["token": token, "caller": "Made-up Away Session", "call": name, "server": server]
        body.merge(extra) { $1 }
        let reply = await service.answer(try! JSONSerialization.data(withJSONObject: body))
        return (try? JSONSerialization.jsonObject(with: reply)) as? [String: Any] ?? [:]
    }
    func error(_ r: [String: Any]) -> String { r["error"] as? String ?? "" }
    var asked: [SessionApproval] = []
    var notices: [(text: String, urgent: Bool)] = []
    service.onAsk = { asked.append($0) }
    service.onAwayPass = { notices.append(($0, $1)) }
    service.approvalWait = 0.3
    service.online = { _ in .nobody }
    func make(_ s: ServerController, minutes: Double = 60, cap: Int = 4) async -> String? {
        // The owner's Mac password first (K1115), from a stand-in; OwnerPasswordChecks covers the check itself.
        let proof = await standInProof(service)
        do { try await service.makeAwayPass(server: s, ends: clock.addingTimeInterval(minutes * 60), cap: cap, proof: proof); return nil }
        catch { return "\(error)" }
    }
    func used() -> Int? { service.awayPass?.used }

    section("Away pass: no session call makes one")
    for name in ["away-pass", "make-away-pass", "pass", "awayPass", "password", "check-password", "owner-password"] {
        let r = await call(name, "Made-up Away A")
        check(r["ok"] as? Bool == false && error(r).contains("isn't a call") && service.awayPass == nil, "\"\(name)\" isn't a session call")
    }
    check(!SessionAction.allCases.contains { $0.rawValue.contains("pass") || $0.rawValue.contains("away") }, "no session action is named for a pass")
    var r = await call("start", "Made-up Away A", ["awayPass": true, "pass": "0000abcd", "cap": 10])
    check(r["ok"] as? Bool == false && asked.count == 1 && service.awayPass == nil, "fields in a request asking for one are ignored: it asks, lapses, and no pass exists")

    section("Away pass: making one is refused in plain words, leaving no pass")
    try? SessionAccess.saveSettings(SessionAccessSettings())
    var why = await make(a)
    check(why?.contains("Session access is off") == true && service.awayPass == nil, "with session access off: \(why ?? "made")")
    try? SessionAccess.saveSettings(on)
    let lab = ServerController(root: LabFiles.root, profile: { var p = ServerProfile(); p.name = "Made-up Lab"; p.isLab = true; return p }())
    service.servers = { [a, b, lab] }
    why = await make(lab)
    check(why?.contains("Lab or a test copy") == true && service.awayPass == nil, "for the Lab: \(why ?? "made")")
    check(!AwayPass.offerable([a, b, lab]).contains { $0 === lab }, "and the Lab isn't offered")
    service.servers = { [a, b] }
    b.isTrialCopy = true
    why = await make(b)
    check(why?.contains("Lab or a test copy") == true && service.awayPass == nil, "for a test copy: \(why ?? "made")")
    b.isTrialCopy = false
    let stray = folder("away-stray")
    write("server-port=25586\nserver-ip=127.0.0.1\n", stray.appendingPathComponent("server.properties"))
    if let s = try? await ServerController.adopt(root: stray, name: "Made-up Away Stray") {
        s.profile.software.jarName = jar
        write("stray jar", stray.appendingPathComponent(jar))
        why = await make(s)
        check(why?.contains("isn't in GilaMonster") == true && service.awayPass == nil, "for a server GilaMonster doesn't have: \(why ?? "made")")
    } else { check(false, "couldn't adopt the stray server") }
    why = await make(a, minutes: 4)
    check(why?.contains("at least 5 minutes") == true && service.awayPass == nil, "an end under 5 minutes away: \(why ?? "made")")
    why = await make(a, minutes: 12 * 60 + 1)
    check(why?.contains("no more than 12 hours") == true && service.awayPass == nil, "an end over 12 hours away: \(why ?? "made")")
    for cap in [0, 11, -1] {
        why = await make(a, cap: cap)
        check(why?.contains("between 1 and 10") == true && service.awayPass == nil, "a cap of \(cap): \(why ?? "made")")
    }
    let jarA = a.paths.root.appendingPathComponent(jar)
    try? FileManager.default.removeItem(at: jarA)
    why = await make(a)
    check(why?.contains("couldn't read the server jar") == true && service.awayPass == nil, "a server jar that isn't there: \(why ?? "made")")
    write("made-up server jar for \(a.profile.name)", jarA)
    service.logFile = folder("away-log-is-a-folder")
    why = await make(a)
    check(why?.contains("record of calls couldn't be written") == true && service.awayPass == nil, "a record that can't be written fails closed: \(why ?? "made")")
    service.logFile = logFile
    check(notices.isEmpty, "no refusal told the owner a pass was made")

    section("Away pass: a covered start with nobody online")
    why = await make(a, minutes: 60, cap: 3)
    check(why == nil && service.awayPass?.serverID == a.profile.id && used() == 0, "the owner's click makes a pass for A: \(why ?? "made")")
    check(a.sessionPermission.childrenMayPlay, "on a server where children may play (owner, 2026-12-06)")
    why = await make(b)
    check(why?.contains("already running") == true && service.awayPass?.serverID == a.profile.id, "a second pass is refused while one runs: \(why ?? "made")")
    equal(notices.count, 1, "making it told the owner once")
    asked.removeAll(); notices.removeAll()
    r = await call("start", "Made-up Away A")
    check(r["ok"] as? Bool == true && asked.isEmpty && used() == 1, "a start on A goes ahead without asking and uses one slot: \(r)")
    check(notices.count == 1 && notices[0].text.contains("Made-up Away A") && notices[0].text.contains("1 of 3") && !notices[0].urgent, "with one notice: \(notices.first?.text ?? "")")
    check(a.console.contains { $0.text.contains("Away pass, and nobody was online: Start Made-up Away A") }, "and a line in A's console")
    check(service.awayPass?.actions.last?.action == .start, "and a line for the menu")
    check(a.state == .stopped && !a.blockers.isEmpty, "and the made-up server didn't launch (no EULA), so nothing ran")

    section("Away pass: what it doesn't cover")
    r = await call("start", "Made-up Away B")
    check(r["ok"] as? Bool == false && asked.count == 1 && asked[0].server == "Made-up Away B" && used() == 1, "a start on another server asks, using no slot")
    for act in [SessionAction.publish, .hostingAdd, .gateCheck, .runCommand, .hostingStart, .hostingStop, .handoff] {
        let c = await service.coveredWithoutAsking(act, server: a)
        check(c == .ask && !AwayPass.covers(act), "\(act.rawValue) never rides the pass")
    }
    r = await call("hosting-start", "Made-up Away A")
    check(r["ok"] as? Bool == false && asked.count == 2 && asked.last?.action == .hostingStart && used() == 1, "pack serving on A still asks")
    try? a.setChildrenMayPlay(false)
    try? a.setStandingPermission(true)
    r = await call("start", "Made-up Away A")
    check(r["ok"] as? Bool == true && asked.count == 2 && used() == 1, "standing permission goes first and uses no slot")
    try? a.setStandingPermission(false)
    try? a.setChildrenMayPlay(true)

    section("Away pass: who's online")
    service.online = { _ in .someone(1) }
    r = await call("start", "Made-up Away A")
    check(r["ok"] as? Bool == false && asked.count == 3 && used() == 1, "with someone online it asks, and lapses, using no slot")
    service.online = { _ in .unsure("made-up reason") }
    r = await call("start", "Made-up Away A")
    check(r["ok"] as? Bool == false && error(r).contains("away pass covers this") && asked.count == 3 && used() == 1, "when that can't be told it's refused without asking: \(error(r))")
    service.online = { _ in .nobody }

    section("Away pass: busy and backups")
    try? a.beginBusy("A made-up backup")
    r = await call("start", "Made-up Away A")
    a.endBusy()
    check(r["ok"] as? Bool == false && error(r).contains("in progress") && used() == 1, "a busy server is refused with the slot unused")
    let job = UUID()
    Backups.inFlight.with { $0[job] = Backups.Job(process: nil, partial: folder("away-partial").appendingPathComponent("x.part"), server: "Made-up Away A", started: Date(), expected: 1) }
    r = await call("start", "Made-up Away A")
    Backups.inFlight.with { $0[job] = nil }
    check(r["ok"] as? Bool == false && error(r).contains("backup") && used() == 1, "a backup being written is refused with the slot unused")

    section("Away pass: the cap")
    r = await call("start", "Made-up Away A")
    check(r["ok"] as? Bool == true && used() == 2, "the second slot")
    notices.removeAll()
    r = await call("start", "Made-up Away A")
    check(r["ok"] as? Bool == true && service.awayPass == nil && service.lastAwayPass?.why == .capReached && service.lastAwayPass?.pass.used == 3,
          "the last slot goes ahead and ends the pass")
    check(notices.count == 2 && notices.last?.text.contains("used its last action") == true, "with a notice for the action and one for the end")
    let before = asked.count
    r = await call("start", "Made-up Away A")
    check(r["ok"] as? Bool == false && asked.count == before + 1, "then it asks again")

    section("Away pass: a pass ended while the online check runs")
    _ = await make(a)
    service.online = { _ in service.endAwayPass(.revoked); return .nobody }
    r = await call("start", "Made-up Away A")
    check(r["ok"] as? Bool == false && asked.count == before + 2 && service.lastAwayPass?.why == .revoked, "it asks as usual")
    service.online = { _ in .nobody }

    section("Away pass: the clocks")
    _ = await make(a, minutes: 30)
    tick += 30 * 60 * 1_000_000_000
    r = await call("start", "Made-up Away A")
    check(r["ok"] as? Bool == false && service.lastAwayPass?.why == .timeUp && service.awayPass == nil, "the monotonic tick ends it, with the wall clock unchanged")
    _ = await make(a, minutes: 30)
    clock = clock.addingTimeInterval(30 * 60)
    service.lapseAwayPass()
    check(service.lastAwayPass?.why == .timeUp && service.awayPass == nil, "a wall clock moved forward ends it early")
    _ = await make(a, minutes: 30)
    clock = clock.addingTimeInterval(-60)
    r = await call("start", "Made-up Away A")
    check(r["ok"] as? Bool == false && service.lastAwayPass?.why == .clockBack, "a wall clock set back before the click ends it")
    check(notices.last?.urgent == true, "and that's told urgently")
    clock = clock.addingTimeInterval(60)
    _ = await make(a, minutes: 30)
    tick -= 1
    service.lapseAwayPass()
    check(service.lastAwayPass?.why == .clockBack, "a tick before the click ends it")
    tick += 1

    section("Away pass: Turn Off, revoke and End")
    _ = await make(a)
    service.turnOff(settingsFile: folder("away-off").appendingPathComponent("session-access.json"))
    check(service.awayPass == nil && service.lastAwayPass?.why == .turnedOff, "Turn Off ends it")
    _ = await make(a)
    service.epoch += 1
    r = await call("start", "Made-up Away A")
    check(r["ok"] as? Bool == false && service.lastAwayPass?.why == .turnedOff, "a moved epoch alone ends it")
    _ = await make(a)
    service.revokeToday()
    check(service.awayPass == nil && service.lastAwayPass?.why == .revoked, "Revoke Today's Allows ends it")
    _ = await make(a)
    service.endAwayPass(.revoked)
    check(service.awayPass == nil && service.lastAwayPass?.why == .revoked, "End Away Pass ends it")

    section("Away pass: the jars and waiting changes")
    _ = await make(a)
    write("made-up server jar, changed", jarA)
    r = await call("start", "Made-up Away A")
    check(r["ok"] as? Bool == false && service.lastAwayPass?.why == .jarChanged && notices.last?.urgent == true, "a server jar with different bytes ends it, urgently")
    _ = await make(a)
    write("made-up plugin", a.paths.plugins.appendingPathComponent("MadeUpPlugin.jar"))
    r = await call("start", "Made-up Away A")
    check(r["ok"] as? Bool == false && service.lastAwayPass?.why == .jarChanged, "a new plugin jar ends it")
    _ = await make(a)
    a.enqueue(PendingChange(kind: .config(path: "made-up.yml"), summary: "A made-up change"))
    r = await call("start", "Made-up Away A")
    check(r["ok"] as? Bool == false && service.lastAwayPass?.why == .jarChanged, "a new waiting change ends it")
    _ = await make(a)
    chmod(jarA.path, 0)
    r = await call("start", "Made-up Away A")
    chmod(jarA.path, 0o644)
    check(r["ok"] as? Bool == false && service.lastAwayPass?.why == .jarUnreadable, "a server jar that can't be read ends it")

    section("Away pass: plugins/update and staged files (K1024 review F1, F2)")
    let updateA = a.paths.plugins.appendingPathComponent("update", isDirectory: true)
    _ = await make(a)
    try? FileOps.ensureDir(updateA)
    write("made-up update jar", updateA.appendingPathComponent("MadeUpUpdate.jar"))
    r = await call("start", "Made-up Away A")
    check(r["ok"] as? Bool == false && service.lastAwayPass?.why == .jarChanged && used() == nil, "a jar placed in plugins/update after the pass is made ends it on the next covered call")
    try? FileManager.default.removeItem(at: updateA)
    let stagedA = a.paths.staged.appendingPathComponent("MadeUpStaged.jar")
    try? FileOps.ensureDir(a.paths.staged)
    write("made-up staged jar", stagedA)
    let stagedChange = PendingChange(kind: .pluginInstall(name: "MadeUpStaged", stagedFile: "MadeUpStaged.jar", finalName: "MadeUpStaged.jar", replaces: nil, upstreamID: nil), summary: "Install MadeUpStaged")
    a.enqueue(stagedChange)
    why = await make(a)
    check(why == nil, "a pass is made with a staged plugin waiting: \(why ?? "made")")
    write("made-up staged jar, swapped in place", stagedA)
    r = await call("start", "Made-up Away A")
    check(r["ok"] as? Bool == false && service.lastAwayPass?.why == .jarChanged && a.pending.contains { $0.id == stagedChange.id },
          "a staged file overwritten in place, with the same change id, ends it")
    try? FileManager.default.removeItem(at: stagedA)
    why = await make(a)
    check(why?.contains("couldn't read") == true && service.awayPass == nil, "a staged file that's gone means no pass: \(why ?? "made")")
    a.discard(stagedChange)

    section("Away pass: a jar swapped in during the online check (K1024 review F4)")
    _ = await make(a)
    let swapped = a.paths.plugins.appendingPathComponent("MadeUpSwapped.jar")
    service.online = { _ in write("made-up plugin swapped in mid-check", swapped); return .nobody }
    asked.removeAll()
    r = await call("start", "Made-up Away A")
    service.online = { _ in .nobody }
    check(r["ok"] as? Bool == false && service.lastAwayPass?.why == .jarChanged && service.lastAwayPass?.pass.used == 0,
          "the print is read again after the online check, so the pass ends with its slot unused")
    check(asked.count == 1, "and the session asks as usual")
    try? FileManager.default.removeItem(at: swapped)

    section("Away pass: a lapsed pass replaced (K1024 review F5)")
    _ = await make(a, minutes: 30)
    let lapsedID = service.awayPass?.id
    tick += 30 * 60 * 1_000_000_000
    check(service.awayPass?.id == lapsedID, "a pass whose time ran out between minute checks is still held")
    why = await make(a, minutes: 30)
    check(why == nil && service.awayPass != nil && service.awayPass?.id != lapsedID, "a new pass replaces it: \(why ?? "made")")
    check(service.lastAwayPass?.pass.id == lapsedID && service.lastAwayPass?.why == .timeUp, "the lapsed one is the last pass, with its reason")
    check(SessionAccess.recentLog(500, from: logFile).contains { $0.call == "away-pass-ended" && $0.pass == lapsedID && $0.endReason == .timeUp },
          "and its away-pass-ended line is written")
    service.endAwayPass(.revoked)

    section("Away pass: quitting writes its end (K1024 review F6)")
    _ = await make(a)
    let quitID = service.awayPass?.id
    notices.removeAll()
    service.appWillQuit()
    check(service.awayPass == nil && service.lastAwayPass?.why == .turnedOff, "the quit hook's service method ends the pass as turned off")
    check(SessionAccess.recentLog(500, from: logFile).contains { $0.call == "away-pass-ended" && $0.pass == quitID && $0.endReason == .turnedOff },
          "with an away-pass-ended line in the record")
    check(notices.isEmpty, "and no notice or speech as the app goes away")
    service.appWillQuit()
    check(service.lastAwayPass?.pass.id == quitID, "with no pass running it does nothing")

    section("Away pass: control and bidi characters in notices (K1024 review F7)")
    let plainName = a.profile.name
    a.profile.name = "Made-up\u{202E}Away\u{2066}\nA\u{0007}\u{2028}"
    notices.removeAll()
    _ = await make(a)
    r = await call("start", a.profile.name)
    check(r["ok"] as? Bool == true, "a start on the oddly named server goes ahead: \(r)")
    service.endAwayPass(.revoked)
    a.profile.name = plainName
    let bad: (Unicode.Scalar) -> Bool = { [.control, .format, .lineSeparator, .paragraphSeparator].contains($0.properties.generalCategory) }
    check(notices.count == 3 && !notices.contains { $0.text.unicodeScalars.contains(where: bad) }, "made, went ahead and ended notices carry no control or bidi characters")
    check(notices.first?.text.contains("Made-upAwayA") == true, "and the name is still there, cleaned: \(notices.first?.text ?? "")")

    section("Away pass: its server gone")
    _ = await make(a)
    service.servers = { [b] }
    service.lapseAwayPass()
    check(service.awayPass == nil && service.lastAwayPass?.why == .serverGone, "a server taken out of GilaMonster ends it")
    service.servers = { [a, b] }

    section("Away pass: the record")
    _ = await make(a, cap: 2)
    r = await call("start", "Made-up Away A")
    let id = service.awayPass?.id ?? "none"
    service.logFile = folder("away-log-is-a-folder")
    r = await call("start", "Made-up Away A")
    service.logFile = logFile
    check(r["ok"] as? Bool == false && error(r) == SessionAccessService.noRecord, "a record that can't be written refuses the action")
    check(service.awayPass == nil && service.lastAwayPass?.pass.used == 2 && service.lastAwayPass?.why == .capReached, "and keeps the slot used, so here the pass ends")
    let lines = SessionAccess.recentLog(500, from: logFile)
    let rode = lines.filter { $0.grant == .awayPass && $0.pass == id }
    check(rode.count == 1 && rode[0].passUsed == 1 && rode[0].passCap == 2 && rode[0].passEnds != nil && rode[0].call == "start" && rode[0].caller == "Made-up Away Session",
          "an action on the pass records the grant, the pass, its slots and its end")
    check(lines.contains { $0.call == "away-pass-made" && $0.caller == "owner" && $0.pass == id }, "making it is recorded, by the owner")
    // This pass's end couldn't be written (the record was a folder then), which is best effort; the earlier ends were.
    check(!lines.contains { $0.call == "away-pass-ended" && $0.pass == id }, "an end that can't be recorded is skipped without stopping the end")
    check(lines.contains { $0.call == "away-pass-ended" && $0.caller == "owner" && $0.endReason == .capReached && $0.passUsed == 3 }, "how a pass ended is recorded, by the owner")
    check(lines.contains { $0.grant == .standing } && lines.contains { $0.call == "away-pass-ended" && $0.endReason == .jarUnreadable }, "standing permission and the other ends are told apart")
    let raw = (try? String(contentsOf: logFile, encoding: .utf8)) ?? ""
    check(!raw.isEmpty && !raw.contains(token), "the token is never in the record")

    section("Away pass: kept in memory only")
    check(!(service.awayPass as Any is Encodable) && !(AwayPass.self is Encodable.Type) && !(AwayPass.self is Decodable.Type), "a pass can't be written to or read from a file")
    check(SessionAccessService().awayPass == nil, "a new GilaMonster starts with no pass, so quitting ends it")
    let written = (try? FileManager.default.subpathsOfDirectory(atPath: logDir.path)) ?? []
    equal(written.sorted(), ["calls.jsonl", "calls.refusals.jsonl"], "nothing but the record and its refusals file is written beside it")
    let serverFiles = [rootA, rootB].flatMap { (try? FileManager.default.subpathsOfDirectory(atPath: $0.path)) ?? [] }
    check(!serverFiles.contains { $0.lowercased().contains("away") || $0.lowercased().contains("pass") }, "and no pass file in either server's folder")
    service.endAwayPass(.revoked)
}
