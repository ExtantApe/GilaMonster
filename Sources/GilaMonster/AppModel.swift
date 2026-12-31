import AppKit
import OSLog
import GilaMonsterCore
import Observation
import SwiftUI
import UserNotifications

enum PageID: String, CaseIterable, Identifiable, Hashable {
    case overview, console, history, players, allowlist, worlds, plugins, software, lab, configs, resourcePacks, links, advisor, launch, backups, changes, cleanup
    var id: String { rawValue }
    /// The module a page belongs to. Nil for the essentials, which are always there.
    var module: AppModule? {
        switch self {
        case .worlds: .worlds
        case .players, .allowlist: .players
        case .history: .history
        case .cleanup: .cleanup
        case .resourcePacks: .resourcePacks
        case .links: .links
        case .advisor: .advisor
        case .lab: .lab
        default: nil
        }
    }
    @MainActor static var visible: [PageID] { allCases.filter { ($0.module.map(Modules.shared.isOn) ?? true) && !($0 == .lab && AdvisorTrial.isOn) } }
    var title: String {
        switch self {
        case .overview: "Overview"
        case .console: "Console"
        case .history: "History"
        case .players: "Players"
        case .allowlist: "Allowlist"
        case .worlds: "Worlds"
        case .cleanup: "Cleanup"
        case .plugins: "Plugins"
        case .resourcePacks: "Resource Packs"
        case .links: "Plugin Links"
        case .advisor: "Advisor"
        case .software: "Software"
        case .lab: "Lab"
        case .configs: "Configs"
        case .launch: "Launch"
        case .backups: "Backups"
        case .changes: "Changes"
        }
    }
    var icon: String {
        switch self {
        case .overview: "gauge.with.dots.needle.33percent"
        case .console: "terminal"
        case .history: "chart.xyaxis.line"
        case .players: "person.2"
        case .allowlist: "person.badge.plus"
        case .worlds: "globe.americas"
        case .cleanup: "sparkles"
        case .plugins: "puzzlepiece.extension"
        case .resourcePacks: "photo.stack"
        case .links: "link"
        case .advisor: "sparkle.magnifyingglass"
        case .software: "shippingbox"
        case .lab: "flask"
        case .configs: "slider.horizontal.3"
        case .launch: "bolt"
        case .backups: "externaldrive"
        case .changes: "clock.arrow.2.circlepath"
        }
    }
}

struct LabSetupRequest: Identifiable {
    let id = UUID()
    let then: @MainActor () -> Void
}

/// The list of servers and app-wide state.
@MainActor @Observable
final class AppModel {
    private(set) var servers: [ServerController] = []
    let lab: LabController
    /// K1330: the test jar and build library refresh. Off until turned on on the Software page.
    let buildCache = BuildCacheModel()
    /// Asks for the EULA before something that needs the Lab, then carries on with it.
    var labSetup: LabSetupRequest?
    /// A snapshot run draws every server in turn and must leave the saved choice alone (D226).
    var selectedID: UUID? { didSet { if !Self.isSnapshot { AppDefaults.store.set(selectedID?.uuidString, forKey: "selectedServer") } } }
    nonisolated static var isSnapshot: Bool { AppMode.isSnapshot }
    var page: PageID = .overview { didSet { if let id = Sections.section(of: page.rawValue)?.id { lastPage[id] = page } } }
    /// Opened from the toolbar while nothing is open, to look at ignored issues. Not saved: the panel goes back to
    /// showing itself only when there's something open (UX audit finding 2).
    var issuesOpenedByHand = false
    var showIssues = AppDefaults.store.object(forKey: "showIssues") as? Bool ?? true {
        didSet { AppDefaults.store.set(showIssues, forKey: "showIssues") }
    }
    var showAddServer = false
    /// The file open on the Configs page, so other pages can jump to one.
    var configPath: String?
    var showFolderSetup = AppPaths.asksForServersFolder
    var appUpdate: (version: String, url: URL)?
    var checkAppUpdates = AppDefaults.store.object(forKey: "checkAppUpdates") as? Bool ?? true {
        didSet { AppDefaults.store.set(checkAppUpdates, forKey: "checkAppUpdates") }
    }

    /// The page last open in each section, so a bead goes back to it (K786). Not saved between launches.
    var lastPage: [String: PageID] = [:]

    /// Sections with at least one page shown. Home is always there.
    var shownSections: [Sections.Section] { Sections.all.filter { !pages(in: $0).isEmpty } }
    /// The section the open page belongs to.
    var currentSection: Sections.Section { Sections.section(of: visiblePage.rawValue) ?? Sections.all[0] }
    /// A section's pages that are shown, in trail order.
    func pages(in section: Sections.Section) -> [PageID] {
        let visible = PageID.visible
        return section.pages.compactMap { PageID(rawValue: $0.key) }.filter { visible.contains($0) }
    }
    /// Opens a section at the page last used there, or its first page.
    func choose(_ section: Sections.Section) {
        let keys = PageID.visible.map(\.rawValue)
        if let key = Sections.landing(section, visible: keys, last: lastPage[section.id]?.rawValue), let target = PageID(rawValue: key) { page = target }
    }
    /// ⌃Tab and ⌃⇧Tab: the next or previous page on the trail, wrapping round.
    func stepTrail(by offset: Int) {
        let keys = pages(in: currentSection).map(\.rawValue)
        if let key = Sections.step(from: visiblePage.rawValue, in: keys, by: offset), let target = PageID(rawValue: key) { page = target }
    }
    /// What's waiting on a page, shown as its badge.
    func badge(for page: PageID, server: ServerController) -> Int {
        switch page {
        case .plugins: server.plugins.filter { server.updateOffer(for: $0) != nil }.count
        case .software: server.softwareUpdate == nil ? 0 : 1
        case .changes: server.pending.count
        case .advisor: AdvisorCenter.shared.count(server)
        default: 0
        }
    }
    func badges(_ server: ServerController) -> [String: Int] {
        Dictionary(uniqueKeysWithValues: PageID.visible.map { ($0.rawValue, badge(for: $0, server: server)) })
    }

    var selected: ServerController? { listed.first { $0.id == selectedID } ?? listed.first }
    /// The Lab stays on disk when its module is off, but isn't shown.
    var listed: [ServerController] { Modules.shared.isOn(.lab) && !AdvisorTrial.isOn ? servers : servers.filter { !$0.isLab } }
    /// The page to show, in case the one asked for belongs to a module that's off.
    var visiblePage: PageID { page.module.map(Modules.shared.isOn) ?? true ? page : .overview }
    var anyLive: Bool { servers.contains { $0.state.isLive || $0.trialIsLive } }
    /// Servers an earlier GilaMonster started and left running when it went away (K692). Their pid file is GilaMonster's
    /// own and names that very process, so stopping them with a SIGTERM (which saves) is safe. A copy running outside
    /// GilaMonster that it didn't start is never one of these, so no quit path signals it (K898 security review H1).
    var leftOver: [ServerController] { ServerController.leftOvers(servers) }

    static let drillLog = Logger(subsystem: Bundle.main.bundleIdentifier ?? "GilaMonster", category: "backup-drills")
    static let cloneLog = Logger(subsystem: Bundle.main.bundleIdentifier ?? "GilaMonster", category: "backup-clones")
    /// True when another GilaMonster with this bundle identifier is running. It may be part-way through a backup.
    static var anotherCopyIsRunning: Bool {
        guard let id = Bundle.main.bundleIdentifier else { return false }
        return NSRunningApplication.runningApplications(withBundleIdentifier: id).contains { $0.processIdentifier != ProcessInfo.processInfo.processIdentifier }
    }

    /// Hooks only, nothing started (K1024): a settings file read on the safe side because its seal was missing or wrong
    /// is shown in Settings and the menu and as one notice each, refused commands get their summary, and an ask that
    /// lapsed while the Mac slept ends as soon as it wakes, so a window left open can't answer it.
    private static func wireSessionNotices() {
        SettingsSeal.onNotice = { text in
            Task { @MainActor in
                SessionAccessService.shared.refreshSealNotices()
                SessionPrompts.notice(text, title: "A setting was read on the safe side")
            }
        }
        SessionAccessService.shared.onRefusedSummary = { text in SessionPrompts.notice(text, title: "Session commands refused") }
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated {
                SessionAccessService.shared.lapseWaiting()
                // An away pass whose time ran out while the Mac slept ends now, before any session can use it.
                SessionAccessService.shared.lapseAwayPass()
            }
        }
    }

    init() {
        let paths: [String] = JSONStore.load(AppPaths.registry, defaults: [])
        var opened = paths.compactMap { ServerController.open(root: URL(fileURLWithPath: $0, isDirectory: true)) }
        let lab = LabController(existing: opened.first(where: \.isLab))
        self.lab = lab
        if let found = lab.server, !opened.contains(where: { $0.id == found.id }) { opened.append(found) }
        servers = opened
        selectedID = (Self.isSnapshot ? nil : AppDefaults.store.string(forKey: "selectedServer").flatMap(UUID.init)) ?? servers.first?.id
        servers.forEach(Alerts.connect)
        // Session access: off until the owner turns it on in Settings, and never in a snapshot or the Advisor trial.
        SessionAccessService.shared.servers = { [weak self] in self?.servers ?? [] }
        SessionPrompts.shared.install()
        Self.wireSessionNotices()
        // A Keychain call that waits on the owner says so (K809): spoken, and as one Mac notification.
        KeychainWait.shared.onShown = { purposes in
            Announcer.say("\(Tone.warning.announcement.prefix): \(KeychainWait.spokenWait)", urgent: true, always: true)
            Alerts.keychainWait(purposes)
        }
        KeychainWait.shared.onCleared = { Alerts.keychainWaitEnded() }
        // A stop that waited for another backup tool's copy (K943): its banner goes away silently, so how it ended
        // is said, whether or not the server's window is open.
        ServerController.stopWaitEnded = { end in Announcer.say(end.words, urgent: true, force: true, always: true) }
        // How it ended is said too, every time: a second no in a row is still news.
        KeychainWait.shared.onOutcome = { outcome in Announcer.say(KeychainWait.spoken(outcome), urgent: outcome != .allowed, always: true) }
        // A run's lab is listed while it exists, and dropped when it's deleted.
        lab.onServerChanged = { [weak self] old, new in
            guard let self else { return }
            let wasSelected = self.selectedID == old?.id
            self.servers.removeAll { $0.id == old?.id || $0.id == new?.id }
            if let new { self.servers.append(new) }
            if wasSelected || self.selectedID == nil { self.selectedID = new?.id }
            self.saveRegistry()
        }
        // Everything that starts by itself at launch is in one place, and a snapshot skips all of it (K829).
        if !AppMode.isSnapshot { startAtLaunch() }
    }

    /// What GilaMonster starts by itself when it opens: servers set to start, tidying, sweeps, session access, the look
    /// for a new GilaMonster and the Lab's leftovers. A snapshot run never calls this (K829).
    private func startAtLaunch() {
        // K1330: off until turned on; runs only while the app is open.
        buildCache.start()
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.buildCache.wake() }
        }

        // A note left by a GilaMonster that went away while a server's saving was paused (K935): before any server
        // starts by itself, so the note is read against the servers as they were. Not while another GilaMonster runs,
        // since the pause could be its own.
        if !Self.anotherCopyIsRunning {
            for server in servers { Task { await server.resumeSavingIfMarked() } }
        }
        // Only servers with "Start when GilaMonster opens" on, which is off by default (owner, 2026-11-16).
        for server in LaunchStart.servers(servers, advisorTrial: AdvisorTrial.isOn, snapshot: AppMode.isSnapshot) {
            Task { await server.start() }
        }
        // Its own switch, off until someone turns it on.
        for server in servers where server.linksPageSettings.on && !server.isLab {
            do { try server.startLinksPage() } catch { server.linksPageError = error.localizedDescription }
        }
        // A server can be running when the app opens, and its players still need the pack's address to answer.
        servers.forEach { $0.startPackHostIfWanted() }
        // Backup clones left by a backup that was cut short (K799): removed now, before any backup can start. Skipped
        // in a snapshot, and when a backup or another copy of GilaMonster is running, since the clone could be theirs.
        for swept in BackupClones.sweep(besideServers: servers.map(\.paths.root), serversFolder: AppPaths.servers, backupRunning: Backups.writing || Self.anotherCopyIsRunning) {
            if let line = swept.result.line(swept.folder) { Self.cloneLog.notice("\(line, privacy: .public)") }
        }
        // A test copy left by a GilaMonster that went away while it had one (K935): only marked copies, and none with a
        // Java still running in it.
        for swept in TrialCopies.sweep(besideServers: servers.map(\.paths.root), serversFolder: AppPaths.servers, busy: TrialCopies.copying || Self.anotherCopyIsRunning) {
            if let line = swept.result.line(swept.folder) { Self.cloneLog.notice("\(line, privacy: .public)") }
        }
        // A backup drill's copy left by a GilaMonster that went away during the drill (K813): its Java is stopped if
        // it's still running, and the copy is removed. Only copies GilaMonster marked as its own. Off the main thread,
        // since stopping a Java can take a few seconds.
        if !AdvisorTrial.isOn {
            let roots = servers.map(\.paths.root)
            let backupFolders = servers.flatMap { server in [Backups.destination(server.profile)] + server.backups.map { Backups.folder(of: $0, profile: server.profile) } }
            let servers = AppPaths.servers, otherCopy = Self.anotherCopyIsRunning
            Task.detached(priority: .utility) {
                for swept in DrillCopies.sweep(besideServers: roots, serversFolder: servers, backupFolders: backupFolders, otherCopyRunning: otherCopy) {
                    if let line = swept.result.line(swept.folder) { Self.drillLog.notice("\(line, privacy: .public)") }
                }
            }
        }
        if !AdvisorTrial.isOn {
            // After the window is up, so a Keychain prompt can't hold up the launch. The settings key comes first: until
            // it's read, the settings and children marks count as off and on (K1024).
            // A save that fails for want of the key asks for it again (F11): once it's in hand, the settings are
            // read again and followed.
            SettingsSeal.onNoKey = {
                Task.detached(priority: .userInitiated) {
                    let got = SettingsSeal.readKey(create: true)
                    SettingsSeal.rereadDone()
                    guard got else { return }
                    await MainActor.run {
                        Task {
                            await SessionAccessService.shared.apply(SessionAccess.loadSettings())
                            SessionAccessService.shared.refreshSealNotices()
                        }
                    }
                }
            }
            Task {
                _ = await Task.detached(priority: .userInitiated) { SettingsSeal.readKey(create: true) }.value
                await SessionAccessService.shared.apply(SessionAccess.loadSettings())
                SessionAccessService.shared.refreshSealNotices()
            }
            // Entries older than 90 days go at launch, as well as daily while calls come in (F9).
            Task.detached(priority: .utility) { SessionAccess.trimRecords() }
        }
        if !AdvisorTrial.isOn { Alerts.ask() }
        if checkAppUpdates, !AdvisorTrial.isOn { Task { await lookForAppUpdate() } }
        // A lab left by a quit or crash in the middle of a run goes now, if it's GilaMonster's own and not running (D229).
        if !AdvisorTrial.isOn {
            Task { await lab.removeLeftover() }
        }
    }

    /// Runs something that needs the Lab, asking for the EULA first if it hasn't been accepted.
    func withLab(_ work: @escaping @MainActor () -> Void) {
        if lab.eulaAccepted { work() } else { labSetup = LabSetupRequest(then: work) }
    }

    /// The Lab page of the server it's modeled on. The lab itself is built only for a run.
    func openLabBoard() {
        guard let real = lab.model(from: servers) else { return }
        selectedID = real.id
        page = .lab
    }

    private func saveRegistry() {
        try? JSONStore.save(servers.map(\.paths.root.path), to: AppPaths.registry)
    }

    func add(_ controller: ServerController) {
        Alerts.connect(controller)
        if !servers.contains(where: { $0.id == controller.id }) { servers.append(controller) }
        selectedID = controller.id
        page = .overview
        saveRegistry()
    }

    /// Forgets a server. Its folder stays exactly where it is.
    func remove(_ controller: ServerController) {
        guard !controller.isLab else { return }
        AdvisorCenter.shared.share(controller, false)
        controller.stopTicker()
        servers.removeAll { $0.id == controller.id }
        if selectedID == controller.id { selectedID = servers.first?.id }
        saveRegistry()
    }

    func pathsChanged() { saveRegistry() }

    /// `source` is why everything is stopping (a quit, the Mac shutting down, a signal), for each server's stop file.
    func stopAll(by source: StopSource) async {
        // A stop held for another backup tool's copy (K943 review): with the main window closed nothing else would
        // show it, so a small panel says what the quit waits for, while anything waits.
        let quitWait = QuitStopWait.watch(servers)
        for server in servers {
            // A backup drill's throwaway server isn't on the list, and used to be left running (K813).
            server.stopDrill(by: source)
            server.stopTrialCopy()
            if server.isLab, lab.isBusy { server.forceStop(by: source) }
            if server.state.isLive { server.stop(by: source) }
        }
        // K943 second review: look straight after the stops were asked, so the panel doesn't wait for the timer.
        quitWait.look()
        // Left-over servers stop alongside, each asked to save and shut down (K692).
        await withTaskGroup(of: Void.self) { group in
            for server in leftOver { group.addTask { await server.stopExternalServer(by: source) } }
        }
        // A stop held for another backup tool's copy (K943) goes ahead at its source's limit, so this ends; the
        // 3 minutes for the stops themselves count from then.
        quitWait.look()
        // Only while GilaMonster quits, and only while a stop waits; the panel looks again each time round.
        while servers.contains(where: { $0.stopWait != nil }) { try? await Task.sleep(for: .milliseconds(250)); quitWait.look() }
        quitWait.end()
        for _ in 0..<(180 * 4) where anyLive { try? await Task.sleep(for: .milliseconds(250)) }
        DrillCopies.endAll()
    }

    /// Unsigned apps can't update themselves safely, so this only tells you where the new build is.
    func lookForAppUpdate() async {
        guard !AppMode.isSnapshot else { return }
        struct Release: Decodable { let tag_name: String; let html_url: String }
        guard let url = URL(string: "https://api.github.com/repos/\(GilaMonster.repository)/releases/latest"),
              let release = try? await HTTP.decode(Release.self, url),
              let latest = LooseVersion(release.tag_name), let current = LooseVersion(GilaMonster.version),
              latest > current, let page = URL(string: release.html_url) else { return }
        appUpdate = (release.tag_name, page)
    }
}

/// Tells you when something goes wrong and GilaMonster isn't in front of you.
@MainActor enum Alerts {
    static var enabled: Bool {
        get { AppDefaults.store.object(forKey: "macAlerts") as? Bool ?? true }
        set { AppDefaults.store.set(newValue, forKey: "macAlerts") }
    }

    static func connect(_ server: ServerController) {
        server.onAlert = { title, detail in show(title, detail) }
    }

    static func ask() {
        guard Bundle.main.bundleIdentifier != nil else { return }
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    /// One notification while a Keychain call waits on the owner, and only if macOS already allows notifications:
    /// nobody is asked for permission here.
    static func keychainWait(_ purposes: [KeychainWait.Purpose]) {
        guard Bundle.main.bundleIdentifier != nil else { return }
        let alertsOn = enabled
        let content = UNMutableNotificationContent()
        content.title = KeychainWait.title
        content.body = KeychainWait.notificationBody(purposes)
        content.sound = .default
        let request = UNNotificationRequest(identifier: KeychainWait.notificationID, content: content, trigger: nil)
        let center = UNUserNotificationCenter.current()
        center.getNotificationSettings { settings in
            guard KeychainWait.mayNotify(authorization: settings.authorizationStatus.rawValue, alertsOn: alertsOn) else { return }
            center.add(request)
        }
    }

    /// Takes the notification away once the wait is over, so it can't be read later as still true.
    static func keychainWaitEnded() {
        guard Bundle.main.bundleIdentifier != nil else { return }
        UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: [KeychainWait.notificationID])
        UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: [KeychainWait.notificationID])
    }

    private static func show(_ title: String, _ detail: String) {
        guard enabled, Bundle.main.bundleIdentifier != nil else { return }
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = detail
        content.sound = .default
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    @MainActor static var model: AppModel?

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    /// The last stop on every way out: nothing half-written is left behind (D213).
    /// A backup drill's Java is stopped and its copy removed here too, for a quit with no server running (K813).
    func applicationWillTerminate(_ notification: Notification) {
        Backups.cancelInFlight(wait: 2)
        DrillCopies.endAll()
        // A running away pass ends with the app: its away-pass-ended line is written, best effort (K1024 review F6).
        MainActor.assumeIsolated { SessionAccessService.shared.appWillQuit() }
    }

    /// Every build, release included: the quit handler reads why macOS is quitting the app (K650).
    func applicationWillFinishLaunching(_ notification: Notification) {
        NSAppleEventManager.shared().setEventHandler(self, andSelector: #selector(handleQuit(_:withReplyEvent:)),
                                                     forEventClass: AEEventClass(kCoreEventClass), andEventID: AEEventID(kAEQuitApplication))
    }

    /// Kept alive for the app's life: the handlers for being told to quit by a signal.
    private static var signalSources: [DispatchSourceSignal] = []
    private static var signalled = false

    @MainActor func applicationDidFinishLaunching(_ notification: Notification) {
        // Killed with SIGTERM, SIGHUP or SIGINT (killall, a script, a terminal), the app used to vanish and leave its
        // servers running with nobody to stop them (K692). Now it stops them with a save first, as at a shutdown.
        Self.signalSources = QuitSignals.watch { sig in MainActor.assumeIsolated { AppDelegate.quitOnSignal(sig) } }
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.willPowerOffNotification, object: nil, queue: .main) { _ in
            AppDelegate.poweringOff = true
        }
        #if DEBUG
        snapshotIfAsked()
        #endif
    }

    #if DEBUG
    /// A bitmap at the snapshot's screen pixels per point, so the picture shows what that screen would.
    nonisolated(unsafe) private static var snapshotScale: CGFloat = 2
    @MainActor private static func snapshotRep(_ host: NSView) -> NSBitmapImageRep? {
        let scale = snapshotScale
        guard scale != 1 else { return host.bitmapImageRepForCachingDisplay(in: host.bounds) }
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(host.bounds.width * scale), pixelsHigh: Int(host.bounds.height * scale), bitsPerSample: 8,
                                   samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)
        rep?.size = host.bounds.size
        return rep
    }

    /// Opens the real ask window on a made-up screen, uses all three "Need More Time" presses, and says what went wrong:
    /// content cut off with nothing to scroll to it, a top edge or middle that moved, a window that widened, grew past
    /// the screen or became key, a click guard that wasn't reset, or the first ask's Deny and Allow out of view. On a
    /// screen too short for every ask the list scrolls (K902), so it is held to that: the whole list can be scrolled to,
    /// and the first ask's buttons are in view without scrolling. The scroll area's VoiceOver label is checked in the
    /// source (SessionAskChecks), since SwiftUI builds its accessibility tree only for a connected assistive app.
    /// Opens the real quit question with a made-up backup, off screen, clicks Wait, and says what went wrong (K860
    /// review): Cancel Backup and Quit sliding into the place Wait left, either of the other buttons moving, Wait's
    /// place not kept, a press of Cancel Backup and Quit or Keep Using right after Wait counting, or one a moment later not counting.
    /// The presses are made outside any mouse event, the way a key press or a VoiceOver press arrives. Nothing is cancelled: the made-up question's cancel only counts.
    @MainActor private static func driveQuitQuestion(look: (NSView) -> Void) async -> [String] {
        let state = QuitDuringBackupState(reason: .user, progress: [
            BackupProgress(server: "Made-up Server", written: 12_300_000_000, expected: 47_000_000_000, started: Date().addingTimeInterval(-600))])
        var cancels = 0
        let asker = QuitDuringBackup.preview(state, origin: CGPoint(x: -8000, y: -8000)) { cancels += 1 }
        defer { asker.previewClose() }
        guard let panel = asker.previewPanel, let host = panel.contentView else { return ["MISSING quit: no quit question"] }
        look(host)
        try? await Task.sleep(for: .seconds(1.5))
        host.layoutSubtreeIfNeeded()
        // Where a button is on the screen, so a window fitted to new content still compares with the one before.
        func onScreen(_ button: QuitButton) -> CGRect? {
            guard let inWindow = asker.previewFrames[button], !inWindow.isNull else { return nil }
            let content = panel.contentRect(forFrameRect: panel.frame)
            return CGRect(x: content.minX + inWindow.minX, y: content.maxY - inWindow.maxY, width: inWindow.width, height: inWindow.height)
        }
        func moved(_ a: CGRect, _ b: CGRect) -> Bool { abs(a.minX - b.minX) > 0.5 || abs(a.minY - b.minY) > 0.5 || abs(a.width - b.width) > 0.5 }
        func words(_ r: CGRect) -> String { "x \(Int(r.minX.rounded() + 8000)), y \(Int(r.minY.rounded() + 8000)), \(Int(r.width.rounded())) wide" }
        guard let wait = onScreen(.wait), let cancel = onScreen(.cancelAndQuit), let keep = onScreen(.keepUsing) else { return ["MISSING quit: the buttons weren't drawn"] }
        var lines: [String] = []
        asker.chose(.wait)
        // A second press straight after Wait, as a key press or VoiceOver press arrives: no mouse event to go by.
        let fromPointer = [NSEvent.EventType.leftMouseDown, .leftMouseUp].contains(NSApp.currentEvent?.type)
        if fromPointer { lines.append("NOT A KEY quit: the press after Wait was made during a mouse event") }
        if asker.chose(.cancelAndQuit) || cancels > 0 { lines.append("UNGUARDED quit: a key or VoiceOver press on Cancel Backup and Quit straight after Wait counted") }
        // Focus is on Keep Using now, so a quick second press of Wait lands there; it must not drop the quit (K903 review).
        if asker.chose(.keepUsing) { lines.append("UNGUARDED quit: a press on Keep Using straight after Wait counted, dropping the quit") }
        // Laid out at once, before the window is fitted to its new content; just after it is fitted; and a while later.
        for (moment, delay) in [("before the fit", 0.0), ("at once", 0.15), ("later", 1.5)] {
            if delay > 0 { try? await Task.sleep(for: .seconds(delay)) }
            host.layoutSubtreeIfNeeded()
            guard let now = onScreen(.cancelAndQuit) else { lines.append("MISSING quit \(moment): Cancel Backup and Quit wasn't drawn"); continue }
            if now.intersects(wait) { lines.append("SLID quit \(moment): Cancel Backup and Quit is at \(words(now)), in the place Wait left at \(words(wait))") }
            if moved(now, cancel) { lines.append("MOVED quit \(moment): Cancel Backup and Quit went from \(words(cancel)) to \(words(now))") }
            if let k = onScreen(.keepUsing), moved(k, keep) { lines.append("MOVED quit \(moment): Keep Using GilaMonster went from \(words(keep)) to \(words(k))") }
            if let space = onScreen(.waitSpace) {
                if moved(space, wait) { lines.append("GAP quit \(moment): Wait's place went from \(words(wait)) to \(words(space))") }
            } else { lines.append("GAP quit \(moment): Wait's place at \(words(wait)) wasn't kept") }
        }
        // Past the guard, a deliberate click counts.
        if !asker.chose(.cancelAndQuit) || cancels != 1 { lines.append("STUCK quit: a press of Cancel Backup and Quit after the guard didn't count") }
        return lines
    }

    @MainActor private static func driveAskWindow(_ label: String, screen: CGRect, folder: String, look: (NSView) -> Void,
                                                  service given: SessionAccessService? = nil, firstInView: Bool = true) async -> [String] {
        let service = given ?? .preview(caller: "helper", action: .stop, server: "Made-up Survival World - Season Two Creative", wait: 107)
        let asking = SessionAskWindow(service: service)
        asking.previewScreen = screen
        asking.show()
        guard let panel = asking.previewPanel, let content = panel.contentView else { return ["MISSING \(label): no ask window"] }
        look(content)
        try? await Task.sleep(for: .seconds(2))
        let before = panel.frame
        var lines: [String] = []
        let pressed = Date()
        for _ in 0..<SessionAccessService.maxExtensions {
            service.previewExtend()
            try? await Task.sleep(for: .seconds(1))
        }
        let after = panel.frame
        // A list taller than the window must be inside a scroll area that holds all of it. Without one, the rest is cut off.
        let scroll = Self.scrollView(in: content)
        let reach = scroll.map { max($0.documentView?.frame.height ?? 0, $0.contentView.bounds.height) } ?? content.bounds.height
        let needed = asking.previewNeededHeight(width: scroll?.contentView.bounds.width ?? content.bounds.width)
        if needed > reach + 0.5 {
            lines.append("CLIPPED \(label): the content needs \(Int(needed.rounded())) pt and the window \(scroll == nil ? "gives it" : "scrolls through") \(Int(reach.rounded())), with no way to reach the rest")
        } else if needed > content.bounds.height + 0.5 {
            lines.append("NOTE \(label): the list scrolls, \(Int(needed.rounded())) pt in a window \(Int(content.bounds.height.rounded())) tall")
        }
        // The first ask's Deny and Allow, where they are in the window before anything is scrolled.
        let first = asking.previewFirstButtons
        if firstInView, first.isNull || first.minY < -0.5 || first.maxY > content.bounds.height + 0.5 || first.minX < -0.5 || first.maxX > content.bounds.width + 0.5 {
            lines.append("BUTTONS \(label): the first ask's Deny and Allow aren't fully in view (\(first.isNull ? "not drawn" : "\(Int(first.minY))...\(Int(first.maxY)) in \(Int(content.bounds.height)) pt"))")
        }
        // On every screen, the short one too, the top of the prompt with the server's name stays in view.
        if asking.previewContentTop < -0.5 { lines.append("TOPCUT \(label): the top \(Int((-asking.previewContentTop).rounded())) pt of the prompt is above the window") }
        if abs(after.maxY - before.maxY) > 0.5 { lines.append("MOVED \(label): the top edge went from \(Int(before.maxY)) to \(Int(after.maxY))") }
        if abs(after.midX - before.midX) > 0.5 || abs(after.width - before.width) > 0.5 { lines.append("WIDENED \(label): \(Int(before.width)) pt wide became \(Int(after.width))") }
        if after.minY < screen.minY - 0.5 { lines.append("OFFSCREEN \(label): the bottom is below the screen") }
        // Left alone, with the countdown running, the guard has to stay as it is, or no click would ever get through.
        let settled = AskPanelSize.shared.moved
        try? await Task.sleep(for: .seconds(2.5))
        if AskPanelSize.shared.moved != settled { lines.append("STUCK \(label): the click guard keeps being reset while nothing changes") }
        if panel.isKeyWindow { lines.append("FOCUS \(label): the window became key") }
        if AskPanelSize.shared.moved < pressed { lines.append("GUARD \(label): the click guard wasn't reset") }
        if let rep = snapshotRep(content) {
            content.cacheDisplay(in: content.bounds, to: rep)
            try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: folder).appendingPathComponent("ask-window-after-third-\(label).png"))
        }
        asking.hide()
        return lines
    }

    /// The first scroll view in a window's views, if it has one.
    @MainActor private static func scrollView(in view: NSView) -> NSScrollView? {
        if let scroll = view as? NSScrollView { return scroll }
        for sub in view.subviews { if let found = scrollView(in: sub) { return found } }
        return nil
    }

    /// Which side edges of a sheet's picture have content on them, below its top band (the Allow window's bead band
    /// runs edge to edge). The rule is `Overflow.edgeHasContent`.
    @MainActor private static func edgesWithContent(_ rep: NSBitmapImageRep, cut: Int = 0) -> [String] {
        let top = Int(12 * snapshotScale)
        guard rep.pixelsHigh > top + 4, rep.pixelsWide > 4 else { return [] }
        func column(_ x: Int) -> [(r: Int, g: Int, b: Int)] {
            (top..<rep.pixelsHigh).compactMap { y in
                guard let c = rep.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB) else { return nil }
                return (Int(c.redComponent * 255), Int(c.greenComponent * 255), Int(c.blueComponent * 255))
            }
        }
        var sides: [String] = []
        if Overflow.edgeHasContent(column(cut)) || Overflow.edgeHasContent(column(cut + 1)) { sides.append("left") }
        if Overflow.edgeHasContent(column(rep.pixelsWide - 1 - cut)) || Overflow.edgeHasContent(column(rep.pixelsWide - 2 - cut)) { sides.append("right") }
        return sides
    }

    /// Debug builds only: draws every page of every listed server to images, off screen, then quits.
    /// `GILAMONSTER_SNAPSHOT=<folder>`, for checking screens nobody has clicked yet. Starts nothing.
    @MainActor private func snapshotIfAsked() {
        guard let folder = AppMode.snapshotFolder, let model = Self.model else { return }
        // GILAMONSTER_SNAPSHOT_THEME=bold|quiet picks the theme for this run, without saving it.
        if let name = ProcessInfo.processInfo.environment["GILAMONSTER_SNAPSHOT_THEME"], let flavor = Palette.Flavor(rawValue: name) { Theme.flavor = flavor }
        // What the Mac would say about text, stood in for here, since a snapshot can't change System Settings (K820).
        // The type rules that follow are the app's own. Nothing is saved.
        //   GILAMONSTER_SNAPSHOT_PIXEL=on|off|auto   the Pixel font setting; auto is the first-launch default. On if unset.
        //   GILAMONSTER_SNAPSHOT_BODY=<points>       the system's body size (13 is the default Text Size)
        //   GILAMONSTER_SNAPSHOT_BOLD=1              Bold Text
        //   GILAMONSTER_SNAPSHOT_SCALE=1|2           screen pixels per point (2 if unset)
        //   GILAMONSTER_SNAPSHOT_CONTRAST=1          Increase Contrast
        let environment = ProcessInfo.processInfo.environment
        Self.snapshotScale = CGFloat(environment["GILAMONSTER_SNAPSHOT_SCALE"].flatMap(Double.init) ?? 2)
        let boldText = environment["GILAMONSTER_SNAPSHOT_BOLD"] != nil
        let pixel: Bool? = switch environment["GILAMONSTER_SNAPSHOT_PIXEL"] { case "off": false; case "auto": nil; default: true }
        TypeState.shared.fix(on: pixel, bodySize: environment["GILAMONSTER_SNAPSHOT_BODY"].flatMap(Double.init), boldText: boldText, scale: Double(Self.snapshotScale))
        Theme.snapshotContrast = environment["GILAMONSTER_SNAPSHOT_CONTRAST"] != nil
        func look(_ host: NSView) {
            let dark = environment["GILAMONSTER_SNAPSHOT_DARK"] != nil
            if environment["GILAMONSTER_SNAPSHOT_LIGHT"] != nil { host.appearance = NSAppearance(named: .aqua) }
            if dark { host.appearance = NSAppearance(named: .darkAqua) }
            if Theme.snapshotContrast { host.appearance = NSAppearance(named: dark ? .accessibilityHighContrastDarkAqua : .accessibilityHighContrastAqua) }
        }
        NSApp.setActivationPolicy(.accessory)
        NSApp.windows.forEach { $0.close() }
        // GILAMONSTER_SNAPSHOT_KEYCHAIN=wait|denied draws every page with a made-up Keychain banner on top (K809).
        switch ProcessInfo.processInfo.environment["GILAMONSTER_SNAPSHOT_KEYCHAIN"] {
        case "wait": KeychainWait.shared.preview(waiting: [.sessionToken, .advisorKey])
        case "denied": KeychainWait.shared.preview(denied: [.sessionToken])
        default: break
        }
        // GILAMONSTER_SNAPSHOT_BANNERS=external,trial-failed,update draws every page with those made-up banners on top, or
        // `all` for one of each kind (K815). The names are ServerController.previewBannerNames, plus `update`.
        let banners = Set((ProcessInfo.processInfo.environment["GILAMONSTER_SNAPSHOT_BANNERS"] ?? "").split(separator: ",").map(String.init))
        // GILAMONSTER_SNAPSHOT_PAGES=overview,console draws only those pages, for a quick look at one thing.
        let onlyPages = ProcessInfo.processInfo.environment["GILAMONSTER_SNAPSHOT_PAGES"].map { Set($0.split(separator: ",").map(String.init)) }
        Task { @MainActor in
            model.showFolderSetup = false
            try? FileOps.ensureDir(URL(fileURLWithPath: folder))
            var windows: [NSWindow] = []   // Kept until the end: closing them while SwiftUI settles isn't safe.
            // The no-overflow report: a page whose fitting width is wider than the window it's drawn in has something that
            // can't shrink (a long name on one line, say). Read by gilamonster-check --snapshot.
            let windowWidth: CGFloat = 1280
            var pagesChecked = 0
            var overflowing: [String] = []
            var sizes: [String] = []
            var pushed: [String] = []
            // GILAMONSTER_SNAPSHOT_FIRST draws only the first server's pages (the others still show in the sidebar).
            let drawn = ProcessInfo.processInfo.environment["GILAMONSTER_SNAPSHOT_FIRST"] != nil ? Array(model.servers.prefix(1)) : model.servers
            if !banners.isEmpty {
                drawn.forEach { $0.previewBanners(banners) }
                if banners.contains("all") || banners.contains("update"), let page = URL(string: "https://example.com/releases") { model.appUpdate = ("9.9.9", page) }
            }
            for server in drawn where ProcessInfo.processInfo.environment["GILAMONSTER_SNAPSHOT_DIALOGS_ONLY"] == nil {
                // Players is drawn a second time with a made-up player picked, when the fixture has one (K786).
                let shots: [(page: PageID, pick: String?)] = PageID.allCases.map { ($0, nil) } + [(.players, "MadeUpKid")]
                for (page, pick) in shots where onlyPages?.contains(page.rawValue) != false {
                    PlayersPage.snapshotPick = pick
                    if pick != nil, !server.knownPlayers.contains(where: { $0.title == pick }) { continue }
                    model.selectedID = server.id
                    model.page = page
                    SnapshotProbe.column = .null
                    SnapshotProbe.banners = .null
                    // GILAMONSTER_SNAPSHOT_FORCE_WIDE=1 makes every page too wide on purpose, to prove the report catches it.
                    let wide = ProcessInfo.processInfo.environment["GILAMONSTER_SNAPSHOT_FORCE_WIDE"] != nil
                    // The real window's minimum size (see the WindowGroup below), so the picture is laid out as the app is.
                    let host = NSHostingView(rootView: AnyView(RootView(model: model).typeRoot().environment(\.legibilityWeight, boldText ? .bold : .regular).tint(Theme.accent).frame(minWidth: wide ? 1700 : 1120, minHeight: 640)))
                    look(host)
                    let window = NSWindow(contentRect: NSRect(x: -6000, y: -6000, width: 1280, height: ProcessInfo.processInfo.environment["GILAMONSTER_SNAPSHOT_HEIGHT"].flatMap(Double.init).map { CGFloat($0) } ?? 1000), styleMask: [.borderless], backing: .buffered, defer: false)
                    window.isReleasedWhenClosed = false
                    window.contentView = host
                    window.orderBack(nil)
                    try? await Task.sleep(for: .seconds(page == .overview ? 5 : page == .resourcePacks ? 12 : 2.5))
                    host.layoutSubtreeIfNeeded()
                    if pick == nil { pagesChecked += 1 }
                    let fitting = host.fittingSize.width
                    // The column beside the spine holds the trail, the banners, the page and the activity bar. When a
                    // banner comes out too tall, the column is taller than the window and its top is off the picture.
                    let column = SnapshotProbe.column, bannerRow = SnapshotProbe.banners
                    if column.isNull {
                        pushed.append("PUSHED \(page.rawValue): the page's place in the window couldn't be measured")
                    } else {
                        if !sizes.contains(where: { $0.hasPrefix("PLACED \(page.rawValue):") }) { sizes.append("PLACED \(page.rawValue): top \(Int(column.minY.rounded())), bottom \(Int(column.maxY.rounded())) of \(Int(host.bounds.height.rounded())), banners \(bannerRow.isNull ? 0 : Int(bannerRow.height.rounded())) tall") }
                        if column.minY < -0.5 || column.maxY > host.bounds.height + 0.5, !pushed.contains(where: { $0.hasPrefix("PUSHED \(page.rawValue):") }) {
                            pushed.append("PUSHED \(page.rawValue): the page runs from \(Int(column.minY.rounded())) to \(Int(column.maxY.rounded())) in a window \(Int(host.bounds.height.rounded())) tall, under banners \(bannerRow.isNull ? 0 : Int(bannerRow.height.rounded())) tall")
                        }
                    }
                    // One line a page: Players is drawn twice (once with a player picked), and a page that is too wide
                    // both times is still one page too wide.
                    if fitting > windowWidth + 0.5, !overflowing.contains(where: { $0.hasPrefix("OVERFLOW \(page.rawValue):") }) {
                        overflowing.append("OVERFLOW \(page.rawValue): fitting width \(Int(fitting.rounded())) is over the window's \(Int(windowWidth))")
                    }
                    if let rep = Self.snapshotRep(host) {
                        host.cacheDisplay(in: host.bounds, to: rep)
                        let name = "\(server.profile.name.replacingOccurrences(of: " ", with: "-"))-\(page.rawValue)\(pick == nil ? "" : "-selected").png"
                        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: folder).appendingPathComponent(name))
                    }
                    window.orderOut(nil)
                    windows.append(window)
                }
            }
            let report = (["checked \(pagesChecked) of \(drawn.count * PageID.allCases.count) pages"] + overflowing + pushed + sizes).joined(separator: "\n") + "\n"
            try? report.write(to: URL(fileURLWithPath: folder).appendingPathComponent("overflow-report.txt"), atomically: true, encoding: .utf8)
            // The dialogs too, which otherwise only appear after a click.
            // The quit question needs no server (D215).
            var quitDialogs: [(String, AnyView)] = [
                    ("quit-during-backup", AnyView(QuitDuringBackupView(state: QuitDuringBackupState(reason: .restart, progress: [
                        BackupProgress(server: "Made-up Server", written: 12_300_000_000, expected: 47_000_000_000, started: Date().addingTimeInterval(-600))]), choose: { _ in }))),
                    ("quit-during-backup-waiting", AnyView(QuitDuringBackupView(state: { let s = QuitDuringBackupState(reason: .user, progress: [
                        BackupProgress(server: "Made-up Server", written: 40_000_000_000, expected: 47_000_000_000, started: Date().addingTimeInterval(-1800))]); s.waiting = true; return s }(), choose: { _ in })))
            ]
            // The Allow prompt, from a separate made-up service: the shared one is never touched (K786).
            let askPreview = SessionAccessService.preview(caller: "helper", action: .stop, server: "Made-up Server", wait: 107)
            // Drawn as on a 1280 pt wide screen, the widest the window may then be.
            quitDialogs.append(("allow-prompt", AnyView(AskPanelLook(widest: 1280) { SessionAskList(service: askPreview, focusFirst: true) })))
            // Long server names (K820): the name is always whole, on lines of its own, wrapped at its spaces.
            let longName = SessionAccessService.preview(caller: "helper", action: .stop, server: "Made-up Survival World - Season Two Creative", wait: 107)
            quitDialogs.append(("allow-prompt-long-name", AnyView(AskPanelLook(widest: 1280) { SessionAskList(service: longName, focusFirst: true) })))
            let longestName = SessionAccessService.preview(caller: "helper", action: .stop, server: "A Made-up Server With A Name Long Enough To Need Several Lines Even In The Widest Window It Can Have", wait: 107)
            quitDialogs.append(("allow-prompt-longest-name", AnyView(AskPanelLook(widest: 1280) { SessionAskList(service: longestName, focusFirst: true) })))
            // On a small screen the buttons go under the words, and Deny and Allow stay fully in view.
            quitDialogs.append(("allow-prompt-narrow-screen", AnyView(AskPanelLook(widest: 440) { SessionAskList(service: longName, focusFirst: true) })))
            // The last "Need More Time" takes the button's room and adds a line (K820 recheck).
            let noTime = SessionAccessService.preview(caller: "helper", action: .stop, server: "Made-up Survival World - Season Two Creative", wait: 107, extensions: SessionAccessService.maxExtensions)
            quitDialogs.append(("allow-prompt-no-time", AnyView(AskPanelLook(widest: 1280) { SessionAskList(service: noTime, focusFirst: true) })))
            quitDialogs.append(("allow-prompt-no-time-narrow-screen", AnyView(AskPanelLook(widest: 440) { SessionAskList(service: noTime, focusFirst: true) })))
            let command = SessionAccessService.preview(caller: "helper", action: .runCommand, server: "Made-up Server", wait: 107, command: "rewild scan world")
            quitDialogs.append(("allow-prompt-command", AnyView(AskPanelLook(widest: 1280) { SessionAskList(service: command, focusFirst: true) })))
            // The away pass window (K1024), as it opens: offerable servers, a 4-hour end, Most actions 4.
            quitDialogs.append(("away-pass", AnyView(AwayPassForm(close: {}))))
            // Its Settings group on its own, since the Settings picture stops before it.
            quitDialogs.append(("away-pass-settings", AnyView(Form { AwayPassSection() }.formStyle(.grouped).frame(width: 640))))
            var askLines: [String] = []
            for (label, width) in [("wide", 1280.0), ("narrow", 440.0)] {
                askLines += await Self.driveAskWindow(label, screen: CGRect(x: -9000, y: -9000, width: width, height: 1200), folder: folder, look: look)
            }
            // Too short for even one ask at the largest text, so only the scrolling is held to here.
            askLines += await Self.driveAskWindow("short", screen: CGRect(x: -9000, y: -9000, width: 440, height: 260), folder: folder, look: look, firstInView: false)
            // Three asks on a 540 pt tall screen (K902): taller than the screen at the largest text, so the list scrolls
            // and the first ask's Deny and Allow stay in view.
            let three = SessionAccessService.preview(asks: [
                (caller: "helper", action: .stop, server: "Made-up Survival World - Season Two Creative"),
                (caller: "builder", action: .publish, server: "A Made-up Server With A Name Long Enough To Wrap"),
                (caller: "helper", action: .restart, server: "Made-up Server")], wait: 107)
            askLines += await Self.driveAskWindow("three-asks", screen: CGRect(x: -9000, y: -9000, width: 960, height: 540), folder: folder, look: look, service: three)
            try? (["checked 4 ask windows"] + askLines).joined(separator: "\n").appending("\n").write(to: URL(fileURLWithPath: folder).appendingPathComponent("ask-window-report.txt"), atomically: true, encoding: .utf8)
            // The quit question during a backup: nothing destructive slides under a second click on Wait (K860 review).
            let quitLines = await Self.driveQuitQuestion(look: look)
            try? (["checked the quit question"] + quitLines).joined(separator: "\n").appending("\n").write(to: URL(fileURLWithPath: folder).appendingPathComponent("quit-report.txt"), atomically: true, encoding: .utf8)
            var serverDialogs: [(String, AnyView)] = []
            if let server = model.servers.first(where: { !$0.isLab }) {
                let build = PackVersion(file: "new.zip", version: "2.0", sha1: "abc", added: Date(), size: 1000, format: 75, description: "", fileCount: 3, imageCount: 1)
                let pack = LibraryPack(id: "zig-zag", title: "Zig Zag", license: PackLicense(id: "LicenseRef-All-Rights-Reserved"), authors: ["Jamizzle"], versions: [build])
                var changes = PackChanges()
                changes.changed = [.init(path: "assets/minecraft/textures/block/stone.png", detail: "zig-zag updated it")]
                changes.added = [.init(path: "assets/minecraft/textures/block/pale_oak_planks.png", detail: "From zig-zag")]
                changes.hidden = [.init(path: "assets/minecraft/items/bricks.json", detail: "zig-zag changed, but tardis-resource-pack still wins")]
                changes.lostPicks = ["assets/minecraft/textures/block/old.png"]
                let recipe = ResourcePacks.loadRecipe(ResourcePacks.recipeNames().first ?? "combined")
                serverDialogs = [
                    ("settings", AnyView(SettingsView(model: model))),
                    ("lab-setup", AnyView(LabSetupSheet(model: model, then: {}))),
                    ("share", AnyView(ShareSheet(recipe: recipe, history: []))),
                    ("update-review", AnyView(UpdateReviewSheet(pending: .init(pack: pack, version: build, changes: changes), onAccept: {}, onCancel: {}))),
                    ("servers-folder", AnyView(ServersFolderSheet())),
                    ("add-server", AnyView(AddServerSheet(model: model))),
                    ("rename", AnyView(RenameSheet(model: model, server: server))),
                    ("switcher-rows", AnyView(SwitcherRowsPreview(model: model))),
                    ("server-rename", AnyView(ServerRenameSheet(model: model, server: server, onDone: {}))),
                    ("add-plugin", AnyView(AddPluginSheet(server: server))),
                    ("update-all", AnyView(UpdateAllSheet(server: server, items: UpdateAll.madeUpItems))),
                    ("welcome", AnyView(WelcomeView(model: model).frame(width: 1000, height: 700))),
                ]
            }
            // The dialog report (K820 review): a sheet has padding all round, so its picture's left and right edges are
            // one flat color unless something has run off the side. Read by gilamonster-check --snapshot. Sheets that
            // can't be judged that way are named with the reason.
            let notJudged = ["welcome": "a whole window, drawn to its edges"]
            // GILAMONSTER_SNAPSHOT_FORCE_NARROW=1 reads each sheet's edges as if the picture were 60% as wide, with a fifth of each side cut off, to prove the report catches content at an edge. A window won't shrink below its content, so the picture itself can't be narrowed.
            let narrow = environment["GILAMONSTER_SNAPSHOT_FORCE_NARROW"] != nil
            var dialogLines: [String] = [], dialogsChecked = 0
            let dialogs = quitDialogs + serverDialogs
            for (name, view) in dialogs {
                    let host = NSHostingView(rootView: view.typeRoot().environment(\.legibilityWeight, boldText ? .bold : .regular).tint(Theme.accent).background(Theme.background))
                    look(host)
                    let size = host.fittingSize
                    host.frame = NSRect(origin: .zero, size: NSSize(width: max(size.width, 320), height: max(min(size.height, 1100), 200)))
                    let window = NSWindow(contentRect: NSRect(x: -6000, y: -6000, width: host.frame.width, height: host.frame.height), styleMask: [.borderless], backing: .buffered, defer: false)
                    window.isReleasedWhenClosed = false
                    window.contentView = host
                    window.orderBack(nil)
                    try? await Task.sleep(for: .seconds(2))
                    if let rep = Self.snapshotRep(host) {
                        host.cacheDisplay(in: host.bounds, to: rep)
                        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: folder).appendingPathComponent("dialog-\(name).png"))
                        if let why = notJudged[name] {
                            dialogLines.append("SKIPPED \(name): \(why)")
                        } else {
                            dialogsChecked += 1
                            let sides = Self.edgesWithContent(rep, cut: narrow ? rep.pixelsWide / 5 : 0)
                            if !sides.isEmpty { dialogLines.append("CLIPPED \(name): content reaches the \(sides.joined(separator: " and ")) edge of the sheet") }
                        }
                    }
                    window.orderOut(nil)
                    windows.append(window)
            }
            let dialogReport = (["checked \(dialogsChecked) of \(dialogs.count - dialogs.filter { notJudged[$0.0] != nil }.count) dialogs"] + dialogLines).joined(separator: "\n") + "\n"
            try? dialogReport.write(to: URL(fileURLWithPath: folder).appendingPathComponent("dialog-report.txt"), atomically: true, encoding: .utf8)
            exit(0)
        }
    }
    #endif

    /// Set when macOS says it's about to power off, so the quit that follows doesn't wait for a click (K650).
    static var poweringOff = false

    /// Set once the backup question has been answered with Wait or Cancel, so the rest of that quit doesn't ask again.
    static var quitApproved = false

    /// Quitting is logged to the system log under the app's own bundle id, to look back on after a shutdown.
    static let quitLog = Logger(subsystem: Bundle.main.bundleIdentifier ?? "GilaMonster", category: "quit")

    /// The reason on the last quit request macOS sent, read when it arrives (see `handleQuit`).
    static var pendingQuitReason: QuitReason = .user

    static func reason(of event: NSAppleEventDescriptor?) -> QuitReason {
        let why = AEKeyword(QuitReason.code("why?"))
        let found = event?.attributeDescriptor(forKeyword: why) ?? event?.paramDescriptor(forKeyword: why)
        return QuitReason(code: found?.enumCodeValue)
    }

    /// The reason on the quit request macOS sends at a shutdown, restart or log out, or `.user` for an ordinary quit.
    @MainActor static func quitReason() -> QuitReason {
        let now = reason(of: NSAppleEventManager.shared().currentAppleEvent)
        return now.unattended ? now : pendingQuitReason
    }

    /// GilaMonster's own handler for macOS's quit request (K650). At a shutdown, restart or log out it doesn't go through
    /// the usual question: it holds macOS's request, stops every server with a save, answers, and quits. AppKit's own
    /// terminate is asked first; if the app is still here two seconds later, it exits, since the servers are saved.
    @MainActor @objc func handleQuit(_ event: NSAppleEventDescriptor, withReplyEvent reply: NSAppleEventDescriptor) {
        let reason = Self.reason(of: event)
        Self.pendingQuitReason = reason
        // A backup running at a shutdown, restart or log out: ask first (D215). macOS waits while the request is held.
        if reason.unattended, Backups.writing || TrialCopies.copying, !Self.quitApproved {
            Self.quitLog.notice("\(reason.words, privacy: .public) during a backup: asking first")
            let held = NSAppleEventManager.shared().suspendCurrentAppleEvent()
            QuitDuringBackup.ask(reason) { [weak self] choice in
                if choice == .keepUsing {
                    // Tells macOS the app declined, so the shutdown, restart or log out stops here.
                    held.map { NSAppleEventManager.shared().replyAppleEvent(forSuspensionID: $0) }?
                        .setParam(NSAppleEventDescriptor(int32: Int32(userCanceledErr)), forKeyword: keyErrorNumber)
                    if let held { NSAppleEventManager.shared().resume(withSuspensionID: held) }
                    return
                }
                Self.quitApproved = true
                if let held { NSAppleEventManager.shared().resume(withSuspensionID: held) }
                self?.handleQuit(event, withReplyEvent: reply)
            }
            return
        }
        guard reason.unattended, let model = Self.model, model.anyLive || !model.leftOver.isEmpty else { NSApp.terminate(nil); return }
        Self.quitLog.notice("\(reason.words, privacy: .public): stopping servers with a save, without asking")
        for server in model.servers where server.state.isLive {
            server.appendWrapper("\(reason.words), so GilaMonster is stopping this server with a save.", level: .info)
        }
        let held = NSAppleEventManager.shared().suspendCurrentAppleEvent()
        Backups.cancelInFlight()
        Task { @MainActor in
            await model.stopAll(by: .mac(reason))
            if let held { NSAppleEventManager.shared().resume(withSuspensionID: held) }
            NSApp.terminate(nil)
            try? await Task.sleep(for: .seconds(2))
            exit(0)
        }
    }

    /// A signal asked the app to quit: stop every server with a save, without asking (nobody may be there to answer),
    /// then exit. A second signal while stopping changes nothing; the stops already have their own time limits.
    @MainActor static func quitOnSignal(_ sig: Int32) {
        guard !signalled else { return }
        signalled = true
        let name = QuitSignals.name(sig)
        quitLog.notice("Asked to quit by \(name, privacy: .public): stopping servers with a save")
        guard let model else { DrillCopies.endAll(); exit(0) }
        for server in model.servers where server.state.isLive {
            server.appendWrapper("GilaMonster was asked to quit (\(name)), so it's stopping this server with a save.", level: .info)
        }
        Backups.cancelInFlight()
        Task { @MainActor in
            await model.stopAll(by: .signal(name))
            // Nothing runs between this and the exit, so no drill can start in the gap (K813).
            DrillCopies.endAll()
            exit(0)
        }
    }

    /// A running server must get the chance to save before the app goes away.
    @MainActor
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        // A backup is running: ask first, with its progress (D215). Wait and Cancel both mean "quit", servers included.
        // A test copy being made of a server counts too (K935): stopping it part way leaves saving to be turned back on.
        if Backups.writing || TrialCopies.copying, !Self.quitApproved {
            let asked = Self.quitReason()
            QuitDuringBackup.ask(asked) { choice in
                guard choice != .keepUsing else { sender.reply(toApplicationShouldTerminate: false); return }
                Self.quitApproved = true
                Task { @MainActor in
                    if let model = Self.model, model.anyLive { await model.stopAll(by: asked.unattended ? .mac(asked) : .quit) }
                    sender.reply(toApplicationShouldTerminate: true)
                }
            }
            return .terminateLater
        }
        guard let model = Self.model, model.anyLive || !model.leftOver.isEmpty else {
            // A backup can run with every server stopped. Quitting mid-way used to leave its partial file (D213).
            Backups.cancelInFlight()
            return .terminateNow
        }
        // At a shutdown, restart or log out nobody is there to click, and a waiting box would make macOS cancel the
        // shutdown or force-quit without the save. So every server is stopped with a save, and the Mac carries on.
        var reason = Self.quitReason()
        if Self.poweringOff, !reason.unattended { reason = .shutdown }
        Self.quitLog.notice("Asked to quit with servers running: \(reason.words, privacy: .public)")
        if reason.unattended {
            for server in model.servers where server.state.isLive {
                server.appendWrapper("\(reason.words), so GilaMonster is stopping this server with a save.", level: .info)
            }
            Backups.cancelInFlight()
            Task { @MainActor in
                await model.stopAll(by: .mac(reason))
                sender.reply(toApplicationShouldTerminate: true)
            }
            return .terminateLater
        }
        // K728 (owner, 2026-11-24: "Build and install (Recommended)"): a quit stopped a live server with one keypress, because
        // Return chose Stop and Quit. Now the alert names what stops, and Return keeps everything running.
        let text = QuitWording.make(running: model.servers.filter { $0.state.isLive }.map(\.displayName),
                                    leftOver: model.leftOver.map(\.displayName),
                                    outside: ServerController.outsideCopies(model.servers).map(\.displayName),
                                    packHost: model.servers.contains { $0.packHostIsListening },
                                    sessionAccess: SessionAccessService.shared.isListening)
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = text.title
        alert.informativeText = text.detail
        let keep = alert.addButton(withTitle: "Keep Running")
        keep.keyEquivalent = "\r"
        let stop = alert.addButton(withTitle: text.stopButton)
        stop.keyEquivalent = ""
        stop.hasDestructiveAction = true
        alert.window.initialFirstResponder = keep
        NSAccessibility.post(element: alert.window, notification: .announcementRequested,
                             userInfo: [.announcement: "\(text.title) \(text.detail)", .priority: NSAccessibilityPriorityLevel.high.rawValue])
        guard alert.runModal() == .alertSecondButtonReturn else { return .terminateCancel }
        Backups.cancelInFlight()
        Task { @MainActor in
            await model.stopAll(by: .quit)
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }
}

@MainActor package func runGilaMonsterApp() {
    GilaMonsterApp.main()
}

struct GilaMonsterApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @State private var model: AppModel
    @AppStorage("appearance", store: AppDefaults.store) private var appearance = "auto"
    @AppStorage(ThemeChoice.key, store: AppDefaults.store) private var themeFlavor = Palette.Flavor.bold.rawValue

    init() {
        // GILAMONSTER_SAMPLE_TICKET=<file.png>: draws a ticket with made-up data and quits, to look at the layout.
        if let out = ProcessInfo.processInfo.environment["GILAMONSTER_SAMPLE_TICKET"] {
            MainActor.assumeIsolated { InviteTicketSheet.writeSample(to: URL(fileURLWithPath: out)) }
            exit(0)
        }
        BrandFonts.register()
        TypeState.shared.start()
        let model = AppModel()
        AppDelegate.model = model
        _model = State(initialValue: model)
    }

    private var scheme: ColorScheme? {
        switch appearance {
        case "light": .light
        case "dark": .dark
        default: nil
        }
    }

    var body: some Scene {
        Window("GilaMonster", id: "main") {
            RootView(model: model)
                .typeRoot()
                .frame(minWidth: 1120, minHeight: 640)
                .tint(Theme.accent)
                .preferredColorScheme(scheme)
        }
        .defaultSize(width: 1280, height: 820)
        .commands { if !AdvisorTrial.isOn { ServerCommands(model: model) } }

        Settings {
            if AdvisorTrial.isOn {
                Text("This trial has no settings.").padding(40)
            } else {
                SettingsView(model: model).typeRoot().tint(Theme.accent).preferredColorScheme(scheme)
            }
        }

        MenuBarExtra(isInserted: .constant(!AdvisorTrial.isOn)) {
            StatusMenu(model: model)
        } label: {
            MenuBarLabel(model: model)
        }
    }
}

struct ServerCommands: Commands {
    let model: AppModel

    var body: some Commands {
        CommandGroup(after: .newItem) {
            Button("Add Server…") { model.showAddServer = true }.keyboardShortcut("n")
        }
        CommandMenu("Server") {
            Button("Start") { if let s = model.selected { Task { await s.start() } } }
                .keyboardShortcut("r").disabled(model.selected?.canStartNow != true)
            Button("Stop") { model.selected?.stop(by: .menu(keyPress: NSApp.currentEvent?.type == .keyDown)) }
                .keyboardShortcut(".", modifiers: [.command, .control]).disabled(model.selected?.state != .running && model.selected?.state != .starting)
            Button("Restart") { model.selected?.restart(by: .menu(keyPress: NSApp.currentEvent?.type == .keyDown)) }
                .keyboardShortcut("r", modifiers: [.command, .shift]).disabled(model.selected?.state != .running)
            Divider()
            Button("Back Up Now") {
                if let s = model.selected { s.attempt { try await s.backupNow() } }
            }
            .keyboardShortcut("b", modifiers: [.command, .shift]).disabled(model.selected == nil)
        }
        CommandGroup(after: .windowList) {
            Button("Requests Waiting for You") { SessionAskWindow.shared.show(activate: true) }
                .keyboardShortcut("r", modifiers: [.command, .option])
        }
        CommandGroup(after: .sidebar) {
            Button(model.showIssues ? "Hide Issues" : "Show Issues") { model.showIssues.toggle(); model.issuesOpenedByHand = model.showIssues }
                .keyboardShortcut("i", modifiers: [.command, .option])
            Divider()
            // The five sections on ⌥⌘1 to ⌥⌘5, in spine order (K786). Pages keep ⌘1 to ⌘9, as before.
            ForEach(Array(Sections.all.enumerated()), id: \.element.id) { index, section in
                Button(section.title) { model.choose(section) }
                    .keyboardShortcut(KeyEquivalent(Character(String(index + 1))), modifiers: [.command, .option])
                    .disabled(model.pages(in: section).isEmpty)
            }
            Button("Next Page") { model.stepTrail(by: 1) }
                .keyboardShortcut(.tab, modifiers: .control)
            Button("Previous Page") { model.stepTrail(by: -1) }
                .keyboardShortcut(.tab, modifiers: [.control, .shift])
            // Each page by number on ⌘1 to ⌘9, unchanged from before the redesign (owner: shortcuts that exist today stay).
            Menu("Go to Page") {
                ForEach(Array(PageID.visible.enumerated()), id: \.element) { index, page in
                    if index < 9 {
                        Button(page.title) { model.page = page }
                            .keyboardShortcut(KeyEquivalent(Character(String(index + 1))), modifiers: .command)
                    } else {
                        Button(page.title) { model.page = page }
                    }
                }
            }
        }
    }
}

/// The menu bar mark: Brand's template, with a dot while a server runs. While a session's ask waits for the owner,
/// it shows how many (K679).
struct MenuBarLabel: View {
    let model: AppModel
    private let service = SessionAccessService.shared

    var body: some View {
        let waiting = service.waiting.count
        if waiting > 0 {
            HStack(spacing: 2) {
                Image(nsImage: Self.mark(dot: false))
                Text("\(waiting)").monospacedDigit()
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("GilaMonster, \(waiting) \(waiting == 1 ? "request" : "requests") waiting for you")
        } else {
            Image(nsImage: Self.mark(dot: model.anyLive))
                .accessibilityLabel(model.anyLive ? "GilaMonster, server running" : "GilaMonster")
        }
    }

    /// The template from brand/ (copied into the app by build-app.sh), drawn as a template so macOS colors it for the
    /// menu bar. A running server adds a dot in its lower right corner, in the same template color.
    static func mark(dot: Bool) -> NSImage {
        let base = NSImage(named: "MenuBarTemplate") ?? NSImage(systemSymbolName: "square.fill", accessibilityDescription: nil) ?? NSImage()
        let size = NSSize(width: 18, height: 18)
        let image = NSImage(size: size, flipped: false) { rect in
            base.draw(in: rect)
            if dot {
                NSColor.black.setFill()  // theme-exempt: a template image; macOS colors it for the menu bar
                NSBezierPath(ovalIn: NSRect(x: rect.maxX - 6, y: 0, width: 6, height: 6)).fill()
            }
            return true
        }
        image.isTemplate = true
        return image
    }
}

struct StatusMenu: View {
    let model: AppModel
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        if !SessionAccessService.shared.waiting.isEmpty {
            Button("Requests Waiting for You (\(SessionAccessService.shared.waiting.count))…") { SessionAskWindow.shared.show(activate: true) }
            Divider()
        }
        // Whenever the switch is on, even if the connection couldn't open (F12).
        if SessionAccessService.shared.switchedOn || SessionAccessService.shared.isListening || SessionAccessService.shared.waitingForKeychain {
            Button("Turn Off Session Access") { SessionAccessService.shared.turnOff() }
                .help("Closes the connection, says no to every waiting ask and ends every allow. Turn it back on in Settings.")
            Divider()
        }
        if !SessionAccessService.shared.sealNotices.isEmpty {
            Text("Settings read on the safe side: see Settings > Session access")
            Divider()
        }
        // The away pass (K1024): make one, or see the one running, what it let through, and end it. The window opens
        // only from this click or Settings.
        let service = SessionAccessService.shared
        let away = AwayPassWords.menu(pass: service.awayPass, last: service.lastAwayPass.map { ($0.pass.serverName, $0.why, $0.at) },
                                      accessOn: service.switchedOn, now: Date())
        if !away.isEmpty {
            if let make = away.make {
                Button(make) { AwayPassWindow.shared.show() }
                    .help("Lets sessions start, stop or restart one server without asking, while nobody is online, until a time you pick.")
            }
            if let status = away.status { Text(status) }
            if let end = away.end {
                Button(end) { service.endAwayPass(.revoked) }
                    .help("Ends the pass now. Sessions ask again before starting, stopping or restarting.")
            }
            if !away.actions.isEmpty {
                Text("Went ahead under the pass:")
                ForEach(Array(away.actions.enumerated()), id: \.offset) { _, line in Text(line) }
            }
            if let ended = away.ended { Text(ended) }
            Divider()
        }
        let today = SessionAccessService.shared.today.active(now: Date())
        let went = SessionAccessService.shared.wentAhead.filter { Calendar.autoupdatingCurrent.isDateInToday($0.at) }.prefix(5)
        if !today.isEmpty || !went.isEmpty {
            if !today.isEmpty {
                Text("Allowed for today: \(today.map(\.family.words).joined(separator: "; "))")
                Button(AwayPassWords.revokeTitle(passLive: service.awayPass != nil)) { SessionAccessService.shared.revokeToday() }
            }
            if !went.isEmpty {
                Text("Went ahead without asking:")
                ForEach(Array(went.enumerated()), id: \.offset) { _, w in
                    Text("\(w.at.formatted(date: .omitted, time: .shortened)) \(w.text)")
                }
            }
            Divider()
        }
        ForEach(model.listed) { server in
            Text("\(server.displayName): \(server.state.title)")
            if server.state.canStart {
                Button("Start \(server.displayName)") { Task { await server.start() } }.disabled(!server.canStartNow)
            } else if server.state == .running {
                Button("Stop \(server.displayName)") { server.stop(by: .menuBar) }
            }
            Divider()
        }
        Button("Open GilaMonster") {
            openWindow(id: "main")
            NSApp.activate(ignoringOtherApps: true)
        }
        Button("Quit") { NSApp.terminate(nil) }.keyboardShortcut("q")
    }
}

struct SettingsView: View {
    @Bindable var model: AppModel
    @State private var serversFolder = AppPaths.servers.path
    @State private var failures: [SettingsAction: String] = [:]
    @State private var detail: Detail?
    @AppStorage("appearance", store: AppDefaults.store) private var appearance = "auto"
    @AppStorage("macAlerts", store: AppDefaults.store) private var notifications = true
    @AppStorage(ThemeChoice.key, store: AppDefaults.store) private var themeFlavor = Palette.Flavor.bold.rawValue
    private let sessions = SessionAccessService.shared

    private enum Detail: String, Identifiable {
        case features, access, away
        var id: Self { self }
        var title: String {
            switch self {
            case .features: "Features"
            case .access: "Session access"
            case .away: "Away pass"
            }
        }
    }

    var body: some View {
        ScrollView {
            SettingsTileBoard(tiles: settingsTiles(snapshot), actions: actions)
        }
        .frame(minWidth: 460, idealWidth: 1240, minHeight: 420, idealHeight: 720)
        .sheet(item: $detail) { item in
            VStack(alignment: .leading, spacing: 12) {
                Text(item.title).type(.tileHeading()).accessibilityAddTraits(.isHeader)
                    .padding(.horizontal, 20).padding(.top, 16)
                Form {
                    switch item {
                    case .features: features
                    case .access: SessionAccessSection(showsTitle: false)
                    case .away: AwayPassSection(showsTitle: false)
                    }
                }
                .formStyle(.grouped)
                Button("Done") { detail = nil }.keyboardShortcut(.cancelAction)
                    .padding([.horizontal, .bottom], 16)
            }
            .frame(width: 660, height: 640)
        }
        .onAppear { sessions.refreshSealNotices() }
    }

    private var snapshot: SettingsTileSnapshot {
        var state = SettingsTileSnapshot()
        state.flavor = Palette.Flavor(rawValue: themeFlavor) ?? .bold
        state.appearance = SettingsAppearance(rawValue: appearance) ?? .system
        state.pixelFont = TypeState.shared.on
        state.updates = model.checkAppUpdates
        state.notifications = notifications
        state.modules = Set(AppModule.allCases.filter { Modules.shared.isOn($0) })
        state.sessionAccess = sessions.switchedOn
        state.awayActive = sessions.awayPass != nil
        state.serversFolder = (serversFolder as NSString).abbreviatingWithTildeInPath
        state.version = GilaMonster.version
        state.notices = sessions.sealNotices + [sessions.refusedSummary].compactMap { $0 }
        state.failures = failures
        if sessions.error != nil { state.failures[.access] = "GilaMonster could not start session access." }
        return state
    }

    private var actions: SettingsTileActions {
        SettingsTileActions(theme: { flavor in
            Announcer.pageChanged()
            Theme.flavor = flavor
            themeFlavor = flavor.rawValue
            Announcer.say("\(flavor == .quiet ? "Quiet" : "Bold") theme", force: true)
        }, appearance: { appearance = $0.rawValue }, pixelFont: { on in
            Announcer.pageChanged()
            TypeState.shared.on = on
            if !AppModel.isSnapshot { PixelType.save(on) }
            Announcer.say(on ? "Pixel font on" : "Pixel font off", force: true)
        }, updates: { model.checkAppUpdates = $0 }, notifications: { notifications = $0 },
        folder: chooseServersFolder, rules: showRulesFolder, features: { detail = .features },
        access: { detail = .access }, away: { detail = .away })
    }

    private var features: some View {
        Section {
            ForEach(AppModule.allCases) { module in
                Toggle(isOn: Binding(get: { Modules.shared.isOn(module) }, set: { on in
                    Modules.shared.set(module, on: on)
                    if module == .advisor, !on { AdvisorCenter.shared.cancelAll() }
                })) {
                    Label {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(module.title).foregroundStyle(Theme.ink)
                            Hint(module.summary)
                        }
                        .fixedSize(horizontal: false, vertical: true)
                    } icon: {
                        Image(systemName: module.icon).foregroundStyle(Theme.accent).accessibilityHidden(true)
                    }
                }
                .accessibilityLabel(module.title).accessibilityHint(module.summary)
            }
        } footer: {
            Hint("Turning one off hides it and stops its background work. Nothing it has saved is deleted, and turning it back on picks up where it left off.")
        }
    }

    private func chooseServersFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.directoryURL = AppPaths.servers
        panel.prompt = "Choose"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try AppPaths.chooseServers(url)
            serversFolder = AppPaths.servers.path
            failures[.folder] = nil
        } catch {
            failures[.folder] = "Could not change the servers folder. Choose a folder you can write to."
        }
    }

    private func showRulesFolder() {
        do {
            try FileOps.ensureDir(AppPaths.rules)
            if NSWorkspace.shared.open(AppPaths.rules) {
                failures[.rules] = nil
            } else {
                failures[.rules] = "Could not open the custom issue rules folder."
            }
        } catch {
            failures[.rules] = "Could not create the custom issue rules folder."
        }
    }
}
