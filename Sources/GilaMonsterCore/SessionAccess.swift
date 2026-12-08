import Foundation
import Security
import Observation

// Session access: lets a program on this Mac (such as an assistant session) read a server's status and run console
// commands in three tiers (K1024, see ConsoleTiers.swift). It's a Unix socket in GilaMonster's own folder, readable
// only by this macOS account, plus a token in the login Keychain. Off until the owner turns it on in Settings.
//
// What it can't do, by design: run anything outside the tiers, pass arguments the owner didn't write, run a shell,
// stop or restart a server by console command, or see chat. Log and command output are cut down to known server lines,
// with player names and addresses taken out. Every call is recorded: allowed ones before anything is sent, refused
// ones in a separate, rate-limited file.

public struct SessionAccessSettings: Codable, Equatable, Sendable {
    public var enabled = false
    /// Commands the owner typed, each sent only after Allow in GilaMonster's window. Exact words only.
    public var askFirst: [String] = []
    /// Entries from the old single list that aren't in a fixed tier. They run nowhere until the owner moves each to
    /// the ask-first list or removes it (L4).
    public var waitingToMove: [String] = []
    public init() {}

    enum CodingKeys: String, CodingKey { case enabled, askFirst, waitingToMove, commands }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? false
        askFirst = try c.decodeIfPresent([String].self, forKey: .askFirst) ?? []
        waitingToMove = try c.decodeIfPresent([String].self, forKey: .waitingToMove) ?? []
        // The single list before K1024: anything outside the fixed tiers waits for the owner to move it.
        for old in try c.decodeIfPresent([String].self, forKey: .commands) ?? [] {
            let n = SessionAccess.normalize(old)
            if !n.isEmpty, ConsoleTiers.fixedTier(n) == nil, !askFirst.contains(n), !waitingToMove.contains(n) { waitingToMove.append(n) }
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(enabled, forKey: .enabled)
        try c.encode(askFirst, forKey: .askFirst)
        try c.encode(waitingToMove, forKey: .waitingToMove)
    }

    /// Whether these settings let a session do anything a default file wouldn't.
    var loosens: Bool { enabled || !askFirst.isEmpty }
}

public enum SessionAccess {
    public static var settingsFile: URL { AppPaths.home.appendingPathComponent("session-access.json") }
    public static var logFile: URL { AppPaths.home.appendingPathComponent("session-access-log.jsonl") }
    /// Kept short: a Unix socket path can't be longer than 103 bytes.
    public static var socketPath: String { AppPaths.home.appendingPathComponent("session.sock").path }
    public static let keychainService = "GilaMonster session access"
    public static let keychainAccount = "token"
    public static let maxRequestBytes = 8 << 10
    public static let maxLogLines = 200
    static let sealPurpose = "session-access"

    /// The settings as GilaMonster may act on them (C1). A file whose seal is missing or wrong, or read without the
    /// key, counts as off with an empty ask-first list, and the owner is told. A good file still has every ask-first
    /// entry checked again, so one Settings would refuse is dropped.
    public static func loadSettings(from file: URL? = nil) -> SessionAccessSettings { loadChecked(from: file).settings }

    public static func loadChecked(from file: URL? = nil) -> (settings: SessionAccessSettings, notice: String?) {
        guard let (read, verdict) = SettingsSeal.read(SessionAccessSettings.self, purpose: sealPurpose, from: file ?? settingsFile) else {
            return (SessionAccessSettings(), nil)
        }
        var s = read
        var notice: String?
        if verdict != .good {
            // Nothing from a file GilaMonster can't vouch for is offered as something to move to Ask first (F5). The
            // one exception is the old single list, `commands`, which only GilaMonster 0.7.0 and earlier wrote, and
            // which never had a seal: its entries still wait under From the old list only for a true old file, one
            // with no seal and none of the keys later versions write (`askFirst`, `waitingToMove`).
            s.waitingToMove = verdict == .missing ? legacyWaiting(file ?? settingsFile) : []
            if s.loosens {
                if verdict != .noKey || SettingsSeal.keyAttempted {
                    notice = SettingsSeal.words(verdict, what: "Session access's settings file", safe: "session access is off and its ask-first list was set aside")
                }
                s.enabled = false
                s.askFirst = []
            }
        } else {
            let bad = s.askFirst.filter { ConsoleTiers.problem(addingAskFirst: $0) != nil }
            if !bad.isEmpty {
                s.askFirst.removeAll { bad.contains($0) }
                notice = "\(bad.count) ask-first entr\(bad.count == 1 ? "y" : "ies") couldn't be used and \(bad.count == 1 ? "was" : "were") left out: a hand-edited entry is checked the same way Settings checks one."
            }
        }
        if let notice { SettingsSeal.tell(notice) }
        return (s, notice)
    }

    /// The entries an old file's single list (`commands`) leaves waiting to move, worked out the same way the decoder
    /// does it. Only a file shaped like one GilaMonster 0.7.0 and earlier wrote counts: an object holding nothing but
    /// `enabled` and `commands`. Any other key (a seal, `askFirst`, `waitingToMove` or something unknown) means a newer
    /// file was changed, so nothing is offered.
    static func legacyWaiting(_ file: URL) -> [String] {
        guard let data = try? Data(contentsOf: file),
              let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              Set(object.keys).isSubset(of: ["enabled", "commands"]),
              let old = object["commands"] as? [String] else { return [] }
        var out: [String] = []
        for entry in old {
            let n = normalize(entry)
            if !n.isEmpty, ConsoleTiers.fixedTier(n) == nil, !out.contains(n) { out.append(n) }
        }
        return out
    }

    /// Writes the settings sealed. Throws until GilaMonster has its settings key from the Keychain.
    public static func saveSettings(_ s: SessionAccessSettings, to file: URL? = nil) throws {
        try SettingsSeal.write(s, purpose: sealPurpose, to: file ?? settingsFile)
    }

    /// One command as the list keeps it: trimmed, single spaces, no leading slash.
    public static func normalize(_ command: String) -> String {
        var t = command.trimmingCharacters(in: .whitespaces)
        if t.hasPrefix("/") { t.removeFirst() }
        return t.split(separator: " ", omittingEmptySubsequences: true).joined(separator: " ")
    }

    /// Why a command can't go on the ask-first list, or nil when it can.
    public static func problem(adding command: String) -> String? { ConsoleTiers.problem(addingAskFirst: command) }

    // MARK: Requests

    public struct Request: Codable, Equatable, Sendable {
        public var token: String?
        /// Who's asking, in their own words. Shown in the log; not proof of anything.
        public var caller: String?
        public var call: String?
        public var server: String?
        public var command: String?
        public var lines: Int?
        /// For pack and hosting actions (D220).
        public var recipe: String?
        public var packs: [String]?
        public var path: String?
        public var url: String?
        public var player: String?
        public var byHand: Bool?
        public init(token: String?, caller: String?, call: String?, server: String? = nil, command: String? = nil, lines: Int? = nil,
                    recipe: String? = nil, packs: [String]? = nil, path: String? = nil, url: String? = nil, player: String? = nil, byHand: Bool? = nil) {
            self.token = token; self.caller = caller; self.call = call; self.server = server; self.command = command; self.lines = lines
            self.recipe = recipe; self.packs = packs; self.path = path; self.url = url; self.player = player; self.byHand = byHand
        }
    }

    public enum Call: Equatable, Sendable {
        case status
        case whoami
        case log(lines: Int)
        case run(command: String, tier: ConsoleTier)
        case act(SessionAction)
    }

    public enum Refusal: Error, Equatable, Sendable {
        case off, unreadable, noToken, badToken, keychainWait, noCaller, unknownCall(String), notOnList(String), lineBreak, tooLong, server(String)
        case characters, power
        public var message: String {
            switch self {
            case .off: "Session access is off. The owner turns it on in GilaMonster's Settings."
            case .unreadable: "The request couldn't be read. Send one JSON object on one line."
            case .noToken: "No token was sent."
            case .badToken: "The token is wrong. A new one may have been made."
            case .keychainWait: "GilaMonster is waiting for Keychain access on the Mac, so it can't check your token yet. Someone at the Mac needs to answer the macOS password window. Nothing was done. Try again after that."
            case .noCaller: "Say who's asking, in caller: 1 to 64 plain printable ASCII characters."
            case let .unknownCall(c): "\(c.isEmpty ? "No call" : "\"\(c)\"") isn't a call. Use status, whoami, log, run, or one of: \(SessionAction.callable.map(\.rawValue).joined(separator: ", "))."
            case .notOnList: "That command isn't in a tier the owner allows, so it wasn't sent. Ask whoami for the lists."
            case .lineBreak: "A command can't contain a line break or control characters."
            case .characters: "A command can only use plain printable ASCII, without ; | & $ ` \\ < or >."
            case .power: "Stop and restart aren't console commands here. Use the stop or restart call, which asks the owner."
            case .tooLong: "The request is too long."
            case let .server(why): why
            }
        }
    }

    /// Who's asking, as the record, prompts and notices may show it: 1 to 64 printable ASCII characters (M7).
    public static func validCaller(_ raw: String?) -> String? {
        guard let c = raw?.trimmingCharacters(in: .whitespaces), (1...64).contains(c.unicodeScalars.count),
              c.unicodeScalars.allSatisfy({ (0x20...0x7E).contains($0.value) }) else { return nil }
        return c
    }

    /// Decides whether a request may go ahead. Only this decides; the listener and the app follow it.
    public static func authorize(_ data: Data, settings: SessionAccessSettings, token expected: String?) -> (Request?, Result<Call, Refusal>) {
        guard data.count <= maxRequestBytes else { return (nil, .failure(.tooLong)) }
        guard let request = try? JSONDecoder().decode(Request.self, from: data) else { return (nil, .failure(.unreadable)) }
        guard settings.enabled else { return (request, .failure(.off)) }
        guard let sent = request.token, !sent.isEmpty else { return (request, .failure(.noToken)) }
        guard let expected, !expected.isEmpty, constantTimeEqual(sent, expected) else { return (request, .failure(.badToken)) }
        guard validCaller(request.caller) != nil else { return (request, .failure(.noCaller)) }
        switch request.call ?? "" {
        case "status": return (request, .success(.status))
        case "whoami": return (request, .success(.whoami))
        case "log": return (request, .success(.log(lines: min(max(request.lines ?? 50, 1), maxLogLines))))
        case "run":
            switch ConsoleTiers.decide(request.command ?? "", askFirst: settings.askFirst) {
            case let .success((command, tier)): return (request, .success(.run(command: command, tier: tier)))
            case let .failure(why): return (request, .failure(why))
            }
        case let other:
            if let action = SessionAction(rawValue: other), SessionAction.callable.contains(action) { return (request, .success(.act(action))) }
            return (request, .failure(.unknownCall(String(other.prefix(40)))))
        }
    }

    static func constantTimeEqual(_ a: String, _ b: String) -> Bool {
        let x = Array(a.utf8), y = Array(b.utf8)
        var diff = UInt8(x.count == y.count ? 0 : 1)
        for i in 0..<max(x.count, y.count) { diff |= (i < x.count ? x[i] : 0) ^ (i < y.count ? y[i] : 0) }
        return diff == 0
    }

    // MARK: What comes back

    /// Log lines as a session may see them: only known server lines (ConsoleTiers.log), with names, addresses and
    /// UUIDs taken out.
    public static func shareable(_ lines: [ConsoleLine], players: [String]) -> [String] {
        ConsoleTiers.log(lines, players: players)
    }

    static let ipv4 = try! NSRegularExpression(pattern: #"\b(?:\d{1,3}\.){3}\d{1,3}(?::\d{1,5})?\b"#)
    /// Anything that might be an IPv6 address. Each is checked with the system's own parser, so times like 12:00:01 stay.
    static let ipv6Candidate = try! NSRegularExpression(pattern: #"[0-9A-Fa-f]{0,4}(?::[0-9A-Fa-f]{0,4}){2,7}(?:%[0-9A-Za-z]+)?"#)
    static let uuid = try! NSRegularExpression(pattern: #"\b[0-9a-fA-F]{8}-?[0-9a-fA-F]{4}-?[0-9a-fA-F]{4}-?[0-9a-fA-F]{4}-?[0-9a-fA-F]{12}\b"#)

    public static func redact(_ text: String, players: [String]) -> String {
        var out = text
        out = uuid.stringByReplacingMatches(in: out, range: NSRange(out.startIndex..., in: out), withTemplate: "[uuid]")
        for match in ipv6Candidate.matches(in: out, range: NSRange(out.startIndex..., in: out)).reversed() {
            guard let range = Range(match.range, in: out) else { continue }
            let candidate = String(out[range]).split(separator: "%").first.map(String.init) ?? ""
            var buffer = in6_addr()
            if candidate.contains("::") || candidate.filter({ $0 == ":" }).count == 7, inet_pton(AF_INET6, candidate, &buffer) == 1 {
                out.replaceSubrange(range, with: "[address]")
            }
        }
        out = ipv4.stringByReplacingMatches(in: out, range: NSRange(out.startIndex..., in: out), withTemplate: "[address]")
        // Longest first, so a name inside another name doesn't leave half of it.
        for name in players.filter({ $0.count >= 3 }).sorted(by: { $0.count > $1.count }) {
            let escaped = NSRegularExpression.escapedPattern(for: name)
            guard let p = try? NSRegularExpression(pattern: "(?<![A-Za-z0-9_])\(escaped)(?![A-Za-z0-9_])", options: [.caseInsensitive]) else { continue }
            out = p.stringByReplacingMatches(in: out, range: NSRange(out.startIndex..., in: out), withTemplate: "[player]")
        }
        return out
    }

    // MARK: The log of calls

    public struct LogEntry: Codable, Equatable, Sendable, Identifiable {
        public var id: String { "\(at.timeIntervalSince1970)-\(call)-\(caller)" }
        public var at: Date
        public var caller: String
        public var call: String
        public var server: String?
        public var command: String?
        public var allowed: Bool
        public var note: String
        // Away pass fields (K1024 slice 2). All optional and left out of the line when nil, so older lines read as
        // before and older copies of GilaMonster skip the keys they don't know.
        /// What let an allowed action go ahead.
        public var grant: Grant? = nil
        /// The away pass's 8-hex id.
        public var pass: String? = nil
        public var passUsed: Int? = nil
        public var passCap: Int? = nil
        public var passEnds: Date? = nil
        /// Why a pass ended, as an `AwayPassEnd` raw value. A string so a line from a newer copy with a reason this one
        /// doesn't know still reads, and isn't dropped when the record is trimmed.
        public var ended: String? = nil

        public var endReason: AwayPassEnd? { ended.flatMap(AwayPassEnd.init(rawValue:)) }

        /// The entry as Settings lists it, after its time: the call, any command or recipe and the server first, then
        /// any note, then the caller's own name last, in GilaMonster's quotes with every quote mark of its own taken
        /// out (K1004, from the K903 review). The caller's name is the session's own words, so put first it could pass
        /// for an entry about another server (`Bot: stop on Kids.`).
        public var summary: String {
            var text = call
            if let c = command, !c.isEmpty { text += " \(c)" }
            if let s = server, !s.isEmpty { text += " on \(s)" }
            text = Self.sentence(text)
            if !note.isEmpty { text += " " + Self.sentence(note) }
            return text + " Caller: \(AskWords.quoted(caller))."
        }

        private static func sentence(_ text: String) -> String {
            text.hasSuffix(".") || text.hasSuffix("?") || text.hasSuffix("!") ? text : text + "."
        }

        mutating func addPass(_ p: AwayPass) {
            pass = p.id; passUsed = p.used; passCap = p.cap; passEnds = p.ends
        }

        /// What let an allowed action go ahead. A raw string underneath, so an unknown value from a newer copy still
        /// reads and round-trips.
        public struct Grant: RawRepresentable, Codable, Hashable, Sendable {
            public let rawValue: String
            public init(rawValue: String) { self.rawValue = rawValue }
            public init(from decoder: Decoder) throws { rawValue = try decoder.singleValueContainer().decode(String.self) }
            public func encode(to encoder: Encoder) throws { var c = encoder.singleValueContainer(); try c.encode(rawValue) }

            /// The owner clicked Allow on this ask.
            public static let owner = Grant(rawValue: "owner")
            public static let allowForToday = Grant(rawValue: "allow-for-today")
            public static let awayPass = Grant(rawValue: "away-pass")
            public static let standing = Grant(rawValue: "standing")
            public static let known: [Grant] = [.owner, .allowForToday, .awayPass, .standing]
        }
    }

    /// The file refusals go in, beside the record of calls.
    public static func refusalsFile(for file: URL) -> URL {
        file.deletingPathExtension().appendingPathExtension("refusals").appendingPathExtension("jsonl")
    }
    /// Entries older than this go when the record is trimmed.
    public static let keepDays = 90
    public static let logCap = 2 << 20
    public static let refusalsCap = 1 << 20
    /// Refusals written per minute; the rest are counted and noted in one line.
    public static let refusalsPerMinute = 30

    /// A refused command as the record keeps it (M5): its first word only when that looks like a command's name, and
    /// how many words followed. A session's words can hold a player's name or a message, so they aren't kept.
    public static func safeForm(_ command: String?) -> String? {
        guard let command, !command.isEmpty else { return nil }
        let words = command.split(whereSeparator: { $0 == " " || $0 == "\t" })
        guard let first = words.first else { return nil }
        let word = String(first)
        let head = word.range(of: #"^/?[A-Za-z0-9_:.\-]{1,32}$"#, options: .regularExpression) != nil ? word : "[unreadable]"
        return words.count > 1 ? "\(head) (+\(words.count - 1) word\(words.count == 2 ? "" : "s"))" : head
    }

    /// Never records the token. Allowed calls are written and flushed to disk before anything is sent, and false means
    /// the entry couldn't be written, so the caller must refuse. Refusals go to their own file, best effort and
    /// rate-limited, and always return true.
    /// `grant` says what let an allowed action go ahead, and `pass` adds the away pass's id, slots and end.
    @discardableResult
    public static func record(_ request: Request?, outcome: Result<Call, Refusal>, server: String?, note: String? = nil, at: Date = Date(),
                              grant: LogEntry.Grant? = nil, pass: AwayPass? = nil, to file: URL = logFile) -> Bool {
        func cut(_ s: String?, _ n: Int) -> String? {
            s.map { String(String(String.UnicodeScalarView($0.unicodeScalars.filter { (0x20...0x7E).contains($0.value) })).prefix(n)) }
        }
        let caller = cut(request?.caller, 64).flatMap { $0.isEmpty ? nil : $0 } ?? "?"
        switch outcome {
        case let .success(call):
            let name: String, command: String?
            switch call {
            case .status: name = "status"; command = nil
            case .whoami: name = "whoami"; command = nil
            case .log: name = "log"; command = nil
            // The owner's own fixed or listed words, so they're kept as sent (M5). They can name a player when the
            // owner wrote one into an ask-first entry; the README says so.
            case let .run(c, _): name = "run"; command = c
            case let .act(a): name = a.rawValue; command = cut(request?.recipe, 60)
            }
            var entry = LogEntry(at: at, caller: caller, call: name, server: cut(server, 80), command: command, allowed: true, note: cut(note, 200) ?? "")
            entry.grant = grant
            if let pass { entry.addPass(pass) }
            return (try? appendStrict(entry, to: file, cap: logCap)) != nil
        case let .failure(refusal):
            let entry = LogEntry(at: at, caller: caller, call: cut(request?.call, 40) ?? "?", server: cut(server ?? request?.server, 80),
                                 command: safeForm(request?.command), allowed: false, note: refusal.message)
            recordRefusal(entry, to: refusalsFile(for: file))
            return true
        }
    }

    /// The owner made or an away pass ended: "away-pass-made" or "away-pass-ended", caller "owner". Strict, so false
    /// means the line couldn't be written: a pass whose making can't be recorded isn't made.
    @discardableResult
    static func recordPass(_ call: String, pass: AwayPass, ended: AwayPassEnd? = nil, at: Date, to file: URL) -> Bool {
        let name = String(String(String.UnicodeScalarView(pass.serverName.unicodeScalars.filter { (0x20...0x7E).contains($0.value) })).prefix(80))
        var entry = LogEntry(at: at, caller: "owner", call: call, server: name, command: nil, allowed: true,
                             note: ended.map { "The away pass ended: \($0.words)" } ?? "The owner made an away pass.")
        entry.grant = .owner
        entry.addPass(pass)
        entry.ended = ended?.rawValue
        return (try? appendStrict(entry, to: file, cap: logCap)) != nil
    }

    private static let refusalLock = NSLock()
    nonisolated(unsafe) private static var refusalWindow: (start: Date, written: Int, dropped: Int) = (.distantPast, 0, 0)

    static func recordRefusal(_ entry: LogEntry, to file: URL) {
        refusalLock.lock()
        var w = refusalWindow
        var note: LogEntry?
        if entry.at.timeIntervalSince(w.start) >= 60 || entry.at < w.start {
            if w.dropped > 0 {
                note = LogEntry(at: entry.at, caller: "GilaMonster", call: "refusals", server: nil, command: nil, allowed: false,
                                note: "\(w.dropped) more refusal\(w.dropped == 1 ? " wasn't" : "s weren't") recorded in the minute before, to keep this file small.")
            }
            w = (entry.at, 0, 0)
        }
        let write = w.written < refusalsPerMinute
        if write { w.written += 1 } else { w.dropped += 1 }
        refusalWindow = w
        refusalLock.unlock()
        if let note { try? appendStrict(note, to: file, cap: refusalsCap) }
        if write { try? appendStrict(entry, to: file, cap: refusalsCap) }
    }

    /// For checks: starts a fresh refusal minute.
    static func resetRefusalWindow() { refusalLock.lock(); refusalWindow = (.distantPast, 0, 0); refusalLock.unlock() }

    /// Appends one line and flushes it to disk. The file is made 0600, and a link in its place is refused.
    static func appendStrict(_ entry: LogEntry, to file: URL, cap: Int) throws {
        recordLock.lock(); defer { recordLock.unlock() }
        try FileOps.ensureDir(file.deletingLastPathComponent())
        var line = try JSONStore.compactEncoder.encode(entry)
        line.append(0x0A)
        let fd = open(file.path, O_WRONLY | O_APPEND | O_CREAT | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw AppError("Couldn't open the record of calls (\(String(cString: strerror(errno)))).") }
        defer { close(fd) }
        fchmod(fd, 0o600)
        let wrote = line.withUnsafeBytes { raw -> Int in write(fd, raw.baseAddress, raw.count) }
        guard wrote == line.count else { throw AppError("Couldn't write the record of calls.") }
        guard fsync(fd) == 0 else { throw AppError("Couldn't flush the record of calls to disk.") }
        var info = stat()
        if fstat(fd, &info) == 0, Int(info.st_size) > cap { trim(file, cap: cap); noteTrimmed(file, at: Date()); return }
        // Entries past `keepDays` also go at least once a day while calls come in, so a quiet, small record still
        // keeps only 90 days (F9). GilaMonster also trims both files at launch and on Turn Off.
        if trimDue(file, at: Date()) { trim(file, cap: cap) }
    }

    private static let trimLock = NSLock()
    /// Held by every append and every trim, so a trim can't rename an older copy over a line just appended. Recursive,
    /// because an append trims while holding it.
    private static let recordLock = NSRecursiveLock()
    nonisolated(unsafe) private static var lastTrim: [String: Date] = [:]

    /// True, and noted, when this file hasn't been trimmed in the last day by this copy of GilaMonster.
    static func trimDue(_ file: URL, at now: Date) -> Bool {
        trimLock.lock(); defer { trimLock.unlock() }
        if let last = lastTrim[file.path], now.timeIntervalSince(last) < 86_400, now >= last { return false }
        lastTrim[file.path] = now
        return true
    }

    static func noteTrimmed(_ file: URL, at now: Date) { trimLock.lock(); lastTrim[file.path] = now; trimLock.unlock() }

    /// For checks: forgets when each file was last trimmed.
    static func resetTrimDates() { trimLock.lock(); lastTrim.removeAll(); trimLock.unlock() }

    /// Trims both files now: entries older than `keepDays` go. The app calls this at launch.
    public static func trimRecords(_ file: URL = logFile) {
        recordLock.lock(); defer { recordLock.unlock() }
        trim(file, cap: logCap); noteTrimmed(file, at: Date())
        let refusals = refusalsFile(for: file)
        trim(refusals, cap: refusalsCap); noteTrimmed(refusals, at: Date())
    }

    /// Drops entries older than `keepDays`, then the oldest until the file is under half its cap. Written to a temporary
    /// file with a name of its own, flushed and renamed over, so a crash leaves the old file or the new one.
    public static func trim(_ file: URL, cap: Int, now: Date = Date()) {
        recordLock.lock(); defer { recordLock.unlock() }
        guard let text = try? String(contentsOf: file, encoding: .utf8) else { return }
        let oldest = now.addingTimeInterval(-Double(keepDays) * 86_400)
        var lines = text.split(separator: "\n").filter { line in
            (try? JSONStore.decoder.decode(LogEntry.self, from: Data(line.utf8))).map { $0.at >= oldest } ?? false
        }
        var size = lines.reduce(0) { $0 + $1.utf8.count + 1 }
        while size > cap / 2, !lines.isEmpty { size -= lines.removeFirst().utf8.count + 1 }
        let out = lines.isEmpty ? "" : lines.joined(separator: "\n") + "\n"
        let temp = file.deletingLastPathComponent().appendingPathComponent(".\(file.lastPathComponent).trim-\(getpid())-\(UUID().uuidString)")
        let fd = open(temp.path, O_WRONLY | O_CREAT | O_TRUNC | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { return }
        let data = Data(out.utf8)
        let ok = data.withUnsafeBytes { raw in raw.count == 0 || write(fd, raw.baseAddress, raw.count) == raw.count } && fsync(fd) == 0
        close(fd)
        if ok, rename(temp.path, file.path) == 0 { return }
        unlink(temp.path)
    }

    /// Both files, newest first.
    public static func recentLog(_ count: Int = 100, from file: URL = logFile) -> [LogEntry] {
        func read(_ url: URL) -> [LogEntry] {
            guard let text = try? String(contentsOf: url, encoding: .utf8) else { return [] }
            return text.split(separator: "\n").suffix(count).compactMap { try? JSONStore.decoder.decode(LogEntry.self, from: Data($0.utf8)) }
        }
        let all = read(file) + read(refusalsFile(for: file))
        return Array(all.enumerated().sorted { a, b in a.element.at != b.element.at ? a.element.at > b.element.at : a.offset > b.offset }.map(\.element).prefix(count))
    }

    // MARK: The token

    /// The current token, made if there isn't one. Only GilaMonster can read it without asking: anything else, such as
    /// `security find-generic-password`, makes macOS ask the owner first.
    public static func token(create: Bool, keychain: SecKeychain? = nil) -> String? {
        if case let .token(value) = readToken(create: create, keychain: keychain) { return value }
        return nil
    }

    /// How a read of the token ended. A no is kept apart from other failures, so the app can say what won't work.
    public enum TokenRead: Equatable, Sendable {
        case token(String)
        /// The owner said no at the macOS password window, or the Keychain refused this program.
        case denied
        /// There's no token, and none was asked for.
        case missing
        case failed(OSStatus)
    }

    /// What a Keychain answer means for the token. A new token is made only when there is none (`missing`): a no
    /// from the owner is never answered by replacing the token and carrying on (K809).
    static func tokenRead(status: OSStatus, data: Data?) -> TokenRead {
        switch status {
        case errSecSuccess:
            guard let data, !data.isEmpty else { return .failed(status) }
            return .token(String(decoding: data, as: UTF8.self))
        case errSecItemNotFound: return .missing
        case errSecUserCanceled, errSecAuthFailed, errSecNoAccessForItem: return .denied
        default: return .failed(status)
        }
    }

    /// Reads the token, and with `create` makes one if there's none. This can wait on a macOS password window for as
    /// long as the owner takes, so the app only calls it through `KeychainWait`, never on the main thread.
    public static func readToken(create: Bool, keychain: SecKeychain? = nil) -> TokenRead {
        var q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: keychainService,
                                kSecAttrAccount as String: keychainAccount, kSecReturnData as String: true]
        if let keychain { q[kSecMatchSearchList as String] = [keychain] }
        var found: CFTypeRef?
        let status = SecItemCopyMatching(q as CFDictionary, &found)
        let read = tokenRead(status: status, data: found as? Data)
        guard read == .missing, create else { return read }
        guard let fresh = try? newToken(keychain: keychain) else { return .failed(errSecIO) }
        return .token(fresh)
    }

    /// Replaces the token, so anything holding the old one is refused from now on.
    @discardableResult
    public static func newToken(keychain: SecKeychain? = nil) throws -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess else { throw AppError("Couldn't make a random token.") }
        let value = bytes.map { String(format: "%02x", $0) }.joined()
        var base: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: keychainService, kSecAttrAccount as String: keychainAccount]
        if let keychain { base[kSecMatchSearchList as String] = [keychain] }
        SecItemDelete(base as CFDictionary)
        var add: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: keychainService,
                                  kSecAttrAccount as String: keychainAccount, kSecValueData as String: Data(value.utf8),
                                  kSecAttrLabel as String: keychainService]
        if let keychain { add[kSecUseKeychain as String] = keychain }
        let status = SecItemAdd(add as CFDictionary, nil)
        guard status == errSecSuccess else { throw AppError("The Keychain didn't save the token (error \(status)).") }
        return value
    }
}

// MARK: - The listener

/// A Unix socket, one request per connection: a line of JSON in, a line of JSON out. Only this macOS account can
/// connect: the folder and the socket are made private to it.
public final class SessionSocket: @unchecked Sendable {
    public let path: String
    private var fd: Int32 = -1
    private let handle: @Sendable (Data) async -> Data
    private let lock = NSLock()

    public init(path: String, handle: @escaping @Sendable (Data) async -> Data) {
        self.path = path
        self.handle = handle
    }

    public var isListening: Bool { lock.lock(); defer { lock.unlock() }; return fd >= 0 }

    public func start() throws {
        guard path.utf8.count < 104 else { throw AppError("The socket's path is too long for macOS.") }
        let dir = (path as NSString).deletingLastPathComponent
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        // Only one listener: an old socket from a crash is removed, but only if it's a socket and nothing answers on
        // it (L1). A live one belongs to another copy of GilaMonster, and is left alone.
        if let type = try? FileManager.default.attributesOfItem(atPath: path)[.type] as? FileAttributeType {
            guard type == .typeSocket else { throw AppError("Something that isn't a socket is in the way at \(path).") }
            guard !Self.answers(path) else { throw AppError("Another copy of GilaMonster is already answering sessions on this Mac, so this one won't. Quit the other copy, then turn this off and on.") }
            unlink(path)
        }
        let s = socket(AF_UNIX, SOCK_STREAM, 0)
        guard s >= 0 else { throw AppError("Couldn't make the socket.") }
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        withUnsafeMutableBytes(of: &address.sun_path) { raw in
            let bytes = Array(path.utf8)
            for (i, b) in bytes.enumerated() { raw[i] = b }
            raw[bytes.count] = 0
        }
        // Made private before bind, so there's no moment anyone else could connect.
        let old = umask(0o077)
        let bound = withUnsafePointer(to: &address) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(s, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) } }
        umask(old)
        guard bound == 0 else { close(s); throw AppError("Couldn't open the socket (\(String(cString: strerror(errno))))") }
        chmod(path, 0o600)
        guard listen(s, 16) == 0 else { close(s); unlink(path); throw AppError("Couldn't listen on the socket.") }
        lock.lock(); fd = s; lock.unlock()
        let thread = Thread { [weak self] in self?.acceptLoop(s) }
        thread.name = "GilaMonster session access"
        thread.start()
    }

    public func stop() {
        lock.lock(); let s = fd; fd = -1; lock.unlock()
        guard s >= 0 else { return }
        // Closing a listening socket from another thread doesn't reliably wake an accept that's waiting on it, and the
        // descriptor's number could then be reused by the next socket (F10). One connection of our own wakes it; the
        // loop sees it's no longer listening on this socket and ends.
        _ = Self.answers(path)
        shutdown(s, SHUT_RDWR)
        close(s)
        unlink(path)
    }

    /// For checks: accept loops still running for this socket.
    var loopsRunning: Int { lock.lock(); defer { lock.unlock() }; return loops }
    private var loops = 0

    /// What an accept that failed with this error means: try again at once, try again after a short pause (out of
    /// descriptors or memory for a moment), or end the loop (the socket was closed).
    enum AcceptFailure: Equatable { case again, pause, end }
    static func acceptFailure(_ code: Int32) -> AcceptFailure {
        switch code {
        case EINTR, ECONNABORTED, EAGAIN, EPROTO: .again
        case EMFILE, ENFILE, ENOBUFS, ENOMEM: .pause
        default: .end
        }
    }

    /// Most connections answered at once (M4). Past this, a new one hears that GilaMonster is busy.
    public static let maxInFlight = 8
    private var inFlight = 0
    private let workers = DispatchQueue(label: "GilaMonster session connections", attributes: .concurrent)

    /// Whether something answers on a socket at this path.
    static func answers(_ path: String) -> Bool {
        let s = socket(AF_UNIX, SOCK_STREAM, 0)
        guard s >= 0 else { return false }
        defer { close(s) }
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        guard bytes.count < MemoryLayout.size(ofValue: address.sun_path) else { return false }
        withUnsafeMutableBytes(of: &address.sun_path) { raw in
            for (i, b) in bytes.enumerated() { raw[i] = b }
            raw[bytes.count] = 0
        }
        return withUnsafePointer(to: &address) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(s, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) } } == 0
    }

    private func acceptLoop(_ s: Int32) {
        lock.lock(); loops += 1; lock.unlock()
        defer { lock.lock(); loops -= 1; lock.unlock() }
        // Listening on this socket still, and not on a later one that happens to have the same number.
        func current() -> Bool { lock.lock(); defer { lock.unlock() }; return fd == s }
        while true {
            let client = accept(s, nil, nil)
            if client < 0 {
                let code = errno
                guard current() else { return }
                switch Self.acceptFailure(code) {
                case .again: continue
                case .pause: usleep(100_000); continue
                case .end: return
                }
            }
            guard current() else { close(client); return }
            // Same account only, checked again by the kernel's own record of who connected.
            var uid: uid_t = 0, gid: gid_t = 0
            guard getpeereid(client, &uid, &gid) == 0, uid == getuid() else { close(client); continue }
            var timeout = timeval(tv_sec: 3, tv_usec: 0)
            setsockopt(client, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
            setsockopt(client, SOL_SOCKET, SO_SNDTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
            // Without this a reply to a caller that already hung up would end GilaMonster with SIGPIPE. macOS refuses
            // the option on a connection whose other end is already gone (a probe that connects and closes, L1), so
            // such a connection is dropped unanswered: nobody is there to read the answer.
            var one: Int32 = 1
            guard setsockopt(client, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size)) == 0 else { close(client); continue }
            lock.lock()
            let room = inFlight < Self.maxInFlight
            if room { inFlight += 1 }
            lock.unlock()
            guard room else {
                Self.send(Data(#"{"error":"GilaMonster is busy answering other sessions. Nothing was done. Try again in a moment.","ok":false}"#.utf8), to: client)
                close(client)
                continue
            }
            // Each connection is read on its own, so one slow sender can't hold up the rest.
            let handle = self.handle
            workers.async { [weak self] in
                let request = Self.readLine(client)
                Task.detached {
                    let reply = await handle(request)
                    Self.send(reply, to: client)
                    close(client)
                    self?.finished()
                }
            }
        }
    }

    private func finished() { lock.lock(); inFlight -= 1; lock.unlock() }

    /// For checks: connections being answered now.
    var answering: Int { lock.lock(); defer { lock.unlock() }; return inFlight }

    static func send(_ body: Data, to client: Int32) {
        var reply = body
        reply.append(0x0A)
        reply.withUnsafeBytes { raw in
            var sent = 0
            while sent < raw.count {
                let n = write(client, raw.baseAddress!.advanced(by: sent), raw.count - sent)
                if n <= 0 { break }
                sent += n
            }
        }
    }

    /// Up to the first line break, or the size limit plus one byte so the limit is noticed.
    static func readLine(_ client: Int32) -> Data {
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 1024)
        while data.count <= SessionAccess.maxRequestBytes {
            let n = read(client, &buffer, buffer.count)
            if n <= 0 { break }
            data.append(contentsOf: buffer[0..<n])
            if let newline = data.firstIndex(of: 0x0A) { return data[data.startIndex..<newline] }
        }
        return data
    }
}

// MARK: - Answering, against the real servers

@MainActor @Observable
public final class SessionAccessService {
    public static let shared = SessionAccessService()
    /// The servers the app knows. Set by the app; the Lab is never offered.
    @ObservationIgnored public var servers: () -> [ServerController] = { [] }
    /// How long to collect a command's output before answering.
    public var commandWait: TimeInterval = 1.5
    public private(set) var socket: SessionSocket?
    public private(set) var error: String?
    /// Bumped on every call, so the app's list can refresh.
    public private(set) var calls = 0
    /// For checks: a throwaway keychain and log file. The app leaves both nil.
    @ObservationIgnored public var keychain: SecKeychain?
    @ObservationIgnored public var logFile: URL?

    /// Requests waiting for the owner's Allow, oldest first (D217).
    public internal(set) var waiting: [SessionApproval] = []
    @ObservationIgnored var answers: [UUID: CheckedContinuation<Bool, Never>] = [:]
    @ObservationIgnored var lastAnswer: [UUID: Answer] = [:]
    /// Requests the owner answered with Allow for today, until their action is recorded.
    @ObservationIgnored var lastToday: Set<UUID> = []
    /// How long a request waits for Allow before it counts as no.
    public var approvalWait: TimeInterval = 120
    /// What "Need More Time" adds.
    public var approvalExtension: TimeInterval = 60
    /// The clock ask deadlines, budgets and cooldowns run on (M2): monotonic, and still counting while the Mac sleeps.
    /// Checks swap in their own.
    @ObservationIgnored var clock: () -> TimeInterval = { SessionAccessService.monotonic() }
    public nonisolated static func monotonic() -> TimeInterval { Double(clock_gettime_nsec_np(CLOCK_MONOTONIC)) / 1_000_000_000 }
    /// Bumped each time session access goes off, so anything that started before can tell and send nothing (M1).
    public internal(set) var epoch = 0
    /// Asks shown to the owner in the last hour, and how many are allowed (M4).
    @ObservationIgnored var askTimes: [TimeInterval] = []
    public static let askBudget = 20
    /// Asks waiting for the owner at once, across every caller, which leaves 3 of the 8 connections for other calls (F8).
    public static let maxWaiting = 5
    /// After a Deny, the same thing isn't asked again for this long (M4).
    @ObservationIgnored var deniedUntil: [String: TimeInterval] = [:]
    public static let denyCooldown: TimeInterval = 600
    static func cooldownKey(_ action: SessionAction, server: String, detail: String) -> String { "\(action.rawValue)|\(server)|\(detail)" }
    /// Console commands sent in the last minute, and how many are allowed.
    @ObservationIgnored var runTimes: [TimeInterval] = []
    public static let runsPerMinute = 30
    /// Unlisted commands refused per caller, gathered into one summary a little after the last (owner, 2026-12-06).
    @ObservationIgnored var refusedNow: [String: Int] = [:]
    @ObservationIgnored var refusedTimer: Task<Void, Never>?
    public var refusedSummaryDelay: TimeInterval = 20
    /// The latest summary, for Settings, until the owner dismisses it.
    public internal(set) var refusedSummary: String?
    /// Set by the app: shows the summary as a notice.
    @ObservationIgnored public var onRefusedSummary: (@MainActor (String) -> Void)?
    static let noRecord = "The record of calls couldn't be written, so nothing was sent."
    /// Set by the app: shows the Allow notification. Nil means nobody can be asked, so every ask is refused.
    @ObservationIgnored public var onAsk: (@MainActor (SessionApproval) -> Void)?
    /// Set by the app: takes a notification away once its request is answered or lapses.
    @ObservationIgnored public var onAnswered: (@MainActor (UUID) -> Void)?
    /// Called once for each ask with how it ended, for announcing it.
    @ObservationIgnored public var onOutcome: (@MainActor (SessionApproval, Answer) -> Void)?

    /// Allow for today (K721): in memory only, added only by `resolveForToday`, cleared when GilaMonster quits.
    public internal(set) var today = TodayGrants()
    /// Set by the app: the notice for an action that went ahead under Allow for today.
    @ObservationIgnored public var onAutoAllowed: (@MainActor (String) -> Void)?
    /// For checks: the clock, the calendar midnight is worked out in, and who's online. The app leaves them as they are.
    @ObservationIgnored var now: () -> Date = { Date() }
    @ObservationIgnored var calendar = Calendar.autoupdatingCurrent
    /// What went ahead under Allow for today, newest first, for the menu bar (the notice that doesn't depend on
    /// notifications being shown).
    public internal(set) var wentAhead: [(at: Date, text: String)] = []
    @ObservationIgnored var online: ((ServerController) async -> Online)?

    /// The away pass (K1024), in memory only. Made only by `makeAwayPass`, which only the owner's click calls; no
    /// session call reaches it.
    public internal(set) var awayPass: AwayPass?
    /// The pass that ended last, why and when, for the menu.
    public internal(set) var lastAwayPass: EndedAwayPass?
    public struct EndedAwayPass: Sendable, Equatable {
        public let pass: AwayPass
        public let why: AwayPassEnd
        public let at: Date
    }
    /// Set by the app: a notice about the pass (made, an action it let through, ended), and whether it's urgent.
    @ObservationIgnored public var onAwayPass: (@MainActor (_ text: String, _ urgent: Bool) -> Void)?
    /// For checks: the monotonic tick a pass's end is measured on. The app leaves it as it is.
    @ObservationIgnored var tick: () -> UInt64 = { AwayPass.tickNow() }
    /// The once-a-minute check that ends a pass whose time ran out while nobody called.
    @ObservationIgnored var lapseTimer: Task<Void, Never>?
    /// Checks the owner's Mac password before a pass is made (K1115). Checks put in a stand-in; the app leaves it.
    @ObservationIgnored var passwordVerifier: any OwnerPasswordVerifier = MacAccountPasswordVerifier()
    /// Wrong tries, the lockout and the one live proof, in memory only. Never holds the password.
    @ObservationIgnored var passwordGate = OwnerPasswordGate()
    /// How long macOS gets to check the password. Checks shorten it.
    @ObservationIgnored var passwordCheckTimeout: TimeInterval = OwnerPasswordGate.checkTimeout

    public init() {}

    public var isListening: Bool { socket?.isListening == true }

    /// True while the token is being read from the Keychain, which can wait on a macOS prompt.
    public private(set) var waitingForKeychain = false
    /// The token once read, so requests don't go back to the Keychain. Only GilaMonster changes it.
    @ObservationIgnored var cachedToken: String?
    /// Where slow Keychain calls are shown to the owner. Checks give each service its own.
    @ObservationIgnored public var keychainWait = KeychainWait.shared
    /// For checks: a stand-in for the Keychain read, so one can block or refuse with no real prompt. The app leaves it nil.
    @ObservationIgnored var tokenReader: (@Sendable (_ create: Bool) -> SessionAccess.TokenRead)?
    /// What the owner's switch last said, so a read that comes back late follows the latest answer.
    @ObservationIgnored private var wanted = false {
        didSet { if switchedOn != wanted { switchedOn = wanted } }
    }
    /// What the owner's switch says now, for the menu bar: Turn Off shows whenever it's on, listening or not (F12).
    public private(set) var switchedOn = false
    @ObservationIgnored private var wantedPath = SessionAccess.socketPath

    /// Starts or stops the socket to match the owner's switch. The Keychain is read off the main thread: after a
    /// rebuild macOS can ask the owner before handing it over, and on 2026-11-16 that prompt, waited for on the main
    /// thread, kept the window from ever opening.
    ///
    /// The socket opens before the token is read (K809), so a session that asks during the wait is told why instead
    /// of finding nobody there. Until the token is in hand every request is refused, and if the read fails or the
    /// owner says no, the socket closes again: without a token nothing listens.
    public func apply(_ settings: SessionAccessSettings, path: String = SessionAccess.socketPath) async {
        wanted = settings.enabled
        wantedPath = path
        guard settings.enabled else { endEverything(); keychainWait.setDenied(.sessionToken, false); return }
        guard !waitingForKeychain else { return }
        guard listen() else { return }
        guard cachedToken == nil else { return }
        waitingForKeychain = true
        let read = await readToken(create: true)
        waitingForKeychain = false
        switch read {
        case let .token(token) where !token.isEmpty:
            cachedToken = token
            // Turned off and on again during the wait: follow the switch as it is now.
            if wanted {
                keychainWait.report(listen() ? .allowed : .failed)
            } else {
                stop()
                keychainWait.setDenied(.sessionToken, false)
            }
        case .denied:
            stop()
            error = "macOS didn't let GilaMonster read its session token, so sessions can't connect. Turn this off and on to try again."
            if wanted { keychainWait.report(.denied) }
        default:
            stop()
            error = "GilaMonster couldn't read its session token from the Keychain, so sessions can't connect. Turn this off and on to try again."
            if wanted { keychainWait.report(.failed) }
        }
    }

    /// Opens the socket if it isn't open. False, with `error` set, when it couldn't.
    private func listen() -> Bool {
        guard socket == nil else { return true }
        let s = SessionSocket(path: wantedPath) { data in await SessionAccessService.answerOnMain(self, data) }
        do { try s.start(); socket = s; error = nil; return true } catch { self.error = error.localizedDescription; return false }
    }

    /// Stops listening and removes the socket.
    public func stop() { socket?.stop(); socket = nil }

    /// Off (M1): closes the socket, says no to every waiting ask, ends every grant and the away pass, and bumps the
    /// epoch so a request already past its checks sends nothing. Grants and passes don't come back when access is
    /// turned on again.
    func endEverything() {
        epoch += 1
        stop()
        for ask in waiting { finish(ask.id, .denied) }
        endAwayPass(.turnedOff)
        revokeToday()
        let log = logFile ?? SessionAccess.logFile
        SessionAccess.trim(log, cap: SessionAccess.logCap)
        SessionAccess.trim(SessionAccess.refusalsFile(for: log), cap: SessionAccess.refusalsCap)
    }

    /// Turn Off Session Access, from the menu bar or Settings. Saves the switch as off and ends everything now. When
    /// the sealed file can't be written (GilaMonster doesn't have its settings key) it's removed, so access stays off
    /// after a relaunch too. That loses the ask-first list, and the owner is told so (F11). When it can't be removed
    /// either, access is still off for now and the owner is told the file wasn't removed. Turning back on is in
    /// Settings only.
    public func turnOff(settingsFile: URL? = nil) {
        let file = settingsFile ?? SessionAccess.settingsFile
        var s = SessionAccess.loadSettings(from: file)
        s.enabled = false
        do {
            try SessionAccess.saveSettings(s, to: file)
        } catch {
            let fallback = Self.offSaveFallback(trial: AdvisorTrial.isOn, hasKey: SettingsSeal.hasKey, error: error)
            if fallback.remove, DrillCopies.kind(file) == S_IFREG {
                do {
                    try FileManager.default.removeItem(at: file)
                    SettingsSeal.tell("GilaMonster couldn't save session access as off, \(fallback.why), so it removed the settings file instead. Access is off. The ask-first list and anything under From the old list went with it; add them again in Settings.")
                } catch {
                    SettingsSeal.tell("GilaMonster couldn't save session access as off, \(fallback.why), and it couldn't remove the settings file either (\(error.localizedDescription)). Access is off now, but the file may still say on, so turn session access off again in Settings once that's fixed, or remove \(file.lastPathComponent) from GilaMonster's settings folder.")
                }
                refreshSealNotices()
            } else if fallback.remove, DrillCopies.kind(file) != nil {
                SettingsSeal.tell("GilaMonster couldn't save session access as off, \(fallback.why), and left \(file.lastPathComponent) alone because it isn't a plain file. Access is off now, but turn it off again in Settings once that's fixed.")
                refreshSealNotices()
            }
        }
        wanted = false
        endEverything()
        keychainWait.setDenied(.sessionToken, false)
    }

    /// What Turn Off does when it can't save the switch as off, and the reason it gives. The Advisor trial saves
    /// nothing by design, so nothing is removed there. Otherwise the file is removed, so access stays off after a
    /// relaunch, and the reason says what failed: the missing Keychain key, or the write error itself (M1).
    nonisolated static func offSaveFallback(trial: Bool, hasKey: Bool, error: Error) -> (remove: Bool, why: String) {
        if trial { return (false, "because the Advisor trial doesn't save anything") }
        if !hasKey { return (true, "because it doesn't have its settings key from the Keychain") }
        return (true, "because writing the settings file failed (\(error.localizedDescription))")
    }

    /// Settings files read on the safe side because their seal was missing or wrong (C1), for Settings and the menu.
    public internal(set) var sealNotices: [String] = []
    public func refreshSealNotices() { sealNotices = SettingsSeal.notices }
    public func dismissSealNotices() { SettingsSeal.dismissNotices(); sealNotices = [] }

    /// The owner dismissed the refused-commands summary.
    public func dismissRefusedSummary() { refusedSummary = nil }

    /// Callers named in one summary; the rest are counted (F7).
    public static let refusedNamesShown = 5

    /// Counts an unlisted command, and says how many were refused, from whom, `refusedSummaryDelay` after the first
    /// one of the batch. Later refusals join the batch without moving the summary back, so a steady trickle can't
    /// keep it from showing (F7).
    func noteRefused(_ caller: String?) {
        let who = SessionAccess.validCaller(caller) ?? "a session that gave no name"
        refusedNow[who, default: 0] += 1
        guard refusedTimer == nil else { return }
        let delay = refusedSummaryDelay
        refusedTimer = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            guard !Task.isCancelled, let self else { return }
            self.flushRefused()
        }
    }

    func flushRefused() {
        refusedTimer?.cancel()
        refusedTimer = nil
        guard !refusedNow.isEmpty else { return }
        let total = refusedNow.values.reduce(0, +)
        // The callers who asked most first, then by name, and only the first few by name.
        let ranked = refusedNow.sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }.map(\.key)
        var who = ranked.prefix(Self.refusedNamesShown).map { AskWords.quoted($0) }.joined(separator: ", ")
        if ranked.count > Self.refusedNamesShown {
            let more = ranked.count - Self.refusedNamesShown
            who += " and \(more) other caller name\(more == 1 ? "" : "s")"
        }
        refusedNow.removeAll()
        let text = "Refused \(total) console command\(total == 1 ? "" : "s") that \(total == 1 ? "isn't" : "aren't") on your lists, asked by \(who). Nothing was sent. The record of calls in Settings has the details."
        refusedSummary = text
        onRefusedSummary?(text)
    }

    /// Replaces the token, off the main thread, and remembers the new one.
    public func newToken() async throws {
        let box = KeychainBox(keychain)
        let made: Result<String, AppError> = await keychainWait.run(.sessionToken) {
            do { return .success(try SessionAccess.newToken(keychain: box.keychain)) }
            catch { return .failure(error as? AppError ?? AppError(error.localizedDescription)) }
        }
        cachedToken = try made.get()
    }

    /// One read of the token, off the main thread and shown to the owner if it takes long.
    func readToken(create: Bool) async -> SessionAccess.TokenRead {
        let box = KeychainBox(keychain)
        let reader = tokenReader
        return await keychainWait.run(.sessionToken) { reader?(create) ?? SessionAccess.readToken(create: create, keychain: box.keychain) }
    }

    nonisolated static func answerOnMain(_ service: SessionAccessService, _ data: Data) async -> Data {
        await service.answer(data)
    }

    public func answer(_ data: Data) async -> Data {
        let startEpoch = epoch
        let settings = SessionAccess.loadSettings()
        defer { calls += 1 }
        let log = logFile ?? SessionAccess.logFile
        if cachedToken == nil, waitingForKeychain {
            // No token to compare with yet, so nothing is allowed, whatever was sent. A request that's wrong in some
            // other way hears that; the rest hear that GilaMonster is waiting, instead of having their token blamed.
            let (request, early) = SessionAccess.authorize(data, settings: settings, token: nil)
            var refusal = SessionAccess.Refusal.keychainWait
            if case let .failure(why) = early, why != .badToken { refusal = why }
            SessionAccess.record(request, outcome: .failure(refusal), server: nil, to: log)
            return Self.reply(["ok": false, "error": refusal.message])
        }
        if cachedToken == nil, case let .token(token) = await readToken(create: false) { cachedToken = token }
        let (request, decision) = SessionAccess.authorize(data, settings: settings, token: cachedToken)
        guard case let .success(call) = decision else {
            SessionAccess.record(request, outcome: decision, server: nil, to: log)
            if case .failure(.notOnList) = decision { noteRefused(request?.caller) }
            if case let .failure(refusal) = decision { return Self.reply(["ok": false, "error": refusal.message]) }
            return Self.reply(["ok": false])
        }
        let known = servers().filter { !$0.isLab }
        func pick() -> (ServerController?, String?) {
            if let name = request?.server?.trimmingCharacters(in: .whitespaces), !name.isEmpty {
                guard let found = known.first(where: { $0.profile.name.caseInsensitiveCompare(name) == .orderedSame }) else {
                    return (nil, "No server called \"\(name.prefix(60))\". Ask for status to see the names.")
                }
                return (found, nil)
            }
            guard known.count == 1 else { return (nil, known.isEmpty ? "GilaMonster has no servers." : "Name a server: \(known.map(\.profile.name).joined(separator: ", ")).") }
            return (known[0], nil)
        }
        func refuse(_ server: String?, _ why: String) -> Data {
            SessionAccess.record(request, outcome: .failure(.server(why)), server: server, to: log)
            return Self.reply(["ok": false, "error": why])
        }

        switch call {
        case .status:
            var chosen = known
            if request?.server?.isEmpty == false {
                let (found, why) = pick()
                guard let found else { return refuse(request?.server, why ?? "") }
                chosen = [found]
            }
            SessionAccess.record(request, outcome: decision, server: chosen.map(\.profile.name).joined(separator: ", "), to: log)
            return Self.reply(["ok": true, "servers": chosen.map(Self.status)])
        case .whoami:
            SessionAccess.record(request, outcome: decision, server: nil, to: log)
            // The lists and the caller's own name only. No children marks or standing permission (L3).
            return Self.reply(["ok": true, "caller": SessionAccess.validCaller(request?.caller) ?? "?",
                               "read": ConsoleTiers.read, "reversible": ConsoleTiers.reversible, "askFirst": settings.askFirst,
                               "calls": ["status", "whoami", "log", "run"] + SessionAction.callable.map(\.rawValue)])
        case let .log(lines):
            let (found, why) = pick()
            guard let server = found else { return refuse(request?.server, why ?? "") }
            SessionAccess.record(request, outcome: decision, server: server.profile.name, note: "\(lines) lines", to: log)
            return Self.reply(["ok": true, "untrusted": true, "server": server.profile.name,
                               "lines": SessionAccess.shareable(Array(server.console.suffix(lines)), players: Self.names(server))])
        case let .run(command, tier):
            let (found, why) = pick()
            guard let server = found else { return refuse(request?.server, why ?? "") }
            guard server.state == ServerState.running else {
                return refuse(server.profile.name, "\(server.profile.name) isn't running under GilaMonster (it's \(server.state.inSentence)), so nothing was sent.")
            }
            let t = clock()
            runTimes.removeAll { t - $0 >= 60 }
            guard runTimes.count < Self.runsPerMinute else {
                return refuse(server.profile.name, "Sessions have sent \(Self.runsPerMinute) commands in the last minute, which is the most GilaMonster allows. Nothing was sent. Try again in a minute.")
            }
            runTimes.append(t)
            if let why = ConsoleTiers.aliasProblem(command, tier: tier, aliases: ConsoleTiers.aliases(root: server.paths.root)) {
                return refuse(server.profile.name, why)
            }
            if tier == .askFirst {
                return await act(.runCommand, request: request ?? SessionAccess.Request(token: nil, caller: nil, call: nil), server: server, log: log, command: command, since: startEpoch)
            }
            guard epoch == startEpoch else { return refuse(server.profile.name, "Session access was turned off, so nothing was sent.") }
            // save-all writes region files even while saving is paused, so it waits out a backup or a job on this server.
            if tier != .read {
                if Backups.writing { return refuse(server.profile.name, "A backup is being written, so nothing was sent. Try again when it's done.") }
                if let busy = server.busyWith { return refuse(server.profile.name, "\(busy) is in progress on \(server.profile.name), so nothing was sent. Try again when it's done.") }
            }
            guard SessionAccess.record(request, outcome: decision, server: server.profile.name, to: log) else {
                return Self.reply(["ok": false, "error": Self.noRecord])
            }
            return Self.reply(await sendCommand(command, tier: tier, to: server, caller: SessionAccess.validCaller(request?.caller) ?? "?"))
        case let .act(action):
            var server: ServerController?
            if action.needsServer {
                let (found, why) = pick()
                guard let found else { return refuse(request?.server, why ?? "") }
                server = found
            }
            return await act(action, request: request ?? SessionAccess.Request(token: nil, caller: nil, call: nil), server: server, log: log)
        }
    }

    /// Sends a command that passed every check and is already in the record, and gathers what plausibly came back.
    func sendCommand(_ command: String, tier: ConsoleTier, to server: ServerController, caller: String) async -> [String: Any] {
        let before = server.console.last?.id ?? -1
        server.appendWrapper("A session calling itself \(AskWords.quoted(caller)) ran: \(command)", level: LogLevel.info)
        server.send(command, by: .session(caller: caller))
        try? await Task.sleep(nanoseconds: UInt64(commandWait * 1_000_000_000))
        let after = server.console.filter { $0.id > before && $0.origin == .server }
        return ["ok": true, "untrusted": true, "server": server.profile.name, "sent": command, "tier": tier.rawValue,
                "output": ConsoleTiers.output(after, command: command, tier: tier, players: Self.names(server))]
    }

    static func names(_ server: ServerController) -> [String] {
        Array(server.players) + server.knownPlayers.compactMap(\.name)
    }

    /// Counts, never names: who's on a server stays with the people running it.
    static func status(_ server: ServerController) -> [String: Any] {
        var out: [String: Any] = [
            "name": server.profile.name,
            "state": server.state.title,
            "software": server.profile.software.label,
            "playersOnline": server.players.count,
            "plugins": server.plugins.map { ["name": $0.name, "enabled": $0.enabled] as [String: Any] },
            "openIssues": server.issues.filter { $0.status == .open }.count,
        ]
        if let t = server.tps { out["tps"] = [t.oneMinute, t.fiveMinutes, t.fifteenMinutes] }
        if let m = server.mspt { out["mspt"] = m }
        if let started = server.startedAt { out["upSeconds"] = Int(Date().timeIntervalSince(started)) }
        // A copy GilaMonster didn't start, or why one couldn't be ruled out (K898): process numbers and plain words only.
        switch server.outsideCopy {
        case .none: break
        case let .running(pid, how):
            out["runningOutside"] = true
            out["outsidePid"] = Int(pid)
            out["outsideNote"] = how + " GilaMonster won't start a second copy. Stopping it asks the owner."
        case let .several(pids, how):
            out["runningOutside"] = true
            out["outsidePids"] = pids.map(Int.init)
            out["outsideNote"] = how + " GilaMonster won't start a second copy, and won't stop one while it can't tell which is the server."
        case .portHeld, .unsure:
            if let words = OutsideCopy.refusal(server.outsideCopy, server: server.profile.name) { out["startRefused"] = "\(words.title). \(words.detail)" }
        }
        return out
    }

    static func reply(_ object: [String: Any]) -> Data {
        (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes])) ?? Data(#"{"ok":false}"#.utf8)
    }
}

/// Carries a test keychain to a background read. The app passes nil.
struct KeychainBox: @unchecked Sendable {
    let keychain: SecKeychain?
    init(_ keychain: SecKeychain?) { self.keychain = keychain }
}
