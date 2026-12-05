import Foundation

/// Pausing and resuming the server's own saving around a backup or a copy (K691, K923).
///
/// Saving is paused only while the worlds are cloned (APFS clones, in a folder of GilaMonster's own on the same disk),
/// then turned back on and confirmed, and only then is everything else cloned. The archive is made from the clone.
/// Which folders count as worlds is BackupPause's, and it fails closed. Turning saving back on is confirmed by the
/// server's own reply, retried once, and raised as an issue if it still can't be confirmed: a server left unsaved for
/// hours is the failure this guards.
extension ServerController {
    static let savingOffIssue = "wrapper:saving-off"
    /// Saving was already off when a backup began, so the backup left it off (K923).
    static let savingLeftOffIssue = "wrapper:saving-left-off"
    /// A backup stopped because copying the worlds kept saving paused too long (K923).
    static let pauseLimitIssue = "wrapper:backup-pause-limit"
    /// The longest a backup keeps saving paused, from save-off to the last world copied. Past it the backup stops and
    /// saving goes back on. Ten minutes is far past what a world's clone takes (seconds for most), and far short of the
    /// 51 minutes seen on 2026-11-29. Changed only by the checks.
    static var backupPauseLimit: TimeInterval = 600

    /// The replies the game gives, compared with the whole line (after Minecraft 26.x's `System chat: ` label), so a
    /// broadcast or a plugin's message that quotes them doesn't count. Player chat never counts at all.
    static let offReplies = ["automatic saving is now disabled", "saving is already turned off"]
    static let onReplies = ["automatic saving is now enabled", "saving is already turned on"]
    static let savedReplies = ["saved the game"]

    /// One run of saving being paused by GilaMonster, shared by every copy that overlaps it on the same server process
    /// (a backup, a Lab copy, an upgrade check). Saving goes back on when the last of them ends (K923 review).
    final class SavingGroup {
        let process: ServerProcess
        var holds = 0
        /// Saving was already off when this group began, by the owner's or a plugin's choice. Belongs to this group
        /// only, so it never outlives the pause it was found in. Set by `ready`.
        var leftOffByOwner = false
        /// The group's save-off and flush, started by its first copy and awaited by every copy that joins, and by the
        /// end of the group before save-on: true when the flush was confirmed. Not tied to any one copy, so a copy that
        /// fails or is stopped doesn't cut it short.
        var ready: Task<Bool, Never>?
        init(process: ServerProcess) { self.process = process }
    }

    /// One copy's share of a pause. Ended exactly once; ending it again does nothing.
    final class SavingHold {
        let group: SavingGroup?
        /// This copy started the pause, rather than joining one GilaMonster already had.
        let first: Bool
        fileprivate(set) var ended: Bool
        /// The save-on the pause limit's watch started, so a caller that must not return before it (a test copy,
        /// K935) can wait for it with `finishSavingPause`.
        fileprivate(set) var ending: Task<ResumeReply, Never>?
        init(group: SavingGroup?, first: Bool) { self.group = group; self.first = first; ended = group == nil }
    }

    /// Ends the pause like `endSavingPause`, but if the pause limit's watch already began ending it, waits for that
    /// save-on to be answered instead of returning at once (K935).
    func finishSavingPause(_ hold: SavingHold, after what: String) async -> ResumeReply {
        if let ending = hold.ending { return await ending.value }
        return await endSavingPause(hold, after: what)
    }

    /// The longest the flush may take to be confirmed.
    static var flushTimeout: Duration = .seconds(120)
    /// How long each save-on waits for its answer. Changed only by the checks.
    static var saveOnTimeout: Duration = .seconds(20)

    /// Pauses saving for a copy, and returns only once the server has stopped saving and its flush is done (or timed
    /// out), so nothing is copied while the world is still being written. The first copy sends save-off and a flush
    /// and notes whether saving was already off. A copy that starts while another of GilaMonster's copies already has
    /// saving paused joins it, sends nothing, and waits for the same flush, with its real result: "already off" then is
    /// GilaMonster's own pause, and a second flush would change files the first copy is reading. `saved` is false when
    /// the flush wasn't confirmed or the server stopped meanwhile. A stopped server gets an ended hold.
    func beginSavingPause(for what: String = "a copy") async throws -> (hold: SavingHold, saved: Bool) {
        guard let process, state == .running else { return (SavingHold(group: nil, first: false), false) }
        // The other backup tool's turn first (K943). Returns at once when the lock is free or GilaMonster's own.
        let turn = try await waitForSavingTurn(process, for: what)
        guard self.process === process, state == .running else {
            // A lock this copy just took, with nothing to own it: let go (or hand it to a stop under way).
            if case .own = turn, pauseLockOwner == nil, pauseLock != nil {
                let token = SavingRecheck()
                pauseLockOwner = token
                letGoOfPauseLock(ownedBy: token, why: nil)
            }
            return (SavingHold(group: nil, first: false), false)
        }
        if case .join(let group) = turn {
            group.holds += 1
            let hold = SavingHold(group: group, first: false)
            let saved = await group.ready?.value ?? false
            return (hold, saved && self.process === process && state == .running)
        }
        // The note that GilaMonster has saving paused goes down before save-off, so a GilaMonster that goes away mid-pause
        // knows at its next launch (K935). Without it, saving isn't paused: nothing is sent.
        guard writeSavingPausedMark(pid: process.pid) else {
            if case .own = turn, pauseLockOwner == nil, pauseLock != nil {
                let token = SavingRecheck()
                pauseLockOwner = token
                letGoOfPauseLock(ownedBy: token, why: nil)
            }
            appendWrapper("GilaMonster couldn't write its note that saving is paused, in the server's .gilamonster folder, so it didn't pause saving.", level: .warn)
            throw SavingNoteUnwritable()
        }
        let group = SavingGroup(process: process)
        group.holds = 1
        savingGroup = group
        pauseLockOwner = group
        let hold = SavingHold(group: group, first: true)
        let offTimeout = Duration.seconds(20), flushTimeout = Self.flushTimeout
        group.ready = Task { @MainActor [weak self] () -> Bool in
            guard let self else { return false }
            let reply = Task { await self.waitForLine(exactly: Self.offReplies, timeout: offTimeout) }
            await Task.yield()
            process.send("save-off")
            let saved = Task { await self.waitForLine(exactly: Self.savedReplies, timeout: flushTimeout) }
            await Task.yield()
            process.send("save-all flush")
            let wasOff = await reply.value?.lowercased().contains("already") == true
            // Off already, and not because an earlier pause of ours couldn't turn it back on: left as it was found.
            group.leftOffByOwner = wasOff && !self.issues.contains { $0.id == Self.savingOffIssue }
            return await saved.value != nil
        }
        let saved = await group.ready?.value ?? false
        return (hold, saved && self.process === process && state == .running)
    }

    enum ResumeReply: Equatable {
        case enabled
        /// The server said saving was already on: something else turned it on while it was meant to be paused.
        case alreadyOn
        /// Saving was off before the pause began, so it was left off.
        case leftOff
        /// Another of GilaMonster's copies still has saving paused; the last one to end turns it back on.
        case stillHeld
        case unconfirmed
        case notRunning
    }

    /// Ends one copy's share of a pause. The last share ends the group: after the group's save-off and flush have
    /// finished (save-on never overtakes them), saving is turned back on and confirmed (tried twice, then an issue that
    /// stays until a later confirmed resume), or left off when it was off before the group began. Until save-on is
    /// sent, a copy that starts joins this group again, and ending is left to it. A stopped server needs nothing:
    /// saving is on again at its next start.
    @discardableResult
    func endSavingPause(_ hold: SavingHold, after what: String) async -> ResumeReply {
        guard !hold.ended, let group = hold.group else { return .stillHeld }
        hold.ended = true
        group.holds = max(0, group.holds - 1)
        guard group.holds == 0 else { return .stillHeld }
        _ = await group.ready?.value
        // A copy joined while the flush finished: it ends the group now.
        guard group.holds == 0 else { return .stillHeld }
        guard group.process === process, state == .running else {
            if savingGroup === group { savingGroup = nil }
            letGoOfPauseLock(ownedBy: group, why: nil)
            // Saving is on again at the server's next start.
            if savingGroup == nil { clearSavingPausedMark() }
            // A share from before a restart says nothing about the new process's issues.
            if process == nil { dropIssue(Self.savingOffIssue); dropIssue(Self.savingLeftOffIssue) }
            return .notRunning
        }
        // Someone had turned saving off before this pause began. It's left as they had it, and said so (K923).
        if group.leftOffByOwner {
            if savingGroup === group { savingGroup = nil }
            letGoOfPauseLock(ownedBy: group, why: nil)
            // Someone else's choice, not GilaMonster's pause: the issue below says so, and the note goes.
            if savingGroup == nil { clearSavingPausedMark() }
            let now = Date()
            let detail = "Saving was already off when GilaMonster paused it (typed save-off, a plugin, or another backup tool), so it was left off after \(what). While it's off, nothing played since is saved if the server crashes."
            appendWrapper(detail + " Type save-on in the Console to turn it back on.", level: .warn)
            reportIssue(IssueRecord(
                id: Self.savingLeftOffIssue, ruleID: "wrapper-saving-left-off", title: "Saving is off", severity: .error, category: "Backups",
                explanation: detail,
                steps: ["If nobody meant to leave it off, type save-on in the Console and check it says \"Automatic saving is now enabled\"."],
                action: IssueAction(page: "console", label: "Open Console"), sample: detail, firstSeen: now, lastSeen: now))
            return .leftOff
        }
        for attempt in 1...2 {
            let confirmed = Task { await waitForLine(exactly: Self.onReplies, timeout: Self.saveOnTimeout) }
            await Task.yield()
            // Checked with no wait between this and the send: a copy that joined meanwhile ends the group itself, and a
            // new group's save-off is never overtaken by this save-on.
            let current = savingGroup
            if attempt == 1 {
                guard current === group || current == nil, group.holds == 0 else { return .stillHeld }
            } else {
                guard current == nil else { return .stillHeld }
            }
            guard let process, process === group.process, state == .running else {
                if current === group { savingGroup = nil }
                letGoOfPauseLock(ownedBy: group, why: nil)
                if savingGroup == nil { clearSavingPausedMark() }
                if self.process == nil { dropIssue(Self.savingOffIssue) }
                return .notRunning
            }
            // From here a copy that starts begins a new group, whose save-off comes after this save-on.
            if current === group { savingGroup = nil }
            process.send("save-on")
            if let line = await confirmed.value {
                // Confirmed on: the note goes, unless a new pause began meanwhile and wrote its own.
                if savingGroup == nil { clearSavingPausedMark() }
                dropIssue(Self.savingOffIssue)
                dropIssue(Self.savingLeftOffIssue)
                letGoOfPauseLock(ownedBy: group, why: nil)
                // Only the first answer counts: a second "already on" is the first save-on's, answered late.
                return attempt == 1 && line.lowercased().contains("already") ? .alreadyOn : .enabled
            }
            if attempt == 1 { appendWrapper("The server didn't confirm saving was back on after \(what). Asking again.", level: .warn) }
        }
        let now = Date()
        let detail = "After \(what), \(displayName) didn't confirm that automatic saving is back on, so the world may not be saving."
        reportIssue(IssueRecord(
            id: Self.savingOffIssue, ruleID: "wrapper-saving-off", title: "Saving may still be off", severity: .error, category: "Backups",
            explanation: detail,
            steps: ["Type save-on in the Console and check it says \"Automatic saving is now enabled\".", "If the server doesn't answer, stop and start it."],
            action: IssueAction(page: "console", label: "Open Console"), sample: detail, firstSeen: now, lastSeen: now))
        recordEvent(.backup, "Saving may still be off", detail: detail)
        // Kept: the other tool would read saving as already off and leave it off too (K943).
        keepCheckingSaving(ownedBy: group)
        return .unconfirmed
    }

    /// The server said saving is on, whoever asked: an issue saying it's off is out of date (K923 review).
    func noteSavingReply(_ message: String) {
        let reply = Self.wholeReply(message)
        guard Self.onReplies.contains(reply) || reply == Self.autosaveOnReply else { return }
        // Saving is on, and no pause of GilaMonster's is under way: the note that it's paused is out of date.
        if savingGroup == nil { clearSavingPausedMark() }
        dropIssue(Self.savingLeftOffIssue)
        dropIssue(Self.savingOffIssue)
        if let token = pauseLockOwner as? SavingRecheck {
            letGoOfPauseLock(ownedBy: token, why: "The server says saving is on, so GilaMonster let other backup tools copy again.")
        }
    }

    /// Autosave turned on over the server's management connection (K943). Compared like the replies, whole line.
    static let autosaveOnReply = "update autosave from false to true"

    /// A console message as the whole-line form the replies are compared in.
    static func wholeReply(_ message: String) -> String {
        var text = message.trimmingCharacters(in: .whitespaces).lowercased()
        if text.hasSuffix(".") { text.removeLast() }
        return text
    }

    // MARK: The clone (K691, split in two by K923)

    struct ClonePlan {
        let folder: URL
        let plan: BackupPause.Plan
        /// Quit's stop count when the backup began: a change stops the copy.
        let stops: Int
        /// Clones (`cp -c`), or a plain full copy that a test copy chose and logged beforehand (K935).
        var clone = true
        /// Copy what links point to, for a test copy (K935).
        var followLinks = false
        /// What the copy is, for the log lines about the pause.
        var what = "a backup"
        /// The watch on the Mac's disk holding the clone (K1023). A backup sets it; a test copy leaves it nil.
        var spaceWatch: CloneSpaceWatch?
        /// BlueMap's map folders this clone left out, because the server's switch is on (K1023 part F).
        var mapTilesLeftOut: [String] = []

        /// Quit, then the clone's disk watch: the `stopIf` every copy of this clone uses.
        func stops(_ quit: @escaping @Sendable () -> String?) -> @Sendable () -> String? {
            let watch = spaceWatch
            return { quit() ?? watch?.check() }
        }

        /// What a copy that came back `.stopped` means: the disk watch tripped, or Quit.
        func whyStopped() -> CloneStop {
            if let why = spaceWatch?.tripped { return .diskLow(why) }
            return .quitting
        }

        /// Copies one item, nested or not, into the clone folder, making the folders above it first.
        func copy(_ item: String, from root: URL, lowPriority: Bool = true, stopIf: (@Sendable () -> String?)?,
                  onStart: (@Sendable (Process) -> Void)? = nil) async -> BackupPause.ItemResult {
            let target = folder.appendingPathComponent(item)
            if item.contains("/") {
                do { try FileOps.ensureDir(target.deletingLastPathComponent()) } catch { return .failed("the folder for \(item) couldn't be made") }
            }
            return await BackupPause.cloneItem(root.appendingPathComponent(item), to: target, lowPriority: lowPriority, stopIf: stopIf,
                                               onStart: onStart, clone: clone, followLinks: followLinks)
        }
    }

    enum CloneStop: Error {
        case limit
        case quitting
        case serverStopped
        case failed(item: String, why: String)
        /// The Mac's disk holding the clone fell under its floor (K1023).
        case diskLow(String)
    }

    /// Before saving is paused: works out which items need the pause, and makes the marked clone folder. Gives why not
    /// when no clone is possible (another file system, a linked world, nothing to copy): then the caller archives the
    /// live files with saving paused, as before. `cp -c` falls back to a full copy where it can't clone, so a top-level
    /// item on another disk is caught here; a volume mounted deeper inside an item isn't looked for.
    func prepareClone(scope: BackupScope, destination: URL? = nil) async -> (clone: ClonePlan?, whyNot: String?) {
        // A backup folder inside the server folder stays out of the clone, as it stays out of the archive (K1023).
        let all = Backups.items(paths.root, scope: scope)
        let whole = destination.map { Backups.withoutDestination(all, root: paths.root, destination: $0) } ?? all
        // BlueMap's drawn maps stay out of the clone too when the switch is on, as they stay out of the archive.
        let (items, mapTilesLeftOut) = Backups.archived(whole, profile: profile, root: paths.root)
        guard !items.isEmpty else { return (nil, "there's nothing to copy") }
        // The place and the name are BackupClones', so the launch sweep (K799) knows a clone left behind when it sees one.
        let clones = BackupClones.folder(besideServer: paths.root)
        do { try FileOps.ensureDir(clones) } catch { return (nil, "the clones folder couldn't be made") }
        if let why = BackupPause.cannotClone(paths.root, items: items, clones: clones) { return (nil, why) }
        let stops = BackupClones.stopCount
        // Off the main thread: looking four levels into every folder can take a moment on a big server.
        let root = paths.root
        let plan = await Task.detached(priority: .utility) { BackupPause.plan(root, items: items) }.value
        let folder = clones.appendingPathComponent(BackupClones.newName(forServer: paths.root), isDirectory: true)
        do { try FileOps.ensureDir(folder) } catch { return (nil, "the clone folder couldn't be made") }
        // The mark beside it is what lets the launch sweep remove it if this backup is cut short. Without it, no clone.
        guard BackupClones.mark(folder) else { Self.removeClone(folder); return (nil, "the clone's mark couldn't be written") }
        var made = ClonePlan(folder: folder, plan: plan, stops: stops)
        made.mapTilesLeftOut = mapTilesLeftOut
        return (made, nil)
    }

    /// How long cp gets to stop after it's asked at the pause limit, before it's killed. Changed only by the checks.
    static var pauseKillGrace: TimeInterval = 10

    /// The copy running now, so the pause limit can stop it whatever it's doing.
    final class RunningCopy: @unchecked Sendable {
        private let lock = NSLock()
        private var process: Process?
        private var abandonedFlag = false
        var abandoned: Bool { lock.lock(); defer { lock.unlock() }; return abandonedFlag }
        func started(_ p: Process) {
            lock.lock(); process = p; let stop = abandonedFlag; lock.unlock()
            if stop { p.terminate() }
        }
        /// Marks the copy abandoned and asks cp to stop, then kills it after `grace` if it hasn't. Not cancellable.
        func abandon(grace: TimeInterval) {
            lock.lock(); abandonedFlag = true; let p = process; lock.unlock()
            p?.terminate()
            DispatchQueue.global().asyncAfter(deadline: .now() + grace) { [self] in
                lock.lock(); let q = process; lock.unlock()
                if let q, q.isRunning { kill(q.processIdentifier, SIGKILL) }
            }
        }
    }

    /// Copies the worlds, with saving paused. Stops at Quit, or if the server stops part way (its stop saves the worlds
    /// while they're being copied). At the pause limit saving is turned back on at once, whatever cp is doing; cp is
    /// asked to stop and killed if it hasn't after a grace period, and the copy can only end in `.limit`, so the
    /// backup is never kept. Returns the files the server removed mid-copy.
    func copyHeld(_ clone: ClonePlan, hold: SavingHold, server: ServerProcess, deadline: Date) async throws -> [String] {
        let quit = BackupClones.stopCheck(since: clone.stops)
        let running = RunningCopy()
        let grace = Self.pauseKillGrace
        let limitWatch = Task { @MainActor [weak self] in
            let wait = deadline.timeIntervalSinceNow
            if wait > 0 { try? await Task.sleep(for: .milliseconds(Int(wait * 1000))) }
            guard !Task.isCancelled, let self else { return }
            running.abandon(grace: grace)
            let ending = Task { @MainActor in await self.endSavingPause(hold, after: "\(clone.what) that reached the pause limit") }
            hold.ending = ending
            _ = await ending.value
        }
        defer { limitWatch.cancel() }
        let watched = clone.stops(quit)
        let stopIf: @Sendable () -> String? = { (running.abandoned ? "the pause limit" : nil) ?? watched() }
        func pastLimit() async -> Bool {
            guard running.abandoned || Date() >= deadline else { return false }
            if !running.abandoned { running.abandon(grace: grace) }
            await endSavingPause(hold, after: "\(clone.what) that reached the pause limit")
            return true
        }
        var gone: [String] = []
        for item in clone.plan.held {
            if await pastLimit() { throw CloneStop.limit }
            // Read between items too: a quick cp can finish before its own watch first looks (K1023).
            if let why = clone.spaceWatch?.check() { throw CloneStop.diskLow(why) }
            let result = await clone.copy(item, from: paths.root, lowPriority: false, stopIf: stopIf, onStart: { running.started($0) })
            if await pastLimit() { throw CloneStop.limit }
            guard state == .running, process === server else { throw CloneStop.serverStopped }
            switch result {
            case .copied(let lost): gone += lost
            case .stopped: throw clone.whyStopped()
            case .failed(let why): throw CloneStop.failed(item: item, why: why)
            }
        }
        if await pastLimit() { throw CloneStop.limit }
        return gone
    }

    /// Copies everything else, with saving back on. Stops only at Quit.
    func copyAfter(_ clone: ClonePlan) async throws -> [String] {
        let quit = BackupClones.stopCheck(since: clone.stops)
        var gone: [String] = []
        let stopIf = clone.stops(quit)
        for item in clone.plan.after {
            if let why = clone.spaceWatch?.check() { throw CloneStop.diskLow(why) }
            switch await clone.copy(item, from: paths.root, stopIf: stopIf) {
            case .copied(let lost): gone += lost
            case .stopped: throw clone.whyStopped()
            case .failed(let why): throw CloneStop.failed(item: item, why: why)
            }
        }
        return gone
    }

    /// What a stopped world copy means for the person, with the issue for the pause limit.
    func heldStopError(_ error: Error) -> AppError {
        switch error as? CloneStop {
        case .limit:
            let minutes = Int((Self.backupPauseLimit / 60).rounded())
            // Another of GilaMonster's copies may still hold the pause this backup joined: then saving stays off until it ends.
            let shared = savingGroup.map { $0.process === process && $0.holds > 0 } ?? false
            let after = shared ? "saving stays paused until GilaMonster's other copy of this server finishes, which then turns it back on" : "saving was put back as it was before the backup"
            let detail = "Copying the worlds kept saving paused for \(minutes) minute\(minutes == 1 ? "" : "s"), the most GilaMonster allows, so the backup was stopped and \(after). No backup was made this time."
            let now = Date()
            reportIssue(IssueRecord(
                id: Self.pauseLimitIssue, ruleID: "wrapper-backup-pause-limit", title: "A backup was stopped so the world keeps saving", severity: .error, category: "Backups",
                explanation: detail,
                steps: ["Check the server's disk isn't nearly full or busy with something else.", "Back up while the server is stopped: then nothing needs pausing."],
                action: IssueAction(page: "backups", label: "Open Backups"), sample: detail, firstSeen: now, lastSeen: now))
            recordEvent(.backup, "Backup stopped at the pause limit", detail: detail)
            return AppError(detail)
        case .quitting:
            return AppError("The backup was stopped because GilaMonster is quitting. Nothing was archived.")
        case .serverStopped:
            return AppError("The server stopped while its worlds were being copied, and stopping saves the worlds, so this copy may not match itself. No backup was made. Back up again now: a stopped server needs no pause.")
        case .failed(let item, let why):
            return AppError("\(item) couldn't be copied, so no backup was made. \(why)")
        case .diskLow(let why):
            let detail = CloneSpaceWatch.stoppedMessage(why)
            appendWrapper(detail, level: .warn)
            recordEvent(.backup, "Backup stopped to keep the Mac's disk from filling", detail: detail)
            return AppError(detail)
        case nil:
            return AppError("The backup was stopped: \(error.localizedDescription)")
        }
    }

    /// Removes a clone folder this controller made, and nothing else: only a path inside backup-clones.
    static func removeClone(_ folder: URL) {
        guard folder.deletingLastPathComponent().lastPathComponent == BackupClones.folderName else { return }
        try? FileManager.default.removeItem(at: folder)
        BackupClones.unmark(folder)
    }

    // MARK: The note that saving is paused (K935)

    /// GilaMonster's note, in the server's .gilamonster folder, that it has this server's saving paused. Written before
    /// save-off and removed once save-on is confirmed, so it's still there if GilaMonster went away mid-pause.
    static let savingPausedMarkName = "saving-paused-by-gilamonster.json"
    var savingPausedMark: URL { paths.meta.appendingPathComponent(Self.savingPausedMarkName) }

    struct SavingPausedNote: Codable, Equatable { var pid: Int32; var since: Date }

    /// Writes the note. False when it can't be written, and then saving must not be paused.
    func writeSavingPausedMark(pid: Int32) -> Bool {
        guard let data = try? JSONStore.encoder.encode(SavingPausedNote(pid: pid, since: Date())) else { return false }
        do { try FileOps.ensureDir(paths.meta); try data.write(to: savingPausedMark, options: .atomic) } catch { return false }
        return true
    }

    func clearSavingPausedMark() {
        if DrillCopies.kind(savingPausedMark) == S_IFREG { try? FileManager.default.removeItem(at: savingPausedMark) }
    }

    /// When the note was last written, from the file itself, so an unreadable note still has a time.
    var savingPausedMarkWritten: Date? {
        (try? FileManager.default.attributesOfItem(atPath: savingPausedMark.path))?[.modificationDate] as? Date
    }

    /// The note's server number, or nil when there's no note. A note that can't be read counts as GilaMonster's, for
    /// any server running now: it fails closed.
    enum SavingPausedFinding: Equatable { case none, pid(Int32), unreadable }
    func readSavingPausedMark() -> SavingPausedFinding {
        guard let kind = DrillCopies.kind(savingPausedMark) else { return .none }
        guard kind == S_IFREG, let data = try? Data(contentsOf: savingPausedMark), data.count < 4096,
              let note = try? JSONStore.decoder.decode(SavingPausedNote.self, from: data) else { return .unreadable }
        return .pid(note.pid)
    }

    /// At launch: a note left by a GilaMonster that went away while saving was paused (K935). A server GilaMonster is
    /// running gets save-on with the usual confirmation. A server still running from before can't be typed into, so
    /// it gets the saving-off issue with what to do. A stopped server needs nothing: saving is on at its next start.
    public func resumeSavingIfMarked() async {
        let found = readSavingPausedMark()
        guard found != .none else { return }
        await detectExternalServer()
        // A server GilaMonster started since then has saving on from its start. Its start time settles it even when
        // the note can't be read, or names a number the system has given out again, so save-on never goes to a
        // server that started at this launch (K935 review).
        if process != nil, let started = startedAt, let written = savingPausedMarkWritten, started > written {
            clearSavingPausedMark(); return
        }
        if let process, case .pid(let pid) = found, pid != process.pid { clearSavingPausedMark(); return }
        if let process, state == .running, savingGroup == nil {
            appendWrapper("GilaMonster went away while this server's saving was paused. Turning saving back on.", level: .warn)
            let group = SavingGroup(process: process)
            group.holds = 1
            savingGroup = group
            await endSavingPause(SavingHold(group: group, first: true), after: "a pause GilaMonster left behind")
            return
        }
        if case .external(let running) = state {
            if case .pid(let pid) = found, pid != running { clearSavingPausedMark(); return }
            let now = Date()
            let detail = "GilaMonster went away while this server's saving was paused, and the server is still running from then. GilaMonster can't type into a server it didn't start this time, so saving may still be off."
            appendWrapper(detail, level: .warn)
            reportIssue(IssueRecord(
                id: Self.savingOffIssue, ruleID: "wrapper-saving-off", title: "Saving may still be off", severity: .error, category: "Backups",
                explanation: detail,
                steps: ["Stop the server from GilaMonster, then start it again. Stopping saves the worlds, and it saves as usual from the next start."],
                action: nil, sample: detail, firstSeen: now, lastSeen: now))
            return
        }
        if process == nil, !state.isLive { clearSavingPausedMark() }
    }
}
