import Foundation

/// A copy waiting for its turn at the save-pause lock, for the page (K943).
public struct CopyWait: Equatable, Sendable {
    public var id: UUID
    /// "a backup", "copying the server".
    public var what: String
    /// Who has it, in words: "PlayBackup has saving paused (copying worlds)".
    public var reason: String
    /// The tool it waits for, as it named itself, made safe to show.
    public var holder: String
    public var since: Date
    public var limit: TimeInterval
    /// The other tool asked for no copies (a hold marker), rather than copying now.
    public var byRequest = false

    /// When the copy is skipped if it's still waiting.
    public var skipsAt: Date { since.addingTimeInterval(limit) }

    /// One sentence for the banner: what happens next, with a clock time rather than a length.
    public var words: String {
        "\(reason). GilaMonster starts \(Self.it(what)) as soon as \(holder) \(byRequest ? "allows it" : "finishes"), and skips it at \(StopWait.clock(skipsAt)) if \(holder) \(byRequest ? "still asks for no copies" : "is still copying") then."
    }

    /// "a backup" becomes "the backup", for a button's spoken label and the sentence above.
    public static func it(_ what: String) -> String {
        what.hasPrefix("a ") ? "the " + what.dropFirst(2) : what
    }
}

/// News about a stop's wait for another tool's copy, for VoiceOver (K943 review): how it ended, or a new time it
/// stops at. A new id each time.
public struct StopWaitEnd: Equatable, Sendable {
    public var id = UUID()
    public var words: String
}

/// A stop waiting for the other backup tool's copy to finish (K943), for the page and the session reply.
public struct StopWait: Equatable, Sendable {
    public var id: UUID
    /// What asked for the stop. A later ask with a shorter time limit takes its place.
    public var source: StopSource
    /// The tool copying, as it named itself, made safe to show.
    public var holder: String
    public var since: Date
    /// When the stop goes ahead anyway. Nil: it waits for the copy, or for a person to choose.
    public var deadline: Date?
    var anyway = false
    var repeatNoted = false

    /// Don't Stop is offered unless GilaMonster or the Mac is quitting: calling those off would leave a server running
    /// with nobody to stop it.
    public var canCallOff: Bool {
        switch source {
        case .quit, .mac, .signal, .forceStop: false
        default: true
        }
    }

    /// One sentence for the banner and the log.
    public var words: String {
        let limit = deadline.map { " If \(holder) is still copying at \(Self.clock($0)), the server stops then and that copy may be cut short." }
            ?? (canCallOff ? " Stop Anyway stops it now. Don't Stop keeps it running." : " Stop Anyway stops it now.")
        return "\(holder) is copying this server's worlds. The server stops as soon as \(holder) finishes.\(limit)"
    }

    public static func clock(_ date: Date) -> String {
        let f = DateFormatter()
        f.timeStyle = .short
        f.dateStyle = .none
        return f.string(from: date)
    }
}

/// Saving wasn't paused because GilaMonster's note that it's paused couldn't be written (K935). Its own type so a
/// scheduled backup refused this way says what to check, instead of the usual advice about room on the drive.
public struct SavingNoteUnwritable: LocalizedError {
    public init() {}
    public var errorDescription: String? {
        "GilaMonster couldn't write its note that saving is paused, in the server's .gilamonster folder, so it didn't pause saving. Nothing was copied."
    }
}

/// A backup skipped because another backup tool kept the lock past the wait limit, or the lock couldn't be used.
/// Its own type so the ticker raises its own issue for it and not the general one.
public struct LockWaitSkipped: LocalizedError {
    public let message: String
    public var errorDescription: String? { message }
}

/// A copy called off while it waited for its turn: Cancel on the page, Quit, or the server stopping. Its own type so
/// an automatic backup called off this way isn't reported as a failure.
public struct CopyWaitCalledOff: LocalizedError {
    public let message: String
    public var errorDescription: String? { message }
}

/// The save-on that wasn't confirmed keeps the lock, and this is what holds it (K943).
final class SavingRecheck {}

extension ServerController {
    static let lockWaitIssue = "wrapper:backup-lock-wait"
    /// How often a waiting copy or stop looks at the lock again. Changed only by the checks.
    static var lockPoll: Duration = .seconds(1)
    /// The longest a copy waits for another backup tool. Changed only by the checks.
    static var copyWaitLimit: TimeInterval = 1200
    /// While save-on isn't confirmed: how often it's sent again, and for how long, holding the lock. Checks only.
    static var recheckEvery: Duration = .seconds(30)
    static var recheckLimit: TimeInterval = 600
    /// How long a stop from each source waits for another tool's copy before going ahead. Nil: no limit, a person
    /// sees the banner and chooses. Changed only by the checks.
    static var stopWaitLimit: (StopSource) -> TimeInterval? = defaultStopWaitLimit

    public static func defaultStopWaitLimit(_ source: StopSource) -> TimeInterval? {
        switch source {
        case .button, .menu, .menuBar, .keyboardShortcut, .console, .outside: nil
        case .session, .app, .lab: 600
        case .quit: 120
        case .mac(let reason): reason == .user ? 120 : 30
        case .signal: 10
        case .forceStop: 0
        }
    }

    enum SavingTurn {
        /// GilaMonster's own pause of this server is running: share it.
        case join(SavingGroup)
        /// The lock is this server's now, in `pauseLock`.
        case own
    }

    /// True while this server holds the lock itself, for a pause or a stop. A second fd would see it as busy.
    var holdsPauseLockItself: Bool { pauseLock?.isHeld == true || stopLock?.isHeld == true }

    /// Waits until a copy may pause saving: no live hold marker from the other tool, and the lock free or already this
    /// server's (K943). Throws LockWaitSkipped after `copyWaitLimit` or when the lock can't be used, and
    /// CancellationError when the wait is called off, GilaMonster quits, or the server stops.
    func waitForSavingTurn(_ process: ServerProcess, for what: String) async throws -> SavingTurn {
        let root = paths.root
        let id = UUID()
        let started = Date()
        let stops = BackupClones.stopCount
        let quit = BackupClones.stopCheck(since: stops)
        let cancels = copyWaitCancels
        var shown: String?
        var lastHold: SavePauseLock.Hold?
        defer { if copyWait?.id == id { copyWait = nil } }
        while true {
            let holds = SavePauseLock.liveHolds(root)
            var reason: String
            var holder: String
            lastHold = holds.first
            if let hold = holds.first {
                reason = "\(hold.who) asked for no copies for now (\(hold.why))"
                holder = hold.who
            } else if let group = savingGroup, group.process === process {
                return .join(group)
            } else if let held = pauseLock, held.isHeld {
                // A pause of GilaMonster's that's ending, or a save-on it's still checking: this copy takes it over.
                pauseRecheck?.cancel()
                pauseRecheck = nil
                pauseLockOwner = nil
                return .own
            } else {
                switch SavePauseLock.take(root, as: .copy) {
                case .taken(let held):
                    pauseLock = held
                    return .own
                case .failed(let why):
                    throw skipped(what, because: "\(why) GilaMonster can't tell whether another backup tool is copying, so it didn't pause saving.")
                case .busy:
                    let who = SavePauseLock.readWho(root)
                    reason = who.kind == .stop ? "\(who.who) is stopping the server" : "\(who.who) has saving paused to copy the worlds"
                    holder = who.who
                }
            }
            if shown != reason {
                appendWrapper("Waiting to start \(what): \(reason). GilaMonster checks again every \(Self.seconds(Self.lockPoll.seconds)), for up to \(Self.minutes(Self.copyWaitLimit)).", level: .info)
                shown = reason
                copyWait = CopyWait(id: id, what: what, reason: reason, holder: holder, since: started, limit: Self.copyWaitLimit, byRequest: lastHold != nil)
            }
            if Date().timeIntervalSince(started) >= Self.copyWaitLimit {
                throw skipped(what, because: nil, hold: lastHold)
            }
            try? await Task.sleep(for: Self.lockPoll)
            if let why = quit() { appendWrapper("Stopped waiting to start \(what): \(why).", level: .info); throw CancellationError() }
            if Task.isCancelled || copyWaitCancels != cancels {
                appendWrapper("Stopped waiting to start \(what): it was cancelled.", level: .info)
                throw CancellationError()
            }
            guard self.process === process, state == .running else {
                appendWrapper("Stopped waiting to start \(what): the server isn't running now.", level: .info)
                throw CancellationError()
            }
        }
    }

    /// The skip: logged, kept as an event, and raised as its own issue with what happens next.
    /// `hold`: the other tool's hold marker that kept it waiting, named with its file and program number so the owner
    /// knows what to remove if that tool is gone and the number now belongs to something else.
    private func skipped(_ what: String, because: String?, hold: SavePauseLock.Hold? = nil) -> LockWaitSkipped {
        let file = hold.map { "\(SavePauseLock.holdPrefix)\($0.pid)" }
        let skippedWhat = what == "a backup" ? "this backup" : what
        let message = because.map { "\(what.prefix(1).uppercased() + what.dropFirst()) was skipped. \($0)" }
            ?? hold.map { "\($0.who) still asked for no copies after \(Self.minutes(Self.copyWaitLimit)) (\($0.why)), so \(skippedWhat) was skipped. The request is the file \(file ?? "") in the server folder, and it lasts while program number \($0.pid) is running." }
            ?? "Another backup tool was still copying after \(Self.minutes(Self.copyWaitLimit)), so \(skippedWhat) was skipped."
        var steps = ["An automatic backup is tried again after an hour if one is still due. A backup, Lab copy or plugin check started by hand isn't: start it again once the other tool has finished.",
                     "If the other tool seems stuck, check it's still running and what it's doing."]
        if let hold, let file {
            steps.append("If \(hold.who) has quit, its request was left behind. Remove \(file) from the server folder, and copies can start again.")
        }
        appendWrapper(message, level: .warn)
        recordEvent(.backup, "Skipped while another backup tool was copying", detail: message)
        let now = Date()
        reportIssue(IssueRecord(
            id: Self.lockWaitIssue, ruleID: "wrapper-backup-lock-wait",
            title: because == nil ? "A copy waited too long for another backup tool" : "A copy was skipped: GilaMonster couldn't check for another backup tool", severity: .warning, category: "Backups",
            explanation: message,
            steps: steps,
            action: IssueAction(page: "backups", label: "Open Backups"), sample: message, firstSeen: now, lastSeen: now))
        return LockWaitSkipped(message: message)
    }

    /// Calls off a copy that's waiting for its turn (the Backups page).
    public func cancelCopyWait() { copyWaitCancels += 1 }

    /// Lets go of the pause lock when `owner` still holds it. While this server is stopping, it becomes the stop's.
    func letGoOfPauseLock(ownedBy owner: AnyObject, why: String?) {
        guard pauseLockOwner === owner, let held = pauseLock else { return }
        pauseLock = nil
        pauseLockOwner = nil
        if owner is SavingRecheck { pauseRecheck?.cancel(); pauseRecheck = nil }
        if let why { appendWrapper(why, level: .info) }
        if state == .stopping, process != nil, stopLock == nil {
            held.relabel(as: .stop)
            stopLock = held
        } else {
            held.release()
        }
    }

    /// Save-on wasn't confirmed: the lock stays, and save-on is sent again every 30 s until the server confirms, stops,
    /// or 10 minutes pass. GilaMonster's next own copy takes it over.
    func keepCheckingSaving(ownedBy group: SavingGroup) {
        guard pauseLockOwner === group, pauseLock != nil else { return }
        let token = SavingRecheck()
        pauseLockOwner = token
        let process = group.process
        appendWrapper("GilaMonster keeps other backup tools from copying while saving may be off. It asks the server to save again every \(Self.seconds(Self.recheckEvery.seconds)), for up to \(Self.minutes(Self.recheckLimit)).", level: .info)
        pauseRecheck?.cancel()
        let every = Self.recheckEvery, limit = Self.recheckLimit
        pauseRecheck = Task { @MainActor [weak self] in
            let started = Date()
            while true {
                try? await Task.sleep(for: every)
                guard !Task.isCancelled, let self, self.pauseLockOwner === token else { return }
                guard self.process === process, self.state == .running else {
                    self.letGoOfPauseLock(ownedBy: token, why: "The server stopped, so GilaMonster let other backup tools copy again.")
                    return
                }
                if Date().timeIntervalSince(started) >= limit {
                    self.letGoOfPauseLock(ownedBy: token, why: "The server still hasn't confirmed saving is on after \(Self.minutes(limit)). GilaMonster let other backup tools copy again, so they aren't kept waiting for ever. The issue about saving stays.")
                    return
                }
                process.send("save-on")
            }
        }
    }

    // MARK: Stops

    /// A left-over server that's still alive after its SIGTERM wait keeps the stop's hold until it exits, so the other
    /// tool doesn't start a copy of a server on its way down. Ends early if the hold was let go another way, or once
    /// `pid` is no longer the process that was stopped (`stillSame` false), so a process number handed to something
    /// else never keeps the hold (K898 security review M2).
    func keepStopLockUntilGone(_ pid: Int32, stillSame: @escaping @MainActor () -> Bool) {
        guard let held = stopLock, held.isHeld else { return }
        Task { @MainActor [weak self] in
            while SystemInfo.isAlive(pid: pid), stillSame() {
                try? await Task.sleep(for: .seconds(1))
                guard let self, self.stopLock === held else { return }
            }
            guard let self, self.stopLock === held else { return }
            held.release()
            self.stopLock = nil
        }
    }

    enum StopCheck {
        case go(note: String?)
        case wait(SavePauseLock.Who)
    }

    /// Whether a stop may go now. Takes the lock as `stop` when it's free.
    func checkStopLock() -> StopCheck {
        if holdsPauseLockItself { return .go(note: nil) }
        switch SavePauseLock.take(paths.root, as: .stop) {
        case .taken(let held):
            stopLock = held
            return .go(note: nil)
        case .failed(let why):
            appendWrapper("\(why) Stopping anyway, without checking for another backup tool's copy.", level: .warn)
            return .go(note: "Stopped without checking for another backup tool's copy. \(why)")
        case .busy:
            let who = SavePauseLock.readWho(paths.root)
            if who.kind == .stop { return .go(note: "\(who.who) was already stopping it") }
            return .wait(who)
        }
    }

    enum StopTurn {
        case go(StopSource, note: String?)
        /// Don't Stop was chosen.
        case calledOff
        /// The server stopped by itself meanwhile.
        case gone
    }

    /// Waits while another tool's copy holds the lock. Shows the wait, and goes ahead when the lock comes free, at the
    /// source's time limit, or at Stop Anyway.
    /// Shows the wait at once, so whoever asked sees it before the first look again.
    func startStopWait(_ source: StopSource, holder: SavePauseLock.Who) -> UUID {
        let id = UUID()
        let now = Date()
        let limit = Self.stopWaitLimit(source)
        let wait = StopWait(id: id, source: source, holder: holder.who, since: now, deadline: limit.map { now.addingTimeInterval($0) })
        stopWait = wait
        appendWrapper("Waiting to stop: " + wait.words, level: .warn)
        recordEvent(.stop, "A stop is waiting for another backup tool's copy", detail: wait.words)
        return id
    }

    func waitForStopTurn(_ id: UUID, stillThere: @escaping @MainActor () -> Bool) async -> StopTurn {
        defer { if stopWait?.id == id { stopWait = nil } }
        let (turn, atLimit) = await lookForStopTurn(id, stillThere: stillThere)
        switch turn {
        case .go where atLimit != nil:
            // K943 review: the time limit isn't an ordinary stop, so it says the copy may be cut short.
            stopWaitEnd = StopWaitEnd(words: "\(atLimit ?? "The other backup tool") was still copying at \(StopWait.clock(Date())), so \(displayName) is stopping now. That copy may be cut short.")
        case .go: stopWaitEnd = StopWaitEnd(words: "Stopping \(displayName) now.")
        case .gone: stopWaitEnd = StopWaitEnd(words: "\(displayName) stopped by itself, so there's nothing left to wait for.")
        // Don't Stop says it there; a stop taken over by Force Stop or a typed stop says nothing more.
        case .calledOff: break
        }
        return turn
    }

    /// The turn, and the tool still copying when it went ahead at its time limit.
    private func lookForStopTurn(_ id: UUID, stillThere: @escaping @MainActor () -> Bool) async -> (StopTurn, atLimit: String?) {
        let step = min(Duration.milliseconds(250), Self.lockPoll)
        var lastLook = Date()
        while true {
            try? await Task.sleep(for: step)
            guard let wait = stopWait, wait.id == id else { return (.calledOff, nil) }
            let waited = Self.seconds(Date().timeIntervalSince(wait.since))
            guard stillThere() else { return (.gone, nil) }
            if wait.anyway {
                appendWrapper("Stop Anyway: stopping now, after waiting \(waited) for \(wait.holder)'s copy.", level: .warn)
                recordEvent(.stop, "Stop Anyway", detail: "Stopped while \(wait.holder) was still copying, after waiting \(waited).")
                return (.go(wait.source, note: "Stop Anyway chosen after waiting \(waited) for \(wait.holder)'s copy"), nil)
            }
            if Date().timeIntervalSince(lastLook) >= Self.lockPoll.seconds {
                lastLook = Date()
                switch checkStopLock() {
                case .go(let note):
                    appendWrapper("\(wait.holder) finished copying. Stopping now, after waiting \(waited).", level: .info)
                    return (.go(wait.source, note: ["Waited \(waited) for \(wait.holder)'s copy", note].compactMap { $0 }.joined(separator: ". ")), nil)
                case .wait(let who):
                    if who.who != wait.holder { stopWait?.holder = who.who }
                }
            }
            if let deadline = wait.deadline, Date() >= deadline {
                let detail = "\(wait.holder) was still copying after \(waited), the most a stop from \(wait.source.words()) waits, so it went ahead. That copy may be cut short."
                appendWrapper(detail, level: .warn)
                recordEvent(.stop, "A stop went ahead at its time limit", detail: detail)
                return (.go(wait.source, note: "Went ahead at its time limit after waiting \(waited) for \(wait.holder)'s copy"), wait.holder)
            }
        }
    }

    /// A stop asked while one is already waiting. A shorter limit shortens the wait, and takes its source; otherwise
    /// it's said once that the stop is already waiting.
    func noteStopWhileWaiting(_ source: StopSource) {
        guard var wait = stopWait else { return }
        if let limit = Self.stopWaitLimit(source) {
            let deadline = Date().addingTimeInterval(limit)
            if wait.deadline.map({ deadline < $0 }) ?? true {
                wait.deadline = deadline
                wait.source = source
                stopWait = wait
                let asker = source.words().prefix(1).uppercased() + source.words().dropFirst()
                appendWrapper("\(asker) also asked to stop. The stop now goes ahead at \(StopWait.clock(deadline)) at the latest.", level: .info)
                // K943 review: a changed time is said, not only shown.
                stopWaitEnd = StopWaitEnd(words: "\(asker) also asked to stop, so \(displayName) stops at \(StopWait.clock(deadline)) at the latest if \(wait.holder) is still copying.")
                return
            }
        }
        guard !wait.repeatNoted else { return }
        wait.repeatNoted = true
        stopWait = wait
        appendWrapper("The stop is already waiting for \(wait.holder)'s copy. Choose Stop Anyway to stop now.", level: .info)
    }

    /// Stops now, without waiting for the other tool's copy.
    public func stopAnyway() { stopWait?.anyway = true }

    /// Calls off a stop (and any restart) that's waiting. The server keeps running.
    public func cancelStopWait() {
        guard let wait = stopWait, wait.canCallOff else { return }
        stopWait = nil
        cancelRestartAfterStop()
        appendWrapper("Don't Stop: the stop asked by \(wait.source.words()) was called off. The server keeps running.", level: .info)
        stopWaitEnd = StopWaitEnd(words: "The stop was called off. \(displayName) keeps running.")
        recordEvent(.stop, "A waiting stop was called off", detail: "Asked by \(wait.source.words()), while \(wait.holder) was copying.")
    }

    public static func minutes(_ seconds: TimeInterval) -> String {
        if seconds < 60 { return Self.seconds(seconds) }
        let m = Int((seconds / 60).rounded())
        return "\(m) minute\(m == 1 ? "" : "s")"
    }

    static func seconds(_ seconds: TimeInterval) -> String {
        if seconds < 1 { return String(format: "%.1f s", seconds) }
        let s = Int(seconds.rounded())
        if s >= 120 { return minutes(seconds) }
        return "\(s) s"
    }
}

extension Duration {
    var seconds: Double { Double(components.seconds) + Double(components.attoseconds) / 1e18 }
}
