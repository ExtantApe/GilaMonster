import Foundation
import OpenDirectory

// The owner's Mac password before an away pass is made (K1115; owner, 2026-12-06). Another program running as the
// same Mac user, with Accessibility permission, can press Make Pass for the owner. It can't type a password it doesn't
// know, so the pass now needs one. Touch ID was ruled out because it doesn't work over a remote desktop sharing app.
// This stops a program that can only press buttons or reach the window. Code running inside GilaMonster itself, or a
// changed copy of the app, could skip the window and the check, so it isn't stopped by this.
//
// The password is handed to macOS to check and then let go. It's never stored on the service, written to the record,
// a notice, a log line or an error, and the window clears its field as soon as the check returns. Swift strings can't
// be wiped from memory on demand, so a copy may sit in freed memory until it's reused; nothing here keeps a reference.

/// What macOS said about a password.
public enum OwnerPasswordResult: Sendable, Equatable {
    case correct
    case wrong
    /// The account couldn't be found or macOS couldn't check (a directory error, an account macOS has locked). Fails
    /// closed: no pass.
    case unavailable
}

/// Checks a password against the Mac account. Blocking, so the service calls it off the main thread. An implementation
/// must not keep, log or print the password.
public protocol OwnerPasswordVerifier: Sendable {
    func check(_ password: String) -> OwnerPasswordResult
}

/// The real check: Open Directory's verifyPassword on the current user's record, through the authentication search
/// node, the same check the login window uses. Any error other than a wrong password reads as unavailable.
public struct MacAccountPasswordVerifier: OwnerPasswordVerifier {
    public let user: String
    public init(user: String = NSUserName()) { self.user = user }

    public func check(_ password: String) -> OwnerPasswordResult {
        guard !user.isEmpty, !password.isEmpty else { return .unavailable }
        do {
            let node = try ODNode(session: ODSession.default(), type: ODNodeType(kODNodeTypeAuthentication))
            let record = try node.record(withRecordType: kODRecordTypeUsers, name: user, attributes: nil)
            try record.verifyPassword(password)
            return .correct
        } catch {
            return Self.isWrongPassword(error) ? .wrong : .unavailable
        }
    }

    /// Only Open Directory's own "credentials invalid" means a wrong password. Everything else is unavailable.
    static func isWrongPassword(_ error: Error) -> Bool {
        let e = error as NSError
        return e.domain == ODFrameworkErrorDomain && e.code == Int(kODErrorCredentialsInvalid.rawValue)
    }
}

/// Proof that the owner typed their Mac password, handed to `makeAwayPass`. Only the service makes one, it's good for
/// one try at making a pass, and it lapses after `OwnerPasswordGate.proofLife` seconds on the monotonic tick.
public struct OwnerPassProof: Sendable, Equatable {
    let id: UUID
    let tick: UInt64
}

/// The password check's state: wrong tries, the lockout and the one live proof. In memory only, kept on the service.
struct OwnerPasswordGate {
    /// Wrong passwords in a row before a lockout.
    static let triesBeforeLockout = 5
    /// The first lockout. Each lockout after it doubles, up to `longestLockout`, until a correct password resets it.
    static let firstLockout: TimeInterval = 60
    static let longestLockout: TimeInterval = 15 * 60
    /// How long a proof is good for after the password is checked.
    static let proofLife: TimeInterval = 60
    /// How long macOS gets to check a password. Past it the check reads as unavailable: no pass, and no wrong try.
    static let checkTimeout: TimeInterval = 30

    var wrongInARow = 0
    var lockouts = 0
    var lockedUntil: UInt64?
    var proof: OwnerPassProof?
    var checking = false

    /// Seconds left in the lockout at `tick`, or nil when there isn't one.
    func lockedFor(tick: UInt64) -> TimeInterval? {
        guard let until = lockedUntil, tick < until else { return nil }
        return Double(until - tick) / 1_000_000_000
    }

    static func lockout(after lockouts: Int) -> TimeInterval {
        min(longestLockout, firstLockout * pow(2, Double(max(0, lockouts - 1))))
    }

    /// Counts a wrong password. Returns the lockout it started, if it started one.
    mutating func wrong(tick: UInt64) -> TimeInterval? {
        wrongInARow += 1
        guard wrongInARow >= Self.triesBeforeLockout else { return nil }
        wrongInARow = 0
        lockouts += 1
        let span = Self.lockout(after: lockouts)
        let (until, overflow) = tick.addingReportingOverflow(UInt64(span * 1_000_000_000))
        lockedUntil = overflow ? .max : until
        return span
    }

    mutating func correct(tick: UInt64) -> OwnerPassProof {
        wrongInARow = 0
        lockouts = 0
        lockedUntil = nil
        let p = OwnerPassProof(id: UUID(), tick: tick)
        proof = p
        return p
    }

    /// Takes the live proof if `given` is it and it hasn't lapsed. The live proof is gone afterwards either way, so
    /// it's good for one try.
    mutating func spend(_ given: OwnerPassProof?, tick: UInt64) -> Bool {
        let live = proof
        proof = nil
        guard let given, let live, given == live, tick >= live.tick else { return false }
        return Double(tick - live.tick) / 1_000_000_000 <= Self.proofLife
    }
}

/// The password prompt's words, kept apart from the view so the checks read every line.
public enum OwnerPasswordWords {
    public static let label = "Your Mac password"
    public static let prompt = "Type the password you use to log in to this Mac. GilaMonster asks for it each time a pass is made, so a program that can only press buttons or reach this window can't make one for you. It doesn't stop code running inside GilaMonster or a changed copy of the app. macOS checks it, and GilaMonster never keeps it."
    public static let hint = "Needed to make the pass. macOS checks it, and it isn't kept."
    public static let needed = "Type your Mac password first."
    public static let checking = "Checking your password…"
    public static let empty = "Type your Mac password to make the pass. No pass was made."
    public static let wrong = "That isn't the password for this Mac account. No pass was made."
    public static let unavailable = "GilaMonster couldn't check your Mac password, so no pass was made. Try again in a moment."
    public static let busy = "Your password is already being checked."
    public static let timedOut = "macOS took too long to check your Mac password, so no pass was made. Try again in a moment."
    /// Said when the field is cleared because nobody typed for a while.
    public static let clearedIdle = "Your Mac password was cleared after a minute without typing. Type it again to make the pass."
    public static let noProof = "Your Mac password wasn't checked for this pass, so no pass was made. Type it and press Make Pass again."

    /// "Too many wrong passwords. Try again in 2 minutes." Minutes are rounded up, so it never says too soon.
    public static func locked(for seconds: TimeInterval) -> String {
        let minutes = max(1, Int((seconds / 60).rounded(.up)))
        return "Too many wrong passwords. No pass was made. Try again in \(minutes) minute\(minutes == 1 ? "" : "s")."
    }
}

extension SessionAccessService {
    /// Checks the owner's Mac password for the away pass, from the window's Make Pass. Returns a proof for
    /// `makeAwayPass`, or throws in plain words: an empty password, a check already running, a lockout after
    /// `triesBeforeLockout` wrong ones, a wrong password, or a check macOS couldn't make. Never a session call.
    public func checkOwnerPassword(_ password: String) async throws -> OwnerPassProof {
        if let left = passwordGate.lockedFor(tick: tick()) { throw AwayPassRefusal(OwnerPasswordWords.locked(for: left)) }
        guard !passwordGate.checking else { throw AwayPassRefusal(OwnerPasswordWords.busy) }
        guard !password.isEmpty else { throw AwayPassRefusal(OwnerPasswordWords.empty) }
        // A new check takes away any proof not yet used.
        passwordGate.proof = nil
        passwordGate.checking = true
        let result = await Self.checkWithin(passwordCheckTimeout, passwordVerifier, password)
        passwordGate.checking = false
        guard let result else { throw AwayPassRefusal(OwnerPasswordWords.timedOut) }
        switch result {
        case .correct:
            return passwordGate.correct(tick: tick())
        case .wrong:
            if let span = passwordGate.wrong(tick: tick()) { throw AwayPassRefusal(OwnerPasswordWords.locked(for: span)) }
            throw AwayPassRefusal(OwnerPasswordWords.wrong)
        case .unavailable:
            throw AwayPassRefusal(OwnerPasswordWords.unavailable)
        }
    }

    /// Runs the blocking check off the main thread and gives up after `seconds`, returning nil. A check that answers
    /// after that is thrown away, so a late correct answer never makes a proof. The hung check's thread is left to
    /// finish on its own, since macOS's call can't be cancelled.
    nonisolated static func checkWithin(_ seconds: TimeInterval, _ verifier: any OwnerPasswordVerifier,
                                        _ password: String) async -> OwnerPasswordResult? {
        let once = AnswerOnce()
        return await withCheckedContinuation { (answer: CheckedContinuation<OwnerPasswordResult?, Never>) in
            DispatchQueue.global(qos: .userInitiated).async {
                let result = verifier.check(password)
                if once.claim() { answer.resume(returning: result) }
            }
            DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + max(0, seconds)) {
                if once.claim() { answer.resume(returning: nil) }
            }
        }
    }
}

/// Lets only the first of the check and the time limit answer.
private final class AnswerOnce: @unchecked Sendable {
    private let lock = NSLock()
    private var taken = false
    func claim() -> Bool { lock.withLock { if taken { return false }; taken = true; return true } }
}

/// When the window clears a typed password it hasn't sent: the app goes to the background, the screen locks or
/// sleeps, or nobody types for `idle` seconds.
public enum OwnerPasswordField {
    public static let idle: TimeInterval = 60
    /// Posted on the distributed notification center when the screen locks.
    public static let screenLocked = Notification.Name("com.apple.screenIsLocked")
    /// True when a typed password has sat for `idle` seconds since the last keystroke.
    public static func idleExpired(lastTyped: Date?, now: Date) -> Bool {
        guard let lastTyped else { return false }
        return now.timeIntervalSince(lastTyped) >= idle
    }
}
