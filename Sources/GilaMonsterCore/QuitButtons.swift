/// The quit-during-backup question's three buttons: their words, what kind of button each is, and which key presses
/// it (K903 review). The panel draws them from these values, so the check can hold the rules without a window:
/// Cancel and Quit is destructive and has no key, so it is never the default; Return presses Wait, and Escape presses
/// Keep Using.
public enum QuitKey: Equatable, Sendable {
    /// No key presses it. Only a click, Space on the focused button, or VoiceOver's press does.
    case none
    /// Escape, the cancel key.
    case escape
    /// Return, the default key.
    case returnKey
}

/// How a button is drawn: the plain button, the accent one, or the danger colour with its outline. All three are the
/// same shape and size; only the colours differ.
public enum QuitRole: Equatable, Sendable { case plain, primary, destructive }

public struct QuitButtonSpec: Equatable, Sendable {
    public let label: String
    public let role: QuitRole
    public let key: QuitKey
}

public enum QuitButtons {
    public static let keepUsing = QuitButtonSpec(label: "Keep Using GilaMonster", role: .plain, key: .escape)
    public static let wait = QuitButtonSpec(label: "Wait, Then Quit", role: .primary, key: .returnKey)

    /// Cancel and Quit names what it stops: the test copy when that is all that runs, otherwise the backup.
    public static func cancel(testCopyOnly: Bool) -> QuitButtonSpec {
        QuitButtonSpec(label: testCopyOnly ? "Cancel Copy and Quit" : "Cancel Backup and Quit", role: .destructive, key: .none)
    }

    /// The buttons in the order they are drawn.
    public static func all(testCopyOnly: Bool) -> [QuitButtonSpec] { [keepUsing, cancel(testCopyOnly: testCopyOnly), wait] }

    /// What is still running, as the subject of "... done".
    static func running(backups: Bool, testCopy: Bool) -> String {
        switch (backups, testCopy) {
        case (true, true): "the backup and the test copy are"
        case (false, true): "the test copy is"
        default: "the backup is"
        }
    }

    /// What Cancel and Quit stops, as its object: "the backup and the test copy" when both run (K903 review).
    static func cancelled(backups: Bool, testCopy: Bool) -> String {
        switch (backups, testCopy) {
        case (true, true): "the backup and the test copy"
        case (false, true): "the test copy"
        default: "the backup"
        }
    }

    /// What the Mac does once GilaMonster has quit, when the Mac asked it to quit.
    static func then(_ reason: QuitReason) -> String {
        switch reason {
        case .user: ""
        case .shutdown: ", and then the Mac shuts down"
        case .restart: ", and then the Mac restarts"
        case .logout: ", and then you're logged out"
        }
    }

    /// The line shown once Wait is chosen, and the heart of what is said then.
    public static func waiting(backups: Bool, testCopy: Bool, reason: QuitReason = .user) -> String {
        "GilaMonster quits as soon as \(running(backups: backups, testCopy: testCopy)) done\(then(reason)). Running servers are stopped with a save first."
    }

    /// Said once Wait is chosen, so a VoiceOver user hears what it did, as Cancel's refusal is heard.
    public static func waitChosen(backups: Bool, testCopy: Bool, reason: QuitReason = .user) -> String {
        "Wait, Then Quit chosen. " + waiting(backups: backups, testCopy: testCopy, reason: reason)
    }

    /// Said, and shown in the panel, when a press of Cancel and Quit comes too soon after Wait, naming the button by
    /// its real label and everything it would stop.
    public static func cancelIgnored(backups: Bool, testCopy: Bool) -> String {
        let label = cancel(testCopyOnly: !backups && testCopy).label
        return "Wait was just pressed, so that press was ignored. Press \(label) again to cancel \(cancelled(backups: backups, testCopy: testCopy))."
    }

    /// Said, and shown in the panel, when a press of Keep Using comes too soon after Wait: the quit still goes ahead.
    public static func keepUsingIgnored(backups: Bool, testCopy: Bool, reason: QuitReason = .user) -> String {
        "Wait was just pressed, so that press was ignored, and GilaMonster still quits as soon as \(running(backups: backups, testCopy: testCopy)) done\(then(reason)). Press \(keepUsing.label) again to stay open."
    }

    /// How long the quit is held when what it waited for finishes while a refused Keep Using press still stands (K1004,
    /// from the K903 review). Without it, a backup that ended inside the 0.8 second guard quit GilaMonster though Keep
    /// Using had just been pressed. The guard's premise is that such a press is most likely a second press of Wait, so
    /// the quit still goes ahead, and a Mac that's shutting down isn't held for long, but the owner gets a few seconds
    /// to press Keep Using again. With VoiceOver on it's longer, so the refusal and the hold line can both be heard
    /// before it runs out (K1004 review).
    public static let doneHold: Double = 5
    public static let doneHoldVoiceOver: Double = 15

    /// The hold's length, with or without VoiceOver.
    public static func holdLength(voiceOver: Bool) -> Double { voiceOver ? doneHoldVoiceOver : doneHold }

    /// What happens when everything the quit waited for is done.
    public enum DoneStep: Equatable, Sendable {
        /// Quit now.
        case quit
        /// Hold the quit until this time on the uptime clock, then quit unless Keep Using is pressed.
        case hold(until: Double)
    }

    /// Whether to quit at once or hold, when the wait is over at `now`. `holding` is the end of a hold already
    /// running; `keepUsingRefused` says a Keep Using press was refused and nothing was pressed since. Fails toward the
    /// quit: a time that isn't a number ends the hold.
    public static func afterDone(now: Double, holding: Double?, keepUsingRefused: Bool, length: Double = doneHold) -> DoneStep {
        if let holding { return now < holding ? .hold(until: holding) : .quit }
        return keepUsingRefused && now.isFinite && length.isFinite && length > 0 ? .hold(until: now + length) : .quit
    }

    /// What Wait does while a done quit is held.
    public enum HoldWait: Equatable, Sendable {
        /// Everything is still done: quit now.
        case quitNow
        /// A backup or test copy started again since the last look: the hold ends and Wait goes back to waiting.
        case backToWaiting
    }

    /// Wait pressed during a hold. `waitIsOver` must be read at the press, not taken from the last tick, so a backup
    /// that started in between is never quit over (K1004 review).
    public static func waitInHold(waitIsOver: Bool) -> HoldWait { waitIsOver ? .quitNow : .backToWaiting }

    /// Shown, and said once, while the quit is held: short, with the buttons by the short names the other quit
    /// messages use. Both buttons are on screen during the hold.
    public static func doneHolding(secondsLeft: Int) -> String {
        let left = max(1, secondsLeft)
        return "It's done. GilaMonster quits in \(left == 1 ? "1 second" : "\(left) seconds"). Keep Using stays open. Wait quits now."
    }
}
