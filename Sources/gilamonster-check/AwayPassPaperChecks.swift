import Foundation
import Security
@testable import GilaMonsterCore

// Away pass on real Paper (K1024 piece 6). `--away-pass-paper --i-accept-the-minecraft-eula` boots one throwaway
// Paper server, "Made-up Server", on 127.0.0.1 in this run's scratch folder, under the shared test-server lock, and
// proves the pass against it:
//   1. a pass made by the service covers a start, a stop, a start and a restart with nobody online, each recorded and
//      counted against the cap, and the last one ends it;
//   2. with a made-up bot online the pass asks, and the stand-in owner's answer (no) is what happens;
//   3. a stop on the pass waits for another tool's save-pause lock, and goes ahead when it's let go;
//   4. a plugin jar copy with different bytes ends the pass with jarChanged before the next action;
//   5. a jar dropped in plugins/update ends it the same way.
// Paper comes from the official download API and is checked against its published sha256 before it's used
// (ServerController.installSoftware), and so is the vanilla jar the bot's packet table is read from. Everything is
// made in the run's own scratch folder, which is the one path deleted at the end, pass or fail.

/// The cross-session test-server lock: one real Paper test server on this Mac at a time. Taken with mkdir, named in
/// `owner`, and released only after this run's Java has exited. A lock someone else holds is never touched.
struct TestServerLock {
    static let folder = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".cache/hog-test-server.lock", isDirectory: true)
    let owner: String

    /// Takes it, or says who holds it.
    static func take(_ what: String) -> Result<TestServerLock, AppError> {
        try? FileManager.default.createDirectory(at: folder.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard mkdir(folder.path, 0o755) == 0 else {
            let holder = (try? String(contentsOf: folder.appendingPathComponent("owner"), encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "unknown"
            return .failure(AppError("The test-server lock is held (\(holder.isEmpty ? "no owner line" : holder)), so no server was started."))
        }
        let line = "gilamonster-check \(what), pid \(getpid()), since \(ISO8601DateFormatter().string(from: Date()))"
        guard (try? FileOps.writeAtomic(line + "\n", to: folder.appendingPathComponent("owner"))) != nil else {
            rmdir(folder.path)
            return .failure(AppError("The test-server lock's owner line couldn't be written, so no server was started."))
        }
        return .success(TestServerLock(owner: line))
    }

    /// Waits up to `seconds` for every Java whose working folder is under `root` to exit, then removes the owner line
    /// and the folder, only if the owner line is still this run's. Says what it did.
    func release(afterJavaUnder root: URL, seconds: Int = 60) -> String {
        let mark = root.lastPathComponent
        func javaLeft() -> Bool {
            let p = Process(), out = Pipe()
            p.executableURL = URL(fileURLWithPath: "/usr/sbin/lsof")
            p.arguments = ["-a", "-d", "cwd", "-c", "java", "-Fn"]
            p.standardOutput = out
            p.standardError = FileHandle.nullDevice
            guard (try? p.run()) != nil else { return true }
            let data = out.fileHandleForReading.readDataToEndOfFile()
            p.waitUntilExit()
            return String(decoding: data, as: UTF8.self).contains(mark)
        }
        var waited = 0
        while javaLeft() {
            guard waited < seconds else { return "Java from this run was still running after \(seconds) s, so the test-server lock was kept. Remove it by hand once that Java exits." }
            sleep(1); waited += 1
        }
        let ownerFile = Self.folder.appendingPathComponent("owner")
        let now = (try? String(contentsOf: ownerFile, encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines)
        guard now == owner else { return "The test-server lock's owner line isn't this run's any more, so it was left alone." }
        unlink(ownerFile.path)
        guard rmdir(Self.folder.path) == 0 else { return "The test-server lock folder had something else in it, so it was left." }
        return "Released the test-server lock."
    }
}

/// Free space on the startup disk, in GB, for the report.
func freeDiskGB() -> String {
    let values = try? URL(fileURLWithPath: "/").resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
    guard let bytes = values?.volumeAvailableCapacityForImportantUsage else { return "unknown" }
    return String(format: "%.1f GB", Double(bytes) / 1_000_000_000)
}

@MainActor func runAwayPassPaper() async {
    section("AWAY PASS ON REAL PAPER (EULA accepted by the person running this, for a throwaway server)")
    let port = 25647, botName = "MadeUpAwayBot"
    let root = folder("away-paper/servers/made-up-server")
    write("server-port=\(port)\nserver-ip=127.0.0.1\nonline-mode=false\nwhite-list=false\nnetwork-compression-threshold=-1\nview-distance=3\nsimulation-distance=3\nmotd=made up\nlevel-type=minecraft\\:flat\nspawn-protection=0\n",
          root.appendingPathComponent("server.properties"))
    var server: ServerController?
    let savedPoll = ServerController.lockPoll
    ServerController.lockPoll = .milliseconds(200)
    var holder: LockHolder?
    var bot: Bot?
    defer {
        ServerController.lockPoll = savedPoll
        holder?.stop()
        bot?.leave()
        try? SessionAccess.saveSettings(SessionAccessSettings())
    }
    do {
        let c = try await ServerController.adopt(root: root, name: "Made-up Server")
        server = c
        try EULA.accept(c.paths)
        c.profile.backup.enabled = false
        c.profile.launch.restartOnCrash = false
        c.profile.launch.maxMemoryMB = 2048
        c.profile.launch.minMemoryMB = 1024
        guard let build = try await SoftwareCatalog.latestBuild(.paper, mc: realMC) else { throw AppError("Paper \(realMC) has no build to download.") }
        try await c.installSoftware(build)
        check(c.pending.isEmpty && FileManager.default.fileExists(atPath: root.appendingPathComponent(c.profile.software.jarName).path),
              "Paper \(build.label) downloaded, matched its published checksum and installed: \(c.profile.software.jarName)")
        c.profile.lastPluginCheck = Date(); c.profile.software.lastCheck = Date()

        let (keychainPath, _) = throwawayKeychain("away-paper")
        var kc: SecKeychain?
        guard SecKeychainOpen(keychainPath, &kc) == errSecSuccess, let kc else { throw AppError("no throwaway keychain") }
        let service = SessionAccessService()
        service.keychain = kc
        let logFile = folder("away-paper/log").appendingPathComponent("calls.jsonl")
        service.logFile = logFile
        service.servers = { [c] }
        var on = SessionAccessSettings(); on.enabled = true
        try SessionAccess.saveSettings(on)
        guard let token = checkedSessionToken(kc, for: "Away pass on real Paper") else { throw AppError("no session token") }
        // The stand-in owner: every ask is recorded and answered no, a moment later, as a click would be.
        var asked: [SessionApproval] = []
        service.onAsk = { ask in
            asked.append(ask)
            Task { @MainActor in service.resolve(ask.id, allow: false) }
        }
        var notices: [(text: String, urgent: Bool)] = []
        service.onAwayPass = { notices.append(($0, $1)) }
        func call(_ name: String) async -> [String: Any] {
            service.deniedUntil.removeAll(); service.askTimes.removeAll(); SessionAccess.resetRefusalWindow()
            let body: [String: Any] = ["token": token, "caller": "Made-up Away Session", "call": name, "server": "Made-up Server"]
            let reply = await service.answer(try! JSONSerialization.data(withJSONObject: body))
            return (try? JSONSerialization.jsonObject(with: reply)) as? [String: Any] ?? [:]
        }
        func make(cap: Int) async -> String? {
            let proof = await standInProof(service)
            do { try await service.makeAwayPass(server: c, ends: Date().addingTimeInterval(3600), cap: cap, proof: proof); return nil }
            catch { return "\(error)" }
        }
        func passLines(_ id: String) -> [SessionAccess.LogEntry] { SessionAccess.recentLog(500, from: logFile).filter { $0.grant == .awayPass && $0.pass == id } }
        func console(_ words: String) -> Int { c.console.filter { $0.text.contains(words) }.count }

        section("Away pass on real Paper: start, stop, start and restart with nobody online, each counted")
        var why = await make(cap: 4)
        check(why == nil && service.awayPass?.used == 0, "the owner's click makes a pass for Made-up Server, cap 4: \(why ?? "made")")
        let first = service.awayPass?.id ?? "none"
        var r = await call("start")
        check(r["ok"] as? Bool == true && asked.isEmpty && service.awayPass?.used == 1, "a start goes ahead without asking, slot 1: \(r)")
        await checkUntil(240, "real Paper is up: \(c.state)") { c.state == .running }
        r = await call("stop")
        check(r["ok"] as? Bool == true && asked.isEmpty && service.awayPass?.used == 2, "a stop goes ahead, slot 2: \(r)")
        await checkUntil(90, "real Paper stopped: \(c.state)") { c.state == .stopped }
        r = await call("start")
        check(r["ok"] as? Bool == true && asked.isEmpty && service.awayPass?.used == 3, "a second start, slot 3: \(r)")
        await checkUntil(240, "real Paper is up again: \(c.state)") { c.state == .running }
        let pidBefore = c.process?.pid
        r = await call("restart")
        check(r["ok"] as? Bool == true && asked.isEmpty, "a restart goes ahead, the last slot: \(r)")
        check(service.awayPass == nil && service.lastAwayPass?.pass.id == first && service.lastAwayPass?.why == .capReached && service.lastAwayPass?.pass.used == 4,
              "and the pass ends with its cap reached")
        await checkUntil(300, "real Paper restarted: \(c.state)") { c.state == .running && c.process?.pid != nil && c.process?.pid != pidBefore }
        let rode = Array(passLines(first).reversed())   // recentLog reads newest first
        equal(rode.map(\.call), ["start", "stop", "start", "restart"], "the record has each action on the pass, in order")
        equal(rode.compactMap(\.passUsed), [1, 2, 3, 4], "with its slot counted")
        check(rode.allSatisfy { $0.passCap == 4 && $0.caller == "Made-up Away Session" && $0.allowed }, "and the cap and the caller on each line")
        check(SessionAccess.recentLog(500, from: logFile).contains { $0.call == "away-pass-ended" && $0.pass == first && $0.endReason == .capReached },
              "the end is recorded as cap reached")
        check(console("Away pass, and nobody was online: Start Made-up Server") == 2 && console("Away pass, and nobody was online: Stop Made-up Server") == 1
              && console("Away pass, and nobody was online: Restart Made-up Server") == 1, "the server's console says each action rode the pass")
        check(notices.filter { $0.text.contains(" of 4") }.count == 4, "and the owner got a notice for each, counting the slots")

        section("Away pass on real Paper: a bot online makes the pass ask")
        // A copy of a plugin jar, put in while Paper runs so it isn't loaded, for the jar print check below.
        let pluginCopy = c.paths.plugins.appendingPathComponent("MadeUpAwayCopy.jar")
        makeJar(pluginCopy, yaml: "name: MadeUpAwayCopy\nversion: 1.0\nmain: madeup.Away\napi-version: '26.1'\n")
        why = await make(cap: 4)
        check(why == nil, "a second pass is made: \(why ?? "made")")
        let second = service.awayPass?.id ?? "none"
        let table = try await ProtocolTable.load(mc: realMC, cache: folder("away-paper/protocol"), java: c.resolvedJava()?.path ?? "")
        bot = try await join(botName, c, table, port: port)
        let online = await c.whoIsOnline()
        equal(online, .someone(1), "the server says one player is on")
        r = await call("stop")
        check(r["ok"] as? Bool == false && (r["error"] as? String) == "The owner said no.", "the stop asks, and the stand-in's no is the answer: \(r)")
        check(asked.count == 1 && asked.first?.action == .stop && asked.first?.server == "Made-up Server", "one ask, for the stop on Made-up Server")
        check(service.awayPass?.id == second && service.awayPass?.used == 0, "the pass is still live, with no slot used")
        try? await Task.sleep(for: .seconds(2))
        check(c.state == .running && c.players.contains(botName), "the server kept running with the bot on it")
        check(passLines(second).isEmpty, "and nothing in the record rode the pass")
        if let b = bot { await leave(b, c) }
        bot = nil
        await checkUntil(20, "the server sees nobody online") { c.players.isEmpty }

        section("Away pass on real Paper: a stop on the pass waits for the save-pause lock")
        holder = LockHolder(root, line: "copy PlayBackup PID")
        check(holder != nil, "another tool's stand-in holds the save-pause lock")
        r = await call("stop")
        check(r["ok"] as? Bool == true && service.awayPass?.used == 1, "the stop rides the pass, slot 1: \(r)")
        check((r["waiting"] as? String)?.contains("PlayBackup") == true && r["waitingFor"] as? String == "PlayBackup", "and the reply says it's waiting for PlayBackup")
        check(c.stopWait != nil && c.stopWait?.source == .session(caller: "Made-up Away Session"), "the stop waits, as a session's stop")
        try? await Task.sleep(for: .seconds(3))
        check(c.state == .running, "the server is still running while the copy holds the lock")
        holder?.stop()
        holder = nil
        await checkUntil(90, "it stops once the lock is let go: \(c.state)") { c.state == .stopped }
        let asks = StopLog.read(StopLog.file(c.paths)).filter { $0.event == .asked }
        check(asks.last?.note?.contains("Waited") == true && asks.last?.note?.contains("PlayBackup") == true, "the stop file says how long it waited and for whom: \(asks.last?.note ?? "none")")

        section("Away pass on real Paper: a plugin jar copy with new bytes ends the pass first")
        let printed = service.awayPass?.print
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(120)], ofItemAtPath: pluginCopy.path)
        let touched = JarPrint.read(root: root, jarName: c.profile.software.jarName, pending: c.pending.map(JarPrint.Waiting.init))
        check(printed != nil && touched == printed, "a touch that only moves its date leaves the print as it was")
        let handle = try FileHandle(forWritingTo: pluginCopy)
        try handle.seekToEnd(); try handle.write(contentsOf: Data("made-up extra bytes".utf8)); try handle.close()
        notices.removeAll()
        r = await call("start")
        check(r["ok"] as? Bool == false && service.awayPass == nil && service.lastAwayPass?.pass.id == second && service.lastAwayPass?.why == .jarChanged,
              "the next start finds the change and the pass ends with jarChanged: \(r)")
        check(service.lastAwayPass?.pass.used == 1 && passLines(second).count == 1, "before the start used a slot")
        check(asked.count == 2 && asked.last?.action == .start, "so the start asked as usual, and the stand-in said no")
        check(notices.contains { $0.urgent && $0.text.contains("is different from when you made it") }, "the owner is told at once")
        try? await Task.sleep(for: .seconds(1))
        check(c.state == .stopped, "and Paper didn't start")

        section("Away pass on real Paper: a jar dropped in plugins/update ends the pass first")
        why = await make(cap: 2)
        check(why == nil, "a third pass is made: \(why ?? "made")")
        let third = service.awayPass?.id ?? "none"
        let update = c.paths.plugins.appendingPathComponent("update", isDirectory: true)
        try FileOps.ensureDir(update)
        makeJar(update.appendingPathComponent("MadeUpAwayCopy.jar"), yaml: "name: MadeUpAwayCopy\nversion: 2.0\nmain: madeup.Away\napi-version: '26.1'\n")
        r = await call("start")
        check(r["ok"] as? Bool == false && service.awayPass == nil && service.lastAwayPass?.pass.id == third && service.lastAwayPass?.why == .jarChanged,
              "the next start finds it and the pass ends with jarChanged: \(r)")
        check(service.lastAwayPass?.pass.used == 0 && passLines(third).isEmpty, "with no slot used")
        try? await Task.sleep(for: .seconds(1))
        check(c.state == .stopped, "and Paper didn't start")

        section("Away pass on real Paper: what the record holds")
        let raw = (try? String(contentsOf: logFile, encoding: .utf8)) ?? ""
        check(!raw.isEmpty && !raw.contains(token), "the token is never in the record")
        check(!raw.contains(botName) && !raw.contains("127.0.0.1"), "nor the bot's name or an address")
    } catch { failures.append("away pass on real Paper: \(error)") }
    if let c = server {
        if c.state.isLive {
            c.stop(by: .app("end of the away pass check"))
            _ = await until(90) { !c.state.isLive }
            if c.state.isLive { c.forceStop(by: .forceStop) }
        }
        c.stopTicker()
    }
}
