import AppKit
import GilaMonsterCore
import SwiftUI

struct RootView: View {
    @Bindable var model: AppModel
    @AppStorage(ThemeChoice.key, store: AppDefaults.store) private var themeFlavor = Palette.Flavor.bold.rawValue

    var body: some View {
        // Without the sheets: adding or setting up a server writes to its folder.
        if AdvisorTrial.isOn {
            AdvisorTrialView(model: model)
        } else {
            Group {
                if let server = model.selected {
                    ServerWindow(model: model, server: server).id(server.id)
                } else {
                    WelcomeView(model: model)
                }
            }
            // A new theme redraws the page content, since colors are read when drawn. The sheets above it, and the
            // window, are left alone, so a sheet that's open stays open.
            // The Pixel font setting does the same (K820). Text size, Bold Text and a move to another screen redraw
            // through TypeState without this, so nothing typed is lost to them.
            .id("\(themeFlavor) \(TypeState.shared.on)")
            .onChange(of: model.page) { Announcer.pageChanged() }
            .onChange(of: model.selectedID) { Announcer.pageChanged() }
            .sheet(isPresented: $model.showAddServer) { AddServerSheet(model: model) }
            .sheet(item: $model.labSetup) { request in LabSetupSheet(model: model, then: request.then) }
            .sheet(isPresented: $model.showFolderSetup, onDismiss: offerServers) { ServersFolderSheet() }
        }
    }

    /// If the chosen folder already holds servers, go straight to picking from them. Nothing is imported until you do.
    private func offerServers() {
        guard !AppPaths.needsServersFolderChoice, model.servers.isEmpty,
              !ServerFolders.find(in: AppPaths.servers).isEmpty else { return }
        model.showAddServer = true
    }
}

// MARK: - First launch

struct ServersFolderSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var error: String?

    private var home: URL { AppPaths.defaultServers }
    private var homeLabel: String { (home.path as NSString).abbreviatingWithTildeInPath }
    private var homeExists: Bool { FileOps.isDirectory(home) }
    private var found: Int { ServerFolders.find(in: home).count }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 64, height: 64).accessibilityHidden(true)
            SheetTitle("Where should your servers live?")
            Text(message).foregroundStyle(Theme.ink).fixedSize(horizontal: false, vertical: true)
            if let error { Callout(tone: .danger, title: error) }
            VStack(alignment: .leading, spacing: 8) {
                // A long path is cut in its middle so the button fits its sheet. The whole path is in the sentence
                // above, in the tooltip and in what VoiceOver reads.
                Button("\(homeExists ? "Use" : "Create") \(Overflow.middle(homeLabel, limit: 44))") { use(home) }
                    .buttonStyle(.themedPrimary).keyboardShortcut(.defaultAction)
                    .help("\(homeExists ? "Use" : "Create") \(homeLabel)").accessibilityLabel("\(homeExists ? "Use" : "Create") \(homeLabel)")
                Button("Choose a Different Location…") { pick(prompt: "Use This Folder", message: "Choose or create a folder for your servers.") }
                    .buttonStyle(.themed)
                if !homeExists {
                    Button("Use an Existing Minecraft Folder…") { pick(prompt: "Use This Folder", message: "Choose the folder that holds your server folders.") }
                        .buttonStyle(.themed)
                }
            }
            Hint("Each server gets its own folder inside. Choosing a folder doesn't import or change the servers in it, and you can change this later in Settings.")
            HStack {
                Spacer()
                Button("Not Now") { dismiss() }.buttonStyle(.themed).keyboardShortcut(.cancelAction)
            }
        }
        .padding(24)
        .frame(width: Theme.sheet(480))
    }

    private var message: String {
        guard homeExists else { return "GilaMonster keeps servers together in one folder. It can make one for you, or use a folder you already have." }
        switch found {
        case 0: return "You already have a \(homeLabel) folder. GilaMonster can keep your servers there."
        case 1: return "You already have a \(homeLabel) folder, with what looks like 1 server in it."
        default: return "You already have a \(homeLabel) folder, with what look like \(found) servers in it."
        }
    }

    private func use(_ folder: URL) {
        do {
            try AppPaths.chooseServers(folder)
            dismiss()
        } catch { self.error = "Couldn't use that folder: \(error.localizedDescription)" }
    }

    private func pick(prompt: String, message: String) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = prompt
        panel.message = message
        if panel.runModal() == .OK, let url = panel.url { use(url) }
    }
}

// MARK: - Welcome

struct WelcomeView: View {
    let model: AppModel
    var body: some View {
        VStack(spacing: 14) {
            Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 96, height: 96).accessibilityHidden(true)
            WelcomeWordmark(color: Theme.ink)
            Text("A lean home for your Minecraft server.").foregroundStyle(Theme.muted)
            Button("Add a Server") { model.showAddServer = true }.buttonStyle(.themedPrimary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        // With no server there's no banner row, and a Keychain wait still has to show.
        .safeAreaInset(edge: .top, spacing: 0) { KeychainBanner().padding(.horizontal, 20).padding(.top, 12) }
        .background(Theme.background)
    }
}

private struct WelcomeWordmark: View {
    var color: Color?
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let name = Text(verbatim: BrandWordmark.name)
        let height = CGFloat(BrandWordmark.height(for: 16 * Double(Theme.textFactor)))
        Group {
            if let art = artwork {
                Canvas { context, size in
                    let scale = size.height / CGFloat(BrandWordmark.rows)
                    var path = Path()
                    for rect in art.rects {
                        path.addRect(rect.applying(CGAffineTransform(scaleX: scale, y: scale)))
                    }
                    let fill = art.ink.map { Theme.art($0) } ?? color ?? Theme.ink
                    context.fill(path, with: .color(fill), style: FillStyle(antialiased: false))
                }
                .frame(width: height * CGFloat(BrandWordmark.width / BrandWordmark.rows), height: height)
            } else {
                Text(verbatim: BrandWordmark.name).type(.wordmarkTitle)
            }
        }
        .foregroundStyle(color ?? Theme.ink)
        .frame(minHeight: height)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(name)
    }

    private var artwork: BrandWordmark? {
        let file = BrandWordmark.file(suppliedColor: color != nil, dark: colorScheme == .dark)
        var candidates: [URL] = []
        if let resources = Bundle.main.resourceURL { candidates.append(resources.appendingPathComponent("Wordmark/\(file)")) }
        #if DEBUG
        let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        candidates.append(repo.appendingPathComponent("brand/wordmark/\(file)"))
        #endif
        return BrandWordmark.load(candidates)
    }
}

// MARK: - Waiting on the Keychain

/// Shown while a Keychain call has waited on the owner for a couple of seconds, and after a no (K809). macOS puts its
/// password window wherever it likes, often behind this one, so the app says to look for it.
struct KeychainBanner: View {
    private let wait = KeychainWait.shared
    private let sessions = SessionAccessService.shared
    private enum Stop { case retry, dismiss }
    @FocusState private var focus: Stop?

    @MainActor static var isShown: Bool { !KeychainWait.shared.banners.isEmpty }

    // Nothing here moves or blinks, so there's nothing for Reduce Motion to turn off. The model does the announcing
    // (AppModel), so each callout stays quiet and nothing is said twice.
    var body: some View {
        VStack(spacing: 8) {
            if let purposes = waitingPurposes {
                // Read as one element: there's nothing in it to press, so it's no stop for the Tab key.
                Callout(tone: .warning, title: KeychainWait.title, detail: KeychainWait.detail(purposes), announces: false, spokenAsOne: true)
            }
            if let retrying {
                // One callout through a retry, so the buttons and the focus on them stay where they are.
                Callout(tone: retrying ? .warning : .danger, title: retrying ? KeychainWait.retryTitle : KeychainWait.deniedTitle,
                        detail: retrying ? KeychainWait.retryDetail : KeychainWait.deniedDetail(.sessionToken), announces: false) {
                    VStack(alignment: .trailing, spacing: 6) {
                        Button(retrying ? KeychainWait.retryButtonWaiting : KeychainWait.retryButton) {
                            // The button is about to go gray, which would drop the focus: it moves to Dismiss first.
                            if focus == .retry { focus = .dismiss }
                            Announcer.say(KeychainWait.spokenRetry, urgent: true, always: true)
                            Task { await sessions.apply(SessionAccess.loadSettings()) }
                        }
                        .buttonStyle(.themedPrimary).disabled(retrying).focused($focus, equals: .retry)
                        .accessibilityHint("macOS asks for Keychain access once more")
                        Button("Dismiss") { wait.setDenied(.sessionToken, false) }.buttonStyle(.themed).focused($focus, equals: .dismiss)
                            .accessibilityLabel("Dismiss the Keychain message")
                    }
                }
            }
        }
    }

    /// What the waiting banner names, or nil when it isn't shown.
    private var waitingPurposes: [KeychainWait.Purpose]? {
        for case let .waiting(purposes) in wait.banners { return purposes }
        return nil
    }

    /// Whether the denied banner is mid-retry, or nil when it isn't shown.
    private var retrying: Bool? {
        for case let .denied(retrying) in wait.banners { return retrying }
        return nil
    }
}

// MARK: - Main window

struct ServerWindow: View {
    @Bindable var model: AppModel
    let server: ServerController
    @State private var renaming = false
    /// The outside copy the owner pressed Stop It for, waiting for their yes (K898).
    @State private var stoppingOutside: Int32?

    var body: some View {
        // The basalt spine on the left, and the trail of the section's pages across the top (K786).
        HStack(spacing: 0) {
            Spine(model: model, server: server, renaming: $renaming)
            VStack(spacing: 0) {
                Trail(model: model, server: server)
                if model.visiblePage != .backups {
                    banners.snapshotProbe { SnapshotProbe.banners = $0 }
                }
                pageView
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                ActivityBar(server: server)
            }
            // The column takes the height it's given and never asks for more. The inspector below measures it at a
            // narrow width too, where a banner's wrapped text is many lines tall. Without this, that tall answer was
            // used for the real layout: the column came out taller than the window and the page left the picture
            // (K809, K815). It covers every banner and page, so none of them needs a layout of its own for it.
            .frame(minHeight: Self.columnMinHeight, maxHeight: .infinity)
            .snapshotProbe { SnapshotProbe.column = $0 }
            .background(Theme.background)
            .inspector(isPresented: Binding(
                get: { model.showIssues && (model.issuesOpenedByHand || server.issues.contains { $0.status == .open }) },
                set: { shown in if !shown { model.showIssues = false; model.issuesOpenedByHand = false } }
            )) {
                IssuesPanel(model: model, server: server)
                    .inspectorColumnWidth(min: 300, ideal: 340, max: 460)
            }
        }
        .navigationTitle(server.displayName)
        // The folder stays findable in the title bar when the title shows another name (K824).
        .navigationSubtitle(ServerName.subtitle(software: server.profile.software.label, display: server.displayName, folder: server.folderName))
        .toolbar { ServerToolbar(model: model, server: server) }
        .toolbarBackground(Theme.background, for: .windowToolbar)
        .sheet(isPresented: blockersShown) { BlockersSheet(model: model, server: server) }
        .sheet(isPresented: $renaming) { RenameSheet(model: model, server: server) }
    }

    /// Zero, always. Debug snapshots only: GILAMONSTER_SNAPSHOT_FORCE_TALL_COLUMN=1 takes it away on purpose, to prove
    /// the snapshot's check catches a page pushed out of view.
    private static var columnMinHeight: CGFloat? {
        #if DEBUG
        if ProcessInfo.processInfo.environment["GILAMONSTER_SNAPSHOT_FORCE_TALL_COLUMN"] != nil { return nil }
        #endif
        return 0
    }

    private var blockersShown: Binding<Bool> {
        Binding(get: { !server.blockers.isEmpty }, set: { if !$0 { server.blockers = [] } })
    }

    private var banners: some View { windowBanners(inBackups: false) }

    @ViewBuilder private func windowBanners(inBackups: Bool) -> some View {
        VStack(spacing: 8) {
            KeychainBanner()
            if let warning = server.diskWarning { Callout(tone: .warning, title: warning) }
            if model.visiblePage != .plugins { TrialBanner(server: server) }
            if model.visiblePage != .plugins, let notice = server.notice {
                Callout(tone: .info, title: notice) {
                    Button("Dismiss") { server.notice = nil }.buttonStyle(.themed)
                }
            }
            if let wait = server.stopWait {
                // K943: a stop held while another backup tool copies the worlds. Words and buttons, never colour alone.
                // Don't Stop carries the emphasis: Stop Anyway may cut the other tool's copy short. Stacked, so large
                // text isn't squeezed.
                Callout(tone: .warning, title: "Waiting to stop until \(wait.holder) finishes copying", detail: wait.words) {
                    VStack(alignment: .trailing, spacing: 6) {
                        if wait.canCallOff {
                            Button("Don't Stop") { server.cancelStopWait() }.buttonStyle(.themedPrimary)
                                .accessibilityHint("Calls off the stop. The server keeps running.")
                        }
                        Button("Stop Anyway") { server.stopAnyway() }.buttonStyle(.themed)
                            .accessibilityHint("Stops the server now. \(wait.holder)'s copy may be cut short.")
                    }
                }
            }
            if let wait = server.copyWait {
                Callout(tone: .info, title: "Waiting to start \(wait.what)", detail: wait.words) {
                    Button("Cancel") { server.cancelCopyWait() }.buttonStyle(.themed)
                        .accessibilityLabel("Cancel \(CopyWait.it(wait.what))")
                        .accessibilityHint("Calls off \(CopyWait.it(wait.what)). Nothing is copied.")
                }
            }
            if case let .external(pid) = server.state {
                Callout(tone: .warning, title: OutsideCopy.bannerTitle, detail: OutsideCopy.bannerDetail(server.outsideCopy, pid: pid)) {
                    // A process GilaMonster didn't start is only signalled after the owner's yes in the question below.
                    // Several copies in the folder, or unsure, offer no stop: the banner says why (security review M4).
                    if OutsideCopy.canOfferStop(server.outsideCopy) {
                        Button("Stop It…") { stoppingOutside = pid }.buttonStyle(.themed)
                            .accessibilityLabel("Stop the copy running outside GilaMonster")
                            .accessibilityHint("Asks first. Nothing is stopped until you confirm.")
                    }
                }
                .confirmationDialog(OutsideCopy.stopQuestion(server: server.displayName).title, isPresented: stopOutsideShown) {
                    Button(OutsideCopy.stopQuestion(server: server.displayName).button, role: .destructive) {
                        guard case .external(let now) = server.state, now == stoppingOutside else { return }
                        // stopExternalServer looks at the process again straight before the signal (review M2).
                        Task { await server.stopExternalServer(by: .button("Stop It, for a server running outside GilaMonster")) }
                    }
                    Button("Keep It Running", role: .cancel) {}
                } message: {
                    Text(OutsideCopy.stopQuestion(server: server.displayName).message)
                }
            }
            if let update = model.appUpdate {
                Callout(tone: .info, title: "GilaMonster \(update.version) is available") {
                    Link("Open on GitHub", destination: update.url).buttonStyle(.themed)
                }
            }
        }
        .padding(.horizontal, inBackups ? 0 : 20)
        .padding(.top, inBackups || ((model.visiblePage == .plugins || server.notice == nil) && model.appUpdate == nil && !isExternal && server.diskWarning == nil && (model.visiblePage == .plugins || server.trialPhase == nil) && server.stopWait == nil && server.copyWait == nil && !KeychainBanner.isShown) ? 0 : 12)
    }

    private var stopOutsideShown: Binding<Bool> {
        Binding(get: { stoppingOutside != nil }, set: { if !$0 { stoppingOutside = nil } })
    }

    private var isExternal: Bool {
        if case .external = server.state { return true }
        return false
    }

    @ViewBuilder private var pageView: some View {
        switch model.visiblePage {
        case .resourcePacks: ResourcePacksPage(server: server)
        case .links: LinksPage(server: server)
        case .advisor: AdvisorPage(model: model, server: server)
        case .overview: OverviewPage(model: model, server: server, renaming: $renaming)
        case .console: ConsolePage(server: server)
        case .history: HistoryPage(server: server)
        case .players, .allowlist: PlayersPage(server: server, title: model.visiblePage.title)
        case .worlds: WorldsPage(model: model, server: server)
        case .cleanup: CleanupPage(server: server)
        case .plugins: PluginsPage(model: model, server: server)
        case .software: SoftwarePage(model: model, server: server)
        case .lab: LabPage(model: model, server: server)
        case .configs: ConfigsPage(model: model, server: server)
        case .launch: LaunchPage(server: server)
        case .backups:
            BackupsPage(server: server) {
                windowBanners(inBackups: true).snapshotProbe { SnapshotProbe.banners = $0 }
            }
        case .changes: ChangesPage(server: server)
        }
    }
}

// MARK: - Toolbar

struct ServerToolbar: ToolbarContent {
    @Bindable var model: AppModel
    let server: ServerController

    var body: some ToolbarContent {
        ToolbarItemGroup(placement: .primaryAction) {
            if server.state.canStart {
                Button { Task { await server.start() } } label: { Label("Start", systemImage: "play.fill") }
                    .disabled(!server.canStartNow)
                    .helped(server.busyWith.map { "Wait: \($0)…" } ?? "Start the server (⌘R)")
            } else {
                Button { server.stop(by: .button("toolbar")) } label: { Label("Stop", systemImage: "stop.fill") }
                    .disabled(server.state != .running && server.state != .starting)
                    .helped("Stop the server (⌃⌘.)")
            }
            Button { server.restart(by: .button("toolbar")) } label: { Label("Restart", systemImage: "arrow.clockwise") }
                .disabled(server.state != .running)
                .helped("Restart the server (⇧⌘R)")
            if server.state == .stopping {
                Button(role: .destructive) { server.forceStop(by: .forceStop) } label: { Label("Force Stop", systemImage: "bolt.slash.fill") }
                    .helped("Stop immediately without waiting for a clean save")
            }
            Button {
                let shown = model.showIssues && (model.issuesOpenedByHand || openIssues > 0)
                model.showIssues = !shown
                model.issuesOpenedByHand = !shown && openIssues == 0
            } label: {
                Label("Issues", systemImage: openIssues > 0 ? "exclamationmark.bubble.fill" : "exclamationmark.bubble")
            }
            .helped("Show or hide the Issues panel (⌥⌘I)")
            .accessibilityValue("\(openIssues) open")
        }
    }

    private var openIssues: Int { server.issues.filter { $0.status == .open }.count }
}

struct ActivityBar: View {
    let server: ServerController
    var body: some View {
        Group { bar }
            .onChange(of: server.activity) { old, new in
                if old == nil, let new { Announcer.say("\(new)", force: true) }
                else if let old, new == nil { Announcer.say("Activity ended: \(old)", force: true) }
            }
    }

    @ViewBuilder private var bar: some View {
        if let activity = server.activity {
            HStack(spacing: 10) {
                if let progress = server.activityProgress {
                    ProgressView(value: progress).frame(width: 140).accessibilityLabel(activity)
                } else {
                    ProgressView().controlSize(.small)
                }
                Text(activity).type(.body).foregroundStyle(Theme.ink)
                Spacer()
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 8)
            .background(Theme.raised)
        }
    }
}

// MARK: - Before starting

struct BlockersSheet: View {
    let model: AppModel
    let server: ServerController
    @Environment(\.dismiss) private var dismiss
    @State private var acceptedEULA = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            SheetTitle("Before this server can start")
            ForEach(server.blockers) { blocker in
                Card {
                    VStack(alignment: .leading, spacing: 8) {
                        HeadingText(blocker.title).foregroundStyle(Theme.ink)
                        Text(blocker.detail).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
                        fix(for: blocker)
                    }
                }
            }
            HStack {
                Button("Close") { server.blockers = [] }.buttonStyle(.themed).keyboardShortcut(.cancelAction)
                Spacer()
                Button(needsEULA ? "Accept and Start" : "Try Again") {
                    if needsEULA {
                        do { try EULA.accept(server.paths) } catch {
                            server.notice = error.localizedDescription
                            server.blockers = []
                            return
                        }
                    }
                    server.blockers = []
                    Task { await server.start() }
                }
                .buttonStyle(.themedPrimary)
                .disabled((needsEULA && !acceptedEULA) || !server.canStartNow)
            }
        }
        .padding(20)
        .frame(width: Theme.sheet(520))
    }

    private var needsEULA: Bool { server.blockers.contains { $0.kind == .eula } }

    @ViewBuilder private func fix(for blocker: Blocker) -> some View {
        switch blocker.kind {
        case .eula:
            Link("Read the Minecraft EULA", destination: EULA.url)
            // Ticking this records nothing. Acceptance is only written by the button below.
            Toggle("I have read and agree to the Minecraft EULA", isOn: $acceptedEULA)
        case let .java(required):
            HStack {
                Button("Download Java \(required)") {
                    server.attempt { try await server.installJava(major: required) }
                }
                .buttonStyle(.themedPrimary).disabled(server.activity != nil)
                Button("Choose on Launch Page") { server.blockers = []; model.page = .launch }.buttonStyle(.themed)
            }
            Hint("Downloads Eclipse Temurin into GilaMonster's own folder. Nothing else on your Mac changes.")
            if let activity = server.activity { Hint(activity) }
        case .noJar:
            Button("Open Software Page") { server.blockers = []; model.page = .software }.buttonStyle(.themed)
        case .portBusy:
            Button("Open Configs") { server.blockers = []; model.page = .configs }.buttonStyle(.themed)
        case .worldData:
            Button("Open Backups") { server.blockers = []; model.page = .backups }.buttonStyle(.themed)
        case .other:
            Button("Open Launch Page") { server.blockers = []; model.page = .launch }.buttonStyle(.themed)
        case .alreadyRunning:
            // Stopping that copy is offered on the banner, with a question first. Nothing here acts on it.
            Hint("If it's a copy of this server, use Stop It on the banner above, then start the server here.")
        }
    }
}

// MARK: - Rename

struct RenameSheet: View {
    let model: AppModel
    let server: ServerController
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    /// No name of the owner's: the server message names the server, or the folder when the message can't.
    @State private var following = false
    @State private var folder = ""
    @State private var message = ""
    @State private var originalMessage = ""
    @State private var error: String?
    @State private var deep = false
    @AccessibilityFocusState private var nameFocused: Bool

    /// What the name will be with no name of the owner's, counting a server message typed here but not saved yet.
    private var fromMessage: String? { message == originalMessage ? server.messageName : ServerName.fromMessage(message) }
    private var automatic: String { ServerName.resolve(custom: nil, message: fromMessage, folder: server.folderName) }
    private var status: String { RenameWording.status(following: following, automatic: automatic, messageUsable: fromMessage != nil) }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            SheetTitle("Rename Server")
            Form {
                TextField("Name in GilaMonster", text: $name).focusOnOpen()
                    .accessibilityFocused($nameFocused)
                    .accessibilityHint(status)
                    .onChange(of: name) { _, new in if new != automatic { following = false } }
                LabeledContent("") {
                    Button("Reset to Server Message") {
                        following = true
                        name = automatic
                        nameFocused = true
                        AccessibilityNotification.Announcement(status).post()
                    }
                    .buttonStyle(.themed).disabled(following)
                    .accessibilityHint("Drops your name for this server. Nothing on the server changes.")
                }
                TextField("Server message", text: $message)
                    .onChange(of: message) { _, _ in if following { name = automatic } }
                TextField("Folder name", text: $folder).disabled(!server.state.canStart)
            }
            .formStyle(.columns)
            Hint(status)
            if !server.state.canStart { Hint("Stop the server to rename its folder.") }
            Hint("The name is kept in GilaMonster. The server message (motd) is what players see in their server list\(server.state.canStart ? "." : ", and a change to it applies at the next restart.")")
            if let error { Callout(tone: .danger, title: error) }
            HStack {
                Button("Cancel") { dismiss() }.buttonStyle(.themed).keyboardShortcut(.cancelAction)
                Spacer()
                Button("Rename Everywhere…") { deep = true }.buttonStyle(.themed)
                    .helped("Also updates the folder, start scripts and other places the name is used, with a preview first")
                Button(following ? "Save" : "Rename") { rename() }.buttonStyle(.themedPrimary).keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: Theme.sheet(460))
        .sheet(isPresented: $deep) { ServerRenameSheet(model: model, server: server, onDone: { dismiss() }) }
        .onAppear {
            following = server.profile.customName == nil
            name = server.displayName
            folder = server.folderName
            originalMessage = server.editableServerMessage ?? ""
            message = originalMessage
        }
    }

    private func rename() {
        do {
            let newFolder = server.state.canStart ? folder : nil
            let moved: URL?
            if following {
                moved = try server.moveFolder(to: newFolder)
                server.resetDisplayName()
            } else {
                moved = try server.rename(to: name, moveFolderTo: newFolder)
            }
            if moved != nil { model.pathsChanged() }
            if message != originalMessage { try server.setServerMessage(message) }
            dismiss()
        } catch { self.error = error.localizedDescription }
    }
}

// MARK: - Add a server

struct AddServerSheet: View {
    let model: AppModel
    @Environment(\.dismiss) private var dismiss

    private enum Mode: String, CaseIterable, Identifiable {
        case existing = "Use an Existing Folder"
        case new = "Create a New Server"
        var id: String { rawValue }
    }
    @State private var mode: Mode = .existing
    @State private var folder: URL?
    @State private var found: [URL] = []
    @State private var name = ""
    @State private var flavor: Flavor = .paper
    @State private var versions: [String] = []
    @State private var version = ""
    @State private var includePrereleases = false
    @State private var working = false
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            SheetTitle("Add a Server")
            Picker("How", selection: $mode) {
                ForEach(Mode.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented).labelsHidden()

            if mode == .existing, !available.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text("In \(serversPath)").type(.label(.semibold)).foregroundStyle(Theme.ink)
                    ForEach(available, id: \.path) { candidate in
                        Button {
                            folder = candidate
                        } label: {
                            HStack {
                                Image(systemName: folder == candidate ? "checkmark.circle.fill" : "circle")
                                    .foregroundStyle(Theme.accent).accessibilityHidden(true)
                                Text(candidate.lastPathComponent).foregroundStyle(Theme.ink)
                                Spacer()
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(folder == candidate ? .isSelected : [])
                    }
                }
            }

            HStack {
                Text(folderText)
                    .foregroundStyle(targetFolder == nil ? Theme.muted : Theme.ink).lineLimit(1).truncationMode(.middle)
                Spacer()
                Button(mode == .existing ? "Choose Another…" : "Change…") { chooseFolder() }.buttonStyle(.themed)
            }

            LabeledContent("Name in GilaMonster") {
                TextField("Name in GilaMonster", text: $name, prompt: Text(folder?.lastPathComponent ?? "My Server")).focusOnOpen()
                    .labelsHidden().textFieldStyle(.growing)
            }

            if mode == .existing {
                Hint("GilaMonster reads what's there and detects the software, version and start script settings. Everything it adds goes in a .gilamonster folder inside; your server files aren't touched.")
            } else {
                newServerFields
            }

            if let error { Callout(tone: .danger, title: error) }

            HStack {
                Button("Cancel") { dismiss() }.buttonStyle(.themed).keyboardShortcut(.cancelAction)
                Spacer()
                if working { ProgressView().controlSize(.small) }
                Button("Add Server") { add() }
                    .buttonStyle(.themedPrimary)
                    .keyboardShortcut(.defaultAction)
                    .disabled(targetFolder == nil || working || (mode == .new && version.isEmpty && flavor != .custom))
            }
        }
        .padding(20)
        .frame(width: Theme.sheet(560))
        .task(id: "\(flavor.rawValue)\(mode)") { await loadVersions() }
        .onAppear { found = ServerFolders.find(in: AppPaths.servers) }
        .onChange(of: mode) { folder = nil }
    }

    private var serversPath: String { (AppPaths.servers.path as NSString).abbreviatingWithTildeInPath }

    /// Servers in the servers folder that aren't already in GilaMonster.
    private var available: [URL] {
        let known = Set(model.servers.map { $0.paths.root.standardizedFileURL.path })
        return found.filter { !known.contains($0.standardizedFileURL.path) }
    }

    /// New servers go in the servers folder, named after the server, unless another folder was chosen.
    private var targetFolder: URL? {
        if let folder { return folder }
        guard mode == .new, let folderName = ServerFolders.folderName(for: name) else { return nil }
        return AppPaths.servers.appendingPathComponent(folderName, isDirectory: true)
    }

    private var folderText: String {
        if let target = targetFolder { return (target.path as NSString).abbreviatingWithTildeInPath }
        return mode == .existing ? "Pick a server, or choose its folder" : "Name the server to create its folder in \(serversPath)"
    }

    private var shownVersions: [String] {
        includePrereleases ? versions : versions.filter { GameVersion($0)?.isStableRelease ?? false }
    }

    @ViewBuilder private var newServerFields: some View {
        Picker("Software", selection: $flavor) {
            ForEach(Flavor.allCases) { Text($0.title).tag($0) }
        }
        Hint(flavor.blurb)
        if flavor.canDownload {
            Picker("Minecraft version", selection: $version) {
                ForEach(shownVersions, id: \.self) { Text($0).tag($0) }
            }
            .disabled(versions.isEmpty)
            Toggle("Show pre-releases", isOn: $includePrereleases)
        } else {
            Hint("Put your jar in the folder, then pick it on the Software page.")
        }
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "Choose"
        // Only open there if it exists: it may not yet on a new setup.
        if FileOps.isDirectory(AppPaths.servers) { panel.directoryURL = AppPaths.servers }
        if panel.runModal() == .OK { folder = panel.url }
    }

    private func loadVersions() async {
        guard mode == .new, flavor.canDownload else { return }
        versions = []
        version = ""
        do {
            versions = try await SoftwareCatalog.versions(flavor)
            version = shownVersions.first ?? ""
        } catch { self.error = "Couldn't load versions: \(error.localizedDescription)" }
    }

    private func add() {
        guard let folder = targetFolder else { return }
        working = true
        error = nil
        Task {
            defer { working = false }
            do {
                if mode == .new {
                    if !FileOps.children(folder).filter({ !$0.lastPathComponent.hasPrefix(".") }).isEmpty {
                        throw AppError("\(folder.lastPathComponent) already has files in it. To use a server that's already there, choose Use an Existing Folder.")
                    }
                    try FileOps.ensureDir(folder)
                }
                let controller = try await ServerController.adopt(root: folder, name: name)
                if mode == .new {
                    controller.profile.software.flavor = flavor
                    if flavor.canDownload {
                        guard let build = try await SoftwareCatalog.latestBuild(flavor, mc: version, channels: GameVersion(version)?.isStableRelease == true ? ["STABLE"] : ["STABLE", "BETA", "ALPHA"]) else {
                            throw AppError("No download is available for \(flavor.title) \(version) yet.")
                        }
                        model.add(controller)
                        dismiss()
                        controller.attempt { try await controller.installSoftware(build) }
                        return
                    }
                }
                model.add(controller)
                dismiss()
            } catch { self.error = error.localizedDescription }
        }
    }
}
