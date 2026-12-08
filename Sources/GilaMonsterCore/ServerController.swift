import Foundation
import Observation

public struct RestartPlan: Equatable, Sendable {
    public var at: Date?
    public var whenEmpty = false
    public var reason: String
    public var warned: Set<Int> = []
    public init(at: Date? = nil, whenEmpty: Bool = false, reason: String) {
        self.at = at; self.whenEmpty = whenEmpty; self.reason = reason
    }
}

public struct ReadinessRow: Identifiable, Equatable, Sendable {
    public var id: String { plugin }
    public let plugin: String
    public let verdict: Compatibility.Verdict?
    public let detail: String
}

/// One server: its process, settings and everything that happens to it. All state lives on the main actor.
@MainActor @Observable
public final class ServerController: Identifiable {
    @ObservationIgnored var accessApplying = false
    /// Only tests turn this on, because bots can't join an online-mode server.
    @ObservationIgnored var accessAllowsOffline = false
    /// The plugin links page, when it's being served. Sessions live here and nowhere else.
    @ObservationIgnored var linksTidying: Task<Void, Never>?
    public internal(set) var linksWeb: LinksWeb?
    public internal(set) var linksListener: LinksListener?
    public var linksPageError: String?
    /// Plugin commands in the shared format, for servers GilaMonster started. Off unless the module is on.
    @ObservationIgnored public private(set) lazy var commands = PluginCommandRunner(
        isEnabled: { Modules.shared.isOn(.pluginCommands) },
        send: { [weak self] line in self?.sendPluginCommand(line) ?? false })
    @ObservationIgnored var mapAccessCache: [String: (date: Date, task: Task<MapAccess, Never>)] = [:]
    @ObservationIgnored var mapCheckRunning = false
    /// The last reason someone was shown no maps, for the app to explain.
    public internal(set) var mapAccessNote: String?
    public nonisolated let id: UUID
    public private(set) var paths: ServerPaths
    public var profile: ServerProfile { didSet { if profile != oldValue { saveProfile() } } }

    // What a connection check found belongs to the state it was run in. A start or stop clears it, so the
    // Overview's Needs you never repeats an old answer; the connections card checks again.
    public private(set) var state: ServerState = .stopped { didSet { if state != oldValue { connectionProblems = [] } } }
    /// For offline checks only: puts a made-up server that never started in a state, so a refusal that depends on it
    /// can be tested without a server process. Internal, so the app can't reach it.
    func setStateForChecks(_ s: ServerState) { state = s }
    public private(set) var startedAt: Date?
    public private(set) var players: Set<String> = []
    /// Who is connected, from the server's own login and disconnect lines. Plugins that hide or rewrite the join
    /// message (vanish, custom welcomes) don't touch these, so Allow for today counts them too (K721 review).
    public internal(set) var connected: Set<String> = []
    public private(set) var metrics: ProcessMetrics?
    public private(set) var console: [ConsoleLine] = []
    public private(set) var issues: [IssueRecord] = []
    public private(set) var plugins: [InstalledPlugin] = []
    public private(set) var records: [String: PluginRecord] = [:]
    public private(set) var pending: [PendingChange] = []
    public private(set) var backups: [BackupRecord] = []
    public private(set) var configs: [ConfigFile] = []
    public private(set) var worlds: [WorldEntry] = []
    /// The server's name as its server message gives it, or nil when the message isn't usable as one (K824).
    public private(set) var messageName: String?
    public private(set) var worldOperation: WorldOperation?
    /// An upgrade you haven't yet decided to keep or roll back.
    public private(set) var activeUpgrade: UpgradeRecord?
    public private(set) var shelved: [ShelvedUpgrade] = []

    public internal(set) var knownPlayers: [PlayerInfo] = []
    public internal(set) var playerHistory: [PlayerSession] = []
    public internal(set) var mergeSuggestions: [MergeSuggestion] = []
    public internal(set) var cleanupItems: [CleanupItem] = []
    public internal(set) var cleanupBatches: [CleanupBatch] = []
    public internal(set) var tps: TPSReading?
    public internal(set) var mspt: Double?
    public internal(set) var timeline: [ServerEvent] = []
    public internal(set) var metricHistory: [MetricSample] = []
    public internal(set) var sizeHistory: [DailySizes] = []
    public internal(set) var playerStats: [PlayerStats] = []
    public internal(set) var playerActivity: [PlayerActivity] = []
    public internal(set) var drillRunning = false
    /// The throwaway server a backup drill has booted, while it's up (K813).
    var drillChild: ServerController?
    var lastTPSRequest = Date.distantPast
    var lastSizeCheck = Date.distantPast
    var lagging = false
    public internal(set) var failedJoins: [FailedJoin] = []
    var awaitingMSPT = 0
    var bucket = MetricBucket()
    var gcReadOffset: UInt64 = 0
    public internal(set) var diskWarning: String?
    #if DEBUG
    /// On once a debug snapshot has put made-up banners here, so the disk and process checks leave them alone.
    var previewingBanners = false
    #endif
    public internal(set) var connectResult: ConnectResult?
    public internal(set) var trialPhase: TrialPhase?
    public internal(set) var trialReport: TrialReport?
    public internal(set) var trialChange: TrialChange?
    public internal(set) var trialController: ServerController?
    var trialFolder: URL?
    /// This controller runs a throwaway copy: no restore points, schedules or snapshots.
    public internal(set) var isTrialCopy = false
    var isTrialFast = false
    var awaitingTPS = false
    var playSeconds: [String: TimeInterval] = [:]
    var playerUUIDs: [String: String] = [:]
    private var lastTick: Date?
    private var tickCount = 0
    public private(set) var restartPlan: RestartPlan?
    public private(set) var softwareUpdate: SoftwareBuild?
    /// "Service: summary" for each connection whose last check needs a look or failed. Set by the connections card's
    /// checks; empty until one has run. Shown in the Overview's Needs you.
    public var connectionProblems: [String] = []
    /// One sentence when a drive this server backs up to is near its cap or nearly out of room. See refreshDriveWarning().
    public private(set) var backupDriveWarning: String?
    public private(set) var launchedCommand: [String]?
    public var nextScheduledRestart: Date?

    public var blockers: [Blocker] = []
    /// Set by the app, to tell you about something you'd otherwise only see with GilaMonster open in front of you.
    public var onAlert: (@MainActor (_ title: String, _ detail: String) -> Void)?
    /// The most recent ones, so tests and the app can both see what's been raised.
    public private(set) var recentAlerts: [String] = []
    public private(set) var activity: String?
    public private(set) var activityProgress: Double?
    public var notice: String?
    /// When the last player left, while running. For smart backups.
    var emptySince: Date?
    /// What smart backups decided at the last tick, in words, for the Backups page.
    public internal(set) var backupPlan: String?
    /// Where the last backup went, and why any earlier storage target was passed over.
    public internal(set) var lastBackupWhere: String?
    /// After an automatic backup fails, the next try waits until this, so a full disk isn't hit every few seconds.
    var backupRetryAfter: Date?
    public private(set) var checkingPlugins = false

    /// Picks which Java runs a server. The app replaces this list on demand.
    public var runtimes: [JavaRuntime] = []

    var process: ServerProcess?
    /// A copy of this server GilaMonster didn't start, or why that couldn't be ruled out (K898). Read-only: finding
    /// one never stops it.
    public private(set) var outsideCopy: OutsideCopy.Finding = .none
    /// The copy as it was seen, for the fresh check straight before it's signalled (security review M2).
    public private(set) var outsideSeen: OutsideCopy.Facts?
    /// Whether the external copy is one GilaMonster itself started and left running: its pid file names that very
    /// process, which started before the file was written. Only such a copy is stopped on quit; any other outside
    /// copy is left alone and named as staying (security review H1).
    public private(set) var leftOverByGilaMonster = false
    /// A server GilaMonster's own pid file left behind, running. Quit offers to stop these, and only these.
    public var isLeftOver: Bool {
        if case .external = state { leftOverByGilaMonster } else { false }
    }
    /// The servers every quit path stops alongside the live ones (the Quit alert, a signal, a shutdown or log out):
    /// left-overs only. A copy running outside GilaMonster is never among them (security review H1).
    public static func leftOvers(_ servers: [ServerController]) -> [ServerController] { servers.filter(\.isLeftOver) }
    /// Copies running outside GilaMonster that it didn't start. Quitting leaves them alone and says so.
    public static func outsideCopies(_ servers: [ServerController]) -> [ServerController] {
        servers.filter { if case .external = $0.state { !$0.isLeftOver } else { false } }
    }
    var packHost: PackHost?
    public internal(set) var packHostError: String?
    private let sampler = MetricsSampler()
    private let analyzer = IssueAnalyzer()
    private var lineBuffer: [String] = []
    private var flushScheduled = false
    private var nextLineID = 0
    private var expectingStop = false
    /// From this run's own log (K692): it ran its own shutdown, and whether anything said it crashed.
    private var sawShutdown = false
    private var sawCrash = false
    private var restartAfterStop = false
    /// The stop that's under way, as it was written to the stop file (K798). Nil when GilaMonster hasn't asked.
    private var stopAsk: StopRecord?
    /// What the stop needed beyond asking, for the exit's line: Java asked to shut down, or the process killed.
    private var stopNote: String?
    /// The newest line of this server's stop file: what last stopped it, and how it exited.
    public internal(set) var lastStop: StopRecord?
    private var crashTimes: [Date] = []
    private var stopDeadline: Task<Void, Never>?
    private var waiters: [(needles: [String], exact: Bool, resume: (String?) -> Void)] = []
    private var ticker: Task<Void, Never>?
    private var backingUp = false
    /// GilaMonster's pause of saving now in progress on this server, shared by overlapping copies (K923).
    var savingGroup: SavingGroup?
    /// The shared save-pause lock while one of this server's pauses holds it (K943), and what it's held for: a
    /// SavingGroup, or a SavingRecheck while save-on is still unconfirmed. One fd per server: a second one would see
    /// this one's hold as busy.
    var pauseLock: SavePauseLock.Held?
    var pauseLockOwner: AnyObject?
    var pauseRecheck: Task<Void, Never>?
    /// GilaMonster's own stop holds the lock as `stop` until Java exits (K943).
    var stopLock: SavePauseLock.Held?
    /// A copy waiting for the other backup tool, for the page (K943). Nil when none is.
    public internal(set) var copyWait: CopyWait?
    var copyWaitCancels = 0
    /// A stop waiting for the other backup tool's copy to finish (K943). Nil when none is.
    public internal(set) var stopWait: StopWait?
    var stopWaitTask: Task<Void, Never>?
    /// How the last stop wait ended, for VoiceOver to say (K943 review).
    public internal(set) var stopWaitEnd: StopWaitEnd? {
        didSet { if let stopWaitEnd { Self.stopWaitEnded?(stopWaitEnd) } }
    }
    /// Set by the app to have each end said by VoiceOver, whether or not the server's window is open.
    public static var stopWaitEnded: (@MainActor (StopWaitEnd) -> Void)?
    /// The automatic backup the ticker started. The ticker doesn't wait for it (K943), so it can wait its turn.
    var autoBackup: Task<Void, Never>?
    private var startedStopWhileStarting = false
    private var sleepAssertion: NSObjectProtocol?
    private var pendingRestorePoint: BackupRecord?
    /// For each queued plugin install the restart check passed, the jar it read as that plugin's: its name and sha1.
    /// Apply archives `replaces` only when it's that name, and the file it moved holds those bytes (K919, K1003).
    var vettedReplaces: [UUID: VettedJar] = [:]
    /// For the checks only: called before each move in or out of the plugins folder, so a check can make one fail, or
    /// change a file just before it moves, in its own temp folder. Nothing sets it outside them (K1003).
    var pluginMoveFault: ((_ from: URL, _ to: URL) throws -> Void)?

    public static let consoleLimit = 5000
    /// Only turned off by tests that run a stand-in jar rather than Minecraft.
    var requiresEULA: Bool = {
        #if DEBUG
        // Debug builds only, for looking at the interface with a stand-in jar. Never in a release build.
        return ProcessInfo.processInfo.environment["GILAMONSTER_STANDIN_JAR"] == nil
        #else
        return true
        #endif
    }()

    public init(root: URL, profile: ServerProfile) {
        self.id = profile.id
        self.paths = ServerPaths(root: root)
        // A server named before K824 keeps that name: it was the owner's label, so it becomes their name for it.
        // Nothing is written here. Opening a server never changes its files, and the next save carries this along.
        var settled = profile
        if !settled.customNameSettled {
            if settled.customName == nil, !settled.isLab, settled.name != root.lastPathComponent { settled.customName = settled.name }
            settled.customNameSettled = true
        }
        self.profile = settled
        load()
    }

    /// Opens a folder that's already managed by GilaMonster.
    public static func open(root: URL) -> ServerController? {
        let paths = ServerPaths(root: root)
        guard let profile = readProfile(root: root) else { return nil }
        let controller = ServerController(root: root, profile: profile)
        // An unreadable settings file is set aside, so without this the server would just look reset.
        let saved = ServerPaths(root: root).profile
        if FileOps.exists(saved.appendingPathExtension("corrupt")), !FileOps.exists(saved) {
            controller.notice = "This server's GilaMonster settings couldn't be read, so they're back to their defaults. The old file was kept as server.json.corrupt in its .gilamonster folder."
        }
        // The Lab is disposable, so it skips restore points, schedules and analytics.
        controller.isTrialCopy = LabFiles.isLab(root: root, profile: profile)
            // A copy GilaMonster made and marked, opened again from disk, gets every copy check (K1009 third review).
            || TrialCopies.markedFolder(holding: root) != nil || DrillCopies.isMarkedCopy(root)
            || DrillCopies.isMarkedCopy(root.deletingLastPathComponent())
        // A backup cut short by a quit or crash leaves its partial file; clear it before anything counts space.
        controller.sweepLeftoverPartials()
        return controller
    }

    static func readProfile(root: URL) -> ServerProfile? {
        let paths = ServerPaths(root: root)
        guard FileOps.exists(paths.profile) else { return nil }
        return JSONStore.load(paths.profile, defaults: ServerProfile())
    }

    /// The Lab can't be removed or renamed.
    public var isLab: Bool { LabFiles.isLab(root: paths.root, profile: profile) }

    /// Starts managing an existing folder. Only `.gilamonster` is written; the server is left as it was.
    public static func adopt(root: URL, name: String?) async throws -> ServerController {
        if let existing = open(root: root) { return existing }
        guard FileOps.isDirectory(root) else { throw AppError("That folder doesn't exist.") }
        var profile = ServerProfile()
        profile.name = name?.isEmpty == false ? name! : root.lastPathComponent
        let detected = await ServerDetector.detect(root)
        profile.software = detected.software
        if let launch = detected.launch { profile.launch = launch }
        profile.launch.maxMemoryMB = min(profile.launch.maxMemoryMB, SystemInfo.memoryMB * 3 / 4)
        profile.launch.minMemoryMB = min(profile.launch.minMemoryMB, profile.launch.maxMemoryMB)
        let controller = ServerController(root: root, profile: profile)
        controller.saveProfile()
        controller.notice = detected.notes.isEmpty ? nil : detected.notes.joined(separator: " ")
        // Past problems are worth knowing about straight away.
        controller.scanLatestLog()
        return controller
    }

    private func load() {
        records = JSONStore.load(paths.pluginRecords, defaults: [:])
        pending = JSONStore.load(paths.pending, defaults: [])
        // Read directly: the merge in JSONStore.load needs a default value, and "no upgrade" isn't one.
        activeUpgrade = (try? Data(contentsOf: paths.activeUpgrade)).flatMap { try? JSONStore.decoder.decode(UpgradeRecord.self, from: $0) }
        shelved = JSONStore.load(paths.shelved, defaults: [])
        let saved: [IssueRecord] = JSONStore.load(paths.issues, defaults: [])
        // Rules improve between versions, so an issue saved as uncategorized gets another look.
        saved.forEach { issue in
            if !issue.isKnown, issue.status == .open, analyzer.ruleMatches(issue.sample) {
                analyzer.ingest(issue.sample, at: issue.lastSeen)
            } else {
                analyzer.restore(issue)
            }
        }
        analyzer.markClean()
        issues = analyzer.sorted
        // No scans, backup folder, ticker, schedules or update checks: each of those can change the server.
        guard !AdvisorTrial.isOn else { return }
        refreshConfigs()
        // Wait for a servers folder to be chosen before putting anything in it.
        if !AppPaths.needsServersFolderChoice { pinBackupFolder() }
        refreshBackups()
        nextScheduledRestart = profile.restart.enabled ? profile.restart.next(after: Date()) : nil
        Task {
            await refreshPlugins()
            await detectExternalServer()
            runtimes = await JavaManager.discover()
        }
        startTicker()
    }

    private func saveProfile() { try? JSONStore.save(profile, to: paths.profile) }
    private func savePending() { try? JSONStore.save(pending, to: paths.pending) }
    private func saveRecords() { try? JSONStore.save(records, to: paths.pluginRecords) }

    func setActivity(_ text: String?, progress: Double? = nil) {
        activity = text
        activityProgress = progress
    }

    // MARK: Players, from the console or the management server

    func playerJoined(_ name: String) {
        players.insert(name)
        playSeconds[name] = 0
    }

    func playerLeft(_ name: String) {
        guard players.contains(name) else { return }
        players.remove(name)
        playSeconds[name] = nil
        // The server writes their data as they leave, so this catches their final state.
        if profile.playerSnapshots.enabled, Modules.shared.isOn(.players), !isTrialCopy {
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(3))
                self?.takeAutomaticSnapshot(name: name, trigger: "left")
            }
        }
    }

    // MARK: Management server (K160)

    @ObservationIgnored var management: ManagementLink?
    /// Where the player list comes from right now, for the Overview.
    public var playerSource: String { management == nil ? "the console" : "the management server" }

    func connectManagement() {
        guard profile.useManagementProtocol, management == nil,
              let text = try? String(contentsOf: paths.properties, encoding: .utf8),
              let endpoint = ManagementEndpoint.from(properties: text) else { return }
        let link = ManagementLink(endpoint)
        link.onEvent = { [weak self] event in
            Task { @MainActor in
                switch event {
                case .joined(let p): self?.playerJoined(p.name)
                case .left(let p): self?.playerLeft(p.name)
                }
            }
        }
        link.onClose = { [weak self] in Task { @MainActor in if self?.management === link { self?.management = nil } } }
        link.open()
        Task { [weak self] in
            guard let list = ManagementText.players(await link.call("minecraft:players")) else {
                link.close()
                await MainActor.run { self?.appendWrapper("The management server didn't answer, so players are read from the console.", level: .warn) }
                return
            }
            await MainActor.run {
                guard let self, self.state == .running else { link.close(); return }
                self.management = link
                let now = Set(list.map(\.name))
                for name in self.players.subtracting(now) { self.players.remove(name); self.playSeconds[name] = nil }
                for name in now.subtracting(self.players) { self.playerJoined(name) }
                self.appendWrapper("Players are read from the management server.", level: .info)
            }
        }
    }

    func closeManagement() {
        management?.close()
        management = nil
    }

    /// Turns the management server on for this Mac only, on a free port. Takes effect at the next start.
    public func enableManagementProtocol() throws {
        let text = (try? String(contentsOf: paths.properties, encoding: .utf8)) ?? ""
        var port = 0
        for candidate in (41000...41999).shuffled() where !SystemInfo.isPortBusy(candidate) { port = candidate; break }
        guard port > 0 else { throw AppError("No free port was found for the management server.") }
        let updated = ManagementEndpoint.enabling(text, port: port)
        if state.canStart { try FileOps.writeAtomic(updated, to: paths.properties) }
        else { try ConfigStage(paths: paths).stage("server.properties", text: updated) }
        profile.useManagementProtocol = true
        saveProfile()
    }

    // MARK: Busy

    /// A long operation that needs this server stopped: starting, applying changes, renaming, merging, restoring.
    /// It's set before the operation's first wait, so nothing else can start the server or change its files
    /// while it runs (the K158 audit: a second Start, or Start during a rename's restore point, ran two servers
    /// or renamed worlds under a running one).
    public private(set) var busyWith: String?

    /// Whether Start can be pressed now.
    public var canStartNow: Bool { state.canStart && process == nil && busyWith == nil }

    /// Takes the busy mark, or refuses if another long operation holds it.
    func beginBusy(_ what: String) throws {
        if let other = busyWith { throw AppError("\(other) is still in progress. Try again when it's done.") }
        busyWith = what
    }

    func endBusy() { busyWith = nil }

    // MARK: Rename

    /// Renames the server. Moving the folder is optional, and only possible while it's stopped.
    public func rename(to name: String, moveFolderTo folderName: String?) throws -> URL? {
        let clean = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !isLab else { throw AppError("The Lab keeps its name, so GilaMonster can always find it.") }
        guard !clean.isEmpty else { throw AppError("The name can't be empty.") }
        let moved = try moveFolder(to: folderName)
        profile.name = clean
        // A name the owner typed is theirs, and it's what the headline shows from now on (K824).
        profile.customName = clean
        moveBackupFolderForRename()
        return moved
    }

    /// Moves the server's folder, leaving its name alone. Only possible while it's stopped.
    @discardableResult
    public func moveFolder(to folderName: String?) throws -> URL? {
        guard let folderName, folderName != paths.root.lastPathComponent else { return nil }
        guard !isLab else { throw AppError("The Lab keeps its folder, so GilaMonster can always find it.") }
        guard !state.isLive else { throw AppError("Stop the server before renaming its folder.") }
        guard !folderName.isEmpty, !folderName.contains("/"), !folderName.hasPrefix(".") else {
            throw AppError("That isn't a usable folder name.")
        }
        let target = paths.root.deletingLastPathComponent().appendingPathComponent(folderName, isDirectory: true)
        guard !FileOps.exists(target) else { throw AppError("A folder called \(folderName) already exists there.") }
        try FileManager.default.moveItem(at: paths.root, to: target)
        paths = ServerPaths(root: target)
        // Saved now, so the folder's new name is never mistaken for an old label at the next launch.
        saveProfile()
        return target
    }

    // MARK: The name shown (K824)

    public var folderName: String { paths.root.lastPathComponent }

    /// What GilaMonster calls this server on screen, aloud and in notifications: the owner's name for it, then the
    /// server message, then the folder. The Lab and test copies keep the names GilaMonster gave them.
    public var displayName: String {
        profile.isLab ? profile.name : ServerName.resolve(custom: profile.customName, message: messageName, folder: folderName)
    }

    /// What the name would be without the owner's own: the server message when it's usable, or the folder.
    public var automaticName: String { ServerName.resolve(custom: nil, message: messageName, folder: folderName) }

    /// Drops the owner's name, so the server message names the server again. Only GilaMonster's own settings change.
    public func resetDisplayName() {
        guard !profile.isLab else { return }
        profile.customName = nil
        saveProfile()
    }

    /// The Overview's headline, and the same sentence with the state for VoiceOver.
    public var headline: String { NeedsYou.sentence(name: displayName, state: state, players: players.count) }
    public var headlineSpoken: String { "\(headline) State: \(state.title)." }
    /// The folder's name for the small line under the headline, when the headline shows something else.
    public var folderLine: String? { ServerName.folderLine(display: displayName, folder: folderName) }

    /// Reads the name from the server message again. Only the motd line of server.properties is kept.
    func refreshMessageName() {
        let fresh = ServerName.fromServerMessage(properties: paths.properties)
        if fresh != messageName { messageName = fresh }
    }

    // MARK: Lifecycle

    public var javaRequirement: Int {
        profile.software.requiredJava ?? profile.software.gameVersion.map(JavaRequirement.estimated) ?? 8
    }

    /// The Java that would be used for the next start.
    public func resolvedJava() -> JavaRuntime? {
        if let path = profile.launch.javaPath {
            return runtimes.first { $0.path == path } ?? JavaRuntime(path: path, version: "?", major: 0, vendor: nil, managed: false)
        }
        return JavaManager.best(for: javaRequirement, in: runtimes)
    }

    /// Says something once, not on every tick, for as long as it stays the same.
    public func raiseAlert(_ title: String, _ detail: String) {
        guard !isTrialCopy else { return }
        recentAlerts = Array((recentAlerts + [title]).suffix(20))
        onAlert?(title, detail)
    }

    public var serverPort: Int {
        let text = try? String(contentsOf: paths.properties, encoding: .utf8)
        return text.flatMap { PropertiesDocument($0).value("server-port") }.flatMap(Int.init) ?? 25565
    }

    /// The ports a second copy would collide on: the game port, and the remote console's when it's on.
    public var serverPorts: [Int] {
        let doc = PropertiesDocument((try? String(contentsOf: paths.properties, encoding: .utf8)) ?? "")
        var ports = [doc.value("server-port").flatMap(Int.init) ?? 25565]
        if doc.value("enable-rcon")?.trimmingCharacters(in: .whitespaces).lowercased() == "true" {
            let rcon = doc.value("rcon.port").flatMap(Int.init) ?? 25575
            if !ports.contains(rcon) { ports.append(rcon) }
        }
        return ports
    }

    /// Looks for a copy of this server running outside GilaMonster. Nothing to find while GilaMonster runs its own.
    /// `ports` false is the five-second look, which binds nothing (security review L7); Start's checks pass true.
    func findOutsideCopy(ports: Bool = true) -> OutsideCopy.Finding {
        guard process == nil else { return .none }
        return OutsideCopy.find(root: paths.root, jarName: profile.software.jarName, ports: ports ? serverPorts : [], own: nil)
    }

    public func preflight() async -> [Blocker] {
        var out: [Blocker] = []
        // A second copy on the same folder and ports would fight the first over the worlds (K898). Unsure is a no.
        let outside = findOutsideCopy()
        if let words = OutsideCopy.refusal(outside, server: displayName) {
            let kind: Blocker.Kind = if case let .portHeld(port) = outside { .portBusy(port) } else { .alreadyRunning }
            out.append(Blocker(kind: kind, title: words.title, detail: words.detail))
        }
        let jar = paths.root.appendingPathComponent(profile.software.jarName)
        let swapPending = pending.contains { if case .software = $0.kind { true } else { false } }
        if !swapPending, profile.software.jarName.isEmpty || !FileOps.exists(jar) {
            out.append(Blocker(kind: .noJar, title: "No server jar", detail: "Download one on the Software page."))
        }
        if !swapPending, let named = ServerDetector.versionInJarName(profile.software.jarName),
           !profile.software.mcVersion.isEmpty, named != profile.software.mcVersion {
            // Starting a newer jar would silently upgrade the world again.
            out.append(Blocker(kind: .noJar, title: "The jar doesn't match this world", detail: "\(profile.software.jarName) is for Minecraft \(named), but this server is on \(profile.software.mcVersion). Choose the matching jar on the Software page."))
        }
        // Observed: with level.dat gone the server starts anyway and writes new world data, losing the seed.
        let propsText = (try? String(contentsOf: paths.properties, encoding: .utf8)) ?? ""
        let level = PropertiesDocument(propsText).value("level-name").flatMap { $0.isEmpty ? nil : $0 } ?? "world"
        let world = paths.root.appendingPathComponent(level)
        if profile.software.flavor != .folia, !FileOps.exists(world.appendingPathComponent("level.dat")),
           FileOps.isDirectory(world.appendingPathComponent("region")) || FileOps.isDirectory(world.appendingPathComponent("dimensions")) {
            out.append(Blocker(kind: .worldData, title: "The main world is missing level.dat", detail: "Starting now would create new world data, losing its seed and settings. Restore a backup first."))
        }
        if requiresEULA, !EULA.isAccepted(paths) {
            out.append(Blocker(kind: .eula, title: "Accept the Minecraft EULA", detail: "Minecraft servers can't run until their owner accepts Mojang's End User License Agreement."))
        }
        if runtimes.isEmpty { runtimes = await JavaManager.discover() }
        let needed = javaRequirement
        if let java = resolvedJava() {
            if java.major > 0, java.major < needed {
                out.append(Blocker(kind: .java(required: needed), title: "Minecraft \(profile.software.mcVersion) needs Java \(needed)", detail: "This server is set to use Java \(java.major)."))
            }
            if !FileManager.default.isExecutableFile(atPath: java.path) {
                out.append(Blocker(kind: .java(required: needed), title: "That Java can't be found", detail: java.path))
            }
        } else {
            out.append(Blocker(kind: .java(required: needed), title: "Java \(needed) is needed", detail: "No suitable Java was found on this Mac. GilaMonster can download one."))
        }
        if outside != .portHeld(serverPort), SystemInfo.isPortBusy(serverPort) {
            out.append(Blocker(kind: .portBusy(serverPort), title: "Port \(serverPort) is in use", detail: "Another program is using it. Stop it, or change server-port in server.properties."))
        }
        if profile.launch.minMemoryMB > profile.launch.maxMemoryMB {
            out.append(Blocker(kind: .other, title: "Memory settings conflict", detail: "Minimum memory is above maximum."))
        }
        if let stranded = await pluginArchiveBlocker() { out.append(stranded) }
        return out
    }

    public func start() async {
        guard !AppMode.isSnapshot else { return }
        guard !AdvisorTrial.isOn else { return }
        guard canStartNow else {
            // A copy already seen running outside: said plainly, so a Start from a menu isn't a silent no (K898).
            if case .external = state, process == nil, busyWith == nil, let words = OutsideCopy.refusal(outsideCopy, server: displayName) {
                blockers = [Blocker(kind: .alreadyRunning, title: words.title, detail: words.detail)]
            }
            return
        }
        busyWith = "Starting"   // before the first wait, so a second Start can't slip in
        defer { endBusy() }
        await detectExternalServer()
        guard state.canStart else {
            // Said plainly, so a Start from a session or a menu isn't a silent no (K898).
            if case .external = state, let words = OutsideCopy.refusal(outsideCopy, server: displayName) {
                blockers = [Blocker(kind: .alreadyRunning, title: words.title, detail: words.detail)]
            }
            return
        }
        blockers = await preflight()
        guard blockers.isEmpty else { return }
        await applyPendingHoldingBusy()
        // A plugin that was there before the changes and is now only in the archive stops Start (K1006).
        if let stranded = await pluginArchiveBlocker() {
            blockers = [stranded]
            return
        }
        // A copy of a server never starts with a plugin that reaches outside or shares the real server's database,
        // however it was started (K1009). This runs after the waiting changes, so nothing can turn one on after it.
        if let refused = await copyStartBlocker() {
            blockers = [refused]
            return
        }
        startPackHostIfWanted()
        launch()
    }

    private func launch() {
        guard !AppMode.isSnapshot else { return }
        guard state.canStart, process == nil else { return }
        // GilaMonster is quitting: a throwaway copy that hasn't started yet doesn't start (K813).
        guard !(isTrialCopy && DrillCopies.isClosing) else { return }
        guard let java = resolvedJava() else { return }
        let arguments = LaunchCommand.arguments(profile.launch, software: profile.software, javaMajor: java.major)
        try? FileOps.ensureDir(paths.meta)
        gcReadOffset = 0
        let child = ServerProcess(java: java.path, arguments: arguments, directory: paths.root, copy: isTrialCopy && !isLab)
        child.onLine = { [weak self] line in
            Task { @MainActor in self?.bufferLine(line) }
        }
        child.onExit = { [weak self] code in
            Task { @MainActor in self?.handleExit(code) }
        }
        do {
            try child.start()
        } catch {
            state = .crashed(code: -1)
            appendWrapper("Couldn't start Java: \(error.localizedDescription)", level: .error)
            return
        }
        process = child
        launchedCommand = arguments
        startedAt = Date()
        players = []
        connected = []
        expectingStop = false
        stopAsk = nil
        stopNote = nil
        sawShutdown = false
        sawCrash = false
        state = .starting
        recordEvent(.start, "Started \(profile.software.label)")
        try? JSONStore.save(child.pid, to: paths.pid)
        appendWrapper("Starting \(profile.software.label) with Java \(java.major > 0 ? String(java.major) : java.path)…", level: .info)
        if profile.launch.keepAwake {
            sleepAssertion = ProcessInfo.processInfo.beginActivity(options: [.idleSystemSleepDisabled, .suddenTerminationDisabled], reason: "Minecraft server running")
        }
    }

    /// Writes that a stop was asked for, and by what, to the server's stop file before anything is sent (K798).
    private func noteStopAsked(_ source: StopSource, note: String? = nil) {
        let record = StopRecord.asked(source, restart: restartAfterStop, note: note)
        stopAsk = record
        lastStop = record
        StopLog.append(record, to: StopLog.file(paths))
    }

    /// Stops the server with a save. `source` is who or what asked, and goes in the server's stop file. While another
    /// backup tool's copy holds the save-pause lock, the stop waits for it, shown on the page, up to the source's time
    /// limit (K943). When the lock is free it's taken as `stop` and the stop is sent at once.
    public func stop(by source: StopSource) {
        guard state == .running || state == .starting, let process else { return }
        if stopWait != nil { noteStopWhileWaiting(source); return }
        switch checkStopLock() {
        case .go(let note):
            sendStop(source, note: note)
        case .wait(let who):
            stopWaitTask?.cancel()
            let id = startStopWait(source, holder: who)
            stopWaitTask = Task { @MainActor [weak self] in
                guard let self else { return }
                let turn = await self.waitForStopTurn(id) { [weak self] in
                    guard let self else { return false }
                    return self.process === process && (self.state == .running || self.state == .starting)
                }
                self.stopWaitTask = nil
                if case .go(let finalSource, let note) = turn, self.process === process, self.state == .running || self.state == .starting {
                    self.sendStop(finalSource, note: note)
                }
            }
        }
    }

    /// The stop itself. The deadlines start here, once `stop` is sent, never while waiting for a copy.
    private func sendStop(_ source: StopSource, note: String?) {
        guard state == .running || state == .starting, let process else { return }
        stopWait = nil
        stopWaitTask?.cancel()
        stopWaitTask = nil
        noteStopAsked(source, note: note)
        expectingStop = true
        startedStopWhileStarting = state == .starting
        state = .stopping
        restartPlan = nil
        // Observed: while starting, the server isn't reading its console yet, so `stop` would sit unread.
        if state == .stopping, startedStopWhileStarting { process.terminate() } else { process.send("stop") }
        stopDeadline?.cancel()
        stopDeadline = Task { [weak self] in
            // Big worlds can take a while to save, so escalate gently.
            try? await Task.sleep(for: .seconds(120))
            guard !Task.isCancelled, let self else { return }
            self.appendWrapper("The server hasn't stopped after 2 minutes. Asking Java to shut down.", level: .warn)
            self.stopNote = "Java was asked to shut down after 2 minutes"
            self.process?.terminate()
            try? await Task.sleep(for: .seconds(45))
            guard !Task.isCancelled else { return }
            self.appendWrapper("Still running. Forcing it to stop; unsaved data may be lost.", level: .error)
            self.stopNote = "GilaMonster forced it to stop after it didn't shut down"
            self.process?.kill()
        }
    }

    /// Stops the server immediately, without waiting for a clean save. Never held by the save-pause lock (K943), but
    /// says so when it cuts another tool's copy short.
    public func forceStop(by source: StopSource) {
        guard process != nil else { return }
        stopWait = nil
        stopWaitTask?.cancel()
        stopWaitTask = nil
        var note = "Forced, without waiting for a save"
        if case .wait(let who) = checkStopLock() {
            appendWrapper("Force Stop cut short \(who.who)'s copy of the worlds. That copy may be incomplete.", level: .warn)
            note += ". It cut short \(who.who)'s copy of the worlds"
        }
        noteStopAsked(source, note: note)
        expectingStop = true
        process?.kill()
    }

    func cancelRestartAfterStop() { restartAfterStop = false }

    public func restart(reason: String = "Restart", by source: StopSource) {
        guard state == .running || state == .starting else { return }
        appendWrapper("\(reason): restarting.", level: .info)
        restartAfterStop = true
        stop(by: source)
    }

    private func handleExit(_ code: Int32) {
        flushLines()
        closeManagement()
        // Observed: a broken config makes the server quit with code 0. Giving up isn't a clean stop.
        let failedToStart = state == .starting && !expectingStop
        stopDeadline?.cancel()
        stopDeadline = nil
        // A stop still waiting for another tool's copy: the server went by itself, and VoiceOver is told so.
        if stopWait != nil { stopWaitEnd = StopWaitEnd(words: "\(displayName) stopped by itself, so there's nothing left to wait for.") }
        stopWait = nil
        stopWaitTask?.cancel()
        stopWaitTask = nil
        // The stop's hold ends with the process (K943). A pause's is let go by the pause, which sees the server gone.
        stopLock?.release()
        stopLock = nil
        process = nil
        metrics = nil
        startedAt = nil
        players = []
        connected = []
        launchedCommand = nil
        if let sleepAssertion { ProcessInfo.processInfo.endActivity(sleepAssertion) }
        sleepAssertion = nil
        try? FileManager.default.removeItem(at: paths.pid)
        finishWaiters()
        persistIssues()
        Task { await refreshPluginsAndConfigs() }

        // Exit code 0 is a clean stop, even when someone typed /stop in the game. So is a shutdown the server ran itself
        // after a stop or SIGTERM from outside (code 143), with no crash in its log (K692): restarting it would undo
        // a stop someone meant, and leave a server GilaMonster later orphans.
        let stoppedElsewhere = !expectingStop && code != 0 && ShutdownSignals.stoppedItself(sawShutdown: sawShutdown, sawCrash: sawCrash)
        let cleanStop = !failedToStart && (expectingStop || code == 0 || stoppedElsewhere)
        // The exit goes in the stop file with what asked for it, or as the server's own doing when nothing here did (K798).
        let exit = StopRecord.exited(code: code, outcome: cleanStop ? .stopped : failedToStart ? .gaveUp : .crashed, ask: stopAsk,
                                     ownShutdown: sawShutdown, crashInLog: sawCrash, note: stopNote)
        StopLog.append(exit, to: StopLog.file(paths))
        lastStop = exit
        stopAsk = nil
        stopNote = nil
        if cleanStop {
            appendWrapper(stoppedElsewhere ? "The server was stopped from outside GilaMonster and saved its worlds. It wasn't restarted." : "Server stopped.", level: .info)
            appendWrapper("What stopped it: \(exit.by). Exit code \(code).", level: .info)
            recordEvent(.stop, stoppedElsewhere ? "Stopped outside GilaMonster" : "Stopped", detail: "From \(exit.by). Exit code \(code).")
            state = .stopped
            if restartAfterStop {
                restartAfterStop = false
                Task { await start() }
            } else if !pending.isEmpty {
                Task { await applyPending() }
            }
            return
        }

        restartAfterStop = false
        state = .crashed(code: code)
        appendWrapper(failedToStart ? "The server gave up before it finished starting. The Issues panel has what it reported." : "The server exited unexpectedly (code \(code)).", level: .error)
        recordEvent(.crash, "Crashed", detail: "Exit code \(code)")
        raiseAlert("\(displayName) \(failedToStart ? "couldn't start" : "crashed")", failedToStart ? "It gave up while starting. The Issues panel has what it reported." : "Exit code \(code).\(profile.launch.restartOnCrash ? " Restarting in 10 seconds." : "")")
        reportCrash(code: code)
        crashTimes = crashTimes.filter { Date().timeIntervalSince($0) < 600 } + [Date()]
        // Starting again won't help something that can't start.
        guard profile.launch.restartOnCrash, !failedToStart else { return }
        if crashTimes.count >= 3 {
            raiseAlert("\(displayName) keeps crashing", "Automatic restarts are paused after \(crashTimes.count) crashes in 10 minutes.")
            appendWrapper("Crashed \(crashTimes.count) times in 10 minutes, so automatic restarts are paused. Check the Issues panel.", level: .error)
            return
        }
        appendWrapper("Restarting in 10 seconds…", level: .warn)
        Task {
            try? await Task.sleep(for: .seconds(10))
            if case .crashed = self.state { await self.start() }
        }
    }

    private func reportCrash(code: Int32) {
        let now = Date()
        var attachment: String?
        let reports = FileOps.children(paths.root.appendingPathComponent("crash-reports")) + FileOps.children(paths.root).filter { $0.lastPathComponent.hasPrefix("hs_err_pid") }
        if let newest = reports.max(by: { (FileOps.modified($0) ?? .distantPast) < (FileOps.modified($1) ?? .distantPast) }),
           let date = FileOps.modified(newest), now.timeIntervalSince(date) < 180 {
            attachment = newest.path
        }
        analyzer.report(IssueRecord(
            id: "wrapper:crash", ruleID: "wrapper-crash", title: "The server crashed", severity: .critical, category: "Crash",
            explanation: "The Java process ended without being asked to, with exit code \(code).",
            steps: ["Look at the issues catalogued just before this one.", attachment == nil ? "No crash report was written, which often points to the system killing Java, for example when memory runs out." : "Read the crash report for the cause."],
            sample: "Exit code \(code)", firstSeen: now, lastSeen: now, attachment: attachment))
        issues = analyzer.sorted
        persistIssues()
    }

    /// A server left running by a previous session, or started outside GilaMonster: by a script, a terminal, or
    /// Paper's own restart after a crash, which runs the start script with no GilaMonster parent (K898).
    /// Read-only. It never stops anything.
    public func detectExternalServer() async {
        guard process == nil else { outsideCopy = .none; outsideSeen = nil; leftOverByGilaMonster = false; return }
        #if DEBUG
        if previewingBanners { return }   // A made-up banner stays for its picture.
        #endif
        // After a reboot the saved number can belong to something else, even another Java program. The search
        // looks for Java running in this folder, whatever its number, so the saved one is only tidied here.
        let finding = findOutsideCopy(ports: false)
        let saved: Int32? = try? JSONStore.decoder.decode(Int32.self, from: Data(contentsOf: paths.pid))
        outsideCopy = finding
        switch finding {
        case let .running(pid, _):
            let seen = OutsideCopy.probe.facts(pid)
            outsideSeen = seen
            if let saved, saved != pid { try? FileManager.default.removeItem(at: paths.pid) }
            // Left over only when the pid file names this process and it started before the file was written: a
            // later process given the same number, after a reboot, doesn't count.
            let written = FileOps.modified(paths.pid).map { UInt64(max(0, $0.timeIntervalSince1970) * 1_000_000) }
            leftOverByGilaMonster = saved == pid && seen?.started != nil && written != nil && seen!.started! <= written! + 5_000_000
            state = .external(pid: pid)
        case let .several(pids, _):
            // Shown as running outside, but nothing is offered a stop, and it's never a left-over (review M4).
            outsideSeen = nil
            leftOverByGilaMonster = false
            if let saved, !pids.contains(saved) { try? FileManager.default.removeItem(at: paths.pid) }
            state = .external(pid: pids.min() ?? pids[0])
        case .none, .portHeld:
            // A held port with nothing visible in the folder isn't a copy GilaMonster can name or stop. Start
            // still refuses on it, in preflight.
            outsideSeen = nil
            leftOverByGilaMonster = false
            if FileOps.exists(paths.pid) { try? FileManager.default.removeItem(at: paths.pid) }
            if case .external = state { state = .stopped }
        case .unsure:
            // Unsure keeps what was known: a copy seen before stays shown until it's seen gone. Nothing is offered a
            // stop meanwhile, and it isn't stopped on quit.
            outsideSeen = nil
            leftOverByGilaMonster = false
            if case let .external(pid) = state, !SystemInfo.isAlive(pid: pid) { state = .stopped }
        }
    }

    /// Asks a server we no longer own to shut down cleanly. Returns whether it was signalled. The process is checked
    /// again straight before the signal, after any wait for the other tool, and nothing is sent unless it's still the
    /// same Java program, started at the same moment, owned by this Mac user and running in this folder (security
    /// review M2). Several copies in the folder, or unsure, signal nothing (review M4).
    @discardableResult
    public func stopExternalServer(by source: StopSource) async -> Bool {
        guard case let .external(pid) = state else { return false }
        if let why = OutsideCopy.stopRefusal(outsideCopy, server: displayName) {
            appendWrapper(why, level: .warn)
            return false
        }
        guard let seen = outsideSeen, OutsideCopy.stillSame(pid: pid, as: seen, root: paths.root) else {
            appendWrapper("Nothing was signalled: process \(pid) is no longer the copy of this server that was seen.", level: .warn)
            await detectExternalServer()
            return false
        }
        if stopWait != nil { noteStopWhileWaiting(source); return false }
        // The other backup tool's copy first (K943), with the same rules as a server GilaMonster started.
        var note = "A server GilaMonster hadn't started"
        // Quit or a signal can shorten the wait; the stop file names whatever asked last.
        var source = source
        switch checkStopLock() {
        case .go(let why): if let why { note += ". \(why)" }
        case .wait(let who):
            let turn = await waitForStopTurn(startStopWait(source, holder: who)) { [weak self] in
                guard let self, case .external(let now) = self.state, now == pid else { return false }
                return SystemInfo.isAlive(pid: pid)
            }
            switch turn {
            case .go(let finalSource, let waited):
                source = finalSource
                if let waited { note += ". \(waited)" }
            case .calledOff: return false
            case .gone: await detectExternalServer(); return false
            }
        }
        // The fresh look, after any wait: a number handed to another program meanwhile is never signalled.
        let root = paths.root
        let same: @MainActor () -> Bool = { OutsideCopy.stillSame(pid: pid, as: seen, root: root) }
        guard same() else {
            stopLock?.release(); stopLock = nil
            appendWrapper("Nothing was signalled: process \(pid) changed while waiting for its turn to stop.", level: .warn)
            await detectExternalServer()
            return false
        }
        // GilaMonster didn't start this one, so there's no exit code to read: the file says it was asked, then gone.
        let ask = StopRecord.asked(source, restart: false, note: note)
        StopLog.append(ask, to: StopLog.file(paths))
        kill(pid, SIGTERM)
        for _ in 0..<60 where SystemInfo.isAlive(pid: pid) && same() { try? await Task.sleep(for: .seconds(1)) }
        let alive = SystemInfo.isAlive(pid: pid) && same()
        // The stop's hold lasts until that Java process exits, as for a server GilaMonster started.
        if alive { keepStopLockUntilGone(pid, stillSame: same) } else { stopLock?.release(); stopLock = nil }
        let gone = StopRecord.exited(code: nil, outcome: alive ? .stillRunning : .gone, ask: ask)
        StopLog.append(gone, to: StopLog.file(paths))
        lastStop = gone
        await detectExternalServer()
        return true
    }

    // MARK: Console

    /// One command. `source` matters only when the command is `stop`: it's who typed it, for the stop file.
    /// Sessions and the Lab come through here, one line per call. The owner's console page uses sendConsole, which
    /// takes several lines and hands them to this one at a time.
    public func send(_ command: String, by source: StopSource = .console) {
        // The console is line-based: a line break would make the rest a second command (K158 audit). Only
        // sendConsole splits a block, so nothing reaches the server as a hidden second line (K1132).
        guard !command.contains(where: \.isNewline) else {
            appendWrapper("Not sent: one command can't contain a line break.", level: .warn)
            return
        }
        let text = command.trimmingCharacters(in: .whitespaces)
        guard !text.unicodeScalars.contains(where: ConsoleBlock.isControl) else {
            appendWrapper("Not sent: the command has a control character, such as a tab inside it. Take it out and send again.", level: .warn)
            return
        }
        guard !text.unicodeScalars.contains(where: ConsoleBlock.isInvisible) else {
            appendWrapper("Not sent: the command has an invisible character, such as a zero-width space, a text direction mark, an unusual space, a blank filler or an emoji style mark, so it may not be what it looks like. Type it again and send.", level: .warn)
            return
        }
        guard !text.isEmpty, let process else { return }
        append(">\u{00A0}\(text)", level: .info, origin: .command)
        let bare = text.hasPrefix("/") ? String(text.dropFirst()) : text
        // Any namespace or capitalization counts (K1024 H1): `minecraft:stop` stops the server just the same, and so
        // does `execute run stop`, from a block or typed alone (K1004).
        if ConsoleTiers.stopsServer(text) {
            noteStopAsked(source)
            // The person's own command isn't held (K943), but they're told when it cuts another tool's copy short.
            stopWait = nil
            stopWaitTask?.cancel()
            stopWaitTask = nil
            if case .wait(let who) = checkStopLock() {
                appendWrapper("\(who.who) is copying this server's worlds. Stopping now may cut that copy short.", level: .warn)
            }
            expectingStop = true
            state = .stopping
        }
        process.send(bare)
    }

    /// What the owner typed or pasted into the console page: one command, or a block of up to ConsoleBlock.maxLines
    /// lines sent one after another (K1132, K1080). Returns false when nothing was taken, so the page keeps the text.
    ///
    /// Text of more than one line is sent only with `approved` equal to its plan, the one the owner was shown in full
    /// and said yes to (security review F1, F2); otherwise nothing is sent. A block goes only to a running server.
    /// The first line goes at once and each next one after consoleBlockGap, in order, and a second command from the
    /// owner waits for the block. Session, Lab and GilaMonster's own commands can still land between two lines, each
    /// under its own rules. Before each line the server has to be still running on the same process; if not, the rest
    /// isn't sent and the console says which lines. A line that stops or restarts the server goes last through send;
    /// lines after it aren't sent. A stop (`stop`, `execute run stop`) gets a typed stop's handling there, once; a
    /// restart is passed on as typed (ConsoleTiers.stopsServer). Not tier-checked: this is the owner's own console.
    @discardableResult
    public func sendConsole(_ raw: String, approved: ConsoleBlock.Plan? = nil) -> Bool {
        if !consoleBlockLeft.isEmpty {
            appendWrapper("Not sent: the last block is still being sent, with \(Self.lines(consoleBlockLeft.count)) to go. Wait for it, or press Stop Sending.", level: .warn)
            return false
        }
        let plan: ConsoleBlock.Plan
        switch ConsoleBlock.plan(raw) {
        case let .failure(problem): appendWrapper(problem.message, level: .warn); return false
        case let .success(p): plan = p
        }
        if plan.needsYes, approved != plan {
            appendWrapper("Not sent: text of several lines is sent only after you've seen every line and said yes. Nothing was sent.", level: .warn)
            return false
        }
        guard let first = plan.lines.first else { return true }
        if plan.lines.count > 1 {
            guard state == .running, let process, process.isRunning else {
                appendWrapper("Not sent: a block of several lines goes only to a running server, and this one is \(state.inSentence). Nothing was sent.", level: .warn)
                return false
            }
            consoleBlockProcess = process
        }
        if let note = ConsoleBlock.afterEndNote(plan) { appendWrapper(note, level: .warn) }
        send(first)
        guard plan.lines.count > 1 else { return true }
        consoleBlockLeft = Array(plan.lines.dropFirst())
        consoleBlockTask = Task { [weak self] in await self?.runConsoleBlock() }
        return true
    }

    /// Lines of the owner's block still to send, in order. Empty when no block is being sent.
    public private(set) var consoleBlockLeft: [String] = []
    @ObservationIgnored private var consoleBlockTask: Task<Void, Never>?
    @ObservationIgnored private weak var consoleBlockProcess: ServerProcess?
    /// The wait between a block's lines. Checks shorten it.
    static var consoleBlockGap: Duration = ConsoleBlock.gap

    private func runConsoleBlock() async {
        // Only an owner's Send begins this, and a snapshot only draws pages (K829), so there it sends nothing more.
        if AppMode.isSnapshot { endConsoleBlock("Stopped sending the block: this is a snapshot, which only draws pages."); return }
        while !consoleBlockLeft.isEmpty {
            try? await Task.sleep(for: Self.consoleBlockGap)
            if Task.isCancelled { return }
            let why: String?
            if let process, process === consoleBlockProcess, process.isRunning {
                why = state == .running ? nil : "the server is \(state.inSentence)"
            } else {
                why = "the server's process ended"
            }
            if let why { endConsoleBlock("Stopped sending the block: \(why)."); return }
            send(consoleBlockLeft.removeFirst())
        }
        consoleBlockTask = nil
        consoleBlockProcess = nil
    }

    /// Stops the owner's block before its next line. Lines already sent stay sent.
    public func cancelConsoleBlock() {
        guard !consoleBlockLeft.isEmpty else { return }
        endConsoleBlock("Stopped sending the block, as asked.")
    }

    private func endConsoleBlock(_ why: String) {
        consoleBlockTask?.cancel()
        consoleBlockTask = nil
        consoleBlockProcess = nil
        let left = consoleBlockLeft
        consoleBlockLeft = []
        appendWrapper("\(why) \(left.count == 1 ? "One line wasn't" : "\(left.count) lines weren't") sent:", level: .warn)
        for line in left { appendWrapper("Not sent: \(line)", level: .warn) }
    }

    private static func lines(_ n: Int) -> String { n == 1 ? "one line" : "\(n) lines" }

    /// Types a plugin command, only into a running server this app started.
    func sendPluginCommand(_ line: String) -> Bool {
        guard state == .running, let process else { return false }
        append(">\u{00A0}\(line)", level: .info, origin: .command)
        process.send(line)
        return true
    }

    public func clearConsole() { console.removeAll() }

    private func bufferLine(_ line: String) {
        lineBuffer.append(line)
        guard !flushScheduled else { return }
        flushScheduled = true
        // Batching keeps a chatty server from redrawing the interface per line.
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(120))
            self.flushLines()
        }
    }

    private func flushLines() {
        flushScheduled = false
        guard !lineBuffer.isEmpty else { return }
        let lines = lineBuffer
        lineBuffer.removeAll(keepingCapacity: true)
        var changedIssues = false
        for line in lines {
            let parsed = ParsedLogLine(line)
            if let reading = TPS.parse(parsed.message) {
                tps = reading
                bucket.tps.append(reading.oneMinute)
                // Asked for by the app, so it shouldn't fill the console every few seconds.
                if awaitingTPS { awaitingTPS = false; continue }
            }
            if awaitingMSPT > 0 {
                if TickTimes.isHeader(parsed.message) || TickTimes.isVanillaExtra(parsed.message) { continue }
                if let value = TickTimes.parse(parsed.message) {
                    mspt = value
                    bucket.mspt.append(value)
                    awaitingMSPT -= 1
                    continue
                }
            }
            if parsed.level != .debug, !parsed.isChat, let refused = JoinFailures.parse(parsed.message, online: players) {
                failedJoins.insert(refused, at: 0)
                if failedJoins.count > 100 { failedJoins.removeLast() }
                recordEvent(.player, "\(refused.name) couldn't join", detail: refused.meaning)
            }
            if !parsed.isChat, let ending = ShutdownSignals.kind(of: parsed.message) {
                if ending == .crash { sawCrash = true } else { sawShutdown = true }
            }
            commands.ingest(line)
            append(line, level: parsed.level, origin: .server)
            if !parsed.isChat { analyzer.ingest(line) }
            changedIssues = changedIssues || parsed.level >= .warn || analyzer.dirty
            observe(parsed)
        }
        if console.count > Self.consoleLimit { console.removeFirst(console.count - Self.consoleLimit) }
        if changedIssues { issues = analyzer.sorted }
    }

    private func append(_ text: String, level: LogLevel, origin: ConsoleLine.Origin) {
        console.append(ConsoleLine(id: nextLineID, text: text, level: level, origin: origin))
        nextLineID += 1
    }

    public func appendWrapper(_ text: String, level: LogLevel) {
        append("[GilaMonster] \(text)", level: level, origin: .wrapper)
    }

    private static let donePattern = regex(#"^Done \(\d+[.,]\d+s\)!"#)
    private static let uuidPattern = regex(#"^UUID of player (\.?[A-Za-z0-9_]{1,16}) is ([0-9a-fA-F-]{36})$"#)
    private static let joinPattern = regex(#"^(\.?[A-Za-z0-9_]{1,16}) (joined|left) the game"#)
    static let loginPattern = regex(#"^(\.?[A-Za-z0-9_]{1,16})\[[^\]]*\] logged in with entity id"#)
    static let lostPattern = regex(#"^(\.?[A-Za-z0-9_]{1,16}) lost connection:"#)

    /// Keeps `connected` from one console line. Separate so the checks can feed it lines.
    func noteConnection(_ message: String) {
        let whole = NSRange(message.startIndex..., in: message)
        if let m = Self.loginPattern.firstMatch(in: message, range: whole), let r = Range(m.range(at: 1), in: message) {
            connected.insert(String(message[r]))
        } else if let m = Self.lostPattern.firstMatch(in: message, range: whole), let r = Range(m.range(at: 1), in: message) {
            connected.remove(String(message[r]))
        }
    }

    private func observe(_ line: ParsedLogLine) {
        // A player can type anything, so chat never finishes a wait or teaches the app a uuid.
        if line.isChat { return }
        // The server says which Minecraft it is as it starts. A jar changed outside GilaMonster shows up here.
        if let running = ServerDetector.versionFromStartLine(line.message), running != profile.software.mcVersion {
            let was = profile.software.mcVersion
            profile.software.mcVersion = running
            saveProfile()
            appendWrapper(was.isEmpty ? "This server runs Minecraft \(running)." : "This server now runs Minecraft \(running), not \(was). GilaMonster has updated its record.", level: .info)
        }
        if let running = ServerDetector.buildFromRunningLine(line.message), running.mc == profile.software.mcVersion, running.build != profile.software.build {
            profile.software.build = running.build
            saveProfile()
        }
        noteSavingReply(line.message)
        if !waiters.isEmpty {
            let lower = line.message.lowercased()
            let whole = Self.wholeReply(line.message)
            for (i, waiter) in waiters.enumerated().reversed() where waiter.exact ? waiter.needles.contains(whole) : waiter.needles.contains(where: lower.contains) {
                waiter.resume(line.message)
                waiters.remove(at: i)
            }
        }
        if state == .starting, Self.donePattern.firstMatch(in: line.message) != nil {
            state = .running
            connectManagement()
            // The server has just written its settings files, so there's more to show.
            refreshConfigs()
            crashTimes.removeAll()
        }
        // With the management server connected, joins and leaves come from it instead (K160).
        if management == nil, let m = Self.joinPattern.firstMatch(in: line.message), m.numberOfRanges == 3,
           let nameRange = Range(m.range(at: 1), in: line.message), let verbRange = Range(m.range(at: 2), in: line.message) {
            let name = String(line.message[nameRange])
            if line.message[verbRange] == "joined" { playerJoined(name) } else { playerLeft(name) }
        }
        noteConnection(line.message)
        if let m = Self.uuidPattern.firstMatch(in: line.message), m.numberOfRanges == 3,
           let n = Range(m.range(at: 1), in: line.message), let u = Range(m.range(at: 2), in: line.message) {
            playerUUIDs[String(line.message[n])] = String(line.message[u])
        }
    }

    /// Waits for a console line containing any of these, and returns it. nil on timeout or exit.
    func waitForLine(containingAny needles: [String], timeout: Duration) async -> String? {
        await waitForLine(needles, exact: false, timeout: timeout)
    }

    /// Waits for a console line that is exactly one of these, ignoring case, spaces at the ends and a final full stop
    /// (K923 review): a broadcast or a plugin's message that only quotes the words doesn't count.
    func waitForLine(exactly lines: [String], timeout: Duration) async -> String? {
        await waitForLine(lines, exact: true, timeout: timeout)
    }

    private func waitForLine(_ needles: [String], exact: Bool, timeout: Duration) async -> String? {
        await withCheckedContinuation { continuation in
            var finished = false
            let resume: (String?) -> Void = { value in
                guard !finished else { return }
                finished = true
                continuation.resume(returning: value)
            }
            waiters.append((needles.map { $0.lowercased() }, exact, resume))
            Task {
                try? await Task.sleep(for: timeout)
                resume(nil)
            }
        }
    }

    func waitForLine(containing needle: String, timeout: Duration) async -> Bool {
        await waitForLine(containingAny: [needle], timeout: timeout) != nil
    }

    private func finishWaiters() {
        waiters.forEach { $0.resume(nil) }
        waiters.removeAll()
    }

    // MARK: Issues

    public func setIssueStatus(_ status: IssueRecord.Status, id: String) {
        analyzer.setStatus(status, id: id)
        issues = analyzer.sorted
        persistIssues()
    }

    func reportIssue(_ record: IssueRecord) {
        analyzer.report(record)
        issues = analyzer.sorted
        persistIssues()
    }

    /// For a test copy, which watches for updates from the real server's source.
    func adoptRecord(_ record: PluginRecord, key: String) {
        records[key] = record
    }

    func dropIssue(_ id: String) {
        analyzer.remove(id: id)
        issues = analyzer.sorted
        persistIssues()
    }

    public func clearIssues() {
        analyzer.clear()
        issues = []
        persistIssues()
    }

    /// Reads `logs/latest.log` into the catalog. Stable, so scanning twice only raises counts.
    public func scanLatestLog() {
        let file = paths.root.appendingPathComponent("logs/latest.log")
        // Only the end: a log from a spam loop can be gigabytes (K158 audit).
        guard let data = PackGate.tail(file, bytes: 16 << 20) else { return }
        let text = String(decoding: data, as: UTF8.self)
        let date = FileOps.modified(file) ?? Date()
        analyzer.setPlugins(plugins)
        for line in text.split(whereSeparator: \.isNewline).suffix(50_000) where !ParsedLogLine(String(line)).isChat { analyzer.ingest(String(line), at: date) }
        issues = analyzer.sorted
        persistIssues()
    }

    private func persistIssues() {
        guard analyzer.dirty else { return }
        try? JSONStore.save(analyzer.sorted, to: paths.issues)
        analyzer.markClean()
    }

    // MARK: Pending changes

    public var isStagingRequired: Bool { state != .stopped && !isCrashedOrStopped }
    private var isCrashedOrStopped: Bool { state.canStart }

    /// Launch settings differ from what the running server started with.
    public var launchChangedSinceStart: Bool {
        guard let launchedCommand else { return false }
        return launchedCommand != LaunchCommand.arguments(profile.launch, software: profile.software, javaMajor: resolvedJava()?.major ?? 0)
    }

    public var needsRestart: Bool { state.isLive && (!pending.isEmpty || launchChangedSinceStart) }

    func enqueue(_ change: PendingChange) {
        // A newer download for the same plugin takes the place of the waiting one, so its staged file goes too.
        for old in pending where old.target == change.target {
            if case let .pluginInstall(_, oldFile, _, _, _) = old.kind, case let .pluginInstall(_, newFile, _, _, _) = change.kind, oldFile != newFile {
                try? FileManager.default.removeItem(at: paths.staged.appendingPathComponent(oldFile))
            }
        }
        pending.removeAll { $0.target == change.target }
        pending.append(change)
        savePending()
    }

    public func discard(_ change: PendingChange) {
        switch change.kind {
        case let .config(path):
            ConfigStage(paths: paths).discard(path)
        case let .software(file, _, _):
            try? FileManager.default.removeItem(at: paths.staged.appendingPathComponent(file))
        case let .pluginInstall(_, file, _, _, _):
            try? FileManager.default.removeItem(at: paths.staged.appendingPathComponent(file))
        default:
            break
        }
        pending.removeAll { $0.id == change.id }
        savePending()
        refreshConfigs()
    }

    /// Applies every queued change. The server must be stopped, and nothing else long may be running.
    public func applyPending() async {
        guard busyWith == nil, state.canStart, !pending.isEmpty else { return }
        busyWith = "Applying changes"
        defer { endBusy() }
        await applyPendingHoldingBusy()
    }

    /// The work of `applyPending`, for a caller that already holds the busy mark (Start).
    private func applyPendingHoldingBusy() async {
        guard state.canStart, !pending.isEmpty else { return }
        await vetQueuedPluginInstalls()
        guard !pending.isEmpty else { return }
        for i in pending.indices { pending[i].conflict = nil }
        pendingRestorePoint = nil

        // A version change always gets a verified restore point, whatever the backup settings say.
        let majorUpgrade = pending.contains { if case .software(_, _, true) = $0.kind { true } else { false } }
        if majorUpgrade, hasWorld, !isTrialCopy {
            do {
                pendingRestorePoint = try await makeRestorePoint()
            } catch {
                holdBack(reason: "Upgrade held back, and nothing was changed, because the restore point failed: \(error.localizedDescription)") { change in
                    if case .software = change.kind { true } else { false }
                }
            }
        }
        // A restore point covers everything, so a second backup would only repeat it.
        if pendingRestorePoint == nil, !isTrialCopy, profile.backup.beforeUpdates, pending.contains(where: { $0.needsBackup && $0.conflict == nil }), hasWorld {
            do {
                _ = try await backupNow(trigger: "before-update")
            } catch {
                holdBack(reason: "Held back because the safety backup failed: \(error.localizedDescription)") { $0.needsBackup }
            }
        }
        setActivity("Applying changes…")
        defer { setActivity(nil) }
        // What the plugins folder held before anything moves, so a plugin left only in the archive is noticed (K1006).
        let movesPlugins = pending.contains {
            switch $0.kind { case .pluginInstall, .pluginRemove, .pluginToggle: $0.conflict == nil; default: false }
        }
        let pluginsBefore = movesPlugins ? await PluginScanner.scan(paths) : []
        let archiveBefore = movesPlugins ? (try? PluginArchiveGuard.archived(paths)).map(Set.init) : nil
        var removedOnPurpose: Set<String> = []
        var noteWritten = false
        // Written down before anything moves, so an apply cut off part way still stops Start for a plugin it left only
        // in the archive (K1004). A note that can't be written holds the plugin changes back: fail closed.
        if movesPlugins {
            await resolveInterruptedApply()
            do {
                if FileOps.exists(PluginArchiveGuard.applyNoteFile(paths)) { throw AppError("the note from an earlier apply is still there") }
                try PluginApplyNote.save(PluginApplyNote(before: pluginsBefore, archiveBefore: archiveBefore, removedOnPurpose: []), paths)
                noteWritten = true
            } catch {
                holdBack(reason: "Plugin changes were held back because GilaMonster couldn't write down what the plugins folder holds before they're made: \(error.localizedDescription)") {
                    switch $0.kind { case .pluginInstall, .pluginRemove, .pluginToggle: true; default: false }
                }
            }
        }
        var remaining: [PendingChange] = []
        for var change in pending {
            if change.conflict != nil { remaining.append(change); continue }
            // Whether a plugin file a remove or switch names is there, so one that found nothing isn't taken as moved
            // on purpose (K1004): an earlier change could have left that very jar only in the archive.
            var movedFile: String?
            switch change.kind {
            case let .pluginRemove(fileName), let .pluginToggle(fileName, _):
                if let source = FileOps.child(fileName, of: paths.plugins), FileOps.exists(source) { movedFile = fileName }
            default: break
            }
            do {
                if let conflict = try applyOne(change) {
                    change.conflict = conflict
                    remaining.append(change)
                    appendWrapper(conflict, level: .warn)
                } else {
                    appendWrapper("Applied: \(change.summary)", level: .info)
                    recordEvent(change.eventKind, change.summary)
                    // Removed or switched on purpose: not a plugin left behind, but only when the file was there and has moved.
                    if let movedFile, let source = FileOps.child(movedFile, of: paths.plugins), !FileOps.exists(source) {
                        removedOnPurpose.insert(movedFile)
                        // A note that can't be updated lists fewer as on purpose, so a cut-off apply records more: fail
                        // closed. The failure is logged, so a later report of this plugin can be explained (K1004 review).
                        if noteWritten {
                            do {
                                try PluginApplyNote.save(PluginApplyNote(before: pluginsBefore, archiveBefore: archiveBefore, removedOnPurpose: removedOnPurpose), paths)
                            } catch {
                                appendWrapper("GilaMonster couldn't note that \(movedFile) was removed on purpose: \(error.localizedDescription). If this change is cut off, \(movedFile) may be reported as left in the plugin archive, and Start refused for it.", level: .warn)
                            }
                        }
                    }
                }
            } catch {
                change.conflict = error.localizedDescription
                remaining.append(change)
                appendWrapper("Couldn't apply \(change.summary): \(error.localizedDescription)", level: .error)
            }
        }
        pending = remaining
        savePending()
        if movesPlugins {
            await notePluginsLeftInArchive(before: pluginsBefore, archiveBefore: archiveBefore, removedOnPurpose: removedOnPurpose)
            // Only this apply's own note goes, and it's kept while an entry is only in memory, so a relaunch works it out
            // again from the note. A note it didn't write (one that can't be read) is left as it was.
            if noteWritten, strandedUnsaved.isEmpty {
                do { try PluginApplyNote.remove(paths) } catch {
                    appendWrapper("GilaMonster couldn't clear its note of this plugin change: \(error.localizedDescription). At the next launch it may report a plugin removed on purpose as left in the plugin archive.", level: .warn)
                }
            }
        }
        await refreshPluginsAndConfigs()
    }

    private func holdBack(reason: String, where matches: (PendingChange) -> Bool) {
        appendWrapper(reason, level: .error)
        for i in pending.indices where matches(pending[i]) { pending[i].conflict = reason }
    }

    func applyOne(_ change: PendingChange) throws -> String? {
        switch change.kind {
        case let .config(path):
            let format = configs.first { $0.path == path }?.format ?? ConfigCatalog.format(for: path)
            let p = paths
            return try ConfigStage(paths: paths).apply(path, format: format) { rel, text in
                ConfigHistory.record(rel, text: text, paths: p)
            }
        case let .software(file, build, _):
            let before = profile.software
            try swapJar(from: paths.staged.appendingPathComponent(file), build: build)
            if let point = pendingRestorePoint {
                setActiveUpgrade(UpgradeRecord(
                    from: before, toLabel: "\(build.flavor.title) \(build.label)", toFileName: build.fileName,
                    backupFile: point.fileName, backupFolder: Backups.destination(profile).path, worlds: Backups.worldFolders(paths.root), size: point.size))
                pendingRestorePoint = nil
            }
            return nil
        case let .pluginInstall(name, file, finalName, replaces, upstreamID):
            let staged = paths.staged.appendingPathComponent(file)
            guard FileOps.exists(staged) else { throw AppError("The staged file for \(name) is missing.") }
            // Checked again just before anything moves, by the disk's own rules: never overwrite another file (K919).
            if let why = PluginFolderGuard.diskClash(installing: name, version: "", as: finalName, replacing: replaces,
                                                     folder: paths.plugins, plugins: plugins) {
                throw AppError(why)
            }
            var archivedOld: (archived: URL, original: URL)?
            if let replaces, FileOps.exists(paths.plugins.appendingPathComponent(replaces)) {
                // Only the jar the restart check read as this plugin's is archived: the same name and bytes, or nothing moves.
                let old = paths.plugins.appendingPathComponent(replaces)
                guard let vetted = vettedReplaces[change.id], vetted.fileName == replaces,
                      let now = try? Hashing.digests(of: old).sha1, now == vetted.sha1 else {
                    throw AppError("\(name) wasn't installed: \(replaces) in the plugins folder couldn't be confirmed as \(name)'s jar, so nothing was changed.")
                }
                let archived = try archivePlugin(replaces)
                // Read again from the file that moved: the name could have been given other bytes between the read
                // above and the move, and only the jar that was vetted may be replaced (K1003).
                guard (try? Hashing.digests(of: archived).sha1) == vetted.sha1 else {
                    let failure = "\(name) wasn't installed: \(replaces) changed while it was being archived."
                    try putBackPlugin(archived, to: old, after: failure)
                    throw AppError("\(name) wasn't installed: \(replaces) changed while it was being archived, so it was put back and nothing was changed.")
                }
                archivedOld = (archived, old)
            }
            let installed = paths.plugins.appendingPathComponent(finalName)
            do {
                try movePluginFile(staged, to: installed)
            } catch {
                // The old jar is already archived: it goes back, so the plugin is never left without one (K1003).
                guard let archivedOld else { throw error }
                let failure = Self.sentence("\(name) wasn't installed: \(error.localizedDescription)")
                try putBackPlugin(archivedOld.archived, to: archivedOld.original, after: failure)
                throw AppError("\(failure) Its old jar was put back as \(archivedOld.original.lastPathComponent), so nothing was changed.")
            }
            var record = records[name.lowercased()] ?? PluginRecord()
            record.installedUpstreamID = upstreamID ?? record.installedUpstreamID
            record.available = nil
            // This jar is the one the upstream id describes, so the next refresh keeps it.
            record.checkedJar = (try? Hashing.digests(of: installed))?.sha1
            records[name.lowercased()] = record
            saveRecords()
            // A switched-off jar replaced by one that's on turns the plugin on: said, never silent (K1006).
            if let line = PluginArchiveGuard.turnsOnLine(name: name, replaces: archivedOld == nil ? nil : replaces, finalName: finalName) {
                appendWrapper(line, level: .warn)
            }
            return nil
        case let .pluginRemove(fileName):
            let source = paths.plugins.appendingPathComponent(fileName)
            if FileOps.exists(source) { try archivePlugin(fileName) }
            return nil
        case let .playerRestore(folder, uuid, _, inventoryOnly, containers):
            guard let snapshot = PlayerSnapshots.list(uuid: uuid, profile: profile).first(where: { $0.folder == folder }) else {
                throw AppError("That snapshot is missing.")
            }
            try applyPlayerRestore(snapshot, inventoryOnly: inventoryOnly, containers: containers)
            return nil
        case let .pluginToggle(fileName, enable):
            let source = paths.plugins.appendingPathComponent(fileName)
            guard FileOps.exists(source) else { return nil }
            let target = enable ? source.deletingPathExtension() : source.appendingPathExtension("disabled")
            // Never over another file: a jar and its switched-off copy can both be there (K1003).
            try movePluginFile(source, to: target)
            return nil
        }
    }

    private func swapJar(from staged: URL, build: SoftwareBuild) throws {
        guard FileOps.exists(staged) else { throw AppError("The downloaded jar is missing. Download it again.") }
        if let old = FileOps.child(profile.software.jarName, of: paths.root), FileOps.exists(old), profile.software.jarName != build.fileName {
            try FileOps.move(old, to: paths.jarArchive.appendingPathComponent(profile.software.jarName))
        }
        try FileOps.move(staged, to: paths.root.appendingPathComponent(build.fileName))
        var software = profile.software
        software.flavor = build.flavor
        software.mcVersion = build.mcVersion
        software.build = build.build
        software.jarName = build.fileName
        software.requiredJava = build.javaMinimum ?? software.requiredJava
        if !build.recommendedFlags.isEmpty { software.recommendedFlags = build.recommendedFlags }
        software.supportStatus = build.supportStatus
        profile.software = software
        softwareUpdate = nil
    }

    // MARK: Scheduling a restart

    public func scheduleRestart(_ plan: RestartPlan) {
        guard state == .running else {
            // Nothing to restart: changes apply straight away.
            if state.canStart { Task { await applyPending() } }
            return
        }
        restartPlan = plan
    }

    public func cancelRestart() {
        guard restartPlan != nil else { return }
        restartPlan = nil
        if state == .running, profile.restart.warnings.isEmpty == false { process?.send("say Restart cancelled.") }
    }

    private func startTicker() {
        guard !AppMode.isSnapshot else { return }   // a snapshot only draws pages (K829)
        ticker?.cancel()
        ticker = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(5))
                await self?.tick()
            }
        }
    }

    public func refreshSchedule() {
        nextScheduledRestart = profile.restart.enabled ? profile.restart.next(after: Date()) : nil
    }

    func tick() async {
        guard !AppMode.isSnapshot else { return }
        let now = Date()
        tickPlayerSnapshots(elapsed: now.timeIntervalSince(lastTick ?? now))
        lastTick = now
        tickCount += 1
        if tickCount % 12 == 1 { tickDisk(); tidyPublishedPacks(now: now); noteBackupDrive(now: now) }
        if isTrialCopy { return }
        if state == .running { await applyWaitingAccess() }
        tickAnalytics(now: now)
        if let pid = process?.pid { metrics = sampler.sample(pid: pid) }
        analyzer.setPlugins(plugins)
        persistIssues()
        tickRestart(now)
        // A copy relaunched outside GilaMonster after a crash shows up within a tick, and one that ends goes (K898).
        if process == nil, !state.isLive, busyWith == nil, stopWait == nil { await detectExternalServer() }
        if let next = nextScheduledRestart, state == .running, restartPlan == nil {
            let lead = Double(profile.restart.warnings.max() ?? 0) + 10
            if next.timeIntervalSince(now) <= lead {
                if !profile.restart.onlyIfPending || needsRestart {
                    restartPlan = RestartPlan(at: next, reason: "Scheduled restart")
                }
                nextScheduledRestart = profile.restart.next(after: next.addingTimeInterval(1))
            }
        } else if let next = nextScheduledRestart, next <= now {
            nextScheduledRestart = profile.restart.next(after: now)
        }
        // Who's been on, for smart backups. Kept on disk, so it survives the app restarting.
        if state == .running {
            if !players.isEmpty {
                emptySince = nil
                if profile.backup.playedSinceBackup != true { profile.backup.playedSinceBackup = true }
            } else if emptySince == nil {
                emptySince = now
            }
        } else {
            emptySince = nil
        }
        // Automatic backups run only while the server is up: a stopped world isn't changing.
        var dueTrigger: String?
        if profile.backup.enabled, !backingUp, autoBackup == nil, stopWait == nil, state == .running, hasWorld, now >= (backupRetryAfter ?? .distantPast) {
            switch profile.backup.smart.timing {
            case .interval:
                if now.timeIntervalSince(profile.backup.lastRun ?? .distantPast) >= Double(profile.backup.intervalHours) * 3600 { dueTrigger = "scheduled" }
                backupPlan = nil
            case .afterPlay:
                let activity = SmartBackup.Activity(now: now, playersOnline: players.count, emptySince: emptySince,
                                                    playedSinceBackup: profile.backup.playedSinceBackup ?? false,
                                                    worldChangedAt: worldChangedAt, lastBackup: profile.backup.lastRun)
                switch SmartBackup.decide(profile.backup.smart, activity) {
                case let .backUp(trigger, reason): dueTrigger = trigger; backupPlan = reason
                case let .wait(reason): backupPlan = reason
                }
            }
        }
        if let dueTrigger {
            if profile.software.flavor == .folia {
                appendWrapper("Skipped the scheduled backup: Folia can only be backed up while stopped.", level: .warn)
                profile.backup.lastRun = now
            } else {
                // Not awaited (K943): a backup may wait up to 20 minutes for another backup tool, and the ticker keeps
                // restarts, warnings and player counts going meanwhile.
                autoBackup = Task { @MainActor [weak self] in
                    await self?.runAutomaticBackup(dueTrigger, at: now)
                    self?.autoBackup = nil
                }
            }
        }
        // Daily background checks, spread out by only running while nothing else is happening.
        let day: TimeInterval = 86_400
        if activity == nil, autoBackup == nil, !checkingPlugins, now.timeIntervalSince(profile.lastPluginCheck ?? .distantPast) > day {
            profile.lastPluginCheck = now
            await checkPluginUpdates(autoInstall: true)
        }
        if activity == nil, autoBackup == nil, now.timeIntervalSince(profile.software.lastCheck ?? .distantPast) > day {
            await checkSoftwareUpdate(autoInstall: true)
        }
    }

    /// One automatic backup, started by the ticker. A failure waits an hour before the next try, if one is still due.
    func runAutomaticBackup(_ trigger: String, at now: Date) async {
        do { try await backupNow(trigger: trigger); backupRetryAfter = nil }
        catch is LockWaitSkipped {
            // Its own issue is raised already, with its own steps.
            backupRetryAfter = Date().addingTimeInterval(3600)
        } catch is CopyWaitCalledOff {
            // Cancel, Quit or a stop while it waited: nobody needs an alert, and the next try is an hour on as usual.
            backupRetryAfter = Date().addingTimeInterval(3600)
            appendWrapper("The automatic backup was called off while it waited. GilaMonster tries again in an hour if a backup is still due then.", level: .info)
        } catch {
            backupRetryAfter = Date().addingTimeInterval(3600)
            let detail = error.localizedDescription
            reportIssue(IssueRecord(
                id: "wrapper:backup-refused", ruleID: "wrapper-backup-refused", title: "An automatic backup didn't run", severity: .error, category: "Backups",
                explanation: "\(detail) GilaMonster tries again in an hour if a backup is still due then.",
                steps: error is SavingNoteUnwritable
                    ? ["Check that the server's .gilamonster folder, inside the server folder, can be written to and that its disk has room.", "Then back up by hand, or wait for the next try."]
                    : profile.backup.fallback != nil
                    ? ["Check \(DriveCheck.name(Backups.destination(profile))) is connected and has room. Backups go only there, and nothing is written anywhere else.", "Or back up by hand once it's back or has room."]
                    : ["Free up space, or add a storage drive with room on the Backups page.", "Or back up by hand once there's room."],
                action: IssueAction(page: "backups", label: "Open Backups"), sample: detail, firstSeen: now, lastSeen: now))
            appendWrapper("Scheduled backup failed: \(error.localizedDescription)", level: .error)
            raiseAlert("\(displayName)'s backup failed", error.localizedDescription)
        }
    }

    var hasWorld: Bool { !Backups.worldFolders(paths.root).isEmpty }

    /// When the main world last saved. A save writes level.dat, so this is cheap and close enough.
    var worldChangedAt: Date? {
        let text = (try? String(contentsOf: paths.properties, encoding: .utf8)) ?? ""
        let level = PropertiesDocument(text).value("level-name").flatMap { $0.isEmpty ? nil : $0 } ?? "world"
        let file = paths.root.appendingPathComponent(level).appendingPathComponent("level.dat")
        return (try? FileManager.default.attributesOfItem(atPath: file.path))?[.modificationDate] as? Date
    }

    /// Routine backups go to the owner's storage targets in order. Restore points (before an update, a restore, an
    /// upgrade, deleting a world) always stay in the server's own folder, where the steps that use them look.
    static let routineTriggers: Set<String> = ["scheduled", "manual", "after-play", "during-play", "world-changed"]

    private func tickRestart(_ now: Date) {
        guard var plan = restartPlan, state == .running else { return }
        if plan.whenEmpty {
            if players.isEmpty {
                restartPlan = nil
                restart(reason: plan.reason, by: .app("for a planned restart once nobody was online (\(plan.reason))"))
            }
            return
        }
        guard let at = plan.at else { return }
        let left = Int(at.timeIntervalSince(now).rounded())
        if left <= 0 {
            restartPlan = nil
            restart(reason: plan.reason, by: .app("for a planned restart (\(plan.reason))"))
            return
        }
        // Announce the warning we've just entered.
        for warning in profile.restart.warnings.sorted() where left <= warning && !plan.warned.contains(warning) {
            plan.warned.formUnion(profile.restart.warnings.filter { $0 >= warning })
            let text = profile.restart.message.replacingOccurrences(of: "{time}", with: RestartSchedule.describe(seconds: warning))
            process?.send("say \(text)")
            break
        }
        restartPlan = plan
    }

    // MARK: Software

    public func checkSoftwareUpdate(autoInstall: Bool = false) async {
        let s = profile.software
        profile.software.lastCheck = Date()
        guard s.flavor.canDownload, !s.mcVersion.isEmpty else { return }
        do {
            guard let build = try await SoftwareCatalog.latestBuild(s.flavor, mc: s.mcVersion, channels: s.channels) else { return }
            // Keep the requirements current even when no update is due.
            if let java = build.javaMinimum { profile.software.requiredJava = java }
            if !build.recommendedFlags.isEmpty { profile.software.recommendedFlags = build.recommendedFlags }
            profile.software.supportStatus = build.supportStatus
            let move = SoftwareCatalog.classify(current: s, flavor: s.flavor, mc: s.mcVersion, build: build.build)
            let newer = move == .newBuild && (build.build ?? 0) > (s.build ?? -1)
            softwareUpdate = newer ? build : nil
            if newer, autoInstall, s.autoInstallBuilds { try await installSoftware(build) }
        } catch {
            if !autoInstall { notice = "Couldn't check for updates: \(error.localizedDescription)" }
        }
    }

    /// Downloads a jar and installs it now, or queues it if the server is running.
    public func installSoftware(_ build: SoftwareBuild) async throws {
        let move = SoftwareCatalog.classify(current: profile.software, flavor: build.flavor, mc: build.mcVersion, build: build.build)
        if move == .downgrade {
            throw AppError("Minecraft worlds can't go back to an older version. To return to \(build.mcVersion), restore a backup made on that version, then switch.")
        }
        let name = "jars/\(build.fileName)"
        let staged = paths.staged.appendingPathComponent(name)
        setActivity("Downloading \(build.flavor.title) \(build.label)…", progress: 0)
        defer { setActivity(nil) }
        guard !build.hashes.isEmpty else { throw AppError("\(build.label) has no published checksum, so it wasn't installed.") }
        try await HTTP.download(HTTP.url(build.downloadURL), to: staged, expect: build.hashes) { [weak self] value in
            Task { @MainActor in self?.activityProgress = value }
        }
        let change = PendingChange(
            kind: .software(stagedFile: name, build: build, needsBackup: move.needsBackup),
            summary: "Switch to \(build.flavor.title) \(build.label)")
        enqueue(change)
        if state.canStart { await applyPending() } else { notice = "\(change.summary) will happen at the next restart." }
    }

    /// Jars previously replaced, available for rollback.
    public var archivedJars: [String] {
        FileOps.children(paths.jarArchive).filter { $0.pathExtension == "jar" }
            .sorted { (FileOps.modified($0) ?? .distantPast) > (FileOps.modified($1) ?? .distantPast) }
            .map(\.lastPathComponent)
    }

    /// Rolls back to an archived jar of the same Minecraft version.
    public func rollbackJar(_ name: String) async throws {
        guard state.canStart else { throw AppError("Stop the server first.") }
        try beginBusy("Rolling back the server jar")
        defer { endBusy() }
        let detected = name.range(of: #"^(paper|purpur|folia)-(.+?)-(\d+)\.jar$"#, options: [.regularExpression, .caseInsensitive]) != nil
        if detected {
            let parts = (name as NSString).deletingPathExtension.components(separatedBy: "-")
            let mc = parts.dropFirst().dropLast().joined(separator: "-")
            if let from = profile.software.gameVersion, let to = GameVersion(mc), to < from {
                throw AppError("That jar is for Minecraft \(mc), older than this world. Restore a backup from that version instead.")
            }
            if parts.count >= 3 { profile.software.build = Int(parts.last ?? "") }
        }
        if let current = FileOps.child(profile.software.jarName, of: paths.root), FileOps.exists(current) {
            try FileOps.move(current, to: paths.jarArchive.appendingPathComponent(profile.software.jarName))
        }
        guard let archived = FileOps.child(name, of: paths.jarArchive), let target = FileOps.child(name, of: paths.root) else { throw AppError("That isn't a jar name.") }
        try FileOps.move(archived, to: target)
        profile.software.jarName = name
    }

    /// Would each plugin work on another Minecraft version?
    public func readiness(for target: GameVersion, flavor: Flavor) async -> [ReadinessRow] {
        var rows: [ReadinessRow] = []
        await withTaskGroup(of: ReadinessRow.self) { group in
            for plugin in plugins where plugin.enabled {
                let source = records[plugin.key]?.source ?? .none
                let name = plugin.name
                group.addTask {
                    guard source.isSet else {
                        return ReadinessRow(plugin: name, verdict: nil, detail: "No source set, so this can't be checked.")
                    }
                    do {
                        let result = try await PluginSources.check(source, mc: target, flavor: flavor)
                        if let c = result.candidate {
                            return ReadinessRow(plugin: name, verdict: c.compatibility.verdict, detail: "\(c.version): \(c.compatibility.reason)")
                        }
                        return ReadinessRow(plugin: name, verdict: .incompatible, detail: result.skippedNote ?? "No compatible release found.")
                    } catch {
                        return ReadinessRow(plugin: name, verdict: nil, detail: "Couldn't check: \(error.localizedDescription)")
                    }
                }
            }
            for await row in group { rows.append(row) }
        }
        return rows.sorted { $0.plugin.lowercased() < $1.plugin.lowercased() }
    }

    // MARK: Plugins

    public func record(for plugin: InstalledPlugin) -> PluginRecord { records[plugin.key] ?? PluginRecord() }

    public func refreshPlugins() async {
        plugins = await PluginScanner.scan(paths)
        reconcileRecords()
        analyzer.setPlugins(plugins)
        refreshConfigs()
        syncPackRoutes()
        await identifySources()
    }

    private func refreshPluginsAndConfigs() async {
        await refreshPlugins()
        refreshConfigs()
    }

    /// An exact Modrinth hash match sets the source only when the project's name agrees with the plugin's own
    /// (anyone can upload someone else's jar as their project). Otherwise it's left as a suggestion (K158 audit).
    private func identifySources() async {
        guard Modules.shared.isOn(.sourceLookup) else { return }
        let unset = plugins.filter { !(records[$0.key]?.source.isSet ?? false) }
        let hashes = unset.compactMap { $0.digests?.sha1 }
        guard !hashes.isEmpty else { return }
        let matches = await SourceFinder.modrinthMatches(sha1s: hashes)
        guard !matches.isEmpty else { return }
        for plugin in unset {
            guard let sha = plugin.digests?.sha1, let project = matches[sha] else { continue }
            var record = records[plugin.key] ?? PluginRecord()
            guard !record.source.isSet else { continue }
            let names = await SourceFinder.modrinthNames(project: project)
            func plain(_ s: String) -> String { s.lowercased().filter { $0.isLetter || $0.isNumber } }
            if names.contains(where: { plain($0) == plain(plugin.name) }) {
                record.source = .modrinth(project: project, allowBeta: false)
                record.note = "Recognised from its file hash."
            } else {
                record.note = "A Modrinth project (\(names.first ?? project)) has this exact file, but under a different name. Set it as the source yourself if it's the right one."
            }
            records[plugin.key] = record
        }
        saveRecords()
    }

    /// Records worked out against another jar, or offering what isn't newer than the jar on disk, are refreshed (K917).
    func reconcileRecords() {
        var changed = false
        for plugin in plugins {
            guard let record = records[plugin.key] else { continue }
            let fixed = PluginRecordRefresh.reconciled(record, with: plugin)
            if fixed != record { records[plugin.key] = fixed; changed = true }
        }
        if changed { saveRecords() }
    }

    /// What Update All would install, each newer than its jar on disk, not kept at its version, and not refused.
    public var updateAllItems: [UpdateAllItem] { UpdateAll.items(plugins: plugins, records: records) }

    /// Why this plugin's offer can't be installed as things stand, or nil (K919).
    public func updateBlocker(for plugin: InstalledPlugin) -> String? {
        guard let offer = records[plugin.key]?.available else { return nil }
        return UpdateAll.blocker(plugin: plugin, offer: offer, plugins: plugins)
    }

    /// The offer to show as an update: nil when kept at its version, or when installing it would be refused (K919).
    public func updateOffer(for plugin: InstalledPlugin) -> UpdateCandidate? {
        let record = record(for: plugin)
        guard record.policy != .pinned, let offer = record.available, updateBlocker(for: plugin) == nil else { return nil }
        return offer
    }

    /// What Update All did with the lines the person confirmed.
    public struct UpdateAllResult: Equatable, Sendable {
        public var done: [String] = []
        /// One plain sentence per line that was skipped or refused.
        public var problems: [String] = []
    }

    /// Installs the confirmed lines, each only as it was shown (K919). A line whose offer or jar changed since is skipped
    /// and says so; one the folder can't take is refused. The rest still go ahead.
    public func installUpdates(_ items: [UpdateAllItem]) async -> UpdateAllResult {
        var result = UpdateAllResult()
        for item in items {
            do {
                try await installUpdate(for: item.plugin, shown: item)
                result.done.append(item.plugin.name)
            } catch {
                result.problems.append(error.localizedDescription)
            }
        }
        return result
    }

    public func setRecord(_ record: PluginRecord, for plugin: InstalledPlugin) {
        var updated = record
        // Kept at this version: an offer found earlier no longer stands.
        if updated.policy == .pinned { updated.available = nil }
        // A different source means earlier results no longer apply.
        if records[plugin.key]?.source != record.source {
            updated.available = nil
            updated.lastError = nil
            updated.installedUpstreamID = nil
        }
        records[plugin.key] = updated
        saveRecords()
    }

    /// Checks every plugin with a source. Installs where the policy says to, given good evidence.
    public func checkPluginUpdates(autoInstall: Bool = false) async {
        guard !checkingPlugins else { return }
        checkingPlugins = true
        defer { checkingPlugins = false }
        let mc = profile.software.gameVersion, flavor = profile.software.flavor
        let targets = plugins.filter { (records[$0.key]?.source.isSet ?? false) && records[$0.key]?.policy != .pinned }
        await withTaskGroup(of: (String, Result<SourceCheck, Error>).self) { group in
            var running = 0
            for plugin in targets {
                // A polite limit: these are free community services.
                if running >= 4 { if let done = await group.next() { apply(done.1, key: done.0) }; running -= 1 }
                let source = records[plugin.key]!.source, key = plugin.key
                running += 1
                group.addTask {
                    do { return (key, .success(try await PluginSources.check(source, mc: mc, flavor: flavor))) }
                    catch { return (key, .failure(error)) }
                }
            }
            for await done in group { apply(done.1, key: done.0) }
        }
        saveRecords()
        guard autoInstall else { return }
        for plugin in plugins {
            let record = record(for: plugin)
            // Only updates whose source publishes a real checksum install by themselves (K158 audit); others wait for a person.
            guard record.policy == .auto, let candidate = record.available, candidate.compatibility.allowsAutoInstall,
                  candidate.hashes.hasStrongHash else { continue }
            do { try await installUpdate(for: plugin) }
            catch {
                records[plugin.key]?.lastError = error.localizedDescription
                saveRecords()
            }
        }
    }

    private func apply(_ result: Result<SourceCheck, Error>, key: String) {
        guard var record = records[key], let plugin = plugins.first(where: { $0.key == key }) else { return }
        record = PluginRecordRefresh.reconciled(record, with: plugin)
        record.lastCheck = Date()
        switch result {
        case let .success(check):
            record.lastError = nil
            record.note = check.skippedNote
            if let candidate = check.candidate {
                if UpdateDecision.isUpdate(candidate, installed: plugin, record: record) {
                    record.available = candidate
                } else {
                    record.available = nil
                    if case .unordered = PluginVersions.order(candidate.version, against: plugin.version),
                       record.installedUpstreamID != candidate.upstreamID {
                        record.note = PluginVersions.refusal(candidate.version, installed: plugin.version, name: plugin.name)
                    }
                    // What's installed now is this release; remember that for later comparisons.
                    if record.installedUpstreamID == nil { record.installedUpstreamID = candidate.upstreamID }
                }
            } else {
                record.available = nil
            }
        case let .failure(error):
            record.lastError = error.localizedDescription
        }
        records[key] = record
    }

    public func checkPlugin(_ plugin: InstalledPlugin) async {
        guard let source = records[plugin.key]?.source, source.isSet else { return }
        do {
            let check = try await PluginSources.check(source, mc: profile.software.gameVersion, flavor: profile.software.flavor)
            apply(.success(check), key: plugin.key)
        } catch { apply(.failure(error), key: plugin.key) }
        saveRecords()
    }

    /// Downloads and vets an update. Every source passes the same checks.
    /// Every path that updates a plugin comes through here (the Install button, Update All, automatic installs, the
    /// Lab and test copies), so the jar on disk is read again now: it may have changed since the check (K917).
    /// With `shown`, installs only the offer and jar a person was shown (Update All, the Install button); if either
    /// changed since, nothing is downloaded and it says so (K919).
    public func installUpdate(for plugin: InstalledPlugin, shown: UpdateAllItem? = nil) async throws {
        let record = records[plugin.key]
        if let shown, record?.policy != .pinned {
            let current = await PluginScanner.scan(paths).first { $0.key == plugin.key }
            if let current, let why = UpdateAll.staleReason(shown: shown, offer: record?.available, current: current) {
                appendWrapper(why, level: .warn)
                throw AppError(why)
            }
        }
        guard let record, let candidate = record.available else { return }
        if record.policy == .pinned {
            records[plugin.key]?.available = nil
            saveRecords()
            throw AppError("\(plugin.name) is kept at this version, so it wasn't updated.")
        }
        let onDisk = await PluginScanner.scan(paths)
        guard let current = onDisk.first(where: { $0.key == plugin.key }) else {
            throw AppError("\(plugin.name) isn't in the plugins folder any more, so it wasn't updated.")
        }
        if let why = PluginVersions.refusal(candidate.version, installed: current.version, name: plugin.name) {
            await refuseUpdate(plugin.key, why)
            throw AppError(why)
        }
        // Two jars with one plugin name: which to replace can't be decided, so the answer is no (K919).
        if let why = PluginFolderGuard.duplicateRefusal(name: plugin.name, in: onDisk) {
            appendWrapper(why, level: .warn)
            throw AppError(why)
        }
        guard let link = candidate.downloadURL else {
            throw AppError("\(plugin.name) can't be downloaded automatically. Get it from its page.")
        }
        // A file name the source states is checked before downloading, and every name again once the jar is here.
        if let target = candidate.fileName.map({ ($0 as NSString).lastPathComponent }), !target.isEmpty,
           let why = folderClash(installing: plugin.name, version: candidate.version, as: target, replacing: current.fileName, onDisk: onDisk) {
            appendWrapper(why, level: .warn)
            throw AppError(why)
        }
        setActivity("Downloading \(plugin.name) \(candidate.version)…", progress: 0)
        defer { setActivity(nil) }
        let (name, descriptor, staged, stagedName) = try await fetchPlugin(link: link, candidate: candidate, expectedName: plugin.name)
        if let why = folderClash(installing: plugin.name, version: descriptor.version, as: name, replacing: current.fileName,
                                 onDisk: await PluginScanner.scan(paths)) {
            try? FileManager.default.removeItem(at: staged)
            appendWrapper(why, level: .warn)
            throw AppError(why)
        }
        // The downloaded jar's own version decides, whatever the source called it. Some sources (Spiget's cache) lag.
        if let why = PluginVersions.refusal(descriptor.version, installed: current.version, name: plugin.name) {
            try? FileManager.default.removeItem(at: staged)
            if PluginVersions.order(descriptor.version, against: current.version) == .same {
                records[plugin.key]?.available = nil
                saveRecords()
                return
            }
            await refuseUpdate(plugin.key, why)
            throw AppError(why)
        }
        let change = PendingChange(
            kind: .pluginInstall(name: plugin.name, stagedFile: stagedName, finalName: name, replaces: current.fileName, upstreamID: candidate.upstreamID),
            summary: "Update \(plugin.name) to \(descriptor.version.isEmpty ? candidate.version : descriptor.version)")
        enqueue(change)
        if state.canStart { await applyPending() }
    }

    /// Why `target` can't go into the plugins folder (K919): a file of that name that isn't the one being replaced is
    /// there, or another queued install for a different plugin uses the same name.
    func folderClash(installing name: String, version: String, as target: String, replacing: String?, onDisk: [InstalledPlugin]) -> String? {
        if let why = PluginFolderGuard.diskClash(installing: name, version: version, as: target, replacing: replacing, folder: paths.plugins, plugins: onDisk) {
            return why
        }
        for change in pending {
            guard case let .pluginInstall(other, _, finalName, _, _) = change.kind, other.lowercased() != name.lowercased(),
                  finalName.lowercased() == target.lowercased() else { continue }
            return "\(name)\(version.isEmpty ? "" : " \(version)") wasn't installed: its file name, \(target), is already used by the waiting change for \(other). Installing it would overwrite that one, so nothing was changed."
        }
        return nil
    }

    private func refuseUpdate(_ key: String, _ why: String) async {
        records[key]?.available = nil
        records[key]?.note = why
        saveRecords()
        await refreshPlugins()
    }

    /// Changes queued for restart are checked again against the jars on disk just before they apply (K917): a jar
    /// installed outside GilaMonster in the meantime may be as new or newer, or may have another file name.
    func vetQueuedPluginInstalls() async {
        let installs = pending.filter { if case .pluginInstall = $0.kind { true } else { false } }
        guard !installs.isEmpty else { return }
        let onDisk = await PluginScanner.scan(paths)
        vettedReplaces = [:]
        func refuse(_ change: PendingChange, _ name: String, _ why: String, clearOffer: Bool) {
            discard(change)
            if clearOffer { records[name.lowercased()]?.available = nil }
            records[name.lowercased()]?.note = why
            saveRecords()
            appendWrapper("Skipped: \(change.summary). \(why)", level: .warn)
        }
        for change in installs {
            guard case let .pluginInstall(name, stagedFile, finalName, replaces, upstreamID) = change.kind else { continue }
            let staged = paths.staged.appendingPathComponent(stagedFile)
            let stagedJar = await PluginYAML.read(jar: staged)
            // The staged file must still be this plugin's jar; anything else is refused, never installed (K919).
            if let other = stagedJar?.name, other.lowercased() != name.lowercased() {
                refuse(change, name, "The downloaded file for \(name) now holds \(other), so it wasn't installed.", clearOffer: false)
                continue
            }
            if let why = PluginFolderGuard.duplicateRefusal(name: name, in: onDisk) {
                refuse(change, name, why, clearOffer: false)
                continue
            }
            let current = onDisk.first { $0.key == name.lowercased() }
            // An update whose plugin has left the folder has nothing it may replace: the recorded name could be
            // another plugin's jar by now, so it's refused (K919 review).
            if replaces != nil, current == nil {
                refuse(change, name, "\(name) isn't in the plugins folder any more, so its waiting update wasn't installed.", clearOffer: true)
                continue
            }
            if let why = PluginFolderGuard.diskClash(installing: name, version: stagedJar?.version ?? "", as: finalName,
                                                     replacing: current?.fileName, folder: paths.plugins, plugins: onDisk) {
                refuse(change, name, why, clearOffer: false)
                continue
            }
            guard let current else { continue }
            // What apply may archive: this jar's bytes, read as this plugin's just now.
            guard let sha = current.digests?.sha1 else {
                refuse(change, name, "\(name)'s jar in the plugins folder couldn't be read, so its waiting update wasn't installed.", clearOffer: false)
                continue
            }
            vettedReplaces[change.id] = VettedJar(fileName: current.fileName, sha1: sha)
            let stagedVersion = stagedJar?.version ?? ""
            if let why = PluginVersions.refusal(stagedVersion, installed: current.version, name: current.name) {
                refuse(change, name, why, clearOffer: true)
            } else if replaces != current.fileName, let i = pending.firstIndex(where: { $0.id == change.id }) {
                pending[i].kind = .pluginInstall(name: name, stagedFile: stagedFile, finalName: finalName, replaces: current.fileName, upstreamID: upstreamID)
                savePending()
            }
        }
    }

    /// Adds a new plugin from a source. Queued while running: Paper doesn't load plugins live.
    public func addPlugin(source: PluginSource) async throws {
        let check = try await PluginSources.check(source, mc: profile.software.gameVersion, flavor: profile.software.flavor)
        guard let candidate = check.candidate else {
            throw AppError(check.skippedNote ?? "No compatible release found for \(profile.software.mcVersion).")
        }
        guard let link = candidate.downloadURL else {
            throw AppError(check.skippedNote ?? "This plugin can't be downloaded automatically.")
        }
        setActivity("Downloading \(candidate.version)…", progress: 0)
        defer { setActivity(nil) }
        let (name, descriptor, staged, stagedName) = try await fetchPlugin(link: link, candidate: candidate, expectedName: nil)
        if plugins.contains(where: { $0.key == descriptor.name.lowercased() }) {
            try? FileManager.default.removeItem(at: staged)
            throw AppError("\(descriptor.name) is already installed. Set its source from the plugin's details instead.")
        }
        if let why = folderClash(installing: descriptor.name, version: descriptor.version, as: name, replacing: nil, onDisk: await PluginScanner.scan(paths)) {
            try? FileManager.default.removeItem(at: staged)
            throw AppError(why)
        }
        var record = PluginRecord()
        record.source = source
        records[descriptor.name.lowercased()] = record
        saveRecords()
        enqueue(PendingChange(
            kind: .pluginInstall(name: descriptor.name, stagedFile: stagedName, finalName: name, replaces: nil, upstreamID: candidate.upstreamID),
            summary: "Add \(descriptor.name) \(descriptor.version)"))
        if state.canStart { await applyPending() }
    }

    private func fetchPlugin(link: String, candidate: UpdateCandidate, expectedName: String?) async throws -> (String, PluginDescriptor, URL, String) {
        let temp = paths.staged.appendingPathComponent("plugins/download-\(UUID().uuidString).part")
        let result = try await HTTP.download(HTTP.url(link), to: temp, expect: candidate.hashes) { [weak self] value in
            Task { @MainActor in self?.activityProgress = value }
        }
        do {
            let descriptor = await PluginYAML.read(jar: temp)
            _ = try UpdateDecision.inspect(descriptor, expectedName: expectedName, mc: profile.software.gameVersion, compat: candidate.compatibility)
            let suggested = candidate.fileName ?? result.suggestedName ?? ""
            let name = suggested.lowercased().hasSuffix(".jar") ? suggested : "\(descriptor!.name)-\(descriptor!.version).jar"
            let safeName = (name as NSString).lastPathComponent
            // Staged under a name of its own, so it can never land on another waiting download (K919 review).
            let relative = "plugins/staged-\(UUID().uuidString)-\(safeName)"
            let staged = paths.staged.appendingPathComponent(relative)
            try FileOps.moveNew(temp, to: staged)
            return (safeName, descriptor!, staged, relative)
        } catch {
            try? FileManager.default.removeItem(at: temp)
            throw error
        }
    }

    public func setEnabled(_ enabled: Bool, plugin: InstalledPlugin) async throws {
        let change = PendingChange(kind: .pluginToggle(fileName: plugin.fileName, enable: enabled), summary: "\(enabled ? "Enable" : "Disable") \(plugin.name)")
        enqueue(change)
        if state.canStart { await applyPending() }
    }

    /// Archives rather than deletes, so a removal can be undone.
    public func removePlugin(_ plugin: InstalledPlugin) async {
        enqueue(PendingChange(kind: .pluginRemove(fileName: plugin.fileName), summary: "Remove \(plugin.name)"))
        if state.canStart { await applyPending() }
    }

    /// Moves a jar from the plugins folder into the archive under a name not used there yet, so an older archived
    /// copy of the same name is kept (K919 review).
    /// Returns where the jar went.
    @discardableResult
    func archivePlugin(_ fileName: String) throws -> URL {
        try FileManager.default.createDirectory(at: paths.pluginArchive, withIntermediateDirectories: true)
        let name = FileOps.freeName(fileName, in: paths.pluginArchive)
        let archived = paths.pluginArchive.appendingPathComponent(name)
        try movePluginFile(paths.plugins.appendingPathComponent(fileName), to: archived)
        return archived
    }

    /// Ends a message with a full stop when it hasn't one, so a second sentence can follow it.
    static func sentence(_ text: String) -> String {
        text.hasSuffix(".") || text.hasSuffix("?") || text.hasSuffix("!") ? text : text + "."
    }

    /// Every move in or out of the plugins folder: never over another file (K919, K1003).
    func movePluginFile(_ from: URL, to: URL) throws {
        try pluginMoveFault?(from, to)
        try FileOps.moveNew(from, to: to)
    }

    /// Puts a jar that was just archived back where it was, never over anything. When it can't, the error says the
    /// first failure, why the jar couldn't go back, and where it's kept, so nothing is lost silently (K1003).
    private func putBackPlugin(_ archived: URL, to original: URL, after failure: String) throws {
        do {
            try movePluginFile(archived, to: original)
        } catch {
            throw AppError("\(failure) Its old jar couldn't be put back as \(PluginArchiveGuard.shown(original.lastPathComponent)) either (\(error.localizedDescription)), so it's kept in the plugin archive as \(PluginArchiveGuard.shown(archived.lastPathComponent)). Restore it from the archive before starting the server.")
        }
    }

    /// Switched-off jars too, so one archived by an update can be restored like any other (K1006).
    public var archivedPlugins: [String] { (try? PluginArchiveGuard.archived(paths)) ?? [] }

    /// Why Start says no while a plugin that was there before an apply sits only in the archive (K1006). The list is
    /// read again against the folders each time, so a restore ends it; one that can't be read says no.
    func pluginArchiveBlocker() async -> Blocker? {
        // An apply cut off part way is worked out first; a note that can't be read says no (K1004).
        if await !resolveInterruptedApply() {
            return Blocker(kind: .other, title: "An unfinished plugin change can't be checked",
                           detail: "GilaMonster was changing plugins when it stopped, and its note of what the plugins folder held, in \(PluginArchiveGuard.applyNoteFile(paths).path), can't be read. It can't tell whether a plugin was left only in the plugin archive. Check the plugins folder against the archive, then remove that file.")
        }
        let fileThere = FileOps.exists(PluginArchiveGuard.file(paths))
        guard fileThere || !strandedUnsaved.isEmpty else { return nil }
        if fileThere && PluginArchiveGuard.unreadable(paths) {
            return Blocker(kind: .other, title: "The plugin archive list can't be read",
                           detail: "GilaMonster keeps a list of plugins left only in the plugin archive, in \(PluginArchiveGuard.file(paths).path), and it can't be read, so it can't tell whether the server would start without one. Check the plugins folder against the archive, then remove that file.")
        }
        let saved = PluginArchiveGuard.merged(fileThere ? PluginArchiveGuard.load(paths) : [], strandedUnsaved)
        // An archive that can't be read keeps every entry: it isn't taken for an empty one.
        let still = PluginArchiveGuard.outstanding(saved, plugins: await PluginScanner.scan(paths), archive: try? PluginArchiveGuard.archived(paths))
        if still != saved || !strandedUnsaved.isEmpty {
            do { try PluginArchiveGuard.save(still, paths); strandedUnsaved = [] } catch { strandedUnsaved = still }
        }
        return PluginArchiveGuard.blocker(still, paths: paths)
    }

    /// Entries that couldn't be written to the list, kept here so Start still says no until this app quits (K1006).
    private var strandedUnsaved: [StrandedPlugin] = []

    /// Writes entries down, or keeps them in memory when the list can't be written, so the guard never fails open.
    private func recordStranded(_ new: [StrandedPlugin]) {
        do {
            // An unreadable list isn't written over: it could hold entries of its own.
            if PluginArchiveGuard.unreadable(paths) { throw AppError("the list there can't be read") }
            try PluginArchiveGuard.save(PluginArchiveGuard.merged(PluginArchiveGuard.load(paths), new), paths)
        } catch {
            strandedUnsaved = PluginArchiveGuard.merged(strandedUnsaved, new)
            appendWrapper("GilaMonster couldn't write down which plugins are only in the plugin archive: \(error.localizedDescription). Start stays refused until GilaMonster quits.", level: .error)
        }
    }

    /// Works out an apply that was cut off part way from its note (K1004): every plugin that was there when it began,
    /// isn't now and wasn't removed on purpose is written down, so Start says no. The note goes once that's saved.
    /// Returns false when a note is there and can't be read.
    @discardableResult
    private func resolveInterruptedApply() async -> Bool {
        let note: PluginApplyNote
        do {
            guard let read = try PluginApplyNote.load(paths) else { return true }
            note = read
        } catch { return false }
        let before = note.plugins
        let after = await PluginScanner.scan(paths)
        let names = try? PluginArchiveGuard.archived(paths)
        let archiveBefore = note.archiveBefore.map(Set.init)
        let archive = names.map { list in
            list.map { name in
                (name: name, sha1: try? Hashing.digests(of: paths.pluginArchive.appendingPathComponent(name)).sha1,
                 isNew: !(archiveBefore?.contains(name) ?? false))
            }
        }
        let stranded = PluginArchiveGuard.stranded(before: before, after: after, removedOnPurpose: Set(note.removedOnPurpose), archive: archive)
        if !stranded.isEmpty {
            recordStranded(stranded)
            appendWrapper("An earlier plugin change was cut off before it finished. " + PluginArchiveGuard.logLine(stranded), level: .error)
        }
        if strandedUnsaved.isEmpty { try? PluginApplyNote.remove(paths) }
        return true
    }

    /// After an apply: notes any plugin that was in the folder before and is now only in the archive (K1006).
    private func notePluginsLeftInArchive(before: [InstalledPlugin], archiveBefore: Set<String>?, removedOnPurpose: Set<String>) async {
        let after = await PluginScanner.scan(paths)
        let gone = before.filter { !PluginArchiveGuard.present($0.key, enabled: $0.enabled, in: after) && !removedOnPurpose.contains($0.fileName) }
        guard !gone.isEmpty else { return }
        // An archive that can't be read records every missing plugin with no copy, so Start still says no.
        let names = try? PluginArchiveGuard.archived(paths)
        let archive = names.map { list in
            list.map { name in
                (name: name, sha1: try? Hashing.digests(of: paths.pluginArchive.appendingPathComponent(name)).sha1,
                 isNew: !(archiveBefore?.contains(name) ?? false))
            }
        }
        let stranded = PluginArchiveGuard.stranded(before: before, after: after, removedOnPurpose: removedOnPurpose, archive: archive)
        guard !stranded.isEmpty else { return }
        recordStranded(stranded)
        appendWrapper(PluginArchiveGuard.logLine(stranded), level: .error)
    }

    public func restorePlugin(fileName: String) async throws {
        guard state.canStart else { throw AppError("Stop the server first.") }
        try beginBusy("Restoring a plugin")
        defer { endBusy() }
        guard let archived = FileOps.child(fileName, of: paths.pluginArchive), let target = FileOps.child(fileName, of: paths.plugins) else {
            throw AppError("That isn't a jar name.")
        }
        guard let descriptor = await PluginYAML.read(jar: archived) else { throw AppError("That jar can't be read.") }
        var replaced: (archived: URL, original: URL)?
        let key = descriptor.name.lowercased()
        // Read from the folder now, not the last scan: a jar added or switched since would be missed (K1004).
        let plugins = await PluginScanner.scan(paths)
        // A switched-off copy never takes the place of a jar that's on: that would turn the plugin off unasked (K1006).
        if fileName.lowercased().hasSuffix(".jar.disabled"), let on = plugins.first(where: { $0.key == key && $0.enabled }) {
            throw AppError("\(PluginArchiveGuard.shown(fileName)) is a switched-off copy, and \(PluginArchiveGuard.shown(descriptor.name)) is on as \(PluginArchiveGuard.shown(on.fileName)). Restoring it would turn the plugin off, so nothing was changed. To use it, switch the plugin off on the Plugins page first.")
        }
        // The jar that's on is the one replaced, when there's one, so a restore never leaves two copies on.
        if let current = plugins.first(where: { $0.key == key && $0.enabled }) ?? plugins.first(where: { $0.key == key }),
           let original = FileOps.child(current.fileName, of: paths.plugins) {
            replaced = (try archivePlugin(current.fileName), original)
        }
        do {
            try movePluginFile(archived, to: target)
        } catch {
            // The jar in use was archived to make room: it goes back, so the plugin isn't left without one (K1003).
            guard let replaced else { throw error }
            let failure = Self.sentence("\(PluginArchiveGuard.shown(fileName)) wasn't restored: \(error.localizedDescription)")
            do {
                try putBackPlugin(replaced.archived, to: replaced.original, after: failure)
            } catch {
                // The jar in use is now only in the archive: Start says no until it's back (K1006).
                let left = StrandedPlugin(key: key, name: descriptor.name, fileName: replaced.original.lastPathComponent,
                                          enabled: replaced.original.pathExtension.lowercased() == "jar",
                                          archivedAs: replaced.archived.lastPathComponent, copies: [replaced.archived.lastPathComponent])
                recordStranded([left])
                appendWrapper(PluginArchiveGuard.logLine([left]), level: .error)
                await refreshPlugins()
                throw error
            }
            throw AppError("\(failure) \(PluginArchiveGuard.shown(descriptor.name))'s jar was put back as \(PluginArchiveGuard.shown(replaced.original.lastPathComponent)), so nothing was changed.")
        }
        // A jar that's on restored in place of a switched-off copy turns the plugin on: said, never silent (K1004).
        if let line = PluginArchiveGuard.restoreTurnsOnLine(name: descriptor.name, replaced: replaced?.original.lastPathComponent, restored: fileName) {
            appendWrapper(line, level: .warn)
        }
        records[descriptor.name.lowercased()]?.available = nil
        await refreshPlugins()
    }

    // MARK: Configs

    public func refreshConfigs() {
        configs = ConfigCatalog.scan(paths, plugins: plugins)
        refreshMessageName()
    }

    /// A plugin's settings files, in the order its page should show them.
    public func configs(for plugin: InstalledPlugin) -> [ConfigFile] {
        let folder = "plugins/\(plugin.name.lowercased())/"
        return configs.filter { $0.path.lowercased().hasPrefix(folder) }
    }

    public func configText(_ file: ConfigFile) -> String {
        ConfigStage(paths: paths).stagedText(file.path)
            ?? (try? String(contentsOf: paths.root.appendingPathComponent(file.path), encoding: .utf8)) ?? ""
    }

    /// What's on disk now, ignoring any edit waiting for a restart.
    public func liveConfigText(_ file: ConfigFile) -> String {
        (try? String(contentsOf: paths.root.appendingPathComponent(file.path), encoding: .utf8)) ?? ""
    }

    /// What players see in their server list, as plain text.
    public var serverMessage: String? {
        let file = configs.first { $0.path == "server.properties" } ?? ConfigCatalog.serverProperties
        guard let motd = PropertiesDocument(configText(file)).value("motd") else { return nil }
        let plain = ConfigForm.plainMOTD(motd)
        return plain.isEmpty ? nil : plain
    }

    /// The server message as typed, codes and all, counting an edit that waits for a restart. For the rename sheet.
    public var editableServerMessage: String? {
        let file = configs.first { $0.path == "server.properties" } ?? ConfigCatalog.serverProperties
        return ServerName.message(inProperties: configText(file))
    }

    /// Changes the server message, by the usual route: now if stopped, at the next restart if running.
    @discardableResult
    public func setServerMessage(_ message: String) throws -> SaveOutcome {
        let file = configs.first { $0.path == "server.properties" } ?? ConfigCatalog.serverProperties
        var doc = PropertiesDocument(configText(file))
        doc.set("motd", message)
        let outcome = try saveConfig(file, text: doc.text)
        refreshConfigs()
        return outcome
    }

    public func hasStagedEdit(_ file: ConfigFile) -> Bool { ConfigStage(paths: paths).stagedText(file.path) != nil }

    public enum SaveOutcome: Equatable { case saved, staged }

    /// Saves an edit now, or stages it for the next restart, according to the file's policy.
    @discardableResult
    public func saveConfig(_ file: ConfigFile, text: String) throws -> SaveOutcome {
        let problems = ConfigValidator.problems(text, format: file.format)
        if let first = problems.first { throw AppError(first.description) }
        if !state.canStart {
            if case let .lockedWhileRunning(hint) = file.policy {
                throw AppError("The server rewrites this file while running, so edits would be lost. \(hint)")
            }
            try ConfigStage(paths: paths).stage(file.path, text: text)
            enqueue(PendingChange(kind: .config(path: file.path), summary: "Update \(file.title)"))
            return .staged
        }
        let url = paths.root.appendingPathComponent(file.path)
        if let old = try? String(contentsOf: url, encoding: .utf8), old != text { ConfigHistory.record(file.path, text: old, paths: paths) }
        try FileOps.writeAtomic(text, to: url)
        // A direct save supersedes any older staged edit.
        if let staged = pending.first(where: { $0.target == "config:\(file.path)" }) { discard(staged) }
        if file.path == "server.properties" { refreshMessageName() }
        return .saved
    }

    public func discardStagedEdit(_ file: ConfigFile) {
        if let staged = pending.first(where: { $0.target == "config:\(file.path)" }) { discard(staged) }
    }

    /// Applies a scaling preset: memory takes effect at next start; world settings follow the usual route.
    public func applyScaling(_ preset: ScalingPreset) throws {
        let reserve = max(SystemInfo.memoryMB / 4, 2048)
        let memory = min(preset.memoryMB, max(1024, SystemInfo.memoryMB - reserve))
        profile.launch.maxMemoryMB = memory
        profile.launch.minMemoryMB = memory
        let file = configs.first { $0.path == "server.properties" } ?? ConfigCatalog.serverProperties
        var doc = PropertiesDocument(configText(file))
        doc.set("view-distance", String(preset.viewDistance))
        doc.set("simulation-distance", String(preset.simulationDistance))
        doc.set("max-players", String(preset.maxPlayers))
        try saveConfig(file, text: doc.text)
    }

    public var memoryWarning: String? {
        let total = SystemInfo.memoryMB, heap = profile.launch.maxMemoryMB
        if heap >= total { return "That's more memory than this Mac has (\(Format.memory(mb: total)))." }
        if heap > total * 3 / 4 { return "This leaves little memory for macOS. The Mac may slow down or Java may be stopped by the system." }
        return nil
    }

    // MARK: Backups

    public var isBackingUp: Bool { backingUp }

    /// Settles where this server's backups go, the first time it matters.
    private func pinBackupFolder() {
        guard profile.backup.destination == nil else { return }
        let folder = Backups.defaultDestination(for: profile)
        guard (try? Backups.claim(folder, for: profile.id)) != nil else { return }
        profile.backup.destination = folder.path
    }

    /// Keeps the backup folder named after the server. Folders someone chose themselves are left alone.
    private func moveBackupFolderForRename() {
        guard let current = profile.backup.destination else { return }
        let old = URL(fileURLWithPath: current, isDirectory: true)
        guard Backups.isDefaultLocation(old), !backingUp else { return }
        let wanted = ServerFolders.folderName(for: profile.name) ?? profile.id.uuidString
        var target = old.deletingLastPathComponent().appendingPathComponent(wanted, isDirectory: true)
        var suffix = 2
        while FileOps.exists(target), target.path != old.path {
            target = old.deletingLastPathComponent().appendingPathComponent("\(wanted) \(suffix)", isDirectory: true)
            suffix += 1
        }
        guard target.path != old.path else { return }
        if FileOps.exists(old) {
            do { try FileManager.default.moveItem(at: old, to: target) } catch {
                notice = "The server was renamed, but its backup folder couldn't be: \(error.localizedDescription) Backups stay at \(old.path)."
                return
            }
        }
        profile.backup.destination = target.path
        if var upgrade = activeUpgrade, upgrade.backupFolder == old.path {
            upgrade.backupFolder = target.path
            setActiveUpgrade(upgrade)
        }
        refreshBackups()
    }

    /// Returns to `<servers folder>/GilaMonster/backups/<server name>`. Backups already made stay where they are.
    public func useDefaultBackupFolder() {
        profile.backup.destination = nil
        pinBackupFolder()
        refreshBackups()
    }

    public func refreshBackups() { backups = Backups.listAll(profile) }

    /// Takes a consistent backup. While running, saving is paused so the world doesn't change underneath it.
    @discardableResult
    public func backupNow(trigger: String = "manual", scope: BackupScope? = nil) async throws -> BackupRecord {
        guard !AppMode.isSnapshot else { throw AppError(AppMode.snapshotRefusal) }
        guard !backingUp else { throw AppError("A backup is already running.") }
        guard state == .running || state.canStart else { throw AppError("Wait until the server has finished starting or stopping.") }
        // Observed: Folia has no save-off or save-all, so a running world can't be held still.
        if state == .running, profile.software.flavor == .folia {
            throw AppError("Folia can't pause saving, so it can only be backed up while stopped. Stop the server, then back up.")
        }
        guard stopWait == nil else { throw AppError("The server is waiting to stop, so it isn't backed up now. Back up once it has stopped: a stopped server needs no pause.") }
        backingUp = true
        defer { backingUp = false }
        pinBackupFolder()
        let previousActivity = activity
        setActivity("Backing up…")
        defer { setActivity(previousActivity) }
        // K691, K923: saving is paused only while the worlds are cloned, then turned back on and confirmed, and only then
        // is everything else cloned. The archive is made from the clone. When a clone isn't possible, the live files are
        // archived with saving paused, and it's turned back on, and confirmed, however the backup ends.
        let effectiveScope = scope ?? profile.backup.scope
        var hold: SavingHold?
        var clone: URL?
        // BlueMap's map folders the clone left out of the live files (K1023 part F).
        var cloneLeftOut: [String] = []
        var notes: [String] = []
        // Before anything that can throw, so every way out removes the clone and turns saving back on.
        defer {
            if let clone { Self.removeClone(clone) }
            if let hold, !hold.ended { Task { await self.endSavingPause(hold, after: "a backup") } }
        }
        // K1023: where the backup goes, and whether it fits there, is settled before anything is cloned or paused, so a
        // backup that would be refused costs the server nothing, and the archive starts as soon as the clone is made.
        var into: URL?
        // Drive caps (D213): each place is checked against its drive's cap, after what could be removed to make room.
        sweepLeftoverPartials()
        // Sized once, here, and handed to create, which no longer walks the clone again (K1023). A backup folder inside
        // the server folder isn't counted, as it isn't archived.
        let scopeItems = Backups.items(paths.root, scope: effectiveScope)
        // BlueMap's drawn maps, when the switch is on, aren't counted either (K1023 part F).
        func sized(for destination: URL) -> Int64 {
            Backups.archived(Backups.withoutDestination(scopeItems, root: paths.root, destination: destination), profile: profile, root: paths.root).items
                .reduce(Int64(0)) { $0 + FileOps.directorySize(paths.root.appendingPathComponent($1).resolvingSymlinksInPath()) }
        }
        // Sized for the server's own folder to choose where to go, then again for the place chosen (K1023 review).
        var sourceBytes = sized(for: Backups.destination(profile))
        let everything = Backups.listAll(profile)
        let estimate = BackupCaps.estimate(records: everything, scope: effectiveScope, sourceBytes: sourceBytes)
        // The drive-only rule (D250, 2026-11-21): the destination's drive or nothing. No other drive, and never the Mac's disk.
        if let rule = profile.backup.fallback, !noteBackupDrive() {
            if case .skip(let why) = rule.decide(connected: false, missingSince: profile.backup.driveMissingSince, now: Date(),
                                                  driveName: DriveCheck.name(Backups.destination(profile))) {
                backupDriveMissing(why)
                throw AppError("This backup was skipped. " + why)
            }
        }
        var capPlans: [String: (plan: BackupCaps.Plan, cap: DriveCap, folders: [URL])] = [:]
        var claimTarget: URL?
        func capChecked(_ t: SmartBackup.Target) -> SmartBackup.Target {
            guard t.usable else { return t }
            let folder = URL(fileURLWithPath: t.path, isDirectory: true)
            guard let ctx = capContext(folder, records: everything) else { return t }
            let plan = BackupCaps.plan(used: BackupCaps.used(ctx.folders), cap: ctx.cap, estimate: estimate, onDrive: ctx.onDrive,
                                       all: everything, tierDrops: tierDrops(everything))
            guard plan.fits else { return SmartBackup.Target(path: t.path, usable: false, reason: plan.reason) }
            capPlans[t.path] = (plan, ctx.cap, ctx.folders)
            return t
        }
        if profile.backup.fallback == nil, Self.routineTriggers.contains(trigger), !profile.backup.smart.targets.isEmpty {
            let needed = sourceBytes
            let folders = profile.backup.smart.targets.map { Backups.targetFolder($0, for: profile) }
            let checked = SmartBackup.check(folders.map(\.path), needed: needed).map(capChecked)
            let own = capChecked(SmartBackup.check([Backups.destination(profile).path], needed: needed)[0])
            guard let chosen = SmartBackup.choose(checked, fallback: own) else {
                let why = (checked + [own]).map { "\($0.path): \($0.reason)" }.joined(separator: " ")
                if !capPlans.isEmpty || (checked + [own]).contains(where: { $0.reason.contains(" cap ") }) { capSkipped(why) }
                throw AppError("No storage has room for this backup. " + why)
            }
            let skipped = checked.prefix { $0.path != chosen.path }.map { "\($0.path): \($0.reason)" }
            lastBackupWhere = chosen.path + (skipped.isEmpty ? "" : ". Passed over: " + skipped.joined(separator: " "))
            if !skipped.isEmpty {
                appendWrapper("Backing up to \(chosen.path). Passed over: \(skipped.joined(separator: " "))", level: .info)
                // Kept as an issue so the reason outlasts the app's memory (it was lost once, 2026-11-15).
                let now = Date()
                let detail = "This backup went to \(chosen.path) instead. " + skipped.joined(separator: " ")
                reportIssue(IssueRecord(
                    id: "wrapper:backup-target-passed-over", ruleID: "wrapper-backup-target", title: "A backup skipped your first storage choice", severity: .warning, category: "Backups",
                    explanation: detail, steps: ["Check the drive is plugged in.", "If it is, check GilaMonster may use it in System Settings > Privacy & Security > Files and Folders.", "The Backups page shows each storage's state now."],
                    action: IssueAction(page: "backups", label: "Open Backups"), sample: detail, firstSeen: now, lastSeen: now))
            } else {
                dropIssue("wrapper:backup-target-passed-over")
            }
            into = URL(fileURLWithPath: chosen.path, isDirectory: true)
            // Claimed only once the place checks below pass, so a refused backup writes nothing there (K1023 review).
            if chosen.path != Backups.destination(profile).path { claimTarget = into }
        } else {
            let own = capChecked(SmartBackup.Target(path: (into ?? Backups.destination(profile)).path, usable: true, reason: "Ready."))
            if !own.usable {
                capSkipped(own.reason)
                throw AppError("This backup was skipped, so the drive stays under its cap. \(own.reason)")
            }
        }
        let writeTo = into ?? Backups.destination(profile)
        let chosenCap = capPlans[writeTo.path]
        // A backup folder inside a server item that holds more than backups is refused before anything is cloned or
        // paused, so the item is never dropped from the backup or copied into itself (K1023 review).
        if let why = Backups.nestedDestinationRefusal(scopeItems, root: paths.root, destination: writeTo) { throw AppError(why) }
        // What the clone and the archive leave out is what writeTo holds, so that's what's counted.
        if writeTo.standardizedFileURL.path != Backups.destination(profile).standardizedFileURL.path { sourceBytes = sized(for: writeTo) }
        // The cheap checks create makes, made now too. What the cap's plan will remove counts as room.
        if let why = Backups.preflight(writeTo, needed: sourceBytes, freed: chosenCap?.plan.remove.reduce(Int64(0)) { $0 + $1.size } ?? 0) {
            throw AppError(why)
        }
        // Claimed only now, so a refused backup has written nothing in the smart target (K1023 review).
        if let claimTarget { try Backups.claim(claimTarget, for: profile.id) }
        var cloneWatch: CloneSpaceWatch?
        var cloneStarted: Date?
        if state == .running, let server = process {
            // The slow looking is done before saving is paused.
            var prepared = await prepareClone(scope: effectiveScope, destination: writeTo)
            clone = prepared.clone?.folder
            cloneLeftOut = prepared.clone?.mapTilesLeftOut ?? []
            // K1023: the Mac's disk holding the clone is watched from now until the archive is done. Checked once
            // before saving is paused, so a disk already short refuses with the server untouched.
            if let folder = prepared.clone?.folder {
                let watch = CloneSpaceWatch(folder)
                prepared.clone?.spaceWatch = watch
                cloneWatch = watch
                if let why = watch.check() { throw heldStopError(CloneStop.diskLow(why)) }
            }
            let paused: (hold: SavingHold, saved: Bool)
            do { paused = try await beginSavingPause(for: "a backup") } catch is CancellationError {
                throw CopyWaitCalledOff(message: "The backup was called off while it waited for another backup tool. Nothing was copied.")
            }
            // Counted from save-off, after any wait for the other tool (K943).
            let pausedAt = Date()
            cloneStarted = pausedAt
            hold = paused.hold
            if !paused.saved { appendWrapper("The server didn't confirm its save in time. Backing up anyway.", level: .warn) }
            // Saving was off before this pause, so the copy was made with it off, and nothing here kept it off (K943).
            let leftOff = paused.hold.group?.leftOffByOwner == true
            if leftOff {
                notes.append("Saving was already off when this backup began. GilaMonster didn't turn it off and left it as it was. GilaMonster can't tell whether something turned saving back on while the worlds were copied, so they may not match each other exactly.")
            }
            if !paused.hold.first, !paused.hold.ended {
                appendWrapper("Another of GilaMonster's copies of this server already has saving paused, so this backup shares that pause. Saving goes back on when the last of them ends.", level: .info)
            }
            if let prepared = prepared.clone {
                let plan = prepared.plan
                var gone: [String]
                do {
                    gone = try await copyHeld(prepared, hold: paused.hold, server: server, deadline: pausedAt.addingTimeInterval(Self.backupPauseLimit))
                } catch {
                    await endSavingPause(paused.hold, after: "a backup that was stopped")
                    throw heldStopError(error)
                }
                let reply = await endSavingPause(paused.hold, after: "copying the worlds for a backup")
                dropIssue(Self.pauseLimitIssue)
                let seconds = Int(Date().timeIntervalSince(pausedAt).rounded())
                let files = plan.held.count - plan.worlds.count
                let rest = plan.after.isEmpty ? "" : " Copying the other \(plan.after.count) item\(plan.after.count == 1 ? "" : "s") now"
                let worldWords = "\(plan.worlds.count) world folder\(plan.worlds.count == 1 ? "" : "s") and \(files) file\(files == 1 ? "" : "s")"
                appendWrapper(reply == .stillHeld
                              ? "The worlds were copied in \(seconds) s (\(worldWords)). Saving stays paused until GilaMonster's other copy of this server finishes.\(rest.isEmpty ? "" : rest + ".")"
                              : reply == .leftOff
                              ? "Saving was already off, so GilaMonster left it off while \(worldWords) were copied, in \(seconds) s.\(rest.isEmpty ? "" : rest + ".")"
                              : "Saving was paused for \(seconds) s while \(plan.worlds.count) world folder\(plan.worlds.count == 1 ? "" : "s") and \(files) file\(files == 1 ? "" : "s") were copied.\(rest.isEmpty ? "" : rest + ", with saving on.")", level: .info)
                let careful = plan.why.keys.sorted().map { "\($0) (\(plan.why[$0]!))" }
                if !careful.isEmpty { appendWrapper("Copied with saving paused, to be safe: \(careful.joined(separator: "; ")).", level: .info) }
                if reply == .alreadyOn {
                    notes.append("Saving was turned back on by something else while the worlds were being copied, so they may not match each other exactly.")
                    appendWrapper("Something turned saving back on while the worlds were being copied. The backup is kept, with a note.", level: .warn)
                }
                do { gone += try await copyAfter(prepared) } catch {
                    if case .failed(let item, let why)? = error as? CloneStop {
                        throw AppError("The worlds were copied, but \(item) couldn't be, so no backup was made. \(why)")
                    }
                    throw heldStopError(error)
                }
                if !gone.isEmpty {
                    let shown = gone.prefix(3).map { FileOps.relative(URL(fileURLWithPath: $0), to: paths.root) }.joined(separator: ", ")
                    let line = "\(gone.count) file\(gone.count == 1 ? " was" : "s were") removed by the server while being copied, so \(gone.count == 1 ? "it isn't" : "they aren't") in this backup: \(shown)\(gone.count > 3 ? " and others" : "")."
                    appendWrapper(line, level: .info)
                    notes.append(line)
                }
            } else {
                appendWrapper("The files can't be cloned (\(prepared.whyNot ?? "unknown")), so saving stays paused while the backup is made.", level: .info)
            }
        }
        // And once more before the archive starts, and before any old backup is removed for the cap.
        if let why = cloneWatch?.check() { throw heldStopError(CloneStop.diskLow(why)) }
        var capWatch: (@Sendable () -> String?)?
        // Removed only once the clone is made, so a backup stopped before then leaves the old backups alone.
        if let chosen = chosenCap {
            for doomed in chosen.plan.remove { try? Backups.delete(doomed, profile: profile) }
            if !chosen.plan.remove.isEmpty {
                appendWrapper(chosen.plan.reason, level: .info)
                recordEvent(.backup, "Made room under the backup cap", detail: chosen.plan.reason)
            }
            capWatch = BackupCaps.watch(chosen.folders, cap: chosen.cap)
        }
        // For progress: the last backup of this kind, or half the files' size when there's none (worlds compress about that much).
        let expectedSize = everything.filter { $0.scope == effectiveScope }.max(by: BackupCaps.older)?.size ?? sourceBytes / 2
        let stopIf: (@Sendable () -> String?)? = cloneWatch == nil ? capWatch : { [capWatch, cloneWatch] in capWatch?() ?? cloneWatch?.check() }
        var record: BackupRecord
        do {
            // A clone already left BlueMap's maps out when the switch is on, so create records what it left out.
            record = try await Backups.create(profile, root: clone ?? paths.root, trigger: trigger, scope: scope, into: into, alsoStopIf: stopIf, expected: expectedSize,
                                              note: notes.isEmpty ? nil : notes.joined(separator: " "), needed: sourceBytes,
                                              mapTiles: clone == nil ? .asSet : .leftOutByClone(cloneLeftOut))
        } catch {
            // The clone's disk ran short while tar ran: said as that, and the clone goes with the defer.
            if let why = cloneWatch?.tripped { throw heldStopError(CloneStop.diskLow(why)) }
            throw error
        }
        if let clone, let cloneStarted { await logCloneDivergence(clone, since: cloneStarted, watch: cloneWatch) }
        if let hold, !hold.ended {
            // No clone: the archive was made from the live files, so a save-on by someone else during it matters (K943).
            if await endSavingPause(hold, after: "a backup") == .alreadyOn {
                let line = "Saving was turned back on by something else while the files were being archived, so the worlds may not match each other exactly."
                appendWrapper("Something turned saving back on while the backup was being made. The backup is kept, with a note.", level: .warn)
                record.warning = [record.warning, line].compactMap { $0 }.joined(separator: " ")
                try? Backups.rewriteSidecar(record, in: into ?? Backups.destination(profile))
            }
        }
        record.location = (into ?? Backups.destination(profile)).path
        profile.backup.lastRun = record.date
        if Self.routineTriggers.contains(trigger) { profile.backup.playedSinceBackup = false }
        if profile.backup.smart.tiered {
            for doomed in SmartBackup.tieredPrunable(Backups.listAll(profile), config: profile.backup.smart, protecting: record.fileName) {
                try? Backups.delete(doomed, profile: profile)
            }
        } else {
            Backups.prune(profile, protecting: record.fileName)
        }
        await copyToMirror(record)
        refreshBackups()
        dropIssue("wrapper:backup-cap-skipped")
        checkCapWarning(writeTo)
        appendWrapper("Backup finished: \(Format.bytes(record.size)).", level: .info)
        recordEvent(.backup, "Backed up", detail: "\(Format.bytes(record.size)), \(trigger)")
        return record
    }

    /// K1023: how far the clone and the live server drifted apart while the archive was made, for the log. Runs off the
    /// main thread at utility priority, within CloneDivergence's budgets, and stops at Quit.
    func logCloneDivergence(_ clone: URL, since: Date, watch: CloneSpaceWatch?) async {
        let live = paths.root
        let quit = BackupClones.stopCheck(since: BackupClones.stopCount)
        // The clone stays alive while it's measured, so a disk running short stops the walk too (K1023 review).
        let stop: @Sendable () -> String? = { quit() ?? watch?.check() }
        let result = await Task.detached(priority: .utility) { CloneDivergence.measure(clone: clone, live: live, since: since, stopIf: stop) }.value
        let said = CloneDivergence.line(result, freeBefore: watch?.freeAtStart, freeAfter: watch?.freeNow())
        appendWrapper(said.text, level: said.warn ? .warn : .info)
    }

    // MARK: Drive caps (D213)

    /// Works out backupDriveWarning off the main thread, since it sizes backup folders. A capped drive warns at
    /// BackupCaps.warnShare of its cap; an uncapped one when its free space wouldn't fit another backup like the last.
    public func refreshDriveWarning() async {
        let folders = backupFolders
        let lastSize = backups.first?.size ?? 0
        let caps = BackupCaps.all()
        let warning: String? = await Task.detached(priority: .utility) {
            var seen = Set<String>()
            for folder in folders {
                guard let drive = BackupCaps.driveID(for: folder), seen.insert(drive.id).inserted else { continue }
                let onDrive = folders.filter { BackupCaps.driveID(for: $0)?.id == drive.id }
                if let cap = caps[drive.id] {
                    if let w = BackupCaps.warning(used: BackupCaps.used(onDrive), cap: cap) { return w }
                } else if lastSize > 0, FileManager.default.fileExists(atPath: folder.path),
                          let free = FileOps.freeSpace(at: folder), Double(free) < Double(lastSize) * BackupCaps.growth {
                    return "\(drive.name) has \(Format.bytes(free)) free, less than another backup like the last one (\(Format.bytes(lastSize))) needs."
                }
            }
            return nil
        }.value
        backupDriveWarning = warning
    }

    /// What a restore says when it kept a live folder holding only backups in place of the archive's older copy
    /// (K1023 seventh review), or nil.
    static func keptLiveNote(_ names: [String]) -> String? {
        names.isEmpty ? nil : "Kept \(names.sorted().joined(separator: ", ")) as it is: it now holds only backups, so the backup's older copy wasn't put back."
    }

    func noteKeptLive(_ names: [String]) {
        if let note = Self.keptLiveNote(names) { appendWrapper(note, level: .info) }
    }

    /// Every folder this server keeps backups in.
    public var backupFolders: [URL] {
        Backups.allFolders(profile)
    }

    /// The cap for the drive holding `folder`, this server's folders on that drive, and its backups there.
    func capContext(_ folder: URL, records: [BackupRecord]) -> (cap: DriveCap, folders: [URL], onDrive: [BackupRecord])? {
        guard let drive = BackupCaps.driveID(for: folder), let cap = BackupCaps.all()[drive.id] else { return nil }
        var sameDrive: [String: Bool] = [:]
        func onDrive(_ path: String) -> Bool {
            if let known = sameDrive[path] { return known }
            let yes = BackupCaps.driveID(for: URL(fileURLWithPath: path, isDirectory: true))?.id == drive.id
            sameDrive[path] = yes
            return yes
        }
        let folders = ([folder] + backupFolders).filter { onDrive($0.path) }
        let here = records.filter { onDrive($0.location ?? Backups.destination(profile).path) }
        return (cap, folders, here)
    }

    /// The backups this server's keeping rules would drop anyway; a cap removes these first.
    func tierDrops(_ records: [BackupRecord]) -> Set<String> {
        let drops = profile.backup.smart.tiered
            ? SmartBackup.tieredPrunable(records, config: profile.backup.smart)
            : Backups.prunable(records, keepLast: max(1, profile.backup.keepLast), keepDays: profile.backup.keepDays)
        return Set(drops.map(\.fileName))
    }

    /// One drive this server keeps backups on, for the Backups page.
    public struct DriveUse: Identifiable, Sendable {
        public var id: String
        public var name: String
        /// A folder on that drive, to set its cap by.
        public var folder: URL
        public var used: Int64
        public var cap: Int64?
        public var warning: String?
    }

    /// Each drive this server's backups use (connected ones only), with what GilaMonster's backups take there and its cap.
    public func driveUse() -> [DriveUse] {
        var seen = Set<String>()
        var out: [DriveUse] = []
        let caps = BackupCaps.all()
        for folder in backupFolders {
            guard FileOps.exists(folder) || FileOps.exists(folder.deletingLastPathComponent()),
                  let drive = BackupCaps.driveID(for: folder), seen.insert(drive.id).inserted else { continue }
            let folders = backupFolders.filter { BackupCaps.driveID(for: $0)?.id == drive.id }
            let used = BackupCaps.used(folders)
            let cap = caps[drive.id]
            out.append(DriveUse(id: drive.id, name: drive.name, folder: folder, used: used, cap: cap?.bytes,
                                warning: cap.flatMap { BackupCaps.warning(used: used, cap: $0) }))
        }
        return out
    }

    private func checkCapWarning(_ folder: URL) {
        guard let ctx = capContext(folder, records: backups) else { dropIssue("wrapper:backup-cap-near"); return }
        guard let text = BackupCaps.warning(used: BackupCaps.used(ctx.folders), cap: ctx.cap) else { dropIssue("wrapper:backup-cap-near"); return }
        let now = Date()
        reportIssue(IssueRecord(
            id: "wrapper:backup-cap-near", ruleID: "wrapper-backup-cap", title: "Backups are near their cap on \(ctx.cap.name)", severity: .warning, category: "Backups",
            explanation: text, steps: ["Raise the cap on the Backups page if the drive has room to share.", "Or pin the backups you want to keep for sure."],
            action: IssueAction(page: "backups", label: "Open Backups"), sample: text, firstSeen: now, lastSeen: now))
    }

    private func capSkipped(_ why: String) {
        let now = Date()
        reportIssue(IssueRecord(
            id: "wrapper:backup-cap-skipped", ruleID: "wrapper-backup-cap", title: "A backup was skipped to stay under a drive's cap", severity: .error, category: "Backups",
            explanation: "Nothing was removed and nothing was written. \(why)",
            steps: ["Raise the cap on the Backups page, if the drive has room to share.", "Or unpin or delete older backups you don't need.", "Or add another storage drive on the Backups page."],
            action: IssueAction(page: "backups", label: "Open Backups"), sample: why, firstSeen: now, lastSeen: now))
        raiseAlert("A backup was skipped", "It would have gone over a drive's backup cap. \(why)")
    }

    /// For the drive-only rule: is the destination's drive connected now? Records when it was last seen and since when
    /// it's been missing, so the fallback waits for a whole absence. Does nothing without the rule.
    @discardableResult
    public func noteBackupDrive(now: Date = Date()) -> Bool {
        guard profile.backup.fallback != nil else { return true }
        let connected = DriveCheck.isConnected(Backups.destination(profile))
        if connected {
            if profile.backup.driveMissingSince != nil { profile.backup.driveMissingSince = nil }
            // Saved at most every ten minutes, so ticking doesn't rewrite the settings file.
            if profile.backup.driveLastSeen.map({ now.timeIntervalSince($0) > 600 }) ?? true { profile.backup.driveLastSeen = now }
            dropIssue("wrapper:backup-drive-missing")
        } else if profile.backup.driveMissingSince == nil {
            profile.backup.driveMissingSince = now
        }
        noteFallbackBackups()
        return connected
    }

    /// Skip and warn, each time: a backup that couldn't go to its drive.
    private func backupDriveMissing(_ why: String) {
        let now = Date()
        reportIssue(IssueRecord(
            id: "wrapper:backup-drive-missing", ruleID: "wrapper-backup-drive", title: "A backup was skipped because its drive isn't connected", severity: .error, category: "Backups",
            explanation: why,
            steps: ["Plug the backup drive back in. The next backup goes to it.", "If it is plugged in, check GilaMonster may use it in System Settings > Privacy & Security > Files and Folders."],
            action: IssueAction(page: "backups", label: "Open Backups"), sample: why, firstSeen: now, lastSeen: now))
        raiseAlert("A backup was skipped", why)
    }

    /// Backups written to the fallback folder stay listed, with where they are, until they're moved or deleted.
    func noteFallbackBackups() {
        guard let rule = profile.backup.fallback else { dropIssue("wrapper:backup-on-fallback"); return }
        let folder = Backups.targetFolder(rule.path, for: profile)
        let held = Backups.owner(of: folder) == profile.id ? Backups.list(profile, in: folder) : []
        guard !held.isEmpty else { dropIssue("wrapper:backup-on-fallback"); return }
        let total = held.reduce(Int64(0)) { $0 + $1.size }
        let drive = DriveCheck.name(Backups.destination(profile))
        let back = DriveCheck.isConnected(Backups.destination(profile))
        let detail = "\(held.count) backup\(held.count == 1 ? " is" : "s are") on the Mac's own disk (\(Format.bytes(total))), in \((folder.path as NSString).abbreviatingWithTildeInPath), written while \(drive) was missing under an earlier rule. New backups never go there. "
            + (back ? "\(drive) is back, and new backups go to it. Move these to it when you like." : "They stay there until you move or delete them.")
        // Reported again only when the wording changes, so a tick doesn't count it up, and the drive coming back shows.
        if issues.first(where: { $0.id == "wrapper:backup-on-fallback" })?.sample == detail { return }
        dropIssue("wrapper:backup-on-fallback")
        let now = Date()
        reportIssue(IssueRecord(
            id: "wrapper:backup-on-fallback", ruleID: "wrapper-backup-fallback", title: "Some backups are on the Mac's own disk", severity: .warning, category: "Backups",
            explanation: detail,
            steps: ["Open the folder in Finder and move the backups (each .tar.gz with its .json) to the server's folder on \(drive).", "Or delete them on the Backups page once newer backups are on \(drive)."],
            action: IssueAction(page: "backups", label: "Open Backups"), sample: detail, firstSeen: now, lastSeen: now))
    }

    /// Partial files from a backup or copy cut short by a quit or crash. Only while nothing is being written.
    public func sweepLeftoverPartials() {
        guard !Backups.writing else { return }
        for (name, bytes) in BackupCaps.sweepPartials(backupFolders) {
            appendWrapper("Removed \(name) (\(Format.bytes(bytes))), left by a backup that was cut short.", level: .info)
        }
    }

    /// A problem here is reported loudly, but never fails the backup itself, which already exists.
    private func copyToMirror(_ record: BackupRecord) async {
        guard let path = profile.backup.mirror, !path.isEmpty, !isTrialCopy else { return }
        let folder = URL(fileURLWithPath: path, isDirectory: true)
        do {
            setActivity("Copying the backup to your second location…")
            try await Backups.mirror(record, profile: profile, to: folder)
            Backups.pruneMirror(profile, folder: folder, protecting: record.fileName)
            profile.backup.lastMirrored = Date()
            appendWrapper("Backup copied to \(path).", level: .info)
        } catch {
            appendWrapper("Couldn't copy the backup to your second location: \(error.localizedDescription)", level: .warn)
            let now = Date()
            reportIssue(IssueRecord(
                id: "wrapper:mirror-failed", ruleID: "wrapper-mirror", title: "A backup wasn't copied to your second location", severity: .warning, category: "Backups",
                explanation: "The backup itself is fine, but it's only in one place. \(error.localizedDescription)",
                steps: ["If it's on another drive, check it's connected.", "It's tried again with the next backup."],
                action: IssueAction(page: "backups", label: "Open Backups"), sample: error.localizedDescription, firstSeen: now, lastSeen: now))
            raiseAlert("A backup wasn't copied", error.localizedDescription)
        }
    }

    public func restoreBackup(_ record: BackupRecord) async throws {
        guard state.canStart else { throw AppError("Stop the server before restoring a backup.") }
        // Busy before the first wait, so Start can't slip in while the place check lists the archive (K1023 ninth
        // review); the defer releases it on every way out, a refusal included.
        try beginBusy("Restoring a backup")
        defer { endBusy() }
        // Before the safety backup, so a refused restore writes nothing (K1023 eighth review).
        let archive = Backups.folder(of: record, profile: profile).appendingPathComponent(record.fileName)
        if let why = await restorePlaceRefusal(record.scope, archive: archive, from: nil, lead: "The restore wasn't started", after: " No safety backup was made.") { throw AppError(why) }
        // Making the safety copy runs retention, which could otherwise remove the very backup being restored.
        let wasPinned = record.pinned
        if !wasPinned { try? Backups.setPinned(record, pinned: true, profile: profile) }
        defer { if !wasPinned { try? Backups.setPinned(record, pinned: false, profile: profile); refreshBackups() } }
        // A safety copy of the present first, in case this was a mistake. It's pinned so pruning can't take it.
        let safety = try await backupNow(trigger: "before-restore", scope: record.scope)
        try? Backups.setPinned(safety, pinned: true, profile: profile)
        Backups.trimSafetyCopies(profile)
        setActivity("Restoring backup…")
        defer { setActivity(nil) }
        let keptLive = try await Backups.restore(record, profile: profile, root: paths.root)
        noteKeptLive(keptLive)
        recordEvent(.restore, "Restored the backup from \(record.date.formatted(date: .abbreviated, time: .shortened))", detail: Self.keptLiveNote(keptLive))
        // A whole-folder backup knows exactly what it ran, so it can start straight away.
        if record.scope == .everything, let software = record.softwareState,
           FileOps.exists(paths.root.appendingPathComponent(software.jarName)) {
            var restored = software
            restored.lastCheck = profile.software.lastCheck
            profile.software = restored
            if let launch = record.launch { profile.launch = launch }
            softwareUpdate = nil
        } else if record.mcVersion != profile.software.mcVersion {
            // Restoring a world from an older version must put the matching version back in charge.
            profile.software.mcVersion = record.mcVersion
            profile.software.build = nil
            // Put the matching jar back if there is one. Without it, the start check refuses to run.
            let wanted = "-\(record.mcVersion)-"
            let rootJars = FileOps.children(paths.root).map(\.lastPathComponent).filter { $0.hasSuffix(".jar") }
            if let jar = rootJars.first(where: { $0.contains(wanted) }) {
                profile.software.jarName = jar
            } else if let jar = archivedJars.first(where: { $0.contains(wanted) }) {
                try? FileOps.move(paths.jarArchive.appendingPathComponent(jar), to: paths.root.appendingPathComponent(jar))
                profile.software.jarName = jar
            } else {
                notice = "This backup was made on Minecraft \(record.mcVersion). Download that version on the Software page before starting."
            }
        }
        await refreshPluginsAndConfigs()
        refreshBackups()
    }

    public func setPinned(_ record: BackupRecord, pinned: Bool) {
        try? Backups.setPinned(record, pinned: pinned, profile: profile)
        refreshBackups()
    }

    public func deleteBackup(_ record: BackupRecord) throws {
        try Backups.delete(record, profile: profile)
        refreshBackups()
    }

    // MARK: Upgrades

    /// A whole-folder archive of the server as it stands, proven readable, pinned so nothing prunes it.
    func makeRestorePoint() async throws -> BackupRecord {
        let worlds = Backups.worldFolders(paths.root)
        let record = try await backupNow(trigger: "before-upgrade", scope: .everything)
        try await Backups.verify(record, in: Backups.destination(profile), expectingWorlds: worlds)
        try Backups.setPinned(record, pinned: true, profile: profile)
        refreshBackups()
        appendWrapper("Restore point verified: \(worlds.joined(separator: ", ")) (\(Format.bytes(record.size))).", level: .info)
        return record
    }

    func setActiveUpgrade(_ upgrade: UpgradeRecord?) {
        activeUpgrade = upgrade
        if let upgrade { try? JSONStore.save(upgrade, to: paths.activeUpgrade) }
        else { try? FileManager.default.removeItem(at: paths.activeUpgrade) }
    }

    private func saveShelved() { try? JSONStore.save(shelved, to: paths.shelved) }

    /// Stops the server if it's running, for actions that need it down.
    /// Why a backup of the whole server into `folder` would be refused for where the folder sits, or nil. Asked before
    /// the server is stopped for work that makes such a backup, so a refusal leaves it running (K1023 review).
    func backupPlaceRefusal(_ folder: URL, lead: String = "The backup wasn't started", advice: String? = nil) -> String? {
        Backups.nestedDestinationRefusal(Backups.items(paths.root, scope: .everything), root: paths.root, destination: folder, lead: lead, advice: advice)
    }

    /// The refusal the restore would give for where its folders sit, or nil, asked before the server is stopped or
    /// anything is written, so a refusal leaves it running. Runs the restore's own checks (`Backups.checkRestore`),
    /// over every folder backups go to, the Shelf and the folder read from (K1023 eighth review). `archive` is nil for
    /// a restore point that isn't made yet.
    func restorePlaceRefusal(_ scope: BackupScope, archive: URL?, from folder: URL?, lead: String, after: String) async -> String? {
        placeCheckStandIn?(self)
        do {
            try await Backups.checkRestore(scope: scope, profile: profile, root: paths.root, archive: archive, from: folder)
            return nil
        } catch {
            let said = error.localizedDescription
            let start = "The restore wasn't started"
            return (said.hasPrefix(start) ? lead + said.dropFirst(start.count) : "\(lead): \(said)") + after
        }
    }

    /// For the checks only: called as the place check starts, so a check can see what's held while it runs.
    var placeCheckStandIn: ((ServerController) -> Void)?

    /// Sets the backup folder the owner picked. A folder inside the server folder that a backup would refuse, or
    /// that holds server files it would leave out, isn't taken, and nothing is written to it (K1023 third review).
    public func chooseBackupFolder(_ url: URL) throws {
        if let why = backupPlaceRefusal(url, lead: "That folder wasn't chosen, and nothing was changed") { throw AppError(why) }
        try? Backups.claim(url, for: profile.id)
        profile.backup.destination = url.path
        refreshBackups()
    }

    /// Runs a step that comes after the server was stopped, and if it fails, says the server is stopped. Those flows
    /// start the server again only when they finish, so a failure leaves it down (K1023 third review).
    func afterStop<T>(_ lead: String, _ body: () async throws -> T) async throws -> T {
        do { return try await body() } catch {
            throw AppError("\(lead) The server is stopped; start it again when you're ready. \(error.localizedDescription)")
        }
    }

    func stopAndWait(_ what: String) async throws {
        if state == .running || state == .starting { stop(by: .app(what)) }
        // A wait for another backup tool's copy has its own limit; the 3 minutes count from the stop being sent.
        while stopWait != nil { try? await Task.sleep(for: .milliseconds(250)) }
        // Don't Stop was chosen while it waited: nothing to wait for.
        if state == .running || state == .starting { throw AppError("The stop was called off, so nothing was changed.") }
        for _ in 0..<(180 * 4) where state.isLive { try? await Task.sleep(for: .milliseconds(250)) }
        guard state.canStart else { throw AppError("The server didn't stop, so nothing was changed.") }
    }

    /// Accepts the upgrade. Its restore point goes back to being an ordinary backup under the retention rules.
    public func keepUpgrade() {
        guard let upgrade = activeUpgrade else { return }
        let folder = URL(fileURLWithPath: upgrade.backupFolder, isDirectory: true)
        if let record = Backups.list(profile, in: folder).first(where: { $0.fileName == upgrade.backupFile }) {
            try? Backups.setPinned(record, pinned: false, profile: profile, in: folder)
        }
        setActiveUpgrade(nil)
        refreshBackups()
    }

    /// Returns to how things were before the upgrade. The upgraded state moves to the Shelf rather than being lost.
    /// If any step before the swap fails, the server is left exactly as it was.
    public func rollBackUpgrade() async throws {
        guard let upgrade = activeUpgrade else { return }
        let folder = URL(fileURLWithPath: upgrade.backupFolder, isDirectory: true)
        guard let record = Backups.list(profile, in: folder).first(where: { $0.fileName == upgrade.backupFile }) else {
            throw AppError("The restore point \(upgrade.backupFile) wasn't found in \(folder.path). If it's on an external drive, check it's connected. Nothing was changed.")
        }
        try await Backups.verify(record, in: folder, expectingWorlds: upgrade.worlds)
        // The restore point's own folder is checked too: as the server folder itself (an old setup), restoring from it
        // would move the archives and the Shelf aside and delete them (K1023 fifth review). The rollback always reads
        // from that folder, so the advice is the way that does work: move the restore point out and restore it from
        // the Backups list (K1023 sixth review).
        let rollbackAdvice = "The rollback reads the restore point from that folder, so choosing another backup folder won't help it. To go back anyway, move \(record.fileName) and its .json file to a folder outside the server folder, choose that folder as the backup folder, and restore it from the Backups list. The upgrade still waits for a decision after that restore; choose Keep to close it."
        if let why = backupPlaceRefusal(folder, lead: "The rollback wasn't started", advice: rollbackAdvice) { throw AppError(why + " Nothing was rolled back, and the server wasn't stopped.") }
        // The restore itself checks the backup folder as well, so a refusal there must come before the stop too
        // (K1023 sixth review).
        if let why = backupPlaceRefusal(Backups.destination(profile), lead: "The rollback wasn't started") { throw AppError(why + " Nothing was rolled back, and the server wasn't stopped.") }
        let shelfFolder = Backups.shelf(profile)
        // Checked before the stop, so a Shelf that can't be used leaves the server as it was (K1023 review).
        if let why = backupPlaceRefusal(shelfFolder) { throw AppError(why + " Nothing was rolled back, and the server wasn't stopped.") }
        // Every other folder the restore protects (storage, fallback, the second location and folders of backups the
        // settings no longer name) refuses here too, before the stop and the Shelf archive (K1023 eighth review).
        if let why = await restorePlaceRefusal(record.scope, archive: folder.appendingPathComponent(record.fileName), from: folder, lead: "The rollback wasn't started", after: " Nothing was rolled back, and the server wasn't stopped.") { throw AppError(why) }
        try await stopAndWait("to roll back an upgrade")
        setActivity("Moving the upgraded server to the Shelf…")
        defer { setActivity(nil) }
        let shelfRecord: BackupRecord
        do {
            // The Shelf's copy may be the only one of the upgraded server, so it keeps BlueMap's maps whatever the switch says.
            shelfRecord = try await Backups.create(profile, root: paths.root, trigger: "shelved", scope: .everything, into: shelfFolder, mapTiles: .keep)
            try await Backups.verify(shelfRecord, in: shelfFolder, expectingWorlds: Backups.worldFolders(paths.root))
        } catch {
            throw AppError("Nothing was rolled back: the upgraded server couldn't be put on the Shelf. The server is stopped; start it again when you're ready. \(error.localizedDescription)")
        }

        setActivity("Restoring the server from before the upgrade…")
        let current = profile.software
        let keptLive = try await afterStop("The rollback didn't finish: the restore point couldn't be put back. A copy of the upgraded server is in the Shelf folder as \(shelfRecord.fileName).") {
            try await Backups.restore(record, profile: profile, root: paths.root, from: folder)
        }
        noteKeptLive(keptLive)
        if current.jarName != upgrade.from.jarName, let jar = FileOps.child(current.jarName, of: paths.root) {
            try? FileManager.default.removeItem(at: jar)
        }
        var software = upgrade.from
        software.lastCheck = current.lastCheck
        profile.software = software
        softwareUpdate = nil
        shelved.insert(ShelvedUpgrade(
            label: upgrade.toLabel, software: current, fromLabel: upgrade.from.label,
            fileName: shelfRecord.fileName, size: shelfRecord.size), at: 0)
        saveShelved()
        setActiveUpgrade(nil)
        appendWrapper("Rolled back to \(software.label). The upgraded server is on the Shelf.", level: .info)
        recordEvent(.restore, "Undid: \(upgrade.toLabel)")
        await refreshPluginsAndConfigs()
        await refreshWorlds()
        refreshBackups()
    }

    /// Picks a shelved upgrade back up. What's running now gets a fresh restore point first.
    public func resumeShelved(_ entry: ShelvedUpgrade) async throws {
        let folder = Backups.shelf(profile)
        guard let record = Backups.list(profile, in: folder).first(where: { $0.fileName == entry.fileName }) else {
            throw AppError("That shelved upgrade's file is missing from \(folder.path).")
        }
        try await Backups.verify(record, in: folder, expectingWorlds: [])
        if let why = backupPlaceRefusal(Backups.destination(profile)) { throw AppError(why + " Nothing was changed, and the server wasn't stopped.") }
        if let why = await restorePlaceRefusal(record.scope, archive: folder.appendingPathComponent(record.fileName), from: folder, lead: "The shelved upgrade wasn't brought back", after: " Nothing was changed, and the server wasn't stopped.") { throw AppError(why) }
        try await stopAndWait("to bring back a shelved upgrade")
        let before = profile.software
        let worlds = Backups.worldFolders(paths.root)
        let point = try await afterStop("Nothing was changed: the restore point couldn't be made.") { try await makeRestorePoint() }
        setActivity("Bringing back \(entry.label)…")
        defer { setActivity(nil) }
        let keptLive = try await afterStop("The shelved upgrade wasn't brought back.") {
            try await Backups.restore(record, profile: profile, root: paths.root, from: folder)
        }
        noteKeptLive(keptLive)
        if before.jarName != entry.software.jarName, let jar = FileOps.child(before.jarName, of: paths.root) {
            try? FileManager.default.removeItem(at: jar)
        }
        var software = entry.software
        software.lastCheck = before.lastCheck
        profile.software = software
        setActiveUpgrade(UpgradeRecord(
            from: before, toLabel: entry.label, toFileName: entry.software.jarName,
            backupFile: point.fileName, backupFolder: Backups.destination(profile).path, worlds: worlds, size: point.size))
        // Its contents are live again, so the shelf copy has done its job.
        try? Backups.delete(record, profile: profile, in: folder)
        shelved.removeAll { $0.id == entry.id }
        saveShelved()
        await refreshPluginsAndConfigs()
        await refreshWorlds()
        refreshBackups()
    }

    public func deleteShelved(_ entry: ShelvedUpgrade) throws {
        let folder = Backups.shelf(profile)
        if let record = Backups.list(profile, in: folder).first(where: { $0.fileName == entry.fileName }) {
            try Backups.delete(record, profile: profile, in: folder)
        }
        shelved.removeAll { $0.id == entry.id }
        saveShelved()
    }

    // MARK: Worlds

    /// The installed Multiverse-Core's major version, if it's installed and enabled.
    public var multiverseMajor: Int? {
        guard let plugin = plugins.first(where: { $0.key == Multiverse.pluginKey && $0.enabled }) else { return nil }
        return LooseVersion(plugin.version)?.parts.first ?? 5
    }

    private var multiverseRemovesPlayers: Bool {
        Multiverse.supportsRemovePlayers(plugins.first { $0.key == Multiverse.pluginKey }.flatMap { LooseVersion($0.version) })
    }

    public func refreshWorlds() async {
        let p = paths
        worlds = await Task.detached(priority: .utility) { WorldScanner.scan(p) }.value
    }

    public struct WorldOperation: Equatable, Sendable {
        public var title: String
        /// Console lines from this point on belong to the operation.
        public var firstLineID: Int
        public var finished = false
        public var succeeded = false
    }

    private func requireMultiverse() throws -> Int {
        guard state == .running else { throw AppError("Start the server first: Multiverse does this work from inside it.") }
        guard let major = multiverseMajor else { throw AppError("Multiverse-Core isn't installed.") }
        guard worldOperation?.finished ?? true else { throw AppError("Another world action is still running.") }
        return major
    }

    /// Sends one Multiverse command and reports how it went. Output stays visible in the page.
    private func runWorldCommand(_ title: String, command: String, success: String, timeout: Duration = .seconds(120)) async {
        worldOperation = WorldOperation(title: title, firstLineID: nextLineID)
        send(command)
        // Stop waiting as soon as Multiverse says it can't, rather than sitting out the timeout.
        let line = await waitForLine(containingAny: [success] + Multiverse.failureTexts, timeout: timeout)
        worldOperation?.finished = true
        worldOperation?.succeeded = line?.lowercased().contains(success) ?? false
        // Multiverse saves worlds.yml just after reporting success.
        try? await Task.sleep(for: .seconds(1))
        await refreshWorlds()
    }

    public func createWorld(_ world: NewWorld) async throws {
        let major = try requireMultiverse()
        guard Multiverse.isValidName(world.name) else { throw AppError("World names can use letters, numbers, - and _.") }
        guard Multiverse.isValidSeed(world.seed) else { throw AppError("Seeds can use letters, numbers, - and _.") }
        await runWorldCommand("Creating \(world.name)", command: Multiverse.createCommand(world, major: major), success: Multiverse.successText(.create, major: major), timeout: .seconds(300))
    }

    public func importWorld(_ name: String, environment: WorldEnvironment) async throws {
        let major = try requireMultiverse()
        guard Multiverse.isValidName(name) else { throw AppError("Multiverse can't import a world with that name.") }
        await runWorldCommand("Importing \(name)", command: Multiverse.importCommand(name, environment: environment), success: Multiverse.successText(.importWorld, major: major), timeout: .seconds(300))
    }

    public func loadWorld(_ name: String) async throws {
        let major = try requireMultiverse()
        guard Multiverse.isValidName(name) else { throw AppError("Multiverse can't safely be given a world named that. World names can use letters, numbers, - and _.") }
        await runWorldCommand("Loading \(name)", command: Multiverse.loadCommand(name), success: Multiverse.successText(.load, major: major))
    }

    public func unloadWorld(_ world: WorldEntry) async throws {
        let major = try requireMultiverse()
        guard !world.isCore else { throw AppError("The server's own worlds can't be unloaded.") }
        guard Multiverse.isValidName(world.name) else { throw AppError("Multiverse can't safely be given a world named that. World names can use letters, numbers, - and _.") }
        await runWorldCommand("Unloading \(world.name)", command: Multiverse.unloadCommand(world.name, removePlayers: multiverseRemovesPlayers), success: Multiverse.successText(.unload, major: major))
    }

    /// Stops Multiverse managing a world. Its folder stays.
    public func removeWorldFromMultiverse(_ world: WorldEntry) async throws {
        let major = try requireMultiverse()
        guard !world.isCore else { throw AppError("The server's own worlds can't be removed.") }
        guard Multiverse.isValidName(world.name) else { throw AppError("Multiverse can't safely be given a world named that. World names can use letters, numbers, - and _.") }
        await runWorldCommand("Removing \(world.name) from Multiverse", command: Multiverse.removeCommand(world.name, removePlayers: multiverseRemovesPlayers), success: Multiverse.successText(.remove, major: major))
    }

    public func cloneWorld(_ world: WorldEntry, to target: String) async throws {
        let major = try requireMultiverse()
        guard Multiverse.isValidName(target), Multiverse.isValidName(world.name) else { throw AppError("World names can use letters, numbers, - and _.") }
        await runWorldCommand("Copying \(world.name) to \(target)", command: Multiverse.cloneCommand(world.name, to: target), success: Multiverse.successText(.clone, major: major), timeout: .seconds(600))
    }

    public func modifyWorld(_ world: WorldEntry, property: String, value: String) async throws {
        let major = try requireMultiverse()
        guard Multiverse.isValidName(world.name), value.range(of: #"^[A-Za-z0-9_ .:'&-]*\z"#, options: .regularExpression) != nil else {
            throw AppError("That value contains characters that can't be sent safely.")
        }
        await runWorldCommand("Setting \(property) on \(world.name)", command: Multiverse.modifyCommand(world.name, property: property, value: value, major: major), success: Multiverse.successText(.modify, major: major), timeout: .seconds(15))
    }

    /// Permanently deletes a world, after an automatic backup. A failed backup stops the delete.
    public func deleteWorld(_ world: WorldEntry) async throws {
        let major = try requireMultiverse()
        guard !world.isCore else { throw AppError("The server's own worlds can't be deleted here.") }
        guard Multiverse.isValidName(world.name) else { throw AppError("Multiverse can't delete a world with that name.") }
        try await backupNow(trigger: "before-world-delete", scope: .worlds)

        worldOperation = WorldOperation(title: "Deleting \(world.name)", firstLineID: nextLineID)
        let done = Multiverse.successText(.delete, major: major)
        send(Multiverse.deleteCommand(world.name, removePlayers: multiverseRemovesPlayers))
        // The prompt carries a one-time code. If confirmation is switched off, deletion just starts.
        let first = await waitForLine(containingAny: ["/mv confirm", done, "deleting world"], timeout: .seconds(20))
        if let first, let confirm = Multiverse.confirmCommand(fromPrompt: first) { send(confirm) }
        var deleted = first?.lowercased().contains(done) ?? false
        if !deleted, first != nil {
            deleted = await waitForLine(containing: done, timeout: .seconds(120))
        }
        worldOperation?.finished = true
        worldOperation?.succeeded = deleted
        try? await Task.sleep(for: .seconds(1))
        await refreshWorlds()
    }

    public func dismissWorldOperation() { worldOperation = nil }

    // MARK: Java

    public func installJava(major: Int) async throws {
        setActivity("Downloading Java \(major)…", progress: 0)
        defer { setActivity(nil) }
        _ = try await JavaManager.installTemurin(major: major) { [weak self] value in
            Task { @MainActor in self?.activityProgress = value }
        }
        runtimes = await JavaManager.discover()
    }

    public func stopTicker() { ticker?.cancel(); ticker = nil }
    /// For the checks: whether this server's ticker was ever started and is still going.
    var tickerIsRunning: Bool { ticker.map { !$0.isCancelled } ?? false }
}

#if DEBUG
extension ServerController {
    /// The made-up banners a debug snapshot can draw above the page (K815). `all` is one of each kind at once.
    public static let previewBannerNames = ["disk", "trial-running", "trial-open", "trial-passed", "trial-failed", "notice", "long-title", "external"]

    /// Debug snapshots only: puts made-up banners in the row above the page so they can be drawn. Nothing is behind
    /// them: no process, no test copy and no disk check. Each has a second line, as the real ones can.
    public func previewBanners(_ names: Set<String>) {
        previewingBanners = true
        let all = names.contains("all")
        if all || names.contains("disk") {
            diskWarning = "The drive holding this server has 1.2 GB free. Backups stop below 1 GB, and a server that can't save can lose its worlds, so free up space or move the backups to another drive."
        }
        if all || names.contains("notice") {
            notice = "This server's GilaMonster settings couldn't be read, so they're back to their defaults. The old file was kept as server.json.corrupt in its .gilamonster folder."
        }
        // One sentence just under the 120 characters a callout's title may run to, so it stays a title and wraps.
        if names.contains("long-title") {
            notice = "The made-up change to plugins/MadeUpPlugin3/config.yml and two more like it will happen at the next restart"
        }
        if all || names.contains("external") { state = .external(pid: 4321) }
        var report = TrialReport()
        report.booted = true
        report.seconds = 41
        var phase: TrialPhase?
        if names.contains("trial-running") { phase = .booting }
        if names.contains("trial-open") { phase = .open }
        if names.contains("trial-passed") { phase = .finished }
        if all || names.contains("trial-failed") {
            phase = .finished
            report.failedPlugins = ["MadeUpPlugin2", "MadeUpPlugin5"]
            report.problems = ["MadeUpPlugin2 couldn't read its config.yml: the value at storage.type isn't one it knows.", "MadeUpPlugin5 needs MadeUpPlugin2, which didn't load."]
            report.notes = ["The copy ran on port 25601 with the allowlist on, so nobody could join it."]
        }
        if let phase {
            trialChange = .pluginUpdate(name: "MadeUpPlugin1")
            trialReport = report
            trialPhase = phase
        }
    }
}
#endif
