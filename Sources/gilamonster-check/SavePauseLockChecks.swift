import Darwin
import Foundation
@testable import GilaMonsterCore

// K943: the save-pause lock shared with another backup tool. Offline on made-up folders, then on a stand-in server.
// The other tool is played by zsh's `zsystem flock`, the way a zsh script would hold the lock. Every process a check
// starts is stopped by that check, and every file it writes is in the suite's own temp folder.

/// A stand-in for the other backup tool: a zsh process holding the lock with `zsystem flock`, after writing `.who` the
/// agreed way (a temp file renamed in). `PID` in the line becomes its own pid. It exits when its stdin closes.
final class LockHolder {
    let process = Process()
    private let input = Pipe()
    var pid: Int32 { process.processIdentifier }

    init?(_ root: URL, line: String) {
        let lock = root.appendingPathComponent(SavePauseLock.lockName).path
        // zsh opens the file for writing and won't create it.
        if !FileManager.default.fileExists(atPath: lock) { FileManager.default.createFile(atPath: lock, contents: nil) }
        let script = """
        zmodload zsh/system || exit 3
        zsystem flock -f lockfd "$1" || exit 4
        line=${2//PID/$$}
        print -r -- "$line" > "$4" && mv -f "$4" "$3"
        read -r unused
        """
        process.executableURL = URL(fileURLWithPath: "/bin/zsh")
        process.arguments = ["-f", "-c", script, "holder", lock, line,
                             root.appendingPathComponent(SavePauseLock.whoName).path,
                             root.appendingPathComponent("\(SavePauseLock.prefix)tmp.holder").path]
        process.standardInput = input
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return nil }
        let expected = line.replacingOccurrences(of: "PID", with: "\(process.processIdentifier)")
        let who = root.appendingPathComponent(SavePauseLock.whoName)
        for _ in 0..<100 {
            if (try? String(contentsOf: who, encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines) == expected { return }
            guard process.isRunning else { return nil }
            usleep(50_000)
        }
        stop()
        return nil
    }

    /// Ends the holder and waits for it, so the lock is free when this returns. Its `.who` stays, as a crashed tool's would.
    func stop() {
        guard process.isRunning else { return }
        try? input.fileHandleForWriting.close()
        for _ in 0..<40 where process.isRunning { usleep(50_000) }
        if process.isRunning { process.terminate() }
        process.waitUntilExit()
    }
    deinit { stop() }
}

/// Whether another process can take the lock now, by perl's flock(2) and by zsh's fcntl lock.
func otherProcessCanLock(_ root: URL) async -> (flock: Bool, zsh: Bool) {
    let path = root.appendingPathComponent(SavePauseLock.lockName).path
    let perl = try? await Tool.run("/usr/bin/perl", ["-MFcntl=:flock", "-e", "open(F, '<', shift) or exit 2; exit(flock(F, LOCK_EX | LOCK_NB) ? 0 : 1)", path])
    let zsh = try? await Tool.run("/bin/zsh", ["-f", "-c", "zmodload zsh/system && zsystem flock -t 0 \"$1\"", "probe", path])
    return (perl?.code == 0, zsh?.code == 0)
}

/// A pid that existed a moment ago and doesn't now.
func deadPid() -> Int32 {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/usr/bin/true")
    try? p.run()
    p.waitUntilExit()
    return p.processIdentifier
}

/// The files of `.save-pause.lock` open in a process, by lsof. Nil when lsof failed or listed no files at all, so a
/// check can't pass just because lsof saw nothing.
func openLockFiles(pid: Int32) async -> [String]? {
    guard let run = try? await Tool.run("/usr/sbin/lsof", ["-n", "-P", "-p", "\(pid)", "-Fn"]) else { return nil }
    let names = run.out.split(whereSeparator: \.isNewline).map(String.init).filter { $0.hasPrefix("n") }
    guard !names.isEmpty else { return nil }
    return names.filter { $0.hasSuffix(SavePauseLock.lockName) }
}

@MainActor func savePauseLockChecks() async {
    let fm = FileManager.default

    section("Save-pause lock (K943): taking it, and another process seeing it held")
    let root = folder("save-pause/made-up-server")
    guard case .taken(let held) = SavePauseLock.take(root, as: .copy) else { check(false, "the lock was taken in an empty folder"); return }
    equal(try? String(contentsOf: root.appendingPathComponent(SavePauseLock.whoName), encoding: .utf8), "copy GilaMonster \(getpid())\n", ".who says copy GilaMonster and this pid")
    check(fm.fileExists(atPath: root.appendingPathComponent(SavePauseLock.lockName).path), "the lock file was made, since zsh won't make it")
    equal((try? fm.attributesOfItem(atPath: root.appendingPathComponent(SavePauseLock.lockName).path)[.size] as? Int) ?? -1, 0, "and nothing is written in it")
    check({ if case .busy = SavePauseLock.take(root, as: .stop) { true } else { false } }(), "a second open of the file in this process sees it held: one fd per server")
    var other = await otherProcessCanLock(root)
    check(!other.flock, "another process can't flock it while it's held")
    check(!other.zsh, "nor take it with zsh's zsystem flock")
    let child = Process()
    child.executableURL = URL(fileURLWithPath: "/bin/sleep")
    child.arguments = ["30"]
    try? child.run()
    let own = await openLockFiles(pid: getpid())
    check(own != nil, "lsof could list this process's files")
    equal(own?.count, 1, "lsof does show the lock open in this process, so seeing none in a child means something")
    let inherited = await openLockFiles(pid: child.processIdentifier)
    check(child.isRunning && inherited != nil, "lsof could list the child's files while it ran")
    equal(inherited, [], "a process started while the lock is held doesn't inherit it (O_CLOEXEC), by lsof")
    child.terminate(); child.waitUntilExit()
    held.relabel(as: .stop)
    equal(try? String(contentsOf: root.appendingPathComponent(SavePauseLock.whoName), encoding: .utf8), "stop GilaMonster \(getpid())\n", "handing it to a stop rewrites .who and keeps the lock")
    let afterRelabel = await otherProcessCanLock(root)
    check(!afterRelabel.flock, "still held after the relabel")
    held.release()
    check(!fm.fileExists(atPath: root.appendingPathComponent(SavePauseLock.whoName).path), "letting go removes .who")
    check(fm.fileExists(atPath: root.appendingPathComponent(SavePauseLock.lockName).path), "and never the lock file")
    other = await otherProcessCanLock(root)
    check(other.flock && other.zsh, "then another process can take it, either way")
    held.release()
    check(!held.isHeld, "letting go twice does nothing")
    equal((try? fm.contentsOfDirectory(atPath: root.path))?.sorted() ?? [], [SavePauseLock.lockName], "only the lock file is left")

    section("Save-pause lock (K943): a zsh holder keeps GilaMonster out, and leaving frees it")
    if let holder = LockHolder(root, line: "copy PlayBackup PID") {
        check({ if case .busy = SavePauseLock.take(root, as: .copy) { true } else { false } }(), "zsystem flock and flock exclude each other")
        equal(SavePauseLock.readWho(root), .init(kind: .copy, who: "PlayBackup", pid: holder.pid), ".who is read")
        holder.stop()
        guard case .taken(let again) = SavePauseLock.take(root, as: .copy) else { check(false, "free once the holder ended"); return }
        equal(try? String(contentsOf: root.appendingPathComponent(SavePauseLock.whoName), encoding: .utf8), "copy GilaMonster \(getpid())\n", "a stale .who from a holder that died is replaced")
        again.release()
    } else { check(false, "the zsh holder started") }

    section("Save-pause lock (K943): what .who says, trusted only so far")
    let gone = deadPid()
    let live: (Int32) -> Bool = { $0 == 4242 }
    equal(SavePauseLock.parseWho("stop PlayBackup 4242\n", alive: live), .init(kind: .stop, who: "PlayBackup", pid: 4242), "stop by a live pid is a stop")
    equal(SavePauseLock.parseWho("stop PlayBackup 4243", alive: live).kind, .copy, "stop by a dead pid counts as copy")
    equal(SavePauseLock.parseWho("stop PlayBackup \(gone)").kind, .copy, "a real pid that has exited counts as copy")
    equal(SavePauseLock.parseWho("copy PlayBackup 4242", alive: live).kind, .copy, "copy is copy")
    for bad in ["", "stop", "stop PlayBackup", "stop PlayBackup x", "stop PlayBackup 0", "stop PlayBackup -5", "halt PlayBackup 4242", "stop Play Backup 4242", "\u{0}\u{1}"] {
        equal(SavePauseLock.parseWho(bad, alive: { _ in true }).kind, .copy, "malformed .who \(bad.debugDescription) counts as copy")
    }
    equal(SavePauseLock.parseWho("", alive: live).who, "another backup tool", "an empty .who is named plainly")
    check(SavePauseLock.parseWho("copy \(String(repeating: "x", count: 300)) 4242", alive: live).who.count <= 40, "a long name is capped")
    equal(SavePauseLock.parseWho("copy Play\u{202E}Backup 4242", alive: live).who, "Play Backup", "bidi controls are taken out of the name")
    equal(SavePauseLock.isAlive(getpid()), true, "this process is alive")
    equal(SavePauseLock.isAlive(1), true, "launchd counts as alive though it can't be signalled (EPERM)")
    equal(SavePauseLock.isAlive(gone), false, "an exited pid isn't")

    section("Save-pause lock (K943): hold markers, live and stale")
    let marks = folder("save-pause/markers")
    let sleeper = Process()
    sleeper.executableURL = URL(fileURLWithPath: "/bin/sleep")
    sleeper.arguments = ["30"]
    try? sleeper.run()
    defer { sleeper.terminate(); sleeper.waitUntilExit() }
    write("until \(sleeper.processIdentifier) PlayBackup restoring a world\n", marks.appendingPathComponent("\(SavePauseLock.holdPrefix)\(sleeper.processIdentifier)"))
    write("until \(gone) PlayBackup long gone\n", marks.appendingPathComponent("\(SavePauseLock.holdPrefix)\(gone)"))
    write("until 1 PlayBackup no pid in the name\n", marks.appendingPathComponent("\(SavePauseLock.holdPrefix)abc"))
    equal(SavePauseLock.liveHolds(marks), [.init(pid: sleeper.processIdentifier, who: "PlayBackup", why: "restoring a world")], "only the marker whose pid is alive counts, and a name without a pid isn't one")
    equal(SavePauseLock.parseHold("pid 12 PlayBackup copying worlds", pid: 12).why, "copying worlds", "the pid form is read too")
    equal(SavePauseLock.parseHold("garbage", pid: 12), .init(pid: 12, who: "another backup tool", why: "no reason given"), "a malformed marker still holds")
    equal(SavePauseLock.parseHold("", pid: 12).why, "no reason given", "an empty one too")
    equal(SavePauseLock.parseHold("until 12 PlayBackup a\tb\u{7}c\n\nsecond line", pid: 12).why, "a b c", "control characters are dropped from the reason")
    check(SavePauseLock.parseHold("until 12 PlayBackup " + String(repeating: "why ", count: 100), pid: 12).why.count <= 120, "a long reason is capped")
    let looped = marks.appendingPathComponent("\(SavePauseLock.holdPrefix)\(getpid())")
    try? fm.createSymbolicLink(at: looped, withDestinationURL: marks.appendingPathComponent("nowhere"))
    check(SavePauseLock.liveHolds(marks).contains { $0.pid == getpid() && $0.why == "no reason given" }, "a marker that can't be read (a link) still holds")
    unlink(looped.path)

    section("Save-pause lock (K943): a lock file that can't be used")
    let linked = folder("save-pause/linked")
    try? fm.createSymbolicLink(at: linked.appendingPathComponent(SavePauseLock.lockName), withDestinationURL: linked.appendingPathComponent("target"))
    check({ if case .failed(let why) = SavePauseLock.take(linked, as: .copy) { why.contains("couldn't open") && why.contains("a link is in its place") && !why.contains("(") } else { false } }(), "a link in its place is refused, never followed, in plain words")
    check(!fm.fileExists(atPath: linked.appendingPathComponent("target").path), "and nothing is made where it points")
    let missing = scratch.appendingPathComponent("save-pause/no-such-folder")
    check({ if case .failed = SavePauseLock.take(missing, as: .copy) { true } else { false } }(), "a folder that isn't there fails, not busy")
    let readOnly = folder("save-pause/read-only")
    chmod(readOnly.path, 0o555)
    check({ if case .failed = SavePauseLock.take(readOnly, as: .copy) { true } else { false } }(), "a read-only folder with no lock file fails")
    chmod(readOnly.path, 0o755)
    // K943 review: a FIFO in its place would block an ordinary open for ever, and the app with it.
    let piped = folder("save-pause/fifo")
    check(mkfifo(piped.appendingPathComponent(SavePauseLock.lockName).path, 0o644) == 0, "made a FIFO at the lock's name")
    let fifoBegan = Date()
    let fifoTake = SavePauseLock.take(piped, as: .copy)
    check(Date().timeIntervalSince(fifoBegan) < 1, "taking it returns at once instead of hanging")
    check({ if case .failed(let why) = fifoTake { why.contains("isn't an ordinary file") } else { false } }(), "a FIFO in its place fails, saying it isn't an ordinary file: \(fifoTake)")
    check(!fm.fileExists(atPath: piped.appendingPathComponent(SavePauseLock.whoName).path), "and no .who is written")
    let dir = folder("save-pause/dir")
    try? FileOps.ensureDir(dir.appendingPathComponent(SavePauseLock.lockName))
    let dirTake = SavePauseLock.take(dir, as: .copy)
    check({ if case .failed = dirTake { true } else { false } }(), "a folder in its place fails too: \(dirTake)")
    // K943 review: a link planted at the temp name used for .who is replaced, never written through.
    let planted = folder("save-pause/planted")
    let victim = planted.appendingPathComponent("victim.txt")
    write("untouched\n", victim)
    try? fm.createSymbolicLink(at: planted.appendingPathComponent("\(SavePauseLock.prefix)tmp.\(getpid())"), withDestinationURL: victim)
    if case .taken(let plantedHeld) = SavePauseLock.take(planted, as: .copy) {
        equal(try? String(contentsOf: victim, encoding: .utf8), "untouched\n", "the file the link pointed at is untouched")
        equal(try? String(contentsOf: planted.appendingPathComponent(SavePauseLock.whoName), encoding: .utf8), "copy GilaMonster \(getpid())\n", ".who is still written")
        check((try? fm.destinationOfSymbolicLink(atPath: planted.appendingPathComponent(SavePauseLock.whoName).path)) == nil, "and .who is an ordinary file, not the link")
        check(!fm.fileExists(atPath: planted.appendingPathComponent("\(SavePauseLock.prefix)tmp.\(getpid())").path), "and the temp name is gone")
        plantedHeld.release()
    } else { check(false, "the lock was taken beside a planted link") }

    section("Save-pause lock (K943): left out of backups, restores and copies")
    let server = folder("save-pause/excludes")
    write("level", server.appendingPathComponent("world/level.dat"))
    write("level-name=world\n", server.appendingPathComponent("server.properties"))
    for name in [SavePauseLock.lockName, SavePauseLock.whoName, "\(SavePauseLock.holdPrefix)123", "\(SavePauseLock.prefix)tmp.9"] { write("x", server.appendingPathComponent(name)) }
    try? FileOps.ensureDir(server.appendingPathComponent("\(SavePauseLock.prefix)folder"))
    for scope in [BackupScope.everything, .worlds] {
        check(!Backups.items(server, scope: scope).contains { SavePauseLock.isOwnFile($0) }, "a \(scope) backup lists none of them, so neither the clone nor the archive has them")
    }
    let plan = BackupPause.plan(server, items: Backups.items(server, scope: .everything))
    check(!(plan.held + plan.after).contains { SavePauseLock.isOwnFile($0) }, "the clone plan copies none of them")
    let copy = folder("save-pause/excludes-copy")
    for name in try! fm.contentsOfDirectory(atPath: server.path) { try? fm.copyItem(at: server.appendingPathComponent(name), to: copy.appendingPathComponent(name)) }
    try? fm.createSymbolicLink(at: copy.appendingPathComponent("\(SavePauseLock.prefix)link"), withDestinationURL: server.appendingPathComponent("world"))
    Trial.dropSavePauseFiles(copy)
    equal(((try? fm.contentsOfDirectory(atPath: copy.path)) ?? []).filter(SavePauseLock.isOwnFile).sorted(), ["\(SavePauseLock.prefix)folder"], "a Lab or trial copy drops the files and links, and leaves a folder of that name alone")
    check(fm.fileExists(atPath: server.appendingPathComponent("world/level.dat").path), "and a link's target is untouched")

    section("Save-pause lock (K943): how long each stop waits for another tool's copy")
    let limits: [(StopSource, TimeInterval?)] = [
        (.button("toolbar"), nil), (.menu, nil), (.menuBar, nil), (.keyboardShortcut, nil), (.console, nil),
        (.session(caller: "made-up"), 600), (.app("a check"), 600), (.lab, 600),
        (.quit, 120), (.mac(.user), 120), (.signal("SIGTERM"), 10), (.forceStop, 0),
    ]
    for (source, limit) in limits { equal(ServerController.defaultStopWaitLimit(source), limit, "\(source.words()) waits \(limit.map { "\(Int($0)) s" } ?? "with no limit")") }
    for reason in [QuitReason.shutdown, .restart, .logout] where reason != .user {
        equal(ServerController.defaultStopWaitLimit(.mac(reason)), 30, "the Mac going off (\(reason)) waits 30 s")
    }
    let waiting = StopWait(id: UUID(), source: .button("toolbar"), holder: "PlayBackup", since: Date(), deadline: nil)
    check(waiting.words.contains("PlayBackup is copying this server's worlds") && waiting.words.contains("Stop Anyway"), "a person's wait says who and what to press: \(waiting.words)")
    check(waiting.canCallOff, "a person may call it off")
    for source in [StopSource.quit, .mac(.shutdown), .signal("SIGTERM")] {
        check(!StopWait(id: UUID(), source: source, holder: "x", since: Date(), deadline: Date()).canCallOff, "\(source.words()) can't be called off: nobody would stop the server")
    }
    let limitedAt = Date().addingTimeInterval(600)
    let limited = StopWait(id: UUID(), source: .app("x"), holder: "PlayBackup", since: Date(), deadline: limitedAt)
    check(limited.words.contains("If PlayBackup is still copying at \(StopWait.clock(limitedAt)), the server stops then"), "a limited wait says the clock time it goes ahead: \(limited.words)")
    check(!waiting.words.contains("still copying at"), "a person's wait names no time")
    equal(StopWait(id: UUID(), source: .quit, holder: "PlayBackup", since: Date(), deadline: nil).words.contains("Don't Stop"), false, "a wait that can't be called off doesn't offer Don't Stop")

    section("Save-pause lock (K943): the limits as shipped, and the copy wait's words")
    equal(ServerController.copyWaitLimit, 1200, "a copy waits up to 20 minutes for another tool")
    equal(ServerController.lockPoll, .seconds(1), "and looks again every second")
    equal(ServerController.recheckEvery, .seconds(30), "an unconfirmed save-on is sent again every 30 s")
    equal(ServerController.recheckLimit, 600, "for up to 10 minutes")
    equal(CopyWait.it("a backup"), "the backup", "a backup becomes the backup, for the Cancel label")
    equal(CopyWait.it("copying the server"), "copying the server", "other words are kept")
    let since = Date()
    let copyWait = CopyWait(id: UUID(), what: "a backup", reason: "PlayBackup has saving paused to copy the worlds", holder: "PlayBackup", since: since, limit: 1200)
    equal(copyWait.words, "PlayBackup has saving paused to copy the worlds. GilaMonster starts the backup as soon as PlayBackup finishes, and skips it at \(StopWait.clock(since.addingTimeInterval(1200))) if PlayBackup is still copying then.", "the copy wait names the tool and a clock time")
    var asked = copyWait
    asked.byRequest = true
    asked.reason = "PlayBackup asked for no copies for now (restoring a world)"
    equal(asked.words, "PlayBackup asked for no copies for now (restoring a world). GilaMonster starts the backup as soon as PlayBackup allows it, and skips it at \(StopWait.clock(since.addingTimeInterval(1200))) if PlayBackup still asks for no copies then.", "a request for no copies says as soon as it allows it")
    // K943 second review: the quit panel's timer fires while a quit waits. A quit that answers .terminateLater runs the
    // loop in the modal-panel mode, where a default-mode timer never fires.
    // In a Cocoa app the common modes include the modal-panel mode (Apple's run loop guide); this tool has no NSApplication, so
    // it does the same first, as the app would have.
    let modalPanel = RunLoop.Mode("NSModalPanelRunLoopMode")
    CFRunLoopAddCommonMode(CFRunLoopGetMain(), CFRunLoopMode(modalPanel.rawValue as CFString))
    var fired = 0
    let quitTimer = CommonModeTimer.every(0.05) { fired += 1 }
    RunLoop.main.run(mode: modalPanel, before: Date().addingTimeInterval(0.4))
    quitTimer.invalidate()
    check(fired >= 2, "the quit panel's timer fires in the modal-panel mode a quit runs in (\(fired) times)")
    let defaultOnly = Timer(timeInterval: 0.05, repeats: false) { _ in fired = -100 }
    RunLoop.main.add(defaultOnly, forMode: .default)
    RunLoop.main.run(mode: modalPanel, before: Date().addingTimeInterval(0.2))
    defaultOnly.invalidate()
    check(fired >= 2, "while a default-mode timer doesn't, which is why it matters")
    let appSources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("GilaMonster")
    let panelSource = (try? String(contentsOf: appSources.appendingPathComponent("QuitStopWait.swift"), encoding: .utf8)) ?? ""
    let modelSource = (try? String(contentsOf: appSources.appendingPathComponent("AppModel.swift"), encoding: .utf8)) ?? ""
    check(panelSource.contains("CommonModeTimer.every(") && !panelSource.contains("Timer.scheduledTimer"), "the quit panel uses that timer, not a default-mode one")
    check(modelSource.contains("try? await Task.sleep(for: .milliseconds(250)); quitWait.look() }"), "and stopAll looks again in its own wait")
    check(panelSource.contains("Button(\"Stop Anyway and Quit\")") && panelSource.contains(".focused($stopFocused)")
          && panelSource.contains(".keyboardShortcut(.delete, modifiers: .command)") && !panelSource.contains(".defaultAction") && !panelSource.contains(".return"),
          "the panel's button says it quits, starts with the focus for Space, has Command-Delete, and is never Return")
    check(panelSource.contains(".typeRoot()") && panelSource.contains(".preferredColorScheme(scheme)"), "the panel follows the text size and appearance settings")
    // K943 review: failures in plain words, without errno names.
    equal(SavePauseLock.plainWhy(ELOOP), "a link is in its place", "a link is named plainly")
    equal(SavePauseLock.plainWhy(EACCES), "GilaMonster isn't allowed to", "so is a refusal")
    equal(SavePauseLock.plainWhy(EROFS), "the disk is read-only", "and a read-only disk")
    equal(SavePauseLock.plainWhy(EIO), "macOS refused (error \(EIO))", "anything else gives its number")
}

/// The lock on a stand-in server: copies waiting their turn, the 20-minute skip shortened, the ticker, and every
/// branch of the stop guard. No TCP port: the stand-in claims its port through the suite's claim files.
@MainActor func savePauseLockLifecycle(jar: URL, jdk: JavaRuntime) async {
    let fm = FileManager.default
    let root = folder("save-pause-live/servers/made-up-lock")
    let savedPoll = ServerController.lockPoll, savedCopy = ServerController.copyWaitLimit, savedStop = ServerController.stopWaitLimit
    ServerController.lockPoll = .milliseconds(200)
    ServerController.copyWaitLimit = 3
    defer {
        ServerController.lockPoll = savedPoll
        ServerController.copyWaitLimit = savedCopy
        ServerController.stopWaitLimit = savedStop
    }
    // What VoiceOver would be told when a stop's wait ends; the app passes these to the announcer.
    final class Heard { var words: [String] = [] }
    let heard = Heard()
    let savedEnded = ServerController.stopWaitEnded
    ServerController.stopWaitEnded = { heard.words.append($0.words) }
    defer { ServerController.stopWaitEnded = savedEnded }
    var holders: [LockHolder] = []
    defer { holders.forEach { $0.stop() } }
    func hold(_ line: String) -> LockHolder? {
        let h = LockHolder(root, line: line)
        if let h { holders.append(h) } else { check(false, "the zsh holder started for \(line)") }
        return h
    }
    do {
        try fm.copyItem(at: jar, to: root.appendingPathComponent("standin.jar"))
        write("server-port=25596\nserver-ip=127.0.0.1\nmotd=made up\nlevel-name=world\n", root.appendingPathComponent("server.properties"))
        write("level", root.appendingPathComponent("world/level.dat"))
        try FileOps.ensureDir(root.appendingPathComponent("plugins"))
        let c = try await ServerController.adopt(root: root, name: "Made-up Lock")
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
        c.profile.backup.scope = .worlds
        c.profile.lastPluginCheck = Date()
        c.profile.software.lastCheck = Date()
        func up(_ why: String) async {
            if !c.state.canStart { _ = await until(30) { c.state.canStart } }
            await c.start()
            await checkUntil(30, "the stand-in is running (\(why))") { c.state == .running }
            if c.state != .running { print("    state \(c.state): " + c.console.suffix(10).map(\.text).joined(separator: " | ")) }
        }
        func lines(_ start: Int) -> [String] { c.console.dropFirst(start).map { $0.text.lowercased() } }
        func lastAsked() -> StopRecord? { StopLog.read(StopLog.file(c.paths)).last { $0.event == .asked } }
        await up("first start")
        defer { if c.state.isLive { c.forceStop(by: .forceStop) } }

        section("Save-pause lock (K943): a backup waits for the other tool's copy, then is skipped at the limit")
        var h = hold("copy PlayBackup PID")
        var start = c.console.count
        let began = Date()
        var message = ""
        do { _ = try await c.backupNow(trigger: "manual", scope: .worlds); message = "made" }
        catch let skip as LockWaitSkipped { message = skip.message } catch { message = "other: \(error)" }
        let took = Date().timeIntervalSince(began)
        equal(message, "Another backup tool was still copying after 3 s, so this backup was skipped.", "the skip says what happened, with the (shortened) limit")
        check(took >= 3 && took < 10, "it waited the limit, then stopped waiting: \(String(format: "%.1f", took)) s")
        check(lines(start).contains { $0.contains("waiting to start a backup: playbackup has saving paused to copy the worlds") }, "the log says what it waited for")
        check(!lines(start).contains { $0.contains("automatic saving is now disabled") }, "saving was never paused by the skipped backup")
        let skipIssue = c.issues.first { $0.id == ServerController.lockWaitIssue }
        check(skipIssue != nil, "the skip is its own issue")
        let steps = skipIssue?.steps.joined(separator: " ") ?? ""
        check(steps.contains("tried again after an hour if one is still due") && steps.contains("started by hand isn't"), "the issue says an automatic backup is retried after an hour and a manual one isn't: \(steps)")
        check(!((skipIssue?.explanation ?? "") + steps).contains("next scheduled backup"), "and never that the next scheduled backup will try again")
        check(c.timeline.contains { $0.title == "Skipped while another backup tool was copying" }, "and it's kept as an event")
        check(c.copyWait == nil, "the page's wait is gone")

        section("Save-pause lock (K943): the ticker isn't held up by a backup waiting its turn")
        c.profile.backup.enabled = true
        c.profile.backup.smart.timing = .interval
        c.profile.backup.lastRun = nil
        c.backupRetryAfter = nil
        let tickBegan = Date()
        await c.tick()
        let tickTook = Date().timeIntervalSince(tickBegan)
        check(tickTook < 1, "tick returned in \(String(format: "%.2f", tickTook)) s while the backup waits")
        check(c.autoBackup != nil, "the automatic backup runs on its own task")
        await checkUntil(3, "the page shows the wait") { c.copyWait != nil }
        check(c.copyWait?.reason.contains("PlayBackup") == true && c.copyWait?.what == "a backup", "with who and what: \(String(describing: c.copyWait))")
        await c.tick()
        check(c.autoBackup != nil, "a second tick doesn't start a second backup")
        await checkUntil(10, "the automatic backup was skipped at the limit") { c.autoBackup == nil }
        check((c.backupRetryAfter ?? .distantPast).timeIntervalSinceNow > 3500, "a skipped automatic backup is tried again in an hour")
        check(!c.issues.contains { $0.id == "wrapper:backup-refused" }, "and isn't reported as a failed backup too")
        c.profile.backup.enabled = false
        c.backupRetryAfter = nil

        section("Save-pause lock (K943): Cancel calls off a waiting backup")
        start = c.console.count
        let cancelled = Task { @MainActor () -> String in
            do { _ = try await c.backupNow(trigger: "manual", scope: .worlds); return "made" }
            catch let off as CopyWaitCalledOff { return off.message } catch { return "other: \(error)" }
        }
        await checkUntil(3, "the backup is waiting") { c.copyWait != nil }
        c.cancelCopyWait()
        equal(await cancelled.value, "The backup was called off while it waited for another backup tool. Nothing was copied.", "Cancel ends the wait and says nothing was copied")
        check(lines(start).contains { $0.contains("stopped waiting to start a backup: it was cancelled") }, "and the log says so")

        section("Save-pause lock (K943): an automatic backup called off while it waits raises no issue")
        c.dropIssue(ServerController.lockWaitIssue)
        let issuesBefore = Set(c.issues.map(\.id))
        c.profile.backup.enabled = true
        c.profile.backup.lastRun = nil
        c.backupRetryAfter = nil
        await c.tick()
        await checkUntil(3, "the automatic backup is waiting") { c.copyWait != nil && c.autoBackup != nil }
        c.cancelCopyWait()
        await checkUntil(5, "the automatic backup ended") { c.autoBackup == nil }
        c.profile.backup.enabled = false
        let newIssues = Set(c.issues.map(\.id)).subtracting(issuesBefore)
        equal(newIssues.sorted(), [], "calling it off raised no issue")
        c.backupRetryAfter = nil

        section("Save-pause lock (K943): the copy goes ahead once the other tool lets go")
        start = c.console.count
        let afterWait = Task { @MainActor () -> BackupRecord? in try? await c.backupNow(trigger: "manual", scope: .worlds) }
        await checkUntil(3, "the backup is waiting") { c.copyWait != nil }
        h?.stop()
        let made = await afterWait.value
        check(made != nil, "the backup was made once the holder ended")
        check(lines(start).contains { $0.contains("automatic saving is now disabled") } && lines(start).contains { $0.contains("automatic saving is now enabled") }, "with saving paused and turned back on as usual")
        check(c.pauseLock == nil && !fm.fileExists(atPath: root.appendingPathComponent(SavePauseLock.whoName).path), "and GilaMonster let go: no .who left")
        let freeAfterBackup = await otherProcessCanLock(root)
        check(freeAfterBackup.flock, "another process can take the lock now")
        if let made {
            let path = Backups.folder(of: made, profile: c.profile).appendingPathComponent(made.fileName).path
            let listed = (try? await Tool.run("/usr/bin/tar", ["-tzf", path]))?.out ?? ""
            check(!listed.contains(SavePauseLock.prefix), "the backup holds none of the save-pause files")
        }

        section("Save-pause lock (K943): a live hold marker makes a copy wait; a stale one doesn't")
        let sleeper = Process()
        sleeper.executableURL = URL(fileURLWithPath: "/bin/sleep")
        sleeper.arguments = ["60"]
        try sleeper.run()
        defer { if sleeper.isRunning { sleeper.terminate(); sleeper.waitUntilExit() } }
        let marker = root.appendingPathComponent("\(SavePauseLock.holdPrefix)\(sleeper.processIdentifier)")
        write("until \(sleeper.processIdentifier) PlayBackup restoring a world\n", marker)
        var markerSkip = ""
        do { _ = try await c.backupNow(trigger: "manual", scope: .worlds) } catch { markerSkip = error.localizedDescription }
        let markerName = "\(SavePauseLock.holdPrefix)\(sleeper.processIdentifier)"
        check(markerSkip.contains("PlayBackup still asked for no copies after 3 s (restoring a world)") && markerSkip.contains(markerName) && markerSkip.contains("program number \(sleeper.processIdentifier)"),
              "a skip at the limit names the marker file and its program number: \(markerSkip)")
        let markerSteps = c.issues.first { $0.id == ServerController.lockWaitIssue }?.steps.joined(separator: " ") ?? ""
        check(markerSteps.contains("Remove \(markerName) from the server folder") && markerSteps.contains("If PlayBackup has quit, its request was left behind."),
              "and the issue's steps say what to remove if PlayBackup is gone: \(markerSteps)")
        let markerWait = Task { @MainActor () -> BackupRecord? in try? await c.backupNow(trigger: "manual", scope: .worlds) }
        await checkUntil(3, "the backup waits for the marker") { c.copyWait != nil }
        check(c.copyWait?.reason == "PlayBackup asked for no copies for now (restoring a world)", "and says why: \(c.copyWait?.reason ?? "nothing")")
        sleeper.terminate(); sleeper.waitUntilExit()
        let markerMade = await markerWait.value
        check(markerMade != nil, "once the marker's pid is gone the backup goes ahead, though the file is still there")
        check(fm.fileExists(atPath: marker.path), "GilaMonster never removes a marker")
        unlink(marker.path)

        section("Save-pause lock (K943): a Lab copy waits its turn too, and leaves the files out")
        h = hold("copy PlayBackup PID")
        // Test copies go in a marked folder since K935; plenty of room is made up.
        let savedProbe = TrialCopyPlan.spaceProbe
        TrialCopyPlan.spaceProbe = { _ in (free: 900_000_000_000, total: 1_000_000_000_000) }
        // Restored however this part ends, a throw included (K935 review).
        defer { TrialCopyPlan.spaceProbe = savedProbe }
        let labTo = folder("save-pause-live/lab").appendingPathComponent(DrillCopies.usualFolderName).appendingPathComponent("trial-lock-1", isDirectory: true)
        check(TrialCopies.begin(labTo), "the test copy's folder was made, with its mark")
        var labMessage = ""
        do { try await c.copyServerForTrial(to: labTo); labMessage = "made" } catch { labMessage = error.localizedDescription }
        check(labMessage.contains("was still copying after 3 s") && labMessage.contains("Try again later"), "a Lab copy is skipped at the limit, with what to do: \(labMessage)")
        check(!fm.fileExists(atPath: labTo.path) && !fm.fileExists(atPath: TrialCopies.markURL(labTo).path), "and the skipped copy's folder and mark are gone")
        h?.stop()
        check(TrialCopies.begin(labTo), "the folder was made again for the second try")
        do { try await c.copyServerForTrial(to: labTo) } catch { check(false, "the Lab copy failed: \(error)") }
        check(fm.fileExists(atPath: labTo.appendingPathComponent("world/level.dat").path), "the Lab copy was made")
        check(!((try? fm.contentsOfDirectory(atPath: labTo.path)) ?? []).contains(where: SavePauseLock.isOwnFile), "with none of the save-pause files in it")
        TrialCopies.finish(labTo)

        // K943 review: a link, FIFO or folder at the lock's name. Copies are skipped, and stops go ahead with a warning.
        let lockPath = root.appendingPathComponent(SavePauseLock.lockName).path
        let elsewhere = root.appendingPathComponent("made-up-target")
        for kind in ["link", "FIFO", "folder"] {
            section("Save-pause lock (K943): a \(kind) at the lock's name skips a backup, and a stop goes ahead with a warning")
            check(c.pauseLock == nil && c.stopLock == nil, "GilaMonster holds nothing before the swap")
            unlink(lockPath)
            switch kind {
            case "link": try? fm.createSymbolicLink(atPath: lockPath, withDestinationPath: elsewhere.path)
            case "FIFO": mkfifo(lockPath, 0o644)
            default: try? FileOps.ensureDir(URL(fileURLWithPath: lockPath))
            }
            start = c.console.count
            let unusableBegan = Date()
            var unusable = ""
            do { _ = try await c.backupNow(trigger: "manual", scope: .worlds); unusable = "made" }
            catch let skip as LockWaitSkipped { unusable = skip.message } catch { unusable = "other: \(error)" }
            check(Date().timeIntervalSince(unusableBegan) < 2, "the backup didn't hang or wait")
            check(unusable.contains("was skipped") && unusable.contains("can't tell whether another backup tool is copying"), "the backup was skipped, saying why: \(unusable)")
            check(!lines(start).contains { $0.contains("automatic saving is now disabled") }, "saving was never paused")
            c.stop(by: .button("toolbar"))
            check(c.stopWait == nil, "the stop doesn't wait")
            await checkUntil(10, "the stop went ahead") { !c.state.isLive }
            check(lines(start).contains { $0.contains("stopping anyway, without checking for another backup tool's copy") }, "with a warning in the log")
            check(lastAsked()?.note?.contains("Stopped without checking for another backup tool's copy") == true, "and in the stop file: \(lastAsked()?.note ?? "none")")
            check(!fm.fileExists(atPath: elsewhere.path), "nothing was made where a link points")
            if kind == "folder" { try? fm.removeItem(atPath: lockPath) } else { unlink(lockPath) }
            fm.createFile(atPath: lockPath, contents: nil)
            await up("after the \(kind) was replaced with a lock file")
        }

        section("Save-pause lock (K943): no server process inherits the lock")
        c.stop(by: .app("for a check"))
        await checkUntil(30, "stopped") { !c.state.isLive }
        if case .taken(let outside) = SavePauseLock.take(root, as: .copy, who: "MadeUpTool", pid: 1) {
            await up("with the lock held")
            if let pid = c.process?.pid { equal(await openLockFiles(pid: pid), [], "lsof on the stand-in's pid shows no .save-pause.lock") }
            else { check(false, "the stand-in has a pid") }
            outside.release()
        } else { check(false, "took the lock before the start") }
        if !c.state.isLive { await up("after the inherit check") }

        section("Save-pause lock (K943): a person's stop waits for a copy, and Stop Anyway stops it")
        h = hold("copy PlayBackup PID")
        start = c.console.count
        c.stop(by: .button("toolbar"))
        check(c.stopWait != nil && c.state == .running, "the stop waits and the server keeps running")
        check(c.stopWait?.deadline == nil, "a person's stop has no time limit")
        check(c.stopWait?.words.contains("PlayBackup is copying") == true, "the banner says who: \(c.stopWait?.words ?? "")")
        let reply = SessionAccessService.stopReply(c)
        check((reply["waiting"] as? String)?.contains("PlayBackup") == true && reply["waitingFor"] as? String == "PlayBackup", "a session's reply says it's waiting and for whom")
        check(reply["goesAheadAt"] == nil, "and no time, since a person's stop has no limit")
        var refusedBackup = ""
        do { _ = try await c.backupNow(trigger: "manual", scope: .worlds) } catch { refusedBackup = error.localizedDescription }
        check(refusedBackup.contains("waiting to stop"), "a backup isn't started while a stop waits: \(refusedBackup)")
        c.stop(by: .menu)
        c.stop(by: .keyboardShortcut)
        equal(lines(start).filter { $0.contains("the stop is already waiting") }.count, 1, "a second Stop says once that it's waiting, and starts no second wait")
        try? await Task.sleep(for: .seconds(1))
        check(c.state == .running && !lines(start).contains { $0.contains("stopping the server") }, "nothing was sent to the server while it waited")
        check(c.timeline.contains { $0.title == "A stop is waiting for another backup tool's copy" }, "the wait is an event")
        c.stopAnyway()
        await checkUntil(10, "Stop Anyway stopped it") { !c.state.isLive }
        check(lastAsked()?.note?.contains("Stop Anyway") == true, "the stop file says Stop Anyway: \(lastAsked()?.note ?? "none")")
        check(c.timeline.contains { $0.title == "Stop Anyway" }, "and it's an event")
        check(c.stopWait == nil, "the banner is gone")
        await up("after Stop Anyway")

        section("Save-pause lock (K943): Don't Stop keeps it running, a restart included")
        start = c.console.count
        c.restart(reason: "A check", by: .button("toolbar"))
        check(c.stopWait != nil, "a restart waits too")
        c.cancelStopWait()
        try? await Task.sleep(for: .seconds(1))
        check(c.state == .running && c.stopWait == nil, "Don't Stop: still running, no wait")
        check(lines(start).contains { $0.contains("don't stop") }, "and the log says so")
        check(c.timeline.contains { $0.title == "A waiting stop was called off" }, "and it's an event")
        equal(heard.words.last, "The stop was called off. \(c.displayName) keeps running.", "VoiceOver is told the stop was called off")
        let calledOff = Task { @MainActor () -> String in
            do { try await c.stopAndWait("a check"); return "stopped" } catch { return error.localizedDescription }
        }
        await checkUntil(3, "an action that needs it stopped waits too") { c.stopWait != nil }
        let offAt = Date()
        c.cancelStopWait()
        equal(await calledOff.value, "The stop was called off, so nothing was changed.", "and Don't Stop tells it at once")
        check(Date().timeIntervalSince(offAt) < 2, "without waiting out the 3 minutes")

        section("Save-pause lock (K943): the stop goes ahead when the copy finishes")
        c.stop(by: .button("toolbar"))
        check(c.stopWait != nil, "waiting")
        heard.words = []
        h?.stop()
        await checkUntil(10, "it stopped once the holder let go") { !c.state.isLive }
        equal(heard.words, ["Stopping \(c.displayName) now."], "VoiceOver is told once that it's stopping now")
        check(lastAsked()?.note?.contains("Waited") == true && lastAsked()?.note?.contains("PlayBackup") == true, "the stop file says how long it waited and for whom: \(lastAsked()?.note ?? "none")")
        await up("after the copy finished")

        section("Save-pause lock (K943): an unattended stop goes ahead at its limit")
        ServerController.stopWaitLimit = { source in
            switch source { case .app, .quit: 1; default: ServerController.defaultStopWaitLimit(source) }
        }
        h = hold("copy PlayBackup PID")
        start = c.console.count
        c.stop(by: .app("a check"))
        check(c.stopWait?.deadline != nil, "GilaMonster's own stop has a limit")
        check(c.stopWait?.canCallOff == true, "and can be called off")
        heard.words = []
        let limitedReply = SessionAccessService.stopReply(c)
        let goesAhead = (limitedReply["goesAheadAt"] as? String).flatMap { ISO8601DateFormatter().date(from: $0) }
        check(goesAhead.map { abs($0.timeIntervalSince(c.stopWait?.deadline ?? .distantPast)) < 1 } == true, "a session's reply says when it goes ahead: \(limitedReply["goesAheadAt"] ?? "nothing")")
        await checkUntil(10, "it went ahead at the limit") { !c.state.isLive }
        check(lines(start).contains { $0.contains("the most a stop from") }, "the log says it went ahead at its limit")
        check(c.timeline.contains { $0.title == "A stop went ahead at its time limit" }, "and it's an event")
        check(lastAsked()?.note?.contains("time limit") == true, "and the stop file: \(lastAsked()?.note ?? "none")")
        let limitWords = heard.words.last ?? ""
        check(limitWords.hasPrefix("PlayBackup was still copying at ") && limitWords.hasSuffix(", so \(c.displayName) is stopping now. That copy may be cut short."),
              "VoiceOver is told it went ahead while the copy ran, not that it's an ordinary stop: \(limitWords)")
        await up("after the limit")

        section("Save-pause lock (K943): a quit while a person's stop waits shortens it")
        c.stop(by: .button("toolbar"))
        check(c.stopWait?.deadline == nil, "no limit yet")
        heard.words = []
        c.stop(by: .quit)
        check(c.stopWait?.deadline != nil && c.stopWait?.source == .quit, "the quit's limit takes over")
        equal(heard.words.first, c.stopWait?.deadline.map { "Quitting GilaMonster also asked to stop, so \(c.displayName) stops at \(StopWait.clock($0)) at the latest if PlayBackup is still copying." },
              "VoiceOver is told the new time")
        check(c.stopWait?.canCallOff == false, "and Don't Stop isn't offered for a quit")
        c.cancelStopWait()
        check(c.stopWait != nil, "Don't Stop does nothing to a quit's wait")
        await checkUntil(10, "it went ahead at the quit's limit") { !c.state.isLive }
        check(lastAsked()?.source == StopSource.quit.key, "recorded as the quit")
        check(heard.words.last?.hasSuffix("so \(c.displayName) is stopping now. That copy may be cut short.") == true, "VoiceOver is told it went ahead at the limit: \(heard.words.last ?? "nothing")")
        ServerController.stopWaitLimit = savedStop
        await up("after the quit")

        section("Save-pause lock (K943): a stop's wait ends when the server stops by itself")
        start = c.console.count
        c.stop(by: .button("toolbar"))
        check(c.stopWait != nil, "the stop waits")
        heard.words = []
        if let pid = c.process?.pid { kill(pid, SIGKILL) } else { check(false, "the stand-in has a pid") }
        await checkUntil(10, "the server went down by itself") { !c.state.isLive }
        await checkUntil(3, "the wait ended") { c.stopWait == nil }
        equal(heard.words, ["\(c.displayName) stopped by itself, so there's nothing left to wait for."], "VoiceOver is told there's nothing left to wait for")
        check(!lines(start).contains { $0.contains("stopping the server") }, "and no stop was sent")
        await up("after the server stopped by itself")

        section("Save-pause lock (K943): Force Stop is never held, and says what it cut short")
        start = c.console.count
        c.forceStop(by: .forceStop)
        await checkUntil(10, "forced off at once") { !c.state.isLive }
        check(lines(start).contains { $0.contains("force stop cut short playbackup's copy") }, "the log says it cut the copy short")
        check(lastAsked()?.note?.contains("cut short PlayBackup's copy") == true, "and the stop file: \(lastAsked()?.note ?? "none")")
        await up("after Force Stop")

        section("Save-pause lock (K943): a typed stop isn't held, but warns")
        start = c.console.count
        c.send("stop")
        await checkUntil(10, "the typed stop stopped it") { !c.state.isLive }
        check(lines(start).contains { $0.contains("playbackup is copying this server's worlds. stopping now may cut that copy short") }, "with a warning")
        h?.stop()
        await up("after the typed stop")

        section("Save-pause lock (K943): another tool already stopping it means go ahead")
        h = hold("stop PlayBackup PID")
        c.stop(by: .button("toolbar"))
        check(c.stopWait == nil, "no wait")
        await checkUntil(10, "stopped") { !c.state.isLive }
        check(lastAsked()?.note?.contains("PlayBackup was already stopping it") == true, "the stop file says so: \(lastAsked()?.note ?? "none")")
        h?.stop()
        await up("after the other tool's stop")
        h = hold("stop PlayBackup \(deadPid())")
        c.stop(by: .button("toolbar"))
        check(c.stopWait != nil, "a stop .who whose pid is dead counts as a copy, so it waits")
        c.cancelStopWait()
        h?.stop()

        section("Save-pause lock (K943): GilaMonster holds the lock as stop until its server exits")
        // The stand-in takes 3 s to exit after `stop` while this marker is there, so the probe lands while Java runs.
        let slowStop = root.appendingPathComponent("slow-stop")
        write("", slowStop)
        c.stop(by: .button("toolbar"))
        equal(try? String(contentsOf: root.appendingPathComponent(SavePauseLock.whoName), encoding: .utf8), "stop GilaMonster \(getpid())\n", ".who says GilaMonster is stopping it")
        let javaBefore = c.state.isLive
        let whileStopping = await otherProcessCanLock(root)
        let javaAfter = c.state.isLive
        check(javaBefore && javaAfter, "the server was still on its way down for the whole probe, so the probe means something")
        check(!whileStopping.flock && !whileStopping.zsh, "another process can't take it while the server is on its way down")
        await checkUntil(10, "stopped") { !c.state.isLive }
        try? fm.removeItem(at: slowStop)
        check(c.stopLock == nil && !fm.fileExists(atPath: root.appendingPathComponent(SavePauseLock.whoName).path), "let go once Java exited")
        let freeAfterStop = await otherProcessCanLock(root)
        check(freeAfterStop.flock, "and another process can take it")
        await up("after GilaMonster's stop")

        section("Save-pause lock (K943): a stop during GilaMonster's own pause doesn't wait on itself")
        let share = try await c.beginSavingPause()
        c.stop(by: .button("toolbar"))
        check(c.stopWait == nil, "no wait: the lock is GilaMonster's own")
        await checkUntil(10, "stopped") { !c.state.isLive }
        equal(await c.endSavingPause(share.hold, after: "a check"), .notRunning, "the pause sees the server gone")
        check(c.pauseLock == nil && c.stopLock == nil, "and nothing is held")
        let freeAfterShare = await otherProcessCanLock(root)
        check(freeAfterShare.flock, "another process can take it")

        var javas: [Process] = []
        defer { for java in javas where java.isRunning { java.terminate(); java.waitUntilExit() } }
        /// A stand-in started outside GilaMonster, seen the way the app sees one at launch: its pid file and a java
        /// command line in this folder.
        func leftRunning() async throws -> Process? {
            let java = Process()
            java.executableURL = URL(fileURLWithPath: jdk.path)
            java.arguments = ["-Xmx64m", "-jar", "standin.jar", "nogui"]
            java.currentDirectoryURL = root
            java.standardInput = Pipe()
            java.standardOutput = FileHandle.nullDevice
            java.standardError = FileHandle.nullDevice
            try java.run()
            javas.append(java)
            try JSONStore.save(java.processIdentifier, to: c.paths.pid)
            for _ in 0..<40 {
                await c.detectExternalServer()
                if case .external = c.state { return java }
                try? await Task.sleep(for: .milliseconds(250))
            }
            check(false, "the left-over server is seen")
            return nil
        }

        section("Save-pause lock (K943): a server left running waits too, before it's sent SIGTERM")
        h = hold("copy PlayBackup PID")
        if let java = try await leftRunning() {
            let external = Task { @MainActor in await c.stopExternalServer(by: .button("Stop It, for a server left running")) }
            await checkUntil(3, "the stop of the left-over server waits") { c.stopWait != nil }
            check(java.isRunning, "and it's still running")
            c.stopAnyway()
            await external.value
            _ = await until(15) { !java.isRunning }
            check(!java.isRunning, "Stop Anyway sent it SIGTERM")
            check(lastAsked()?.note?.contains("Stop Anyway") == true, "the stop file says so: \(lastAsked()?.note ?? "none")")
            check(c.stopLock == nil, "and GilaMonster let go once it exited")
        }

        section("Save-pause lock (K943): a quit that shortens a left-over server's wait is what the stop file names")
        ServerController.stopWaitLimit = { source in source == .quit ? 1 : ServerController.defaultStopWaitLimit(source) }
        if let java = try await leftRunning() {
            let external = Task { @MainActor in await c.stopExternalServer(by: .button("Stop It, for a server left running")) }
            await checkUntil(3, "the stop of the left-over server waits") { c.stopWait != nil }
            await c.stopExternalServer(by: .quit)
            check(c.stopWait?.source == .quit, "the quit's limit takes over")
            await external.value
            _ = await until(15) { !java.isRunning }
            check(!java.isRunning, "it went ahead at the quit's limit")
            equal(lastAsked()?.source, StopSource.quit.key, "and the stop file says the quit asked")
        }
        ServerController.stopWaitLimit = savedStop
        h?.stop()
        try? fm.removeItem(at: c.paths.pid)
        await c.detectExternalServer()
        let freeAtEnd = await otherProcessCanLock(root)
        check(freeAtEnd.flock && freeAtEnd.zsh, "nothing holds the lock at the end")
    } catch { failures.append("save-pause lock lifecycle: \(error)") }
}
