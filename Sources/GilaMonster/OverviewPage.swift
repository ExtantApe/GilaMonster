import AppKit
import GilaMonsterCore
import SwiftUI

struct OverviewPage: View {
    @Bindable var model: AppModel
    let server: ServerController
    @Binding var renaming: Bool
    @State private var confirmRemove = false
    @State private var choosingIcon = false

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// The status glyph pulses once when the state changes, and not at all with Reduce Motion.
    @State private var pulse = false

    var body: some View {
        let host = server.isLab ? nil : SystemInfo.lanAddress()
        let port = server.serverPort
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                header
                if server.isLab { LabRunCard(model: model) }
                UpgradeBanner(server: server)
                if server.allowlistSurprise {
                    Callout(tone: .info, title: "The allowlist is on", detail: "New servers on Minecraft 26 start with it on, so only players you add can join. Turn it off in Configs under Players, or add people to the allowlist there.")
                }
                if server.needsRestart {
                    Callout(tone: .warning, title: "Restart needed", detail: pendingDetail) {
                        Button("Review") { model.page = .changes }.buttonStyle(.themed)
                    }
                }
                if let plan = server.restartPlan {
                    Callout(tone: .info, title: planTitle(plan)) {
                        Button("Cancel Restart") { server.cancelRestart() }.buttonStyle(.themed)
                    }
                }

                if let line = model.buildCache.overviewLine {
                    Callout(tone: .warning, title: line) {
                        Button("Open Software") { model.page = .software }.buttonStyle(.themed)
                    }
                }
                needsYou
                homeGrid(host: host)
                VStack(alignment: .leading, spacing: 8) {
                    if !server.isLab {
                        ConnectCheckRow(server: server)
                    }
                    WrapRow {
                        if let host {
                            Button("Copy Network Address") {
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.setString(port == 25565 ? host : "\(host):\(port)", forType: .string)
                            }
                            .buttonStyle(.themed)
                        }
                        Button("Open Software") { model.page = .software }.buttonStyle(.themed)
                    }
                }
                if !server.isLab { ConnectionsCard(server: server) }
            }
            .padding(20)
            .frame(maxWidth: 1080, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .task(id: server.backups.first?.date) { await server.refreshDriveWarning() }
        .sheet(isPresented: $choosingIcon) {
            VStack(alignment: .trailing, spacing: 12) {
                ServerIconCard(server: server)
                Button("Done") { choosingIcon = false }.buttonStyle(.themedPrimary).keyboardShortcut(.defaultAction)
            }
            .padding(20).frame(minWidth: 460)
        }
        .confirmationDialog("Remove \(server.displayName) from GilaMonster?", isPresented: $confirmRemove) {
            Button("Remove", role: .destructive) { model.remove(server) }
        } message: {
            Text("The server's folder stays where it is, with all its files and worlds. Backups aren't deleted either.")
        }
    }

    private var openIssueCount: Int { server.issues.filter { $0.status == .open }.count }

    /// The status sentence with its glyph, the actions beside it, and the one muted fact line.
    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .center, spacing: 10) {
                GlyphView(glyph: server.state.glyph, size: 22)
                    .scaleEffect(pulse ? 1.35 : 1)
                Text(server.headline)
                    .type(.display(28)).foregroundStyle(Theme.ink)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityHeading(.h1)
                    .accessibilityLabel(server.headlineSpoken)
                Spacer(minLength: 12)
                actions
            }
            // The folder's name, small, when the headline shows the server message or the owner's name (K824).
            if let folder = server.folderLine {
                Text(folder).type(.label()).foregroundStyle(Theme.muted).lineLimit(1).truncationMode(.middle).textSelection(.enabled)
            }
            Text(NeedsYou.factLine(software: server.profile.software.label, running: server.state == .running, since: server.startedAt,
                                   lastBackup: server.backups.first?.date, isLab: server.isLab,
                                   needs: NeedsYou.items(needsYouFacts).count, openIssues: openIssueCount))
                .foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
            // What last stopped it, from the server's stop file (K798), while it's down.
            if !server.state.isLive, let stop = server.lastStop {
                Text(StopLog.sentence(stop)).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            }
        }
        .onChange(of: server.state) {
            guard !reduceMotion else { return }
            withAnimation(.easeOut(duration: 0.18)) { pulse = true }
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(200))
                withAnimation(.easeIn(duration: 0.2)) { pulse = false }
            }
        }
    }

    @ViewBuilder private var actions: some View {
        HStack(spacing: 8) {
            // Start, Stop and Restart here and in the toolbar (owner, 2026-11-16: "Both").
            if server.state.canStart {
                Button { Task { await server.start() } } label: { Label("Start", systemImage: "play.fill") }
                    .buttonStyle(.themedPrimary).disabled(!server.canStartNow)
            } else {
                Button { server.stop(by: .button("Overview")) } label: { Label("Stop", systemImage: "stop.fill") }
                    .buttonStyle(.themed).disabled(server.state != .running && server.state != .starting)
                Button { server.restart(by: .button("Overview")) } label: { Label("Restart", systemImage: "arrow.clockwise") }
                    .buttonStyle(.themed).disabled(server.state != .running)
            }
            Button("Show in Finder") { NSWorkspace.shared.open(server.paths.root) }.buttonStyle(.themed)
            Menu {
                // The folder path, server icon and rename live here, out of the way (K672).
                Section((server.paths.root.path as NSString).abbreviatingWithTildeInPath) {
                    Button("Copy Folder Path") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(server.paths.root.path, forType: .string)
                    }
                }
                if !server.isLab {
                    Button("Rename…") { renaming = true }
                    Button("Server Icon…") { choosingIcon = true }
                    Divider()
                    Button("Remove from GilaMonster…") { confirmRemove = true }.disabled(server.state.isLive)
                }
            } label: {
                Label("More", systemImage: "ellipsis.circle").labelStyle(.iconOnly)
            }
            .menuStyle(.borderlessButton).fixedSize().accessibilityLabel("More actions").help("More actions")
        }
    }

    private var needsYouFacts: NeedsYouFacts {
        var f = NeedsYouFacts()
        f.isLab = server.isLab
        f.hasBackup = !server.backups.isEmpty
        f.autoBackups = server.profile.backup.enabled
        f.driveWarning = server.backupDriveWarning
        f.seriousIssues = server.issues.filter { $0.status == .open && $0.severity >= .error }.count
        f.connectionProblems = server.connectionProblems
        f.pluginUpdates = server.plugins.filter { server.updateOffer(for: $0) != nil }.map(\.name)
        f.softwareUpdate = server.softwareUpdate.map { u in u.build.map { "build \($0)" } ?? "version" }
        return f
    }

    /// Needs you, as one quiet card: each item with its words and its one action, or "Nothing needs you."
    private var needsYou: some View {
        let items = NeedsYou.items(needsYouFacts)
        return FactCard(title: items.isEmpty ? "Nothing needs you" : "Needs you (\(items.count))") {
            if items.isEmpty {
                Text(server.isLab ? "All clear." : "Backups are on and everything is up to date. No connection problems turned up.")
                    .foregroundStyle(Theme.ink).fixedSize(horizontal: false, vertical: true)
            }
            ForEach(items) { item in
                let tone: Tone = item.tone == .warning ? .warning : .info
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Image(systemName: tone.icon).foregroundStyle(tone.color).accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(item.title).type(.label(.semibold)).foregroundStyle(Theme.ink).fixedSize(horizontal: false, vertical: true)
                        if !item.detail.isEmpty { Text(item.detail).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true) }
                        if let action = item.action, let title = item.actionTitle {
                            Button(title) { perform(action) }
                                .buttonStyle(item.kind == .noBackup || items.count == 1 ? .themedPrimary : .themed)
                                .disabled(action == .backUpNow && server.isBackingUp)
                                .padding(.top, 2)
                        }
                    }
                    Spacer(minLength: 0)
                }
                .accessibilityElement(children: .contain)
                .accessibilityLabel("\(tone.announcement.prefix): \(item.title)")
            }
        }
    }

    private func perform(_ action: NeedsYouItem.Action) {
        switch action {
        case .backUpNow: server.attempt { try await server.backupNow() }
        case .turnOnAutoBackups: server.profile.backup.enabled = true
        case .openBackups: model.page = .backups
        case .openIssues: model.showIssues = true
        case .openPlugins: model.page = .plugins
        case .openSoftware: model.page = .software
        }
    }

    private var pendingDetail: String {
        var parts: [String] = []
        if !server.pending.isEmpty { parts.append("\(server.pending.count) change\(server.pending.count == 1 ? "" : "s") waiting") }
        if server.launchChangedSinceStart { parts.append("launch settings changed") }
        return parts.joined(separator: " and ") + "."
    }

    private func planTitle(_ plan: RestartPlan) -> String {
        if plan.whenEmpty { return "Restarting when the last player leaves" }
        if let at = plan.at { return "Restarting at \(at.formatted(date: .omitted, time: .shortened))" }
        return "Restart planned"
    }

    private func homeGrid(host: String?) -> some View {
        let now = Date()
        return HomeTileGrid(contents: homeTiles(homeSnapshot(host: host), now: now), navigate: { destination in
            switch destination {
            case .players: model.page = .players
            case .backups: model.page = .backups
            case .plugins: model.page = .plugins
            case .worlds: model.page = .worlds
            case .configs: model.page = .configs
            case .console: model.page = .console
            }
        }, stop: { server.stop(by: .button("Overview")) }, restart: { server.restart(by: .button("Overview")) },
           backUpNow: { server.attempt { try await server.backupNow() } })
    }

    private func homeSnapshot(host: String?) -> HomeTileSnapshot {
        var snapshot = HomeTileSnapshot(state: server.state, heapMB: server.profile.launch.maxMemoryMB,
                                        macMemoryMB: SystemInfo.memoryMB, port: server.serverPort,
                                        software: server.profile.software.label)
        snapshot.isLab = server.isLab
        snapshot.networkHost = host
        snapshot.serverMessage = server.serverMessage
        if let java = server.resolvedJava() { snapshot.java = java.major > 0 ? String(java.major) : "Custom" }
        if let update = server.softwareUpdate {
            snapshot.softwareStatus = update.build.map { "Build \($0) available" } ?? "Software update available"
        } else if server.profile.software.supportStatus == "UNSUPPORTED" {
            snapshot.softwareStatus = "This version no longer gets updates"
        }

        snapshot.startedAt = server.startedAt
        snapshot.players = Array(server.players)
        for session in server.playerHistory where session.end == nil && server.players.contains(session.name) {
            snapshot.playerStarts[session.name] = max(snapshot.playerStarts[session.name] ?? .distantPast, session.start)
        }
        snapshot.tps = server.tps.map { ($0.oneMinute, $0.fiveMinutes, $0.fifteenMinutes) }
        snapshot.mspt = server.mspt
        snapshot.memoryBytes = server.metrics?.memoryBytes
        snapshot.cpuPercent = server.metrics?.cpuPercent
        snapshot.backups = server.backups.map { ($0.date, $0.size) }
        snapshot.isBackingUp = server.isBackingUp
        if server.profile.backup.enabled {
            snapshot.backupSchedule = server.profile.backup.smart.timing == .interval
                ? "Every \(server.profile.backup.intervalHours) h" : "After play"
        }
        if let drill = server.profile.lastDrill {
            snapshot.backupDrill = (drill.date, drill.passed)
        }
        snapshot.pluginCount = server.plugins.count
        snapshot.enabledPluginCount = server.plugins.filter(\.enabled).count
        snapshot.pluginsWithoutSource = server.plugins.filter { !server.record(for: $0).source.isSet }.count
        snapshot.pluginUpdates = server.plugins.filter { server.updateOffer(for: $0) != nil }.map(\.name)
        snapshot.worlds = server.worlds.filter(Overflow.loadsAtStartup).map(\.title)
        snapshot.worldCount = server.worlds.count
        snapshot.consoleCount = server.console.count
        return snapshot
    }

}

/// Only runs when pressed, because it sends this Mac's public address to outside services.
struct ConnectCheckRow: View {
    let server: ServerController
    @State private var checking = false

    var body: some View {
        if let result = server.connectResult {
            Callout(tone: result.reachable ? .good : .warning, title: result.reachable ? "Reachable from the internet" : "Not reachable from the internet", detail: result.detail)
        }
        HStack {
            Button("Can Friends Connect?") { run() }.buttonStyle(.themed).disabled(checking)
                .disabled(because: server.state != .running && !checking ? "Start the server first. This checks it from the internet." : nil)
            if checking { ProgressView().controlSize(.small).accessibilityLabel("Checking") }
        }
        .helped("Asks an outside service to try connecting. This shares your public address with api.ipify.org and api.mcsrvstat.us.")
    }

    private func run() {
        checking = true
        server.attempt {
            defer { checking = false }
            try await server.checkConnection()
        }
    }
}


/// Icons to rotate between: the ones in the server's server-icons folder, with the one in use marked.
struct ServerIconCard: View {
    let server: ServerController
    @State private var icons: [ServerIconChoice] = []
    @State private var unsaved = false
    @State private var message: String?
    @State private var error: String?

    var body: some View {
        Card(title: "Server icon", systemImage: "photo") {
            if icons.isEmpty {
                Text(unsaved ? "The icon in use isn't in the icon folder yet." : "No icons in the icon folder yet.").foregroundStyle(Theme.ink)
            } else {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 76), alignment: .top)], alignment: .leading, spacing: 10) {
                    ForEach(icons) { icon in tile(icon) }
                }
            }
            if unsaved {
                HStack {
                    Hint("The icon in use isn't one of these. It's saved into the folder before another is picked.")
                    Button("Keep It Now") { act { _ = try ServerIcons.keepCurrent(server.paths) } }.buttonStyle(.themed)
                }
            }
            Hint("Minecraft reads the icon when the server starts, so a new one shows in players' server lists after the next restart. Icons are 64×64 PNGs.")
            if let message { Callout(tone: .good, title: message) }
            if let error { Callout(tone: .warning, title: error) }
            HStack {
                Button("Add Icon…") { add() }.buttonStyle(.themed)
                Button("Open Icon Folder") {
                    try? FileOps.ensureDir(ServerIcons.folder(server.paths))
                    NSWorkspace.shared.open(ServerIcons.folder(server.paths))
                }
                .buttonStyle(.themed)
                Button("Refresh") { reload() }.buttonStyle(.themed)
            }
        }
        .onAppear { reload() }
    }

    private func tile(_ icon: ServerIconChoice) -> some View {
        Button {
            act {
                try ServerIcons.use(icon, paths: server.paths)
                message = "\(icon.name) is the icon now" + (server.state.isLive ? ". Players see it after the next restart." : ".")
            }
        } label: {
            VStack(spacing: 4) {
                Group {
                    if let image = NSImage(contentsOf: icon.file) {
                        Image(nsImage: image).interpolation(.none).resizable().frame(width: 64, height: 64)
                    } else {
                        Color.clear.frame(width: 64, height: 64)
                    }
                }
                .overlay(RoundedRectangle(cornerRadius: 4).stroke(icon.inUse ? Theme.accent : Theme.controlBorder, lineWidth: icon.inUse ? 3 : 1))
                Text(icon.name).type(.body).foregroundStyle(Theme.ink).lineLimit(2).multilineTextAlignment(.center).frame(width: 76)
                if icon.inUse { Text("In use").type(.label(.semibold)).foregroundStyle(Theme.accent) }
                else if !icon.fits { Text("\(icon.width)×\(icon.height)").type(.body).foregroundStyle(Theme.warning) }
            }
        }
        .buttonStyle(.plain)
        .disabled(icon.inUse || !icon.fits)
        .accessibilityLabel("\(icon.name)\(icon.inUse ? ", in use" : "")\(icon.fits ? "" : ", \(icon.width) by \(icon.height), not usable")")
        .accessibilityHint(icon.inUse || !icon.fits ? "" : "Makes this the server icon")
        .help(icon.fits ? (icon.inUse ? "In use" : "Use this icon") : "Minecraft needs 64×64. Add it again to have it scaled.")
    }

    private func add() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        panel.allowedContentTypes = [.png, .jpeg, .gif, .bmp, .tiff, .heic]
        panel.prompt = "Add"
        guard panel.runModal() == .OK else { return }
        act {
            var notes: [String] = []
            for url in panel.urls {
                switch try ServerIcons.add(url, paths: server.paths) {
                case let .added(file): notes.append("Added \(file.deletingPathExtension().lastPathComponent).")
                case let .scaled(file, from): notes.append("Added \(file.deletingPathExtension().lastPathComponent), scaled from \(from)×\(from) to 64×64.")
                case let .alreadyThere(file): notes.append("\(url.lastPathComponent) is already there as \(file.deletingPathExtension().lastPathComponent).")
                }
            }
            message = notes.joined(separator: " ")
        }
    }

    private func act(_ work: () throws -> Void) {
        error = nil
        message = nil
        do { try work() } catch { self.error = error.localizedDescription }
        reload()
    }

    private func reload() {
        icons = ServerIcons.list(server.paths)
        unsaved = ServerIcons.activeIsUnsaved(server.paths)
    }
}
