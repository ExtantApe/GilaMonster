import Foundation

// Session actions (D217, D220; 2026-11-16): what gilamonster-session can do beyond status, log and listed commands.
//
// Three kinds. Reads and builds go ahead without asking: they change nothing players see. Everything else (start,
// stop, restart, publishing a pack, changing hosting, telling Packmule, and asking about a named player) waits for
// the owner to press Allow, on a Mac notification or in Settings. No answer in time means no. Nothing that waits
// for Allow runs while a backup is being written.
//
// The owner can give a server standing permission, so its asks go ahead without a prompt. A server marked
// "Children may play here" can never have it. The mark is on unless the owner cleared it in the app, and a mark
// file that can't be read counts as on. gilamonster-session has no call that changes either.
//
// Since K1024 the mark file carries the tamper seal (SettingsSeal): a file that clears the mark or gives standing
// permission counts only when its seal is good. An ask-first console command is the run-command action. It always
// asks, whatever standing permission or Allow for today says, and only from GilaMonster's own window.

public enum SessionAction: String, CaseIterable, Sendable {
    case backupStatus = "backup-status"
    case hostingStatus = "hosting-status"
    case gateCheck = "gate-check"
    case packAdd = "pack-add"
    case recipeSet = "recipe-set"
    case recipeBuild = "recipe-build"
    case start, stop, restart, publish, handoff
    case hostingStart = "hosting-start"
    case hostingStop = "hosting-stop"
    case hostingAdd = "hosting-add"
    case hostingRemove = "hosting-remove"
    /// An ask-first console command (K1024). Reached only through the run call, never by its own name.
    case runCommand = "run-command"

    /// The actions a session may name in `call`.
    public static var callable: [SessionAction] { allCases.filter { $0 != .runCommand } }

    public enum Kind: Sendable { case read, build, ask }

    public var kind: Kind {
        switch self {
        case .backupStatus, .hostingStatus, .gateCheck: .read
        case .packAdd, .recipeSet, .recipeBuild: .build
        case .start, .stop, .restart, .publish, .handoff, .hostingStart, .hostingStop, .hostingAdd, .hostingRemove, .runCommand: .ask
        }
    }

    /// The library and recipes belong to GilaMonster, not one server.
    public var needsServer: Bool { ![.packAdd, .recipeSet, .recipeBuild].contains(self) }

    /// The action in words, with the recipe the session named inside it: "publish the newest Made-up build for".
    public func verb(recipe: String?) -> String {
        let r = recipe.map { " \($0)" } ?? ""
        switch self {
        case .start: return "start"
        case .stop: return "stop"
        case .restart: return "restart"
        case .publish: return "publish the newest\(r) build for"
        case .handoff: return "mark Packmule updated with\(r) on"
        case .hostingStart: return "start serving packs for"
        case .hostingStop: return "stop serving packs for"
        case .hostingAdd: return "give\(r) a pack address on"
        case .hostingRemove: return "remove\(r)'s pack address from"
        case .gateCheck: return "check whether a named player would get a pack from"
        case .runCommand: return "run a command on"
        default: return rawValue
        }
    }

    /// The same, with none of the session's words, for the start of the prompt (K903 review round 2): the action and
    /// the server are said first, and the recipe and the session's name only after them.
    public var doing: String {
        switch self {
        case .publish: return "publish the newest build for"
        case .handoff: return "mark Packmule updated on"
        case .hostingAdd: return "give a recipe a pack address on"
        case .hostingRemove: return "remove a recipe's pack address from"
        default: return verb(recipe: nil)
        }
    }
}

/// One server's session permission, kept in its GilaMonster folder.
public struct SessionPermission: Codable, Equatable, Sendable {
    /// On unless the owner cleared it in the app.
    public var childrenMayPlay = true
    /// Asks go ahead without a prompt. Ignored while children may play.
    public var standing = false
    public init(childrenMayPlay: Bool = true, standing: Bool = false) { self.childrenMayPlay = childrenMayPlay; self.standing = standing }

    enum CodingKeys: String, CodingKey { case childrenMayPlay, standing }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        childrenMayPlay = try c.decodeIfPresent(Bool.self, forKey: .childrenMayPlay) ?? true
        standing = try c.decodeIfPresent(Bool.self, forKey: .standing) ?? false
    }

    /// Whether an ask may skip the prompt. Both have to be plainly set.
    public var skipsPrompt: Bool { !childrenMayPlay && standing }

    public static func file(meta: URL) -> URL { meta.appendingPathComponent("session-permission.json") }

    /// The seal's purpose names the folder, so one server's file can't be copied over another's.
    static func sealPurpose(meta: URL) -> String { "session-permission|" + meta.standardizedFileURL.path }

    /// Missing or unreadable is the safe default: children may play, no standing permission. A file that says
    /// otherwise counts only with a good seal (C1); without one the default holds and the owner is told.
    public static func load(meta: URL, name: String? = nil) -> SessionPermission {
        guard let (p, verdict) = SettingsSeal.read(SessionPermission.self, purpose: sealPurpose(meta: meta), from: file(meta: meta)) else {
            return SessionPermission()
        }
        let loosens = !p.childrenMayPlay || p.standing
        guard verdict != .good, loosens else { return p.standing && p.childrenMayPlay ? SessionPermission() : p }
        if verdict != .noKey || SettingsSeal.keyAttempted {
            let what = "The children mark for \(name ?? meta.deletingLastPathComponent().lastPathComponent)"
            SettingsSeal.tell(SettingsSeal.words(verdict, what: what, safe: "it counts as on, with no standing permission"))
        }
        return SessionPermission()
    }

    public static func save(_ p: SessionPermission, meta: URL) throws {
        guard p.standing == false || p.childrenMayPlay == false else {
            throw AppError("A server where children may play can't have standing permission.")
        }
        try SettingsSeal.write(p, purpose: sealPurpose(meta: meta), to: file(meta: meta))
    }
}

extension ServerController {
    public var sessionPermission: SessionPermission { SessionPermission.load(meta: paths.meta, name: profile.name) }

    /// For the app only, after the owner confirms. Marking a server also takes away its standing permission.
    public func setChildrenMayPlay(_ on: Bool) throws {
        var p = sessionPermission
        guard p.childrenMayPlay != on else { return }
        p.childrenMayPlay = on
        if on { p.standing = false }
        try SessionPermission.save(p, meta: paths.meta)
        let line = on ? "Marked: children may play here. Sessions must ask for every change." : "Cleared the mark saying children may play here."
        appendWrapper(line, level: .info)
        recordEvent(.config, on ? "Children may play here" : "Children mark cleared")
    }

    /// For the app only. Refused while children may play.
    public func setStandingPermission(_ on: Bool) throws {
        var p = sessionPermission
        if on && p.childrenMayPlay { throw AppError("A server where children may play can't have standing permission.") }
        guard p.standing != on else { return }
        p.standing = on
        try SessionPermission.save(p, meta: paths.meta)
        appendWrapper(on ? "Sessions may now start, stop and change packs here without asking." : "Sessions must ask again for every change here.", level: .info)
        recordEvent(.config, on ? "Standing permission given" : "Standing permission taken away")
    }

    /// Removes a recipe's address from this server. The old address stops working straight away.
    public func removeHostedRecipe(_ name: String) throws {
        var settings = packHostSettings
        guard settings.recipes.removeValue(forKey: ResourcePacks.slug(name)) != nil else { throw AppError("\(name) has no pack address here.") }
        packHostSettings = settings
    }
}

/// One request waiting for the owner.
public struct SessionApproval: Identifiable, Equatable, Sendable {
    public let id: UUID
    public let caller: String
    public let action: SessionAction
    public let server: String
    public let recipe: String?
    public let asked: Date
    public var deadline: Date
    /// How many times the owner asked for more time (SessionAccessService.extend).
    public var extensions = 0
    /// For run-command: the exact command, from the owner's ask-first list.
    public var command: String? = nil
    /// For stop: the server is a copy running outside GilaMonster (K898), so the prompt says so.
    public var outside = false
    /// When the ask lapses, on the service's monotonic clock (M2), which keeps counting while the Mac sleeps.
    public var expires: TimeInterval = 0
    /// The name the main window's headline shows (the owner's name, the server message or the folder), so the prompt
    /// names the server the same way (K826). Nil uses `server`, the stored name sessions go by.
    public var display: String? = nil
    /// The server's folder, shown beside the name when the two differ, so the owner can tell which folder is meant.
    public var folder: String? = nil

    /// "Stop Made-up Server. Asked by a session calling itself “Head of Games”". The caller's name is their own claim.
    public var sentence: String { words.spoken }

    /// The ask in its pieces, built apart: what GilaMonster knows (the action and the server) and what the session
    /// says (its name, and any recipe), so the prompt says the first before the second (K903).
    public var words: AskWords {
        let shown = display ?? server
        if outside, action == .stop { return AskWords(doing: AskWords.stopOutside, server: shown, recipe: recipe, caller: caller, command: command, folder: folder) }
        return AskWords(caller: caller, action: action, recipe: recipe, server: shown, command: command, folder: folder)
    }

    /// Whether the prompt offers Allow for today. Never for a console command.
    public var canAllowForToday: Bool { action != .runCommand && !outside && action.todayFamily != nil }
}

extension PackGate {
    /// For a session's gate check: the decision for one named player, without downloading anything. The player is
    /// found in the whitelist by name; a name that isn't there is a no.
    public static func wouldAdmit(name: String, root: URL, now: Date = Date()) -> Bool {
        guard let whitelist = tail(root.appendingPathComponent("whitelist.json"), bytes: 4 << 20),
              let rows = try? JSONSerialization.jsonObject(with: whitelist) as? [[String: Any]],
              let row = rows.first(where: { ($0["name"] as? String)?.lowercased() == name.lowercased() }),
              let uuid = (row["uuid"] as? String)?.lowercased(), let exact = row["name"] as? String else { return false }
        return admits(Player(name: exact, uuid: uuid), whitelist: whitelist,
                      log: tail(root.appendingPathComponent("logs/latest.log"), bytes: logTail).map { String(decoding: $0, as: UTF8.self) },
                      now: now)
    }
}

// MARK: - Asking the owner, and doing it

extension SessionAccessService {
    public enum Answer: Sendable { case allowed, denied, noAnswer }

    /// The owner's Allow or Deny, from the notification or Settings. An id that's already answered is ignored, and an
    /// Allow that arrives after the ask lapsed (a click on a window left open over sleep, say) counts as no answer.
    public func resolve(_ id: UUID, allow: Bool) {
        if allow, let ask = waiting.first(where: { $0.id == id }), clock() >= ask.expires { finish(id, .noAnswer); return }
        finish(id, allow ? .allowed : .denied)
    }

    /// "Deny, End Access" (M4, first called Deny and Turn Off): says no to this ask, then turns session access off
    /// until the owner turns it back on in Settings.
    public func denyAndTurnOff(_ id: UUID) {
        resolve(id, allow: false)
        turnOff()
    }

    /// Ends every ask whose time ran out. The app calls it when the Mac wakes, so an ask that lapsed in sleep can't be
    /// answered from a window left on screen.
    public func lapseWaiting() {
        let t = clock()
        for ask in waiting where t >= ask.expires { finish(ask.id, .noAnswer) }
    }

    /// The owner's Allow for today, from the ask window, Settings or the notification. It allows this request and adds
    /// a grant for its kind of action on every server until local midnight. Only a request that's waiting, and whose
    /// action can be covered, adds one; anything else does nothing.
    public func resolveForToday(_ id: UUID) {
        guard let ask = waiting.first(where: { $0.id == id }), ask.canAllowForToday, let family = ask.action.todayFamily else { return }
        guard clock() < ask.expires else { finish(id, .noAnswer); return }
        _ = today.add(family, now: now(), calendar: calendar)
        lastToday.insert(id)
        finish(id, .allowed)
    }

    /// Most times one ask can be given more time, so an ask can't be kept open for ever.
    public static let maxExtensions = 3

    /// The owner pressed "Need More Time": the ask waits `approvalExtension` seconds longer, up to `maxExtensions`
    /// times. Nothing is allowed by this, and the default is still no when time runs out. Returns whether it extended.
    @discardableResult
    public func extend(_ id: UUID) -> Bool {
        guard answers[id] != nil, let i = waiting.firstIndex(where: { $0.id == id }), waiting[i].extensions < Self.maxExtensions else { return false }
        guard clock() < waiting[i].expires else { return false }
        waiting[i].extensions += 1
        waiting[i].deadline = waiting[i].deadline.addingTimeInterval(approvalExtension)
        waiting[i].expires += approvalExtension
        return true
    }

    /// The menu bar's revoke: every grant ends now, and the away pass with them (owner, 2026-12-06).
    public func revokeToday() {
        today.revokeAll()
        endAwayPass(.revoked)
    }

    // MARK: Away pass (K1024)

    /// Makes the away pass for `server`, from the owner's click in the menu bar or Settings. Nothing a session sends
    /// reaches this. Throws in plain words when session access is off, a pass is already running, the server is the
    /// Lab, a test copy or not in GilaMonster, the end or the cap is out of range, the jars or waiting changes can't
    /// be read, or the record can't be written. Every refusal leaves no pass.
    ///
    /// `proof` comes from `checkOwnerPassword` (K1115). It's checked first and used up, whatever happens next, so a
    /// caller without the owner's password, or one replaying a proof, gets no pass.
    @discardableResult
    public func makeAwayPass(server: ServerController, ends: Date, cap: Int, proof: OwnerPassProof?) async throws -> AwayPass {
        func refuse(_ why: String) -> AwayPassRefusal { AwayPassRefusal(why) }
        guard passwordGate.spend(proof, tick: tick()) else { throw refuse(OwnerPasswordWords.noProof) }
        guard SessionAccess.loadSettings().enabled else { throw refuse("Session access is off, so there's nothing for an away pass to allow. Turn it on in Settings first.") }
        try endLapsedOrRefuse()
        guard AwayPass.isOfferable(isLab: server.isLab, isTrialCopy: server.isTrialCopy) else {
            throw refuse("An away pass can't be made for the Lab or a test copy.")
        }
        guard servers().contains(where: { $0 === server }) else { throw refuse("That server isn't in GilaMonster any more.") }
        let startEpoch = epoch
        let print = await JarPrint.readDetached(root: server.paths.root, jarName: server.profile.software.jarName, pending: server.pending.map(JarPrint.Waiting.init))
        // Things may have moved while the jars were read.
        guard epoch == startEpoch, SessionAccess.loadSettings().enabled else { throw refuse("Session access was turned off while the jars were read, so no pass was made.") }
        try endLapsedOrRefuse()
        let pass = try AwayPass.make(serverID: server.profile.id, serverName: server.profile.name, isLab: server.isLab, isTrialCopy: server.isTrialCopy,
                                     ends: ends, cap: cap, print: print, epoch: epoch, now: now(), tick: tick())
        guard SessionAccess.recordPass("away-pass-made", pass: pass, at: now(), to: logFile ?? SessionAccess.logFile) else {
            throw refuse("The record of calls couldn't be written, so no pass was made.")
        }
        awayPass = pass
        onAwayPass?("Away pass made for \(AwayPassWords.shown(pass.serverName)): up to \(pass.cap) start\(pass.cap == 1 ? "" : "s"), stops or restarts with nobody online, until \(pass.ends.formatted(date: .omitted, time: .shortened)).", false)
        startLapseTimer()
        return pass
    }

    /// A pass that has lapsed but not yet been ended (its time ran out between minute checks, say) is ended now, with
    /// its reason, so it gets its away-pass-ended line and shows as the last pass before a new one replaces it (K1024
    /// review F5). A live one refuses.
    private func endLapsedOrRefuse() throws {
        guard let pass = awayPass else { return }
        if let why = lapse(pass) { endAwayPass(why); return }
        throw AwayPassRefusal("An away pass for \(AwayPassWords.shown(pass.serverName)) is already running. End it first.")
    }

    /// Ends the pass, if there is one: kept for the menu, recorded best effort, and the owner is told unless `tell` is
    /// false.
    public func endAwayPass(_ why: AwayPassEnd, tell: Bool = true) {
        guard let pass = awayPass else { return }
        awayPass = nil
        lapseTimer?.cancel()
        lapseTimer = nil
        let at = now()
        lastAwayPass = EndedAwayPass(pass: pass, why: why, at: at)
        SessionAccess.recordPass("away-pass-ended", pass: pass, ended: why, at: at, to: logFile ?? SessionAccess.logFile)
        if tell { onAwayPass?("The away pass for \(AwayPassWords.shown(pass.serverName)) ended: \(why.words)", why.urgent) }
    }

    /// Called by the app as it quits (K1024 review F6): a pass lives only in memory, so quitting ends it, and this
    /// writes its away-pass-ended line, best effort, as turned off. No notice or speech, since the app is going away.
    public func appWillQuit() {
        endAwayPass(.turnedOff, tell: false)
    }

    /// Why the pass has ended by itself, or nil while it's live: its clocks, the epoch, its cap, or its server gone.
    func lapse(_ pass: AwayPass) -> AwayPassEnd? {
        if let why = pass.live(tick: tick(), now: now(), epoch: epoch) { return why }
        guard servers().contains(where: { $0.profile.id == pass.serverID && !$0.isLab && !$0.isTrialCopy }) else { return .serverGone }
        return nil
    }

    /// Ends the pass when it has lapsed. Called after the Mac wakes, once a minute while a pass runs, and before each
    /// use. The jar print is checked when a session asks, since reading jars takes a moment.
    public func lapseAwayPass() {
        guard let pass = awayPass, let why = lapse(pass) else { return }
        endAwayPass(why)
    }

    private func startLapseTimer() {
        lapseTimer?.cancel()
        lapseTimer = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 60_000_000_000)
                guard !Task.isCancelled, let self, self.awayPass != nil else { return }
                self.lapseAwayPass()
            }
        }
    }

    /// What lets an action through without asking, after standing permission (which is checked first and uses no
    /// slot). A console command always asks. The away pass covers start, stop and restart on its own server only,
    /// while it's live, its jars and waiting changes are as they were, and nobody is online. Then Allow for today.
    enum Coverage: Equatable { case pass(String), today, ask, refuse(String) }

    func coveredWithoutAsking(_ action: SessionAction, server: ServerController) async -> Coverage {
        if action == .runCommand { return .ask }
        passBranch: if AwayPass.covers(action), let pass = awayPass, pass.serverID == server.profile.id {
            if let why = lapse(pass) { endAwayPass(why); break passBranch }
            let fresh = await JarPrint.readDetached(root: server.paths.root, jarName: server.profile.software.jarName, pending: server.pending.map(JarPrint.Waiting.init))
            guard let again = awayPass, again.id == pass.id else { break passBranch }
            if let why = lapse(again) ?? again.print.end(comparedWith: fresh) { endAwayPass(why); break passBranch }
            let who: Online
            if let online { who = await online(server) } else { who = await server.whoIsOnline() }
            switch who {
            case .nobody:
                // Ended while checking: go on as if there were no pass.
                guard awayPass?.id == pass.id else { break passBranch }
                // The print is read once more, after the online check, so a jar or staged file swapped in while that
                // ran is caught (K1024 review F4). This read is the last await before act() uses the slot: from here
                // to `spend` everything is synchronous on the main actor. What's left is the read itself. Hashing is
                // off the main thread, so a file changed after it was hashed and before the slot is used goes unseen
                // until the next covered call, and so does anything that changes after the action is done.
                let last = await JarPrint.readDetached(root: server.paths.root, jarName: server.profile.software.jarName, pending: server.pending.map(JarPrint.Waiting.init))
                guard let still = awayPass, still.id == pass.id else { break passBranch }
                if let why = lapse(still) ?? still.print.end(comparedWith: last) { endAwayPass(why); break passBranch }
                return .pass(pass.id)
            case .someone:
                return .ask
            case let .unsure(why):
                return .refuse("The away pass covers this, but GilaMonster couldn't tell whether anyone is on \(server.profile.name) (\(why)), so nothing was done.")
            }
        }
        guard let family = action.todayFamily, today.covers(family, now: now()) else { return .ask }
        // Allowed for today: still only with nobody on this server, and never when that can't be told.
        let who: Online
        if let online { who = await online(server) } else { who = await server.whoIsOnline() }
        switch who {
        case .nobody where !today.covers(family, now: now()):
            return .ask   // revoked, or midnight passed, while checking: ask as usual
        case .nobody:
            return .today
        case .someone:
            return .ask
        case let .unsure(why):
            return .refuse("This is allowed for today, but GilaMonster couldn't tell whether anyone is on \(server.profile.name) (\(why)), so nothing was done.")
        }
    }

    func finish(_ id: UUID, _ answer: Answer) {
        guard let c = answers.removeValue(forKey: id) else { return }
        if let ask = waiting.first(where: { $0.id == id }) { onOutcome?(ask, answer) }
        waiting.removeAll { $0.id == id }
        onAnswered?(id)
        c.resume(returning: answer == .allowed)
        lastAnswer[id] = answer
    }

    /// Waits for the owner. With nobody to ask, the answer is no. The deadline is on the monotonic clock (M2), checked
    /// at least every second, so sleep or a changed wall clock can't stretch an ask.
    func askOwner(_ approval: SessionApproval) async -> Answer {
        guard let onAsk else { return .noAnswer }
        var approval = approval
        approval.expires = clock() + approvalWait
        let ask = approval
        let allowed = await withCheckedContinuation { (c: CheckedContinuation<Bool, Never>) in
            answers[ask.id] = c
            waiting.append(ask)
            onAsk(ask)
            Task { @MainActor [weak self] in
                while let self, self.answers[ask.id] != nil {
                    guard let expires = self.waiting.first(where: { $0.id == ask.id })?.expires else { break }
                    let left = expires - self.clock()
                    if left <= 0 { break }
                    try? await Task.sleep(nanoseconds: UInt64(min(left, 1) * 1_000_000_000))
                }
                self?.finish(ask.id, .noAnswer)
            }
        }
        let answer = lastAnswer.removeValue(forKey: approval.id) ?? (allowed ? .allowed : .denied)
        return answer
    }

    /// The state after a stop or restart, and when the stop is waiting for another backup tool's copy (K943), what
    /// for and until when, so the caller knows the server is still running on purpose.
    @MainActor static func stopReply(_ server: ServerController) -> [String: Any] {
        var out: [String: Any] = ["state": server.state.title]
        if let wait = server.stopWait {
            out["waiting"] = wait.words
            out["waitingFor"] = wait.holder
            if let deadline = wait.deadline { out["goesAheadAt"] = ISO8601DateFormatter().string(from: deadline) }
        }
        return out
    }

    func act(_ action: SessionAction, request: SessionAccess.Request, server: ServerController?, log: URL, command: String? = nil, since: Int? = nil) async -> Data {
        let startEpoch = since ?? epoch
        // The caller's name is shown in prompts, notices, the menu and the server's log, so control and format
        // characters (line breaks, bidi overrides) are taken out.
        let caller = String(String(String.UnicodeScalarView((request.caller ?? "?").unicodeScalars.filter {
            !CharacterSet.controlCharacters.contains($0) && !CharacterSet.newlines.contains($0)
        })).prefix(64))
        var note: String?
        var recorded = false
        func refuse(_ why: String) -> Data {
            SessionAccess.record(request, outcome: .failure(.server(why)), server: server?.profile.name, to: log)
            return Self.reply(["ok": false, "error": why])
        }
        func done(_ body: [String: Any]) -> Data {
            if !recorded { SessionAccess.record(request, outcome: .success(.act(action)), server: server?.profile.name, note: note, to: log) }
            var out = body
            out["ok"] = true
            if let server { out["server"] = server.profile.name }
            return Self.reply(out)
        }

        // Everything a request names is checked before the owner is bothered.
        let recipe = request.recipe?.trimmingCharacters(in: .whitespaces) ?? ""
        if recipe.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) || CharacterSet.newlines.contains($0) }) {
            return refuse("A recipe name can't contain line breaks or control characters.")
        }
        let recipeKey = ResourcePacks.slug(recipe)
        let needsRecipe: Set<SessionAction> = [.publish, .handoff, .hostingAdd, .hostingRemove, .recipeSet, .recipeBuild]
        if needsRecipe.contains(action) {
            guard !recipe.isEmpty, recipe.count <= 64, !recipeKey.isEmpty else { return refuse("Name a recipe.") }
            if action != .recipeSet, action != .hostingRemove, !ResourcePacks.recipeNames().contains(recipeKey) {
                return refuse("There's no recipe called \(AskWords.quoted(String(recipe.prefix(64)))). Recipes: \(ResourcePacks.recipeNames().joined(separator: ", ")).")
            }
        }
        let player = request.player?.trimmingCharacters(in: .whitespaces) ?? ""
        if !player.isEmpty, player.range(of: "^[A-Za-z0-9_]{3,16}$", options: .regularExpression) == nil {
            return refuse("That isn't a Minecraft player name.")
        }
        // A copy relaunched outside GilaMonster (Paper's restart after a crash, a script) is looked for first, so
        // the answer below is about what's running now (K898). Read-only.
        if let server, [.start, .stop, .restart].contains(action), server.process == nil, server.busyWith == nil {
            await server.detectExternalServer()
        }
        // The process a stop of an outside copy is about. The owner is asked about this one, and only this one is signalled.
        let outsidePID: Int32? = if action == .stop, let server, case let .external(pid) = server.state { pid } else { nil }
        if let server {
            // A long job on this server (a backup, applying changes, a start already under way) makes Start do
            // nothing and could be cut short by a stop, so these are refused with the reason, before anyone is asked.
            if [.start, .stop, .restart].contains(action), let busy = server.busyWith {
                return refuse("\(busy) is in progress on \(server.profile.name), so nothing was changed. Try again when it's done.")
            }
            switch action {
            case .start where !server.state.canStart:
                if case .external = server.state, let words = OutsideCopy.refusal(server.outsideCopy, server: server.profile.name) {
                    return refuse("\(words.title). \(words.detail)")
                }
                return refuse("\(server.profile.name) is \(server.state.inSentence), so it can't be started.")
            case .restart where outsidePID == nil && { if case .external = server.state { true } else { false } }():
                return refuse("\(server.profile.name) is running outside GilaMonster, so it can't be restarted from here. Ask to stop it (the owner is asked), then to start it.")
            case .stop where outsidePID != nil && OutsideCopy.stopRefusal(server.outsideCopy, server: server.profile.name) != nil:
                // Several copies in the folder, or unsure: nobody is asked about a guess (security review M4).
                return refuse(OutsideCopy.stopRefusal(server.outsideCopy, server: server.profile.name)!)
            case .stop where server.state != .running && outsidePID == nil, .restart where server.state != .running:
                return refuse("\(server.profile.name) isn't running under GilaMonster (it's \(server.state.inSentence)).")
            case .publish where ResourcePacks.history(recipe).isEmpty: return refuse("\(AskWords.quoted(recipe)) has no build yet. Build it first.")
            case .hostingRemove where server.packHostSettings.recipes[recipeKey] == nil: return refuse("\(AskWords.quoted(recipe)) has no pack address here.")
            default: break
            }
        }

        // Anything players would notice, and naming a player, waits for the owner.
        // A named player is asked about only while the gate is deciding: stopped or open, the answer is the same for all.
        let gateDecides = server.map { $0.packHostIsListening && $0.packHostSettings.joiningOnly } ?? false
        let asks = action.kind == .ask || (action == .gateCheck && !player.isEmpty && gateDecides)
        if asks, let server {
            if Backups.writing { return refuse("A backup is being written, so nothing was changed. Try again when it's done.") }
            let family = action.todayFamily
            var coveredToday = false
            var coveredByPass: String?
            var grant: SessionAccess.LogEntry.Grant = .owner
            // A console command always asks: standing permission and Allow for today never cover it (owner, 2026-12-06).
            // A stop of a copy GilaMonster didn't start always asks too: nothing standing covers signalling it (K898).
            if outsidePID != nil {
                // Asked below, every time.
            } else if action != .runCommand, server.sessionPermission.skipsPrompt {
                note = "Standing permission"
                grant = .standing
            } else {
                switch await coveredWithoutAsking(action, server: server) {
                case let .pass(id):
                    coveredByPass = id
                    note = "Away pass \(id); nobody online"
                    grant = .awayPass
                case .today:
                    coveredToday = true
                    note = "Allowed for today by the owner; nobody online"
                    grant = .allowForToday
                case .ask: break
                case let .refuse(why): return refuse(why)
                }
            }
            if note == nil {
                // Asks are limited (M4): so many an hour, and none for a few minutes after the owner said no to the same thing.
                let key = Self.cooldownKey(action, server: server.profile.name, detail: command ?? recipeKey)
                let t = clock()
                askTimes.removeAll { t - $0 >= 3600 }
                if let until = deniedUntil[key], t < until {
                    return refuse("The owner said no to this a few minutes ago, so it wasn't asked again. Try again in \(Int((until - t) / 60) + 1) minutes.")
                }
                guard askTimes.count < Self.askBudget else {
                    return refuse("Sessions have asked the owner \(Self.askBudget) times in the last hour, which is the most GilaMonster allows. Nothing was done. Try again later.")
                }
                // Each waiting ask holds a connection, so a few are allowed at once, and one per caller name, which
                // leaves room for status calls (F8). A caller's name is its own claim, so the total is the real limit.
                guard waiting.count < Self.maxWaiting else {
                    return refuse("\(Self.maxWaiting) requests are already waiting for the owner, which is the most GilaMonster allows at once. Nothing was done. Try again after they're answered.")
                }
                guard !waiting.contains(where: { $0.caller == caller }) else {
                    return refuse("A request from \(AskWords.quoted(caller)) is already waiting for the owner. Nothing was done. Wait for that answer first.")
                }
                askTimes.append(t)
                let now = Date()
                let approval = SessionApproval(id: UUID(), caller: caller, action: action, server: server.profile.name,
                                               recipe: recipe.isEmpty ? nil : recipe, asked: now, deadline: now.addingTimeInterval(approvalWait),
                                               command: command, outside: outsidePID != nil,
                                               display: server.displayName, folder: server.folderName)
                switch await askOwner(approval) {
                case .allowed where lastToday.remove(approval.id) != nil:
                    note = "Allowed for today by the owner, until midnight"
                    grant = .allowForToday
                case .allowed: note = "Allowed by the owner"
                case .denied:
                    deniedUntil[key] = clock() + Self.denyCooldown
                    return refuse("The owner said no.")
                case .noAnswer:
                    return refuse(onAsk == nil ? "GilaMonster couldn't ask the owner, so nothing was done."
                                               : "The owner didn't answer within \(Int(approvalWait)) seconds, so nothing was done.")
                }
            }
            // Turned off while waiting (M1): nothing goes ahead, whatever the answer was.
            guard epoch == startEpoch, SessionAccess.loadSettings().enabled else {
                return refuse("Session access was turned off while waiting, so nothing was done.")
            }
            if Backups.writing { return refuse("A backup started while waiting, so nothing was changed.") }
            if [.start, .stop, .restart].contains(action), let busy = server.busyWith {
                return refuse("\(busy) started on \(server.profile.name) while waiting, so nothing was changed.")
            }
            // The same outside copy, still in this folder: a yes is for the process the owner was asked about.
            if let pid = outsidePID {
                await server.detectExternalServer()
                guard server.state == .external(pid: pid), OutsideCopy.canOfferStop(server.outsideCopy) else {
                    return refuse("\(server.profile.name) changed while waiting (it's \(server.state.inSentence) now), so nothing was stopped.")
                }
            }
            switch action {
            case .start where !server.canStartNow, .stop where server.state != .running && outsidePID == nil, .restart where server.state != .running,
                 .runCommand where server.state != .running:
                return refuse("\(server.profile.name) became \(server.state.inSentence) while waiting, so nothing was changed.")
            default: break
            }
            // The owner may have taken the entry off the list while the ask waited.
            if action == .runCommand {
                guard let command, case .success((_, .askFirst)) = ConsoleTiers.decide(command, askFirst: SessionAccess.loadSettings().askFirst) else {
                    return refuse("That command came off the ask-first list while waiting, so it wasn't sent.")
                }
                // And commands.yml is read again, so an alias added while the ask waited is caught.
                if let why = ConsoleTiers.aliasProblem(command, tier: .askFirst, aliases: ConsoleTiers.aliases(root: server.paths.root)) {
                    return refuse(why)
                }
            }
            // The pass is checked once more and its slot used here, with no await since the checks above, so two
            // sessions can't both take the last slot. The slot is used before the record, so a record that fails
            // still counts it.
            var spentPass: AwayPass?
            if let id = coveredByPass {
                guard var pass = awayPass, pass.id == id, lapse(pass) == nil, pass.spend(action, at: now()) else {
                    return refuse("The away pass ended while this was being checked, so nothing was done.")
                }
                awayPass = pass
                spentPass = pass
            }
            defer { if let p = awayPass, p.id == coveredByPass, p.used >= p.cap { endAwayPass(.capReached) } }
            if coveredToday, let family {
                // Said as the prompt says it: the action and the server first, the session's own words last (K903 review).
                let words = AskWords(caller: caller, action: action, recipe: recipe.isEmpty ? nil : recipe, server: server.displayName, folder: server.folderName)
                wentAhead.insert((now(), words.spoken), at: 0)
                if wentAhead.count > 20 { wentAhead.removeLast(wentAhead.count - 20) }
                server.appendWrapper("Allowed for today, and nobody was online: \(words.spoken).", level: .info)
                onAutoAllowed?(AskWords.wentAhead(words, family: family.words))
            }
            // Written and flushed before anything is done; no record, no action.
            let outcome: Result<SessionAccess.Call, SessionAccess.Refusal> = command.map { .success(.run(command: $0, tier: .askFirst)) } ?? .success(.act(action))
            guard SessionAccess.record(request, outcome: outcome, server: server.profile.name, note: note, grant: grant, pass: spentPass, to: log) else {
                return Self.reply(["ok": false, "error": SessionAccessService.noRecord])
            }
            recorded = true
            if let pass = spentPass {
                // Told once it's recorded, so the console and the notice never say something went ahead that didn't.
                let words = AskWords(caller: caller, action: action, recipe: nil, server: server.displayName, folder: server.folderName)
                server.appendWrapper("Away pass, and nobody was online: \(words.spoken).", level: .info)
                onAwayPass?(AwayPassWords.clean(AskWords.wentAheadOnPass(words, used: pass.used, cap: pass.cap)), false)
            }
        }

        do {
            switch action {
            case .runCommand:
                guard let server, let command else { return refuse("No command was sent.") }
                return Self.reply(await sendCommand(command, tier: .askFirst, to: server, caller: caller))
            case .backupStatus:
                let server = server!
                let running = Backups.running().filter { $0.server == server.profile.name }
                var out: [String: Any] = ["writing": !running.isEmpty, "automatic": server.profile.backup.enabled]
                if let last = server.profile.backup.lastRun { out["lastBackup"] = ISO8601DateFormatter().string(from: last) }
                out["running"] = running.map { b -> [String: Any] in
                    var row: [String: Any] = ["started": ISO8601DateFormatter().string(from: b.started), "writtenBytes": b.written]
                    if let f = b.fraction { row["fraction"] = (f * 100).rounded() / 100 }
                    return row
                }
                return done(out)

            case .hostingStatus:
                let server = server!
                let s = server.packHostSettings
                let recipes = s.recipes.keys.sorted().map { key -> [String: Any] in
                    var row: [String: Any] = ["recipe": key]
                    if let elsewhere = s.recipes[key]?.elsewhere { row["elsewhere"] = elsewhere }
                    if let address = server.packAddress(recipe: key) { row["address"] = address }
                    if let served = server.servedPackSHA1(recipe: key) { row["served"] = served }
                    return row
                }
                var out: [String: Any] = ["listening": server.packHostIsListening, "address": s.address, "port": s.port,
                                          "joiningOnly": s.joiningOnly, "packCheckToken": server.packCheckTokenPath != nil, "recipes": recipes]
                if let e = server.packHostError { out["error"] = e }
                return done(out)

            case .gateCheck:
                let server = server!
                let s = server.packHostSettings
                let text = request.url?.trimmingCharacters(in: .whitespaces) ?? ""
                guard PackHosting.isFullAddress(text) else { return refuse("Give the pack's full address.") }
                guard !s.address.isEmpty, text.lowercased().hasPrefix(s.address + "/") else {
                    return done(["matches": false, "decision": "That address isn't served by \(server.profile.name), so this check can't say."])
                }
                let path = String(text.dropFirst(s.address.count))
                let routes = s.recipes.compactMap { key, hosted in
                    hosted.elsewhere == nil ? PackRoute(token: hosted.token, recipe: key, url: nil, published: hosted.published, followsProperties: false) : nil
                }
                guard let (route, _) = PackHosting.match(path: path, routes: routes) else {
                    return done(["matches": false, "decision": "Nothing is served at that address. Everyone gets 404."])
                }
                var out: [String: Any] = ["matches": true, "recipe": route.recipe, "listening": server.packHostIsListening, "joiningOnly": s.joiningOnly]
                if !server.packHostIsListening {
                    out["decision"] = "Pack serving is stopped, so nobody gets it."
                } else if !s.joiningOnly {
                    out["decision"] = "Anyone with the address gets it."
                } else if player.isEmpty || !asks {
                    out["decision"] = "Only a player on the allowlist, joining now or online, gets it. Packmule's link check gets it with the pack-check token. Everyone else gets 404."
                } else {
                    let yes = PackGate.wouldAdmit(name: player, root: server.paths.root)
                    out["player"] = player
                    out["wouldGet"] = yes
                    out["decision"] = yes ? "\(player) would get it now." : "\(player) would get 404 now."
                }
                return done(out)

            case .packAdd:
                let path = request.path ?? ""
                guard path.hasPrefix("/"), path.lowercased().hasSuffix(".zip") else { return refuse("Give the full path of a .zip file.") }
                var info = stat()
                guard lstat(path, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { return refuse("That isn't a plain file (a link or folder won't do).") }
                guard info.st_size <= 1 << 30 else { return refuse("That pack is over 1 GB.") }
                let pack = try await ResourcePacks.add(URL(fileURLWithPath: path))
                return done(["pack": pack.id, "title": pack.title, "version": pack.latest?.sha1 ?? ""])

            case .recipeSet:
                let ids = (request.packs ?? []).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
                guard !ids.isEmpty, ids.count <= 50, Set(ids).count == ids.count else { return refuse("List the packs, highest priority first, each once.") }
                let library = ResourcePacks.list()
                var entries: [PackRecipe.Entry] = []
                for id in ids {
                    guard let pack = library.first(where: { $0.id == id }), let latest = pack.latest else {
                        return refuse("There's no pack \"\(id.prefix(64))\" in the library.")
                    }
                    entries.append(PackRecipe.Entry(pack: pack.id, version: latest.sha1))
                }
                var r = ResourcePacks.loadRecipe(recipeKey)
                r.entries = entries
                ResourcePacks.saveRecipe(r)
                return done(["recipe": recipeKey, "packs": ids])

            case .recipeBuild:
                let build = try await ResourcePacks.combine(ResourcePacks.loadRecipe(recipeKey))
                return done(["recipe": recipeKey, "sha1": build.sha1, "bytes": build.size, "warnings": build.warnings])

            case .start:
                let server = server!
                server.appendWrapper("A session calling itself \(AskWords.quoted(caller)) started the server.", level: .info)
                await server.start()
                var out: [String: Any] = ["state": server.state.title]
                if !server.blockers.isEmpty { out["blockers"] = server.blockers.map(\.title) }
                return done(out)

            case .stop:
                let server = server!
                if let pid = outsidePID {
                    server.appendWrapper("A session calling itself \(AskWords.quoted(caller)) asked to stop the copy running outside GilaMonster (process \(pid)), with the owner's yes.", level: .info)
                    guard await server.stopExternalServer(by: .session(caller: caller)) else {
                        return refuse("GilaMonster didn't signal process \(pid): it was no longer the copy of \(server.profile.name) the owner was asked about, or the stop was called off. Nothing was stopped.")
                    }
                    return done(Self.stopReply(server))
                }
                server.appendWrapper("A session calling itself \(AskWords.quoted(caller)) stopped the server.", level: .info)
                server.stop(by: .session(caller: caller))
                return done(Self.stopReply(server))

            case .restart:
                let server = server!
                server.restart(reason: "Restart asked for by a session calling itself \(AskWords.quoted(caller))", by: .session(caller: caller))
                return done(Self.stopReply(server))

            case .publish:
                let server = server!
                guard let newest = ResourcePacks.history(recipeKey).first else { return refuse("\(AskWords.quoted(recipe)) has no build yet.") }
                let made = try server.publishPack(recipe: recipeKey, sha1: newest.sha1)
                return done(["recipe": recipeKey, "sha1": made.sha1, "url": made.url])

            case .handoff:
                let server = server!
                if request.byHand == true {
                    server.markHandedOff(recipe: recipeKey)
                    return done(["recipe": recipeKey, "handedOff": true])
                }
                switch await server.tellPackmule(recipe: recipeKey) {
                case let .done(text): return done(["recipe": recipeKey, "handedOff": true, "note": text])
                case let .notTold(text): return refuse(text)
                }

            case .hostingStart:
                try server!.startPackHost()
                return done(["listening": server!.packHostIsListening, "joiningOnly": server!.packHostSettings.joiningOnly])

            case .hostingStop:
                server!.stopPackHost()
                return done(["listening": false])

            case .hostingAdd:
                let server = server!
                server.hostedRecipe(recipeKey)
                var out: [String: Any] = ["recipe": recipeKey]
                if let address = server.packAddress(recipe: recipeKey) { out["address"] = address }
                return done(out)

            case .hostingRemove:
                try server!.removeHostedRecipe(recipeKey)
                return done(["recipe": recipeKey, "removed": true])
            }
        } catch {
            return refuse(error.localizedDescription)
        }
    }
}

/// An ask in its pieces (K903). The action and the server's name come from GilaMonster; the session's name and any
/// recipe are the session's own words and may hold any text, a copy of the prompt's wording included. So everything
/// that says an ask says GilaMonster's part first and the session's words last, in quotes: a session called
/// `Bot wants to stop. Server: Kids` asking to stop Hilltop is heard as "Stop Hilltop. Asked by a session calling
/// itself “Bot wants to stop. Server: Kids”", and the real name always comes before anything the session wrote.
public struct AskWords: Equatable, Sendable {
    /// "stop", "publish the newest build for": from the action, with none of the session's words.
    public let doing: String
    /// The server's name as the main window's headline shows it (K826): the owner's name for it, the server
    /// message, or the folder.
    public let server: String
    /// The recipe the session named, if any. The session's words.
    public let recipe: String?
    /// The name the session gave itself. The session's words.
    public let caller: String
    /// For a console command: the exact words, which matched an entry the owner typed on the ask-first list.
    public let command: String?
    /// The server's folder, from GilaMonster. Shown beside the name when the two differ (K826).
    public let folder: String?

    public init(doing: String, server: String, recipe: String? = nil, caller: String, command: String? = nil, folder: String? = nil) {
        self.doing = doing; self.server = server; self.recipe = recipe; self.caller = caller; self.command = command; self.folder = folder
    }

    public init(caller: String, action: SessionAction, recipe: String?, server: String, command: String? = nil, folder: String? = nil) {
        self.init(doing: action.doing, server: server, recipe: recipe, caller: caller, command: command, folder: folder)
    }

    /// The server's name as shown and spoken. A name that is empty or only spaces would show nothing and be heard as
    /// nothing, so it is called what it is (K903 review).
    public var shownServer: String {
        server.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? Self.unnamed : server
    }
    public static let unnamed = "unnamed server"
    /// A stop of a copy GilaMonster didn't start (K898): "Stop the outside copy of Made-up Server".
    public static let stopOutside = "stop the outside copy of"

    /// The folder, when it has something in it and isn't what the name already says, the way the headline's
    /// folder line works (`ServerName.folderLine`).
    public var shownFolder: String? {
        guard let folder, !folder.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, folder != server else { return nil }
        return folder
    }
    /// Said between the name and the folder: "Made-up Realms, folder survival", as the server switcher says it.
    public static let folderLead = ", folder "

    /// The server as the prompt names it: the headline's name, then its folder when that differs.
    public var place: String { shownFolder.map { shownServer + Self.folderLead + $0 } ?? shownServer }

    /// "Stop", "Publish the newest build for": the prompt's first line.
    public var heading: String { doing.prefix(1).uppercased() + doing.dropFirst() }

    /// "Stop Hilltop", "Stop Made-up Realms, folder survival": GilaMonster's part, said first everywhere, and the
    /// notification's whole title.
    public var trusted: String { "\(heading) \(place)" }

    /// The recipe, when there is one with something in it once quote marks are taken out.
    public var shownRecipe: String? {
        guard let recipe else { return nil }
        let plain = Self.unquoted(recipe)
        return plain.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : plain
    }

    /// The session's name, when it gave one with something in it once quote marks are taken out.
    public var shownCaller: String? {
        let plain = Self.unquoted(caller)
        return plain.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : plain
    }

    /// Quote marks a session's words could use to close GilaMonster's quotes early and write something after them
    /// that reads as the prompt's own (K1004): curly and low quotes, angle quotes, corner brackets, primes and the
    /// heavy ornament quotes, plus the plain double quote, which the pixel face draws much like a curly one. The plain
    /// apostrophe stays, so a name like Made-up's Bot reads as written.
    public static let quoteMarks: Set<Unicode.Scalar> = [
        "\u{22}", "\u{AB}", "\u{BB}", "\u{2BA}", "\u{2DD}", "\u{2018}", "\u{2019}", "\u{201A}", "\u{201B}", "\u{201C}", "\u{201D}",
        "\u{201E}", "\u{201F}", "\u{2032}", "\u{2033}", "\u{2035}", "\u{2036}", "\u{2039}", "\u{203A}", "\u{275B}", "\u{275C}",
        "\u{275D}", "\u{275E}", "\u{275F}", "\u{2760}", "\u{2E42}", "\u{300C}", "\u{300D}", "\u{300E}", "\u{300F}", "\u{301D}",
        "\u{301E}", "\u{301F}", "\u{FE41}", "\u{FE42}", "\u{FE43}", "\u{FE44}", "\u{FF02}", "\u{FF62}", "\u{FF63}", "\u{1F676}",
        "\u{1F677}", "\u{1F678}",
    ]

    /// The text with every quote mark in `quoteMarks` taken out.
    public static func unquoted(_ text: String) -> String {
        var plain = String.UnicodeScalarView()
        plain.append(contentsOf: text.unicodeScalars.filter { !quoteMarks.contains($0) })
        return String(plain)
    }

    /// The session's words, in curly quotes, so they read as something said and never as the prompt's own labels.
    /// Any quote marks of their own are taken out first, so they can't end the quote early (K1004).
    public static func quoted(_ text: String) -> String { "\u{201C}\(unquoted(text))\u{201D}" }
    public static let askedByLead = "Asked by a session calling itself "
    public static let noName = "Asked by a session that gave no name"

    /// The session's part, said last: any recipe, then who asked.
    public var untrusted: String {
        let asked = shownCaller.map { Self.askedByLead + Self.quoted($0) } ?? Self.noName
        return shownRecipe.map { "Recipe: \(Self.quoted($0)). \(asked)" } ?? asked
    }

    /// What VoiceOver hears, and what notices and logs say: GilaMonster's part, a stop, then the session's part. A
    /// console command is said between them.
    public var spoken: String { command.map { "\(trusted). Command: \($0). \(untrusted)" } ?? "\(trusted). \(untrusted)" }

    /// The Allow for Today notice: the same order, so the session's name never comes before the server's.
    public static func wentAhead(_ words: AskWords, family: String) -> String {
        "Went ahead without asking: \(words.spoken). You allowed \(family) for today."
    }

    /// The away pass notice, in the same order.
    public static func wentAheadOnPass(_ words: AskWords, used: Int, cap: Int) -> String {
        "Went ahead without asking: \(words.spoken). Your away pass has used \(used) of \(cap) action\(cap == 1 ? "" : "s")."
    }
}
