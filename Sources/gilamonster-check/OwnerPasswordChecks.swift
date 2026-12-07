import Foundation
import OpenDirectory
import Security
@testable import GilaMonsterCore

/// A stand-in for macOS's password check: right for one made-up password, or a forced answer, and it can hold a check
/// open for the busy case. Counts calls so the checks can see when the verifier was never asked.
final class StandInPassword: OwnerPasswordVerifier, @unchecked Sendable {
    static let right = "made-up-Owner-Pa55word-K1115"
    private let lock = NSLock()
    private var forcedAnswer: OwnerPasswordResult?
    private var count = 0
    private var hold: DispatchSemaphore?

    var forced: OwnerPasswordResult? {
        get { lock.withLock { forcedAnswer } }
        set { lock.withLock { forcedAnswer = newValue } }
    }
    var calls: Int { lock.withLock { count } }
    /// The next checks wait until this is signalled.
    func holdChecks(_ s: DispatchSemaphore?) { lock.withLock { hold = s } }

    func check(_ password: String) -> OwnerPasswordResult {
        let (answer, wait) = lock.withLock { () -> (OwnerPasswordResult?, DispatchSemaphore?) in
            count += 1
            return (forcedAnswer, hold)
        }
        wait?.wait()
        if let answer { return answer }
        return password == Self.right ? .correct : .wrong
    }
}

/// A proof from the stand-in, for checks that need a pass made. Nil if the check refused.
@MainActor func standInProof(_ service: SessionAccessService) async -> OwnerPassProof? {
    if !(service.passwordVerifier is StandInPassword) { service.passwordVerifier = StandInPassword() }
    return try? await service.checkOwnerPassword(StandInPassword.right)
}

/// The Mac password before an away pass (K1115; owner, 2026-12-06). A stand-in verifier, a made-up server that never
/// launches Java, a throwaway keychain, stand-in clocks and a record of calls in scratch. The real Open Directory
/// check is only ever given a made-up account name, so no real account sees a wrong password.
@MainActor func ownerPasswordChecks() async {
    let root = folder("owner-password")
    write("server-port=25587\nserver-ip=127.0.0.1\nmotd=made up\n", root.appendingPathComponent("server.properties"))
    guard let a = try? await ServerController.adopt(root: root, name: "Made-up Server") else { check(false, "couldn't adopt the made-up server"); return }
    a.profile.software.jarName = "paper-made-up.jar"
    write("made-up server jar", root.appendingPathComponent("paper-made-up.jar"))
    let (path, _) = throwawayKeychain("owner-password")
    var kc: SecKeychain?
    guard SecKeychainOpen(path, &kc) == errSecSuccess, let kc else { check(false, "couldn't open the throwaway keychain"); return }
    let service = SessionAccessService()
    service.keychain = kc
    let logFile = folder("owner-password-log").appendingPathComponent("calls.jsonl")
    service.logFile = logFile
    service.servers = { [a] }
    var tick: UInt64 = 7_000_000_000_000
    let clock = Date(timeIntervalSince1970: 1_796_000_000)
    service.now = { clock }
    service.tick = { tick }
    var notices: [String] = []
    service.onAwayPass = { text, _ in notices.append(text) }
    var on = SessionAccessSettings(); on.enabled = true
    try? SessionAccess.saveSettings(on)
    defer { try? SessionAccess.saveSettings(SessionAccessSettings()) }
    let verifier = StandInPassword()
    service.passwordVerifier = verifier
    let wrongPassword = "made-up-Wrong-Pa55word-K1115"
    var refusals: [String] = []
    /// Checks a password; the refusal's words, or nil with a proof.
    func typed(_ password: String) async -> (proof: OwnerPassProof?, why: String?) {
        do { return (try await service.checkOwnerPassword(password), nil) }
        catch { refusals.append("\(error)"); return (nil, "\(error)") }
    }
    func make(_ proof: OwnerPassProof?, cap: Int = 4) async -> String? {
        do { try await service.makeAwayPass(server: a, ends: clock.addingTimeInterval(3600), cap: cap, proof: proof); return nil }
        catch { refusals.append("\(error)"); return "\(error)" }
    }
    func seconds(_ s: Double) -> UInt64 { UInt64(s * 1_000_000_000) }

    section("Away pass password: no proof, no pass")
    var why = await make(nil)
    check(why == OwnerPasswordWords.noProof && service.awayPass == nil && verifier.calls == 0, "a call with no proof is refused before anything else: \(why ?? "made")")
    check(notices.isEmpty, "and no notice says a pass was made")
    let forged = OwnerPassProof(id: UUID(), tick: tick)
    why = await make(forged)
    check(why == OwnerPasswordWords.noProof && service.awayPass == nil, "a proof the service didn't hand out is refused")

    section("Away pass password: empty, wrong and unavailable each fail closed")
    var t = await typed("")
    check(t.proof == nil && t.why == OwnerPasswordWords.empty && verifier.calls == 0, "an empty password is refused without asking macOS")
    check(service.passwordGate.wrongInARow == 0, "and doesn't count as a wrong try")
    t = await typed(wrongPassword)
    check(t.proof == nil && t.why == OwnerPasswordWords.wrong && verifier.calls == 1, "a wrong password is refused in plain words")
    why = await make(nil)
    check(why == OwnerPasswordWords.noProof && service.awayPass == nil, "and leaves nothing to make a pass with")
    verifier.forced = .unavailable
    t = await typed(StandInPassword.right)
    check(t.proof == nil && t.why == OwnerPasswordWords.unavailable, "when macOS can't check, it's refused, even with the right password")
    check(service.passwordGate.wrongInARow == 1, "and that isn't counted as a wrong try")
    verifier.forced = nil

    section("Away pass password: cancelling leaves nothing behind")
    t = await typed(StandInPassword.right)
    let stale = t.proof
    t = await typed(wrongPassword)
    why = await make(stale)
    check(stale != nil && why == OwnerPasswordWords.noProof && service.awayPass == nil, "a new check takes away a proof that wasn't used, so a cancelled try can't be finished later")
    t = await typed(StandInPassword.right)
    let unused = t.proof
    verifier.forced = .unavailable
    _ = await typed(StandInPassword.right)
    verifier.forced = nil
    why = await make(unused)
    check(why == OwnerPasswordWords.noProof, "so does a check macOS couldn't make")

    section("Away pass password: a proof is good for one try")
    t = await typed(StandInPassword.right)
    check(t.proof != nil && service.passwordGate.wrongInARow == 0, "the right password gives a proof and clears the wrong count")
    why = await make(t.proof)
    check(why == nil && service.awayPass != nil, "which makes the pass: \(why ?? "made")")
    service.endAwayPass(.revoked)
    why = await make(t.proof)
    check(why == OwnerPasswordWords.noProof && service.awayPass == nil, "the same proof again is refused")
    t = await typed(StandInPassword.right)
    why = await make(t.proof, cap: 0)
    check(why?.contains("between 1 and 10") == true && service.awayPass == nil, "a try refused for another reason uses the proof up too")
    why = await make(t.proof)
    check(why == OwnerPasswordWords.noProof && service.awayPass == nil, "so it can't be used for a second try")
    t = await typed(StandInPassword.right)
    tick += seconds(OwnerPasswordGate.proofLife + 1)
    why = await make(t.proof)
    check(why == OwnerPasswordWords.noProof && service.awayPass == nil, "a proof older than a minute has lapsed")
    t = await typed(StandInPassword.right)
    tick -= 1
    why = await make(t.proof)
    tick += 1
    check(why == OwnerPasswordWords.noProof && service.awayPass == nil, "a tick before the proof was made fails closed")
    t = await typed(StandInPassword.right)
    let elsewhere = SessionAccessService()
    elsewhere.passwordVerifier = verifier
    elsewhere.servers = { [a] }
    elsewhere.logFile = logFile
    do { try await elsewhere.makeAwayPass(server: a, ends: Date().addingTimeInterval(3600), cap: 4, proof: t.proof); check(false, "another service took the proof") }
    catch { check("\(error)" == OwnerPasswordWords.noProof && elsewhere.awayPass == nil, "a proof from one service isn't good on another") }

    section("Away pass password: a lockout after 5 wrong tries")
    for i in 1...4 {
        t = await typed(wrongPassword)
        check(t.why == OwnerPasswordWords.wrong, "wrong try \(i) says so")
    }
    t = await typed(wrongPassword)
    check(t.why == OwnerPasswordWords.locked(for: 60) && t.why?.contains("1 minute.") == true, "the fifth wrong try locks the check for a minute: \(t.why ?? "")")
    let before = verifier.calls
    t = await typed(StandInPassword.right)
    check(t.proof == nil && t.why?.contains("Too many wrong passwords") == true && verifier.calls == before, "while locked even the right password is refused, without asking macOS")
    t = await typed("")
    check(t.proof == nil && t.why?.contains("Too many wrong passwords") == true, "and an empty one says it's locked")
    tick += seconds(59)
    t = await typed(StandInPassword.right)
    check(t.proof == nil, "still locked a second before the minute is up")
    tick += seconds(1)
    for _ in 1...5 { t = await typed(wrongPassword) }
    check(t.why?.contains("2 minutes.") == true, "another 5 wrong after it lifts locks for twice as long: \(t.why ?? "")")
    tick += seconds(61)
    t = await typed(StandInPassword.right)
    check(t.proof == nil && t.why?.contains("Try again in 1 minute.") == true, "and says how long is left, rounded up: \(t.why ?? "")")
    tick += seconds(60)
    t = await typed(StandInPassword.right)
    check(t.proof != nil && service.passwordGate.lockouts == 0, "the right password once it lifts gives a proof and resets the lockouts")
    equal(OwnerPasswordGate.lockout(after: 1), 60, "the first lockout is a minute")
    equal(OwnerPasswordGate.lockout(after: 4), 480, "they double")
    equal(OwnerPasswordGate.lockout(after: 30), 900, "up to 15 minutes")
    var g = OwnerPasswordGate()
    for _ in 1...4 { _ = g.wrong(tick: .max - 5) }
    check(g.wrong(tick: .max - 5) != nil && g.lockedFor(tick: .max - 1) != nil, "a lockout near the end of the tick holds rather than wrapping round")

    section("Away pass password: one check at a time")
    let held = DispatchSemaphore(value: 0)
    verifier.holdChecks(held)
    let first = Task { @MainActor in await typed(StandInPassword.right) }
    while !service.passwordGate.checking { await Task.yield() }
    t = await typed(StandInPassword.right)
    check(t.proof == nil && t.why == OwnerPasswordWords.busy, "a second check while one runs is refused")
    verifier.holdChecks(nil)
    held.signal()
    let firstResult = await first.value
    check(firstResult.proof != nil && !service.passwordGate.checking, "and the first one finishes")
    _ = await make(firstResult.proof)
    service.endAwayPass(.revoked)

    section("Away pass password: a check macOS doesn't answer fails closed")
    check(service.passwordCheckTimeout == 30 && OwnerPasswordGate.checkTimeout == 30, "macOS gets 30 seconds to check")
    let hung = DispatchSemaphore(value: 0)
    verifier.holdChecks(hung)
    service.passwordCheckTimeout = 0.2
    let wrongBefore = service.passwordGate.wrongInARow
    t = await typed(StandInPassword.right)
    check(t.proof == nil && t.why == OwnerPasswordWords.timedOut, "a check that hangs past the limit is refused, with no proof")
    check(!service.passwordGate.checking, "and the check is no longer marked running, so the next one can start")
    equal(service.passwordGate.wrongInARow, wrongBefore, "a timeout doesn't count as a wrong try")
    check(service.passwordGate.proof == nil, "and leaves no proof")
    verifier.holdChecks(nil)
    hung.signal()
    try? await Task.sleep(for: .milliseconds(100))
    check(service.passwordGate.proof == nil, "the hung check answering late still makes no proof")
    let lateRefusal = await make(nil)
    check(lateRefusal != nil && service.awayPass == nil, "so no pass can be made from it")
    service.passwordCheckTimeout = 30
    t = await typed(StandInPassword.right)
    check(t.proof != nil, "a check that answers in time still works after a timeout")
    _ = await make(t.proof)
    service.endAwayPass(.revoked)
    check(OwnerPasswordWords.timedOut.contains("No pass was made") || OwnerPasswordWords.timedOut.contains("no pass was made"), "the timeout says no pass was made")

    section("Away pass password: the field clears when left")
    let typedAt = Date(timeIntervalSince1970: 1_796_000_000)
    check(!OwnerPasswordField.idleExpired(lastTyped: nil, now: typedAt), "an empty field has nothing to clear")
    check(!OwnerPasswordField.idleExpired(lastTyped: typedAt, now: typedAt.addingTimeInterval(59)), "a password typed 59 seconds ago stays")
    check(OwnerPasswordField.idleExpired(lastTyped: typedAt, now: typedAt.addingTimeInterval(60)), "after a minute without typing it's cleared")
    equal(OwnerPasswordField.idle, 60, "the idle limit is a minute")

    section("Away pass password: never kept, logged or shown")
    let words = refusals + notices + [OwnerPasswordWords.label, OwnerPasswordWords.prompt, OwnerPasswordWords.hint, OwnerPasswordWords.needed]
    check(!words.contains { $0.contains(StandInPassword.right) || $0.contains(wrongPassword) }, "no refusal, notice or prompt line holds a password")
    let raw = (try? String(contentsOf: logFile, encoding: .utf8)) ?? ""
    check(!raw.isEmpty && !raw.contains(StandInPassword.right) && !raw.contains(wrongPassword), "the record of calls holds neither password")
    check(!a.console.contains { $0.text.contains(StandInPassword.right) || $0.text.contains(wrongPassword) }, "nor does the server's console")
    check(!holdsText(service, StandInPassword.right) && !holdsText(service, wrongPassword), "the service keeps no copy of either password")
    check(!holdsText(service.passwordGate, StandInPassword.right), "nor does the gate")
    check(!(OwnerPassProof.self is Encodable.Type) && !(OwnerPassProof.self is CustomStringConvertible.Type), "a proof can't be written out")

    section("Away pass password: the real check")
    let nobody = MacAccountPasswordVerifier(user: "made-up-nobody-k1115")
    check(nobody.check("made-up") == .unavailable, "an account that doesn't exist reads as unavailable, so no pass")
    check(MacAccountPasswordVerifier(user: "").check("made-up") == .unavailable, "an empty account name reads as unavailable")
    check(MacAccountPasswordVerifier(user: "made-up-nobody-k1115").check("") == .unavailable, "an empty password never reaches macOS")
    check(MacAccountPasswordVerifier.isWrongPassword(NSError(domain: ODFrameworkErrorDomain, code: Int(kODErrorCredentialsInvalid.rawValue))),
          "Open Directory's credentials-invalid error is a wrong password")
    for code in [kODErrorCredentialsAccountLocked, kODErrorCredentialsAccountTemporarilyLocked, kODErrorCredentialsServerUnreachable, kODErrorNodeUnknownName] {
        check(!MacAccountPasswordVerifier.isWrongPassword(NSError(domain: ODFrameworkErrorDomain, code: Int(code.rawValue))), "error \(code.rawValue) is unavailable, not wrong")
    }
    check(!MacAccountPasswordVerifier.isWrongPassword(NSError(domain: NSCocoaErrorDomain, code: Int(kODErrorCredentialsInvalid.rawValue))), "the same number from another domain is unavailable")
    check(SessionAccessService().passwordVerifier is MacAccountPasswordVerifier, "the app's service uses the real check by default")

    section("Away pass password: the window")
    let app = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("GilaMonster")
    let window = (try? String(contentsOf: app.appendingPathComponent("AwayPassWindow.swift"), encoding: .utf8)) ?? ""
    check(window.contains("SecureField(OwnerPasswordWords.label"), "the password is typed into a secure field")
    if let take = window.range(of: "let (end, most, typed) = (ends, cap, password)") {
        check(window[take.upperBound...].prefix(40).contains("password = \"\""), "the field is cleared as soon as Make Pass takes the password")
    } else { check(false, "Make Pass takes the password in one place") }
    if let asked = window.range(of: "checkOwnerPassword(typed)"), let made = window.range(of: "makeAwayPass(server: server, ends: end, cap: most, proof: proof)") {
        check(asked.upperBound <= made.lowerBound, "the password is checked before the pass is asked for, with its proof")
    } else { check(false, "the window checks the password and passes the proof") }
    check(window.contains(".onDisappear { clearPassword() }"), "closing the window clears the field")
    check(window.contains("NSApplication.didResignActiveNotification)) { _ in clearPassword() }"), "the app going to the background clears the field")
    check(window.contains("publisher(for: OwnerPasswordField.screenLocked)) { _ in clearPassword() }")
          && window.contains("NSWorkspace.screensDidSleepNotification)) { _ in clearPassword() }")
          && window.contains("NSWorkspace.sessionDidResignActiveNotification)) { _ in clearPassword() }"), "the screen locking or sleeping, or a user switch, clears the field")
    check(window.contains(".onChange(of: password) { typedChanged() }") && window.contains("Task.sleep(for: .seconds(OwnerPasswordField.idle))")
          && window.contains("OwnerPasswordField.idleExpired(lastTyped: lastTyped, now: Date())"), "each keystroke restarts the idle minute, and it clears the field when it runs out")
    if let clear = window.range(of: "private func clearPassword() {") {
        check(window[clear.upperBound...].prefix(160).contains("password = \"\""), "clearing empties the field")
    } else { check(false, "the window has one clear helper") }
    check(window.contains("fail(refusal.message, refocusPassword: true)") && window.contains("Announcer.say(AwayPassWords.error(message)"),
          "a refused password is shown, announced for VoiceOver and puts the focus back in the field")
    let files = (try? FileManager.default.contentsOfDirectory(at: app, includingPropertiesForKeys: nil)) ?? []
    var makers: [String] = []
    for file in files where file.pathExtension == "swift" {
        guard let text = try? String(contentsOf: file, encoding: .utf8) else { continue }
        if text.contains(".makeAwayPass(") || text.contains("checkOwnerPassword(") { makers.append(file.lastPathComponent) }
    }
    equal(makers, ["AwayPassWindow.swift"], "only the away pass window checks the password or makes a pass")
    let core = (try? String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("GilaMonsterCore/OwnerPassword.swift"), encoding: .utf8)) ?? ""
    for source in [window, core] {
        let lines = source.components(separatedBy: "\n").filter { $0.contains("password") || $0.contains("typed") }
        check(!lines.contains { $0.contains("print(") || $0.contains("NSLog") || $0.contains("Logger") || $0.contains("os_log") || $0.contains("Announcer") },
              "no line that touches the password prints, logs or speaks it")
    }

    section("Away pass password: the words are plain")
    let all = [OwnerPasswordWords.label, OwnerPasswordWords.prompt, OwnerPasswordWords.hint, OwnerPasswordWords.needed, OwnerPasswordWords.checking,
               OwnerPasswordWords.empty, OwnerPasswordWords.wrong, OwnerPasswordWords.unavailable, OwnerPasswordWords.busy, OwnerPasswordWords.noProof,
               OwnerPasswordWords.timedOut, OwnerPasswordWords.clearedIdle, OwnerPasswordWords.locked(for: 1), OwnerPasswordWords.locked(for: 899)]
    check(OwnerPasswordWords.prompt.contains("only press buttons or reach this window") && OwnerPasswordWords.prompt.contains("doesn't stop code running inside GilaMonster"),
          "the prompt says what the password stops and what it doesn't")
    check(all.allSatisfy { !$0.contains("\u{2014}") && !$0.contains("\u{2013}") && !$0.lowercased().contains("not just") }, "no em or en dashes and no stock phrases")
    check([OwnerPasswordWords.empty, OwnerPasswordWords.wrong, OwnerPasswordWords.unavailable, OwnerPasswordWords.noProof, OwnerPasswordWords.locked(for: 60)]
            .allSatisfy { $0.contains("no pass was made") || $0.contains("No pass was made") }, "every refusal says no pass was made")
    equal(OwnerPasswordWords.locked(for: 1), "Too many wrong passwords. No pass was made. Try again in 1 minute.", "a lockout says how long, singular")
    check(OwnerPasswordWords.locked(for: 899).hasSuffix("15 minutes."), "and plural, rounded up")
}

/// True when `value`, or anything it holds a few levels down, is a string containing `text`.
private func holdsText(_ value: Any, _ text: String, depth: Int = 4) -> Bool {
    if let s = value as? String { return s.contains(text) }
    guard depth > 0 else { return false }
    return Mirror(reflecting: value).children.contains { holdsText($0.value, text, depth: depth - 1) }
}
