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

    struct PauseResult {
        /// The server confirmed its save in time.
        var saved: Bool
        /// The server said saving was already off before this pause.
        var wasOff: Bool
    }

    /// Pauses saving and flushes the world to disk, and notes whether saving was already off.
    func pauseSaving() async -> PauseResult {
        guard let process else { return PauseResult(saved: false, wasOff: false) }
        let reply = Task { await waitForLine(containingAny: ["automatic saving is now disabled", "saving is already turned off"], timeout: .seconds(20)) }
        await Task.yield()
        process.send("save-off")
        let saved = Task { await waitForLine(containing: "saved the game", timeout: .seconds(120)) }
        await Task.yield()
        process.send("save-all flush")
        let wasOff = await reply.value?.lowercased().contains("already") == true
        return PauseResult(saved: await saved.value, wasOff: wasOff)
    }

    enum ResumeReply: Equatable {
        case enabled
        /// The server said saving was already on: something else turned it on while it was meant to be paused.
        case alreadyOn
        /// Saving was off before the backup, so it was left off.
        case leftOff
        case unconfirmed
        case notRunning
    }

    /// Turns saving back on and waits for the server to say so. Tries twice, then reports an issue that stays until a
    /// later resume is confirmed. A stopped server needs nothing: saving is on again at its next start.
    @discardableResult
    func resumeSaving(after what: String) async -> Bool {
        await resumeSavingReply(after: what) != .unconfirmed
    }

    func resumeSavingReply(after what: String) async -> ResumeReply {
        guard process != nil, state == .running else { dropIssue(Self.savingOffIssue); dropIssue(Self.savingLeftOffIssue); return .notRunning }
        // Someone had turned saving off before this backup began. It's left as they had it, and said so (K923).
        if keepSavingOff {
            let now = Date()
            let detail = "Saving was already off when the backup began (typed save-off, or a plugin), so GilaMonster left it off after \(what). While it's off, nothing played since is saved if the server crashes."
            appendWrapper(detail + " Type save-on in the Console to turn it back on.", level: .warn)
            reportIssue(IssueRecord(
                id: Self.savingLeftOffIssue, ruleID: "wrapper-saving-left-off", title: "Saving is off", severity: .error, category: "Backups",
                explanation: detail,
                steps: ["If nobody meant to leave it off, type save-on in the Console and check it says \"Automatic saving is now enabled\"."],
                action: IssueAction(page: "console", label: "Open Console"), sample: detail, firstSeen: now, lastSeen: now))
            return .leftOff
        }
        for attempt in 1...2 {
            guard let process, state == .running else { dropIssue(Self.savingOffIssue); return .notRunning }
            let confirmed = Task { await waitForLine(containingAny: ["automatic saving is now enabled", "saving is already turned on"], timeout: .seconds(20)) }
            await Task.yield()
            process.send("save-on")
            if let line = await confirmed.value {
                dropIssue(Self.savingOffIssue)
                dropIssue(Self.savingLeftOffIssue)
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
        return .unconfirmed
    }

    // MARK: The clone (K691, split in two by K923)

    struct ClonePlan {
        let folder: URL
        let plan: BackupPause.Plan
        /// Quit's stop count when the backup began: a change stops the copy.
        let stops: Int
    }

    enum CloneStop: Error {
        case limit
        case quitting
        case serverStopped
        case failed(item: String, why: String)
    }

    /// Before saving is paused: works out which items need the pause, and makes the marked clone folder. Gives why not
    /// when no clone is possible (another file system, a linked world, nothing to copy): then the caller archives the
    /// live files with saving paused, as before. Never a full copy, which could fill the Mac's disk.
    func prepareClone(scope: BackupScope) async -> (clone: ClonePlan?, whyNot: String?) {
        let items = Backups.items(paths.root, scope: scope)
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
        return (ClonePlan(folder: folder, plan: plan, stops: stops), nil)
    }

    /// Copies the worlds, with saving paused. Stops at the pause limit, at Quit, or if the server stops part way (its
    /// stop saves the worlds while they're being copied). Returns the files the server removed mid-copy.
    func copyHeld(_ clone: ClonePlan, server: ServerProcess, deadline: Date) async throws -> [String] {
        let quit = BackupClones.stopCheck(since: clone.stops)
        let limit = "the pause limit"
        let stopIf: @Sendable () -> String? = { quit() ?? (Date() > deadline ? limit : nil) }
        var gone: [String] = []
        for item in clone.plan.held {
            let result = await BackupPause.cloneItem(paths.root.appendingPathComponent(item), to: clone.folder.appendingPathComponent(item), lowPriority: false, stopIf: stopIf)
            guard state == .running, process === server else { throw CloneStop.serverStopped }
            switch result {
            case .copied(let lost): gone += lost
            case .stopped(let why): throw why == limit ? CloneStop.limit : CloneStop.quitting
            case .failed(let why): throw CloneStop.failed(item: item, why: why)
            }
        }
        return gone
    }

    /// Copies everything else, with saving back on. Stops only at Quit.
    func copyAfter(_ clone: ClonePlan) async throws -> [String] {
        let quit = BackupClones.stopCheck(since: clone.stops)
        var gone: [String] = []
        for item in clone.plan.after {
            switch await BackupPause.cloneItem(paths.root.appendingPathComponent(item), to: clone.folder.appendingPathComponent(item), stopIf: quit) {
            case .copied(let lost): gone += lost
            case .stopped: throw CloneStop.quitting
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
            let detail = "Copying the worlds kept saving paused for \(minutes) minute\(minutes == 1 ? "" : "s"), the most GilaMonster allows, so the backup was stopped and \(keepSavingOff ? "saving left off, as it was before" : "saving turned back on"). No backup was made this time."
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
}
