import AppKit
import GilaMonsterCore
import SwiftUI

struct PluginsPage: View {
    @Bindable var model: AppModel
    let server: ServerController
    @State private var adding = false
    @State private var findingSources = false
    @State private var editing: InstalledPlugin?
    @State private var reviewingUpdates = false
    @State private var installing: Set<String> = []
    @State private var queued: Set<String> = []
    @State private var installBlockedMessage: String?
    @State private var updateFailures: [String: String] = [:]
    @State private var archiveFailure: String?
    @State private var trialFailure: String?
    @State private var rowFailures: [String: String] = [:]

    var body: some View {
        ScrollView {
            TimelineView(.periodic(from: .now, by: 30)) { time in
                let tiles = pluginsTiles(snapshot, now: time.date)
                PluginsTileBoard(tiles: tiles, software: server.profile.software.label) {
                    pageMessages(tiles)
                } controls: {
                    pageControls(tiles)
                } updates: {
                    ForEach(tiles.updates) { row in
                        PluginUpdateTile(row: row, trialBlocked: tiles.trialBlocked,
                                         test: Modules.shared.isOn(.testCopies) ? { await server.startTrial(.pluginUpdate(name: row.plugin.name)) } : nil,
                                         update: { if let offer = row.offer { install([UpdateAllItem(plugin: row.plugin, candidate: offer)]) } })
                    }
                } installed: {
                    ForEach(tiles.rows) { row in
                        PluginInstalledTile(row: row, actionFailure: rowFailures[row.id], trialFailure: trialProblem(for: row)) {
                            PluginTileDetails(model: model, server: server, row: row, editing: $editing) { error in
                                rowFailures[row.id] = error
                                if let error { server.notice = error }
                            }
                        }
                    }
                }
            }
        }
        .sheet(isPresented: $adding) { AddPluginSheet(server: server) }
        .sheet(isPresented: $findingSources) { FindSourcesSheet(server: server) }
        .sheet(item: $editing) { SourceEditor(server: server, plugin: $0) }
        .sheet(isPresented: $reviewingUpdates) {
            UpdateAllSheet(server: server, items: server.updateAllItems, onInstall: install)
        }
    }

    private var snapshot: PluginsTileSnapshot {
        var snapshot = PluginsTileSnapshot()
        snapshot.supportsPlugins = server.profile.software.flavor.supportsPlugins
        snapshot.plugins = server.plugins
        snapshot.records = server.records
        snapshot.pending = server.pending
        snapshot.checking = server.checkingPlugins
        snapshot.stopped = server.state.canStart
        snapshot.trialRunning = Modules.shared.isOn(.testCopies) && server.trialPhase != nil
        snapshot.hasArchive = !server.archivedPlugins.isEmpty
        snapshot.gameVersion = server.profile.software.gameVersion
        snapshot.installing = installing
        snapshot.queued = queued
        snapshot.failures = updateFailures
        snapshot.activity = server.activity
        return snapshot
    }

    @ViewBuilder private func pageMessages(_ tiles: PluginsTiles) -> some View {
        if let installBlockedMessage {
            Callout(tone: .warning, title: installBlockedMessage, announces: false, spokenAsOne: true)
        }
        TrialBanner(server: server, onPluginsPage: true, onProceed: proceedAfterTrial)
        if let notice = server.notice, notice != archiveFailure, notice != trialFailure,
           !rowFailures.values.contains(notice), !updateFailures.values.contains(notice) {
            Callout(tone: .info, title: pluginTileMessage(notice), spokenAsOne: true)
        }
        if let archiveFailure {
            Callout(tone: .danger, title: "Could not restore archived jar", detail: archiveFailure, spokenAsOne: true,
                    disclosureContext: "archived jar restore")
        }
        if let trialFailure {
            Callout(tone: .danger, title: "Could not proceed after testing", detail: trialFailure, spokenAsOne: true,
                    disclosureContext: "test copy follow-up")
        }
        ForEach(tiles.rows) { row in
            if let error = rowFailures[row.id] {
                Callout(tone: .danger, title: "Action failed for plugin \(row.actionName)", detail: error, spokenAsOne: true,
                        disclosureContext: "failed action for plugin \(row.actionName)")
            }
        }
        if server.notice != nil {
            PluginTileButton("Dismiss notice", icon: "xmark") { server.notice = nil }
        }
    }

    private func pageControls(_ tiles: PluginsTiles) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            VStack(alignment: .leading, spacing: 8 * Theme.textFactor) {
                PluginTileButton("Add plugin…", icon: "plus") { adding = true }
                PluginTileButton("Check for updates", icon: "arrow.clockwise", blocked: tiles.checkBlocked) {
                    Task { await server.checkPluginUpdates() }
                }
                if !server.pluginsWithoutSource.isEmpty {
                    PluginTileButton("Find sources for \(server.pluginsWithoutSource.count) plugins…", icon: "magnifyingglass") {
                        findingSources = true
                    }
                    .helped("Looks up where the plugins with no source come from, so they can get update checks.")
                }
                if !server.updateAllItems.isEmpty {
                    PluginTileButton("Update all plugins (\(server.updateAllItems.count))…", icon: "arrow.down.circle", blocked: tiles.updateAllBlocked) {
                        reviewingUpdates = true
                    }
                    .helped("Review the exact list before confirming.")
                }
            }
            if server.checkingPlugins || server.activity != nil || !installing.isEmpty {
                PluginTileProgress(title: server.checkingPlugins ? "Checking for updates" : "Working",
                                   progress: server.activityProgress)
            }
            if !server.archivedPlugins.isEmpty {
                PluginArchiveControl(files: server.archivedPlugins, blocked: tiles.restoreBlocked) { file in
                    archiveFailure = nil
                    Task {
                        do { try await server.restorePlugin(fileName: file) }
                        catch {
                            let message = pluginTileMessage(error.localizedDescription)
                            archiveFailure = message
                            server.notice = message
                        }
                    }
                }
            }
        }
    }

    private func trialProblem(for row: PluginsTiles.Row) -> String? {
        guard case let .pluginUpdate(name)? = server.trialChange, name == row.plugin.name,
              server.trialPhase == .finished, let report = server.trialReport, !report.passed else { return nil }
        return report.failure.map(pluginTileMessage) ?? "This update had problems on the test copy."
    }

    private func proceedAfterTrial() {
        let plugin: InstalledPlugin?
        if case let .pluginUpdate(name)? = server.trialChange {
            plugin = server.plugins.first { $0.name == name }
        } else {
            plugin = nil
        }
        trialFailure = nil
        if let plugin { rowFailures[plugin.id] = nil }
        Task {
            do { try await server.proceedAfterTrial() }
            catch {
                let message = pluginTileMessage(error.localizedDescription)
                if let plugin { rowFailures[plugin.id] = message } else { trialFailure = message }
                server.notice = message
            }
        }
    }

    private func install(_ items: [UpdateAllItem]) {
        guard installing.isEmpty, queued.isEmpty else {
            let message = "An install is already running. Wait for it to finish."
            installBlockedMessage = message
            Announcer.say(message, always: true)
            return
        }
        let ids = Set(items.map { $0.plugin.id })
        queued = ids
        for id in ids { updateFailures[id] = nil }
        Task {
            for item in items {
                let id = item.plugin.id
                queued.remove(id)
                installing.insert(id)
                let result = await server.installUpdates([item])
                if !result.problems.isEmpty {
                    let message = pluginTileMessage(result.problems.joined(separator: "\n"))
                    updateFailures[id] = message
                    server.notice = message
                }
                installing.remove(id)
            }
            installBlockedMessage = nil
        }
    }
}

package struct PluginsTileBoard<Messages: View, Controls: View, Updates: View, Installed: View>: View {
    let tiles: PluginsTiles
    let software: String?
    @ViewBuilder let messages: Messages
    @ViewBuilder let controls: Controls
    @ViewBuilder let updates: Updates
    @ViewBuilder let installed: Installed

    package init(tiles: PluginsTiles, software: String? = nil, @ViewBuilder messages: () -> Messages,
                 @ViewBuilder controls: () -> Controls, @ViewBuilder updates: () -> Updates,
                 @ViewBuilder installed: () -> Installed) {
        self.tiles = tiles
        self.software = software
        self.messages = messages()
        self.controls = controls()
        self.updates = updates()
        self.installed = installed()
    }

    package var body: some View {
        VStack(alignment: .leading, spacing: 12 * Theme.textFactor) {
            PageHeading(title: "Plugins", subtitle: software)
            ForEach(tiles.messages) { message in
                Callout(tone: tone(message.kind), title: message.title, detail: message.detail, spokenAsOne: true,
                        disclosureContext: message.title)
            }
            messages
            TileSurface(hue: .teal, icon: "puzzlepiece.extension", title: "Summary", headingTrait: false) {
                if let count = tiles.installedCount {
                    Fact(label: "Installed", value: "\(count)", wraps: true)
                    if count > 0 { Fact(label: "Enabled", value: "\(tiles.rows.filter { $0.plugin.enabled }.count)", wraps: true) }
                }
                if let count = tiles.updateCount { Fact(label: "Known updates", value: "\(count)", wraps: true) }
                controls
            }
            if !tiles.updates.isEmpty {
                TileSurface(hue: .teal, icon: "arrow.down.circle", title: "Updates", headingTrait: false) {
                    updates
                }
            }
            if let count = tiles.installedCount {
                TileSurface(hue: .teal, icon: "puzzlepiece", title: "Installed", headingTrait: false) {
                    if count == 0 {
                        Hint("No plugins yet. Add one from Modrinth, Hangar, SpigotMC, GitHub, Jenkins or a web link.")
                    }
                    installed
                }
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 20 * Theme.textFactor)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func tone(_ kind: PluginsTiles.Message.Kind) -> Tone {
        switch kind {
        case .info: .info
        case .warning: .warning
        case .error: .danger
        }
    }
}

struct PluginArchiveControl: View {
    let files: [String]
    let blocked: String?
    let restore: (String) -> Void
    @State private var expanded = false

    var body: some View {
        PluginTileButton(expanded ? "Hide archived jars" : "Restore archived jar", icon: "archivebox", blocked: blocked) {
            expanded.toggle()
        }
        if expanded && blocked == nil {
            ForEach(files, id: \.self) { file in
                PluginTileButton("Restore archived jar \(file)", icon: "arrow.uturn.backward") { restore(file) }
            }
        }
    }
}

package struct PluginTileProgress: View {
    package static let tintRole: TileContentRole = .text
    let title: String
    let progress: Double?
    @Environment(\.tileContentColors) private var tile
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    package init(title: String, progress: Double? = nil) {
        self.title = title
        self.progress = progress
    }

    package var body: some View {
        if let progress {
            ProgressView(value: progress)
                .tint(tile?.text(Self.tintRole) ?? Theme.accent)
                .accessibilityLabel(title)
                .transaction { if reduceMotion { $0.animation = nil } }
        } else if reduceMotion {
            Hint(title)
        } else {
            ProgressView().controlSize(.small)
                .tint(tile?.text(Self.tintRole) ?? Theme.accent)
                .accessibilityLabel(title)
        }
    }
}
