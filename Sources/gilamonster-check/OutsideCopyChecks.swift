import Darwin
import Foundation
import Security
@testable import GilaMonsterCore

/// K898: a copy of a server GilaMonster didn't start (Paper's own restart after a crash, a script, a terminal) is
/// seen, shown as running outside GilaMonster, a second copy is refused, and stopping it needs the owner's yes.
/// Processes and ports are made up through `OutsideCopy.probeStandIn`, so no server or Java is started. The one real
/// process is a `sleep` this check starts in its own folder and ends itself, as the copy a yes is allowed to stop.
@MainActor func outsideCopyChecks() async {
    defer { OutsideCopy.probeStandIn = nil }
    let me = getpid()

    /// A made-up Mac: these processes, these held ports, and whether the list or a port can be read.
    func probe(_ processes: [Int32: OutsideCopy.Facts], held: Set<Int> = [], listable: Bool = true, unreadablePorts: Set<Int> = []) -> OutsideCopy.Probe {
        OutsideCopy.Probe(listPIDs: { listable ? Array(processes.keys) : nil },
                          facts: { processes[$0] },
                          portHeld: { port in unreadablePorts.contains(port) ? nil : held.contains(port) })
    }
    func java(in folder: String?, args: [String]? = ["java", "-Xmx2G", "-jar", "paper.jar", "--nogui"], sameUser: Bool? = true) -> OutsideCopy.Facts {
        OutsideCopy.Facts(executable: "/Library/Java/JavaVirtualMachines/made-up-25.jdk/Contents/Home/bin/java", workingDirectory: folder, arguments: args, sameUser: sameUser)
    }

    section("Outside copies (K898): the search, on a made-up Mac")
    let root = folder("outside-copy-made-up")
    let elsewhere = folder("outside-copy-other-server")
    let ports = [25591, 25592]
    func find(_ p: OutsideCopy.Probe, own: Int32? = nil) -> OutsideCopy.Finding {
        OutsideCopy.find(root: root, jarName: "paper.jar", ports: ports, own: own, probe: p)
    }
    equal(find(probe([:])), .none, "nothing running and the ports free: none found")
    equal(find(probe([501: java(in: elsewhere.path), 502: OutsideCopy.Facts(executable: "/bin/sh", workingDirectory: root.path, arguments: ["sh", "./start.sh"])])), .none,
          "Java in another server's folder, and a shell in this one, aren't this server")
    if case let .running(pid, how) = find(probe([4100: java(in: root.path)])) {
        check(pid == 4100 && how.contains("this server's jar") && how.contains("paper.jar"), "Java running this server's jar in its folder is found: \(how)")
    } else { check(false, "Java in the folder is found") }
    if case let .running(_, how) = find(probe([4100: java(in: root.path, args: nil)])) {
        check(!how.contains("jar"), "its arguments unreadable, it's still found, and the words claim no jar: \(how)")
    } else { check(false, "Java in the folder with unreadable arguments is found") }
    let link = folder("outside-copy-links").appendingPathComponent("through-a-link")
    try? FileManager.default.createSymbolicLink(at: link, withDestinationURL: root)
    if case .running = find(probe([4200: java(in: link.path)])) { check(true, "a folder reached through a link counts as the same folder") }
    else { check(false, "a folder reached through a link counts as the same folder") }
    if case let .running(pid, how) = find(probe([4300: java(in: root.path, args: ["java", "-jar", "other.jar"]), 4301: java(in: root.path)])) {
        check(pid == 4301 && how.contains("2 Java programs") && how.contains("process 4300"), "two in the folder, one running this server's jar: that one is the copy, and the other is named: \(how)")
    } else { check(false, "the copy running this server's jar is chosen (review M4)") }
    if case let .several(pids, how) = find(probe([4300: java(in: root.path), 4301: java(in: root.path)])) {
        check(pids == [4300, 4301] && how.contains("4300 and 4301") && how.contains("can't tell"), "two both running this server's jar: several, both named: \(how)")
    } else { check(false, "two copies of the same jar are several (review M4)") }
    if case let .several(pids, _) = find(probe([4300: java(in: root.path, args: nil), 4301: java(in: root.path, args: ["java", "-jar", "x.jar"]), 4302: java(in: root.path, args: ["java", "-jar", "y.jar"])])) {
        check(pids == [4300, 4301, 4302], "three, none running this server's jar: several")
    } else { check(false, "three copies with no matching jar are several") }
    check(!OutsideCopy.canOfferStop(.several(pids: [1, 2], how: "x")) && !OutsideCopy.canOfferStop(.unsure("x")) && OutsideCopy.canOfferStop(.running(pid: 1, how: "x")),
          "only a single clear copy is offered a stop")
    let severalWords = OutsideCopy.stopRefusal(.several(pids: [4300, 4301], how: "2 Java programs are running in this server's folder, processes 4300 and 4301, and GilaMonster can't tell which one is the server."), server: "Made-up Server") ?? ""
    check(severalWords.contains("4300 and 4301") && severalWords.contains("Nothing was stopped"), "a stop of several says why and names the processes: \(severalWords)")
    check(OutsideCopy.bannerDetail(.several(pids: [4300, 4301], how: "2 Java programs are running in this server's folder, processes 4300 and 4301, and GilaMonster can't tell which one is the server."), pid: 4300).contains("won't offer to stop one"),
          "and the banner says it won't offer a stop")
    equal(find(probe([4100: java(in: root.path)]), own: 4100), .none, "the copy GilaMonster started itself is never reported as outside")
    equal(find(probe([me: java(in: root.path)])), .none, "nor is GilaMonster's own process")
    equal(find(probe([4400: java(in: nil, sameUser: false)])), .none, "another user's Java, which can't be looked into, isn't counted")
    if case let .unsure(why) = find(probe([4400: java(in: nil, sameUser: true)])) {
        check(why.contains("process 4400") && why.contains("End that program, then try again"), "one of ours hiding its folder is unsure, named, with how to clear it (review M3): \(why)")
    } else { check(false, "one of our Java programs hiding its folder is unsure") }
    if case let .unsure(why) = find(probe([4400: java(in: nil), 4401: java(in: nil)])) {
        check(why.contains("processes 4400 and 4401") && why.contains("End those programs"), "two hidden: both named: \(why)")
    } else { check(false, "two hidden Java programs are unsure") }
    if case let .unsure(why) = find(probe([4402: OutsideCopy.Facts(executable: nil, workingDirectory: nil, sameUser: true)])) {
        check(why.contains("process 4402"), "one of ours whose program can't be read is unsure, not skipped (review L5): \(why)")
    } else { check(false, "an unreadable program of ours is unsure (review L5)") }
    equal(find(probe([4403: OutsideCopy.Facts(executable: nil, workingDirectory: nil, sameUser: false)])), .none, "another user's unreadable program isn't counted")
    let unsureWords = OutsideCopy.refusal(find(probe([4400: java(in: nil)])), server: "Made-up Server")?.detail ?? ""
    check(unsureWords.contains("4400") && unsureWords.contains("End that program") && unsureWords.contains("won't start the server"), "the refused start names it too: \(unsureWords)")
    if case .unsure = find(probe([4400: java(in: nil, sameUser: nil)])) { check(true, "Java whose owner can't be read, hiding its folder, is unsure") }
    else { check(false, "Java whose owner can't be read, hiding its folder, is unsure") }
    if case let .unsure(why) = find(probe([:], listable: false)) { check(why.contains("couldn't read the list"), "an unreadable process list is unsure: \(why)") }
    else { check(false, "an unreadable process list is unsure") }
    if case let .unsure(why) = find(probe([:], unreadablePorts: [25592])) { check(why.contains("25592"), "a port that can't be checked is unsure: \(why)") }
    else { check(false, "a port that can't be checked is unsure") }
    equal(find(probe([:], held: [25592])), .portHeld(25592), "a held port with nothing visible in the folder is reported")
    equal(find(probe([4100: java(in: root.path)], listable: true, unreadablePorts: [25591])).isRunning, true, "a copy in the folder is named even when a port can't be checked")
    for finding in [OutsideCopy.Finding.running(pid: 1, how: "x."), .portHeld(25591), .unsure("x")] {
        check(OutsideCopy.refusal(finding, server: "Made-up Server") != nil, "every finding but none refuses a start: \(finding)")
    }
    check(OutsideCopy.refusal(.none, server: "Made-up Server") == nil, "none refuses nothing")
    let words = [OutsideCopy.refusal(.running(pid: 7, how: "A Java program is running in this server's folder."), server: "Made-up Server")!,
                 OutsideCopy.refusal(.unsure("GilaMonster couldn't read the list of programs running on this Mac"), server: "Made-up Server")!]
    check(words[0].title == "Made-up Server is already running outside GilaMonster" && words[0].detail.contains("won't start a second copy"), "the refusal says what and why: \(words[0])")
    check(words[1].detail.contains("won't start the server"), "unsure says it won't start: \(words[1].detail)")
    check(!(words.map { $0.title + $0.detail } + [OutsideCopy.stopQuestion(server: "Made-up Server").message]).joined().contains("\u{2014}"), "the words have no long dashes")
    // The jar name is another program's argument: nothing in it may reorder, hide or break the line (review L6).
    let sneaky = "pa\u{202E}raj.\u{2066}x\nfake line\r\u{2028}\u{0007}per.jar"
    let shown = OutsideCopy.describe(["java", "-jar", sneaky], jarName: "paper.jar")
    check(!shown.unicodeScalars.contains { [.control, .format, .lineSeparator, .paragraphSeparator].contains($0.properties.generalCategory) },
          "control, line-break and bidi characters are taken out of the jar name: \(shown.debugDescription)")
    check(!shown.contains("this server's jar"), "and a look-alike isn't called this server's jar")
    let long = OutsideCopy.describe(["java", "-jar", String(repeating: "a", count: 500) + ".jar"], jarName: "paper.jar")
    check(long.count < 200 && long.contains("\u{2026}"), "a very long jar name is cut short: \(long.count) characters")
    for finding in [OutsideCopy.find(root: root, jarName: "paper.jar", ports: [], own: nil, probe: probe([4500: java(in: root.path, args: ["java", "-jar", sneaky])]))] {
        let words = (OutsideCopy.refusal(finding, server: "Made-up Server")?.detail ?? "") + OutsideCopy.bannerDetail(finding, pid: 4500)
        check(!words.unicodeScalars.contains { [.control, .format, .lineSeparator, .paragraphSeparator].contains($0.properties.generalCategory) },
              "the refusal and the banner built from it are clean too")
    }
    check(OutsideCopy.isJava("/usr/bin/java") && !OutsideCopy.isJava("/usr/bin/javac") && !OutsideCopy.isJava("/bin/sh"), "only the java program itself counts as Java")

    section("Outside copies (K898): the real probe reads this Mac without starting anything")
    let real = OutsideCopy.Probe.system
    let listed = real.listPIDs()
    check((listed?.count ?? 0) > 1 && listed?.contains(me) == true, "the process list is read and includes this check")
    let mine = real.facts(me)
    check(mine?.sameUser == true && mine?.executable?.hasSuffix("gilamonster-check") == true, "this check's own program and owner are read from the kernel")
    check(mine?.workingDirectory == nil && mine?.arguments == nil, "and a program that isn't Java isn't looked into further")
    check(SystemProcesses.arguments(me)?.first?.hasSuffix("gilamonster-check") == true && SystemProcesses.arguments(me)?.contains("--outside-copy") == CommandLine.arguments.contains("--outside-copy"),
          "the argument reader returns this check's own arguments")
    check(real.facts(Int32.max - 7) == nil, "a process that isn't there reads as gone")
    check(mine?.started != nil && mine?.started == real.facts(me)?.started, "its start time is read, and reads the same twice")
    // A zombie (exited, not yet reaped) can't be read, yet still answers kill(pid, 0). Observed on this Mac: such
    // processes were the only ones whose program couldn't be read. It must read as gone, so it never makes Start unsure.
    var zombie: pid_t = 0
    let spawned = "/usr/bin/true".withCString { path in
        var argv: [UnsafeMutablePointer<CChar>?] = [strdup(path), nil]
        defer { free(argv[0]) }
        return posix_spawn(&zombie, path, nil, nil, &argv, nil)
    }
    if spawned == 0 {
        var waited = 0
        while waited < 100, SystemProcesses.kinfo(zombie)?.kp_proc.p_stat != CChar(SZOMB) { usleep(20_000); waited += 1 }
        check(SystemProcesses.kinfo(zombie)?.kp_proc.p_stat == CChar(SZOMB) && kill(zombie, 0) == 0, "a zombie made for the check is there")
        check(real.facts(zombie) == nil, "and reads as gone, not as an unreadable program")
        var status: Int32 = 0
        waitpid(zombie, &status, 0)
    } else { check(false, "couldn't make a zombie for the check: \(spawned)") }
    // The port probe can say it holds, it's free, or it can't tell; a listener this check opens on loopback is seen.
    // A listener is a port opened, so it runs only with --with-ports: the default set promises none, and its
    // audit fails when the watch catches one, even for the moment this one is open (K1006 CI, 2026-12-08).
    if !portsAllowed {
        needsPorts("Outside copies: the port probe against a loopback listener")
    } else {
        let listener = socket(AF_INET, SOCK_STREAM, 0)
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size); address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = INADDR_LOOPBACK.bigEndian; address.sin_port = 0
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let bound = withUnsafeMutablePointer(to: &address) { a in a.withMemoryRebound(to: sockaddr.self, capacity: 1) {
            bind(listener, $0, length) == 0 && listen(listener, 1) == 0 && getsockname(listener, $0, &length) == 0 } }
        if listener >= 0, bound {
            let held = Int(UInt16(bigEndian: address.sin_port))
            let saved = SystemInfo.portProbeStandIn
            SystemInfo.portProbeStandIn = nil
            equal(SystemInfo.portState(held), true, "a port held on loopback reads as held")
            close(listener)
            check(SystemInfo.portState(held) != nil, "and once closed, it reads as held or free, never unknown")
            SystemInfo.portProbeStandIn = saved
        } else { check(false, "couldn't open a loopback listener for the check"); if listener >= 0 { close(listener) } }
    }
    equal(SystemProcesses.portHeld(0), nil, "a port out of range can't be told")

    section("Outside copies (K898): a made-up server sees the copy, refuses a second, and says so")
    let serverRoot = folder("outside-copy-server")
    write("server-port=25594\nserver-ip=127.0.0.1\nenable-rcon=true\nrcon.port=25595\nmotd=made up\n", serverRoot.appendingPathComponent("server.properties"))
    guard let server = try? await ServerController.adopt(root: serverRoot, name: "Made-up Outside") else { check(false, "couldn't adopt a made-up server"); return }
    equal(server.serverPorts, [25594, 25595], "the ports a second copy would collide on: game and remote console")
    var launches = 0
    ServerProcess.launchObserver = { _, _, _ in launches += 1 }
    defer { ServerProcess.launchObserver = nil }
    final class Count: @unchecked Sendable { var n = 0 }
    let portLooks = Count()
    let counting = probe([:])
    OutsideCopy.probeStandIn = OutsideCopy.Probe(listPIDs: counting.listPIDs, facts: counting.facts, portHeld: { _ in portLooks.n += 1; return false })
    await server.detectExternalServer()
    equal(portLooks.n, 0, "the five-second look binds no port (review L7)")
    _ = await server.preflight()
    check(portLooks.n >= 2, "Start's checks look at both ports: \(portLooks.n)")
    OutsideCopy.probeStandIn = probe([4500: java(in: serverRoot.path)])
    await server.detectExternalServer()
    equal(server.state, .external(pid: 4500), "a copy in its folder shows as running outside GilaMonster")
    equal(server.state.title, "Running outside GilaMonster", "with that title")
    equal(server.state.inSentence, "running outside GilaMonster", "and GilaMonster keeps its capitals in a sentence")
    check(!server.canStartNow, "Start can't be pressed")
    await server.start()
    check(launches == 0 && server.state == .external(pid: 4500), "a start launches nothing")
    check(server.blockers.first?.kind == .alreadyRunning && server.blockers.first?.title.contains("already running outside GilaMonster") == true,
          "and says why in plain words: \(server.blockers.map(\.title))")
    server.blockers = []
    OutsideCopy.probeStandIn = probe([:], listable: false)
    await server.detectExternalServer()
    check(server.state == .external(pid: 4500) || !SystemInfo.isAlive(pid: 4500), "unsure keeps a copy seen before shown while that process lives")
    OutsideCopy.probeStandIn = probe([:])
    await server.detectExternalServer()
    equal(server.state, .stopped, "once it's seen gone, the server shows stopped")
    equal(server.outsideCopy, .none, "with nothing outside")

    OutsideCopy.probeStandIn = probe([:], listable: false)
    await server.detectExternalServer()
    equal(server.state, .stopped, "unsure, with nothing seen before, stays stopped")
    check(server.canStartNow, "so Start can be pressed")
    await server.start()
    check(launches == 0 && server.process == nil, "but an unsure start launches nothing")
    check(server.blockers.contains { $0.kind == .alreadyRunning && $0.title.contains("couldn't tell") }, "and says it couldn't tell: \(server.blockers.map(\.title))")
    server.blockers = []
    OutsideCopy.probeStandIn = probe([:], unreadablePorts: [25594])
    let cantTell = await server.preflight()
    check(cantTell.contains { $0.kind == .alreadyRunning && $0.detail.contains("couldn't check whether port 25594") }, "a port that can't be checked refuses a start (review L5): \(cantTell.map(\.detail))")
    OutsideCopy.probeStandIn = probe([:], held: [25595])
    let rconBusy = await server.preflight()
    check(rconBusy.contains { $0.kind == .portBusy(25595) }, "the remote console's port held refuses a start too: \(rconBusy.map(\.title))")
    OutsideCopy.probeStandIn = probe([:], held: [25594])
    let gameBusy = await server.preflight()
    equal(gameBusy.filter { $0.kind == .portBusy(25594) }.count, 1, "a held game port is said once")
    OutsideCopy.probeStandIn = probe([:])
    let clear = await server.preflight()
    check(!clear.contains { $0.kind == .alreadyRunning }, "nothing outside, nothing about it in the way")

    // The session channel: status, start, restart and stop of the outside copy.
    let (path, _) = throwawayKeychain("outside-copy")
    var kc: SecKeychain?
    guard SecKeychainOpen(path, &kc) == errSecSuccess, let kc else { check(false, "couldn't open the throwaway keychain"); return }
    let service = SessionAccessService()
    service.keychain = kc
    service.logFile = folder("outside-copy-log").appendingPathComponent("calls.jsonl")
    service.servers = { [server] }
    var on = SessionAccessSettings(); on.enabled = true
    try? SessionAccess.saveSettings(on)
    defer { try? SessionAccess.saveSettings(SessionAccessSettings()) }
    guard let token = checkedSessionToken(kc, for: "Outside copies") else { return }
    func call(_ name: String) async -> [String: Any] {
        service.deniedUntil.removeAll(); service.askTimes.removeAll(); SessionAccess.resetRefusalWindow()
        let body: [String: Any] = ["token": token, "caller": "Made-up Session", "call": name, "server": "Made-up Outside"]
        let reply = await service.answer(try! JSONSerialization.data(withJSONObject: body))
        return (try? JSONSerialization.jsonObject(with: reply)) as? [String: Any] ?? [:]
    }
    func error(_ r: [String: Any]) -> String { r["error"] as? String ?? "" }

    // The copy a yes may stop: a sleep this check starts in the server's folder, described to GilaMonster as Java.
    let copy = Process()
    copy.executableURL = URL(fileURLWithPath: "/bin/sleep")
    copy.arguments = ["60"]
    copy.currentDirectoryURL = serverRoot
    copy.standardInput = FileHandle.nullDevice
    copy.standardOutput = FileHandle.nullDevice
    copy.standardError = FileHandle.nullDevice
    do { try copy.run() } catch { check(false, "couldn't start the stand-in copy: \(error)"); return }
    defer { if copy.isRunning { copy.terminate(); copy.waitUntilExit() } }
    let pid = copy.processIdentifier
    /// What the stand-in reports for the copy, changed below to play a process number handed to something else.
    final class Look: @unchecked Sendable {
        var started: UInt64?; var folder: String; var extra: [Int32: OutsideCopy.Facts] = [:]
        init(started: UInt64?, folder: String) { self.started = started; self.folder = folder }
    }
    let realStart = SystemProcesses.startTime(pid)
    check(realStart != nil, "the stand-in copy's real start time is read")
    let look = Look(started: realStart, folder: serverRoot.path)
    OutsideCopy.probeStandIn = OutsideCopy.Probe(
        listPIDs: { [pid] + look.extra.keys },
        facts: { p in p == pid && SystemInfo.isAlive(pid: pid) ? OutsideCopy.Facts(executable: "/made-up/bin/java", workingDirectory: look.folder, arguments: ["java", "-jar", "paper.jar"], started: look.started) : look.extra[p] },
        portHeld: { _ in false })
    func askedCount() -> Int { StopLog.read(StopLog.file(server.paths)).filter { $0.event == .asked }.count }

    section("Outside copies (K898): sessions see it, can't start a second, and stopping it asks")
    // Status reads what the server's five-second tick last saw, so the check runs that look first.
    await server.detectExternalServer()
    var r = await call("status")
    let row = (r["servers"] as? [[String: Any]])?.first ?? [:]
    check(row["state"] as? String == "Running outside GilaMonster" && row["runningOutside"] as? Bool == true && row["outsidePid"] as? Int == Int(pid),
          "status says it's running outside GilaMonster, with its process: \(row)")
    check((row["outsideNote"] as? String)?.contains("asks the owner") == true, "and that stopping it asks the owner")
    r = await call("start")
    check(r["ok"] as? Bool == false && error(r).contains("already running outside GilaMonster") && error(r).contains("won't start a second copy"),
          "a session start is refused in plain words: \(error(r))")
    check(launches == 0, "and launches nothing")
    r = await call("restart")
    check(r["ok"] as? Bool == false && error(r).contains("can't be restarted from here"), "a restart is refused: \(error(r))")

    section("Outside copies (K898 review H1): quitting leaves a copy it didn't start alone")
    check(!server.isLeftOver, "a copy with no pid file of GilaMonster's isn't a left-over")
    check(ServerController.leftOvers([server]).isEmpty && ServerController.outsideCopies([server]).count == 1, "so no quit path picks it to stop, and it's listed as outside")
    var asks = askedCount()
    for each in ServerController.leftOvers([server]) { await each.stopExternalServer(by: .quit) }
    check(copy.isRunning && askedCount() == asks, "a quit's stops leave it running and record no stop")
    let quitText = QuitWording.make(running: ["Made-up Live"], leftOver: [], outside: ["Made-up Outside"], packHost: false, sessionAccess: false)
    check(!quitText.title.contains("Made-up Outside") && !quitText.stopButton.contains("Made-up Outside") && quitText.title.contains("Made-up Live"),
          "the Quit alert never says it stops the outside copy: \(quitText.title) / \(quitText.stopButton)")
    check(quitText.detail.contains("Made-up Outside keeps running") && quitText.detail.contains("leaves it alone"), "and says it keeps running: \(quitText.detail)")
    try? JSONStore.save(pid, to: server.paths.pid)
    await server.detectExternalServer()
    check(server.isLeftOver && ServerController.leftOvers([server]).count == 1, "with GilaMonster's own pid file naming that process, it's a left-over, as before")
    try? FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-3600)], ofItemAtPath: server.paths.pid.path)
    await server.detectExternalServer()
    check(!server.isLeftOver, "a pid file written before that process started (its number reused) doesn't make it a left-over")
    try? FileManager.default.removeItem(at: server.paths.pid)
    await server.detectExternalServer()
    check(!server.isLeftOver && server.state == .external(pid: pid), "without the file it's an outside copy again")

    section("Outside copies (K898 review M4): several copies in the folder offer no stop")
    look.extra = [pid + 100_000: OutsideCopy.Facts(executable: "/made-up/bin/java", workingDirectory: serverRoot.path, arguments: ["java", "-jar", "paper.jar"], started: 1)]
    await server.detectExternalServer()
    if case let .several(pids, _) = server.outsideCopy { check(pids.contains(pid) && pids.count == 2, "two running this server's jar are several") }
    else { check(false, "two running this server's jar are several: \(server.outsideCopy)") }
    r = await call("status")
    let severalRow = (r["servers"] as? [[String: Any]])?.first ?? [:]
    check((severalRow["outsidePids"] as? [Int])?.count == 2 && (severalRow["outsideNote"] as? String)?.contains("won't stop one") == true, "status names both and says no stop: \(severalRow)")
    var askedSeveral: [SessionApproval] = []
    service.onAsk = { a in askedSeveral.append(a); service.resolve(a.id, allow: true) }
    r = await call("stop")
    check(r["ok"] as? Bool == false && askedSeveral.isEmpty && error(r).contains("\(pid)") && copy.isRunning, "a session stop is refused naming them, and nobody is asked: \(error(r))")
    asks = askedCount()
    let severalStop = await server.stopExternalServer(by: .button("Stop It, for a server running outside GilaMonster"))
    check(!severalStop && copy.isRunning && askedCount() == asks, "and the controller signals nothing")
    look.extra = [:]
    await server.detectExternalServer()
    check(server.outsideCopy.isRunning, "with the other gone, it's one clear copy again")

    section("Outside copies (K898 review M2): the process is checked again straight before the signal")
    look.started = (realStart ?? 0) + 1
    asks = askedCount()
    var signalled = await server.stopExternalServer(by: .button("Stop It, for a server running outside GilaMonster"))
    check(!signalled && copy.isRunning && askedCount() == asks, "a process number now on a later process is never signalled")
    look.started = realStart
    await server.detectExternalServer()
    look.folder = elsewhere.path
    signalled = await server.stopExternalServer(by: .button("Stop It, for a server running outside GilaMonster"))
    check(!signalled && copy.isRunning, "nor one now running in another folder")
    look.folder = serverRoot.path
    await server.detectExternalServer()
    // Changed during the wait for another backup tool's copy: the look after the wait catches it.
    if let holder = LockHolder(serverRoot, line: "copy PlayBackup PID") {
        let stopping = Task { @MainActor in await server.stopExternalServer(by: .button("Stop It, for a server running outside GilaMonster")) }
        await checkUntil(5, "the stop waits for the other tool") { server.stopWait != nil }
        look.started = (realStart ?? 0) + 1
        asks = askedCount()
        server.stopAnyway()
        signalled = await stopping.value
        check(!signalled && copy.isRunning && askedCount() == asks, "a process that changed while the stop waited is never signalled")
        check(server.stopLock == nil, "and no hold is kept for it")
        holder.stop()
        look.started = realStart
        await server.detectExternalServer()
    } else { check(false, "the lock holder started") }
    // The hold kept after a stop ends once the number is no longer that process.
    _ = server.checkStopLock()
    if server.stopLock?.isHeld == true {
        final class Flag: @unchecked Sendable { var same = true }
        let flag = Flag()
        server.keepStopLockUntilGone(pid, stillSame: { flag.same })
        try? await Task.sleep(for: .milliseconds(1500))
        check(server.stopLock != nil, "the hold stays while it's the same process")
        flag.same = false
        await checkUntil(5, "and ends once it isn't, though the number is still in use") { server.stopLock == nil }
        check(copy.isRunning, "with the copy itself left running")
    } else { check(false, "a stop hold was taken for the check") }
    if server.stopLock != nil { server.stopLock?.release(); server.stopLock = nil }

    service.onAsk = nil
    r = await call("stop")
    check(r["ok"] as? Bool == false && error(r).contains("couldn't ask the owner") && copy.isRunning, "with nobody to ask, the stop is refused and the copy keeps running: \(error(r))")
    var asked: [SessionApproval] = []
    service.onAsk = { a in asked.append(a); service.resolve(a.id, allow: false) }
    r = await call("stop")
    check(asked.count == 1 && asked.first?.outside == true, "a stop of the outside copy asks the owner")
    check(asked.first?.sentence.hasPrefix("Stop the outside copy of Made-up Outside") == true, "the prompt says it's the outside copy: \(asked.first?.sentence ?? "")")
    check(asked.first?.canAllowForToday == false, "and offers no Allow for today")
    check(r["ok"] as? Bool == false && error(r) == "The owner said no." && copy.isRunning, "a no leaves it running: \(error(r))")
    try? server.setChildrenMayPlay(false)
    try? server.setStandingPermission(true)
    check(server.sessionPermission.skipsPrompt, "standing permission set for the next check")
    asked = []
    r = await call("stop")
    check(asked.count == 1 && copy.isRunning, "standing permission never covers stopping a copy GilaMonster didn't start: it still asks")
    try? server.setStandingPermission(false)
    try? server.setChildrenMayPlay(true)
    server.profile.software.jarName = "paper.jar"
    write("made-up server jar", serverRoot.appendingPathComponent("paper.jar"))
    do {
        _ = try await service.makeAwayPass(server: server, ends: Date().addingTimeInterval(3600), cap: 4, proof: await standInProof(service))
        asked = []
        r = await call("stop")
        check(asked.count == 1 && copy.isRunning, "an away pass never covers it either: it still asks")
        check(service.awayPass?.used == 0, "and uses none of the pass's actions")
    } catch { check(false, "couldn't make an away pass for the check: \(error)") }
    service.endAwayPass(.revoked, tell: false)
    asked = []
    service.onAsk = { a in asked.append(a); service.resolve(a.id, allow: true) }
    r = await call("stop")
    _ = await until(15) { !copy.isRunning }
    check(asked.count == 1 && r["ok"] as? Bool == true && !copy.isRunning, "a yes stops that copy: \(r)")
    equal(copy.terminationReason == .uncaughtSignal ? copy.terminationStatus : -1, SIGTERM, "with SIGTERM, which Paper saves its worlds on")
    let lastAsk = StopLog.read(StopLog.file(server.paths)).last { $0.event == .asked }
    check(lastAsk?.source == StopSource.session(caller: "Made-up Session").key, "the stop file says a session asked: \(lastAsk?.source ?? "none")")
    equal(server.state, .stopped, "and the server shows stopped once it's gone")

    section("Outside copies (K898): the app's Stop It asks first (from the source)")
    let sources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    let rootView = (try? String(contentsOf: sources.appendingPathComponent("GilaMonster/RootView.swift"), encoding: .utf8)) ?? ""
    check(rootView.contains("Button(\"Stop It…\") { stoppingOutside = pid }"), "the banner's Stop It only opens the question")
    let dialog = rootView.range(of: ".confirmationDialog(OutsideCopy.stopQuestion")
    let signal = rootView.range(of: "await server.stopExternalServer(")
    check(dialog != nil && signal != nil && dialog!.lowerBound < signal!.lowerBound && rootView.components(separatedBy: "stopExternalServer(").count == 2,
          "and the one call that stops it sits inside the question's yes button")
    check(rootView.contains("guard case .external(let now) = server.state, now == stoppingOutside else { return }"), "which stops only the process the owner was asked about")
    check(rootView.contains("if OutsideCopy.canOfferStop(server.outsideCopy) {\n                        Button(\"Stop It…\")"), "and Stop It is shown only for one clear copy")
    let appModel = (try? String(contentsOf: sources.appendingPathComponent("GilaMonster/AppModel.swift"), encoding: .utf8)) ?? ""
    check(appModel.contains("var leftOver: [ServerController] { ServerController.leftOvers(servers) }"), "the app's quit list is left-overs only")
    check(appModel.components(separatedBy: "stopExternalServer(").count == 2 && appModel.contains("for server in leftOver { group.addTask { await server.stopExternalServer(by: source) } }"),
          "and the app's one outside stop on quit runs over that list")
    check(appModel.contains("outside: ServerController.outsideCopies(model.servers)"), "the Quit alert is told which copies stay")

    section("Outside copies (K898): the docs say what it does")
    let repo = sources.deletingLastPathComponent()
    let readme = (try? String(contentsOf: repo.appendingPathComponent("README.md"), encoding: .utf8)) ?? ""
    let audit = (try? String(contentsOf: repo.appendingPathComponent("docs/test-audit.md"), encoding: .utf8)) ?? ""
    let changelog = (try? String(contentsOf: repo.appendingPathComponent("CHANGELOG.md"), encoding: .utf8)) ?? ""
    check(readme.contains("running outside GilaMonster"), "the README says a copy running outside GilaMonster is shown")
    check(readme.contains("Quitting GilaMonster leaves it alone"), "and that quitting leaves it alone")
    check(!readme.contains("nothing is stopped unless you say so"), "and no longer makes the old promise quit didn't keep")
    check(audit.contains("K898") && changelog.contains("K898"), "the test audit and the changelog name K898")
}

extension OutsideCopy.Finding {
    var isRunning: Bool { if case .running = self { true } else { false } }
}
