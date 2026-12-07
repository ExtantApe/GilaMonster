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
    if case let .running(pid, how) = find(probe([4300: java(in: root.path), 4301: java(in: root.path)])) {
        check(pid == 4300 && how.contains("2 Java programs"), "two copies: the first is named, and the words say there are two: \(how)")
    } else { check(false, "two copies are found") }
    equal(find(probe([4100: java(in: root.path)]), own: 4100), .none, "the copy GilaMonster started itself is never reported as outside")
    equal(find(probe([me: java(in: root.path)])), .none, "nor is GilaMonster's own process")
    equal(find(probe([4400: java(in: nil, sameUser: false)])), .none, "another user's Java, which can't be looked into, isn't counted")
    if case let .unsure(why) = find(probe([4400: java(in: nil, sameUser: true)])) { check(why.contains("couldn't see which folder"), "one of ours hiding its folder is unsure: \(why)") }
    else { check(false, "one of our Java programs hiding its folder is unsure") }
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

    section("Outside copies (K898): a made-up server sees the copy, refuses a second, and says so")
    let serverRoot = folder("outside-copy-server")
    write("server-port=25594\nserver-ip=127.0.0.1\nenable-rcon=true\nrcon.port=25595\nmotd=made up\n", serverRoot.appendingPathComponent("server.properties"))
    guard let server = try? await ServerController.adopt(root: serverRoot, name: "Made-up Outside") else { check(false, "couldn't adopt a made-up server"); return }
    equal(server.serverPorts, [25594, 25595], "the ports a second copy would collide on: game and remote console")
    var launches = 0
    ServerProcess.launchObserver = { _, _, _ in launches += 1 }
    defer { ServerProcess.launchObserver = nil }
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
    OutsideCopy.probeStandIn = OutsideCopy.Probe(
        listPIDs: { [pid] },
        facts: { $0 == pid && SystemInfo.isAlive(pid: pid) ? OutsideCopy.Facts(executable: "/made-up/bin/java", workingDirectory: serverRoot.path, arguments: ["java", "-jar", "paper.jar"]) : nil },
        portHeld: { _ in false })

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

    section("Outside copies (K898): the docs say what it does")
    let repo = sources.deletingLastPathComponent()
    let readme = (try? String(contentsOf: repo.appendingPathComponent("README.md"), encoding: .utf8)) ?? ""
    let audit = (try? String(contentsOf: repo.appendingPathComponent("docs/test-audit.md"), encoding: .utf8)) ?? ""
    let changelog = (try? String(contentsOf: repo.appendingPathComponent("CHANGELOG.md"), encoding: .utf8)) ?? ""
    check(readme.contains("running outside GilaMonster"), "the README says a copy running outside GilaMonster is shown")
    check(audit.contains("K898") && changelog.contains("K898"), "the test audit and the changelog name K898")
}

extension OutsideCopy.Finding {
    var isRunning: Bool { if case .running = self { true } else { false } }
}
