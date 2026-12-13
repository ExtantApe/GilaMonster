import AppKit
import GilaMonsterCore
import SwiftUI

struct PluginTileButton: View {
    let title: String
    let icon: String?
    let navigates: Bool
    let blocked: String?
    let action: () -> Void

    init(_ title: String, icon: String? = nil, navigates: Bool = false, blocked: String? = nil, action: @escaping () -> Void) {
        self.title = title
        self.icon = icon
        self.navigates = navigates
        self.blocked = blocked
        self.action = action
    }

    var body: some View {
        BackupTileButton(title, icon: icon, navigates: navigates, blocked: blocked, action: action)
            .fixedSize(horizontal: false, vertical: true)
    }
}

package struct PluginUpdateTile: View {
    let row: PluginsTiles.Row
    let trialBlocked: String?
    let test: (() async -> Void)?
    let update: () -> Void
    @Environment(\.openURL) private var openURL

    package init(row: PluginsTiles.Row, trialBlocked: String? = nil, test: (() async -> Void)? = nil,
                 update: @escaping () -> Void) {
        self.row = row
        self.trialBlocked = trialBlocked
        self.test = test
        self.update = update
    }

    package var body: some View {
        if let offer = row.offer {
            VStack(alignment: .leading, spacing: 8) {
                SubTile(label: row.actionName,
                        value: row.version.map { "\($0) to \(offer.version)" } ?? offer.version,
                        style: .update, stateLabel: row.updateBlocked == nil ? nil : row.state)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("\(row.spoken). Offered version \(offer.version)")
                Callout(tone: offer.compatibility.verdict.tone, title: offer.compatibility.verdict.title,
                        detail: pluginTileMessage(offer.compatibility.reason), announces: false, spokenAsOne: true,
                        disclosureContext: "update compatibility for plugin \(row.actionName)")
                VStack(alignment: .leading, spacing: 8 * Theme.textFactor) {
                    if !row.updateRefused, let page = offer.pageURL.flatMap(PluginLinks.clean).flatMap(URL.init(string:)) {
                        PluginTileButton("Open update page for plugin \(row.actionName)", navigates: true) { openURL(page) }
                    }
                    if !row.updateRefused, let test, offer.downloadURL != nil {
                        PluginTileButton("Test update for plugin \(row.actionName)", icon: "flask", blocked: trialBlocked) {
                            Task { await test() }
                        }
                        .helped("Tries this update on a throwaway copy of the server first.")
                    }
                    PluginTileButton("Update plugin \(row.actionName)", icon: "arrow.down.circle", blocked: row.updateBlocked, action: update)
                }
                if row.installing { PluginTileProgress(title: "Installing update for plugin \(row.actionName)") }
                if let error = row.failure ?? row.conflict {
                    Callout(tone: .danger, title: "Update problem", detail: error, announces: false, spokenAsOne: true,
                            disclosureContext: "update problem for plugin \(row.actionName)")
                }
            }
        }
    }
}

package struct PluginInstalledTile<Details: View>: View {
    let row: PluginsTiles.Row
    let actionFailure: String?
    let trialFailure: String?
    @ViewBuilder let details: Details
    @State private var expanded: Bool
    @Environment(\.tileContentColors) private var tile

    package static var borderRole: TileContentRole { .text }

    package init(row: PluginsTiles.Row, actionFailure: String? = nil, trialFailure: String? = nil,
                 expanded: Bool = false,
                 @ViewBuilder details: () -> Details) {
        self.row = row
        self.actionFailure = actionFailure
        self.trialFailure = trialFailure
        self.details = details()
        _expanded = State(initialValue: expanded)
    }

    package var body: some View {
        let shape = RoundedRectangle(cornerRadius: 12 * Theme.textFactor)
        VStack(alignment: .leading, spacing: 8) {
            VStack(alignment: .leading, spacing: 3) {
                Text(row.actionName).type(.tileLabel(16)).fixedSize(horizontal: false, vertical: true)
                if let version = row.version { Hint(version) }
                if !row.plugin.enabled { Hint("Disabled") }
                Hint(row.state)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(row.spoken)
            if let problem = row.problem {
                Callout(tone: .warning, title: problem, announces: false, spokenAsOne: true,
                        disclosureContext: "compatibility problem for plugin \(row.actionName)")
            }
            if let actionFailure { rowError("Plugin action failed", actionFailure) }
            if let trialFailure { rowError("Test copy problem", trialFailure) }
            if let failure = row.failure { rowError("Update failed", failure) }
            if let conflict = row.conflict { rowError("Plugin change blocked", conflict) }
            if let error = row.record.lastError { rowError("Update check failed", error) }
            PluginTileButton(expanded ? "Hide details for plugin \(row.actionName)" : "Show details for plugin \(row.actionName)",
                             icon: expanded ? "chevron.up" : "chevron.down") { expanded.toggle() }
            if expanded { details }
        }
        .padding(12 * Theme.textFactor)
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay { shape.strokeBorder(tile?.text(Self.borderRole) ?? Theme.border, lineWidth: 2).allowsHitTesting(false) }
        .accessibilityElement(children: .contain)
    }

    private func rowError(_ title: String, _ detail: String) -> some View {
        Callout(tone: .danger, title: title, detail: pluginTileMessage(detail), announces: false, spokenAsOne: true,
                disclosureContext: "\(title.lowercased()) for installed plugin \(row.actionName)")
    }
}

struct PluginTileDetails: View {
    @Bindable var model: AppModel
    let server: ServerController
    let row: PluginsTiles.Row
    @Binding var editing: InstalledPlugin?
    let report: (String?) -> Void
    @State private var suggestions: [SourceSuggestion]?
    @Environment(\.openURL) private var openURL

    private var plugin: InstalledPlugin { row.plugin }

    var body: some View {
        let record = row.record
        VStack(alignment: .leading, spacing: 8) {
            if let description = plugin.descriptor?.description { Hint(pluginTileMessage(description)) }
            Fact(label: "Jar", value: plugin.fileName, wraps: true)
            Fact(label: "Size", value: Format.bytes(plugin.size), wraps: true)
            if let descriptor = plugin.descriptor {
                if let api = descriptor.apiVersion { Fact(label: "API version", value: api, wraps: true) }
                if !descriptor.authors.isEmpty { Fact(label: "Authors", value: descriptor.authors.joined(separator: ", "), wraps: true) }
                if !descriptor.depend.isEmpty { Fact(label: "Dependencies", value: descriptor.depend.joined(separator: ", "), wraps: true) }
            }
            if let checked = row.checked { Fact(label: "Last checked", value: checked, wraps: true) }
            if let note = record.note {
                Callout(tone: .info, title: pluginTileMessage(note), announces: false,
                        disclosureContext: "source note for plugin \(row.actionName)")
            }
            BackupOptionMenu(title: "Update policy for plugin \(row.actionName)", selection: policyBinding,
                             choices: PluginRecord.Policy.allCases.map { ($0, $0.title) })
            if record.policy == .auto {
                Hint("Installs by itself only when the source gives evidence it fits this Minecraft version. The jar is always checked before it replaces anything.")
            }
            sourceControls
            settingsControls
            VStack(alignment: .leading, spacing: 8 * Theme.textFactor) {
                PluginTileButton(plugin.enabled ? "Disable plugin \(row.actionName)" : "Enable plugin \(row.actionName)",
                                 icon: plugin.enabled ? "pause.circle" : "play.circle") {
                    report(nil)
                    Task {
                        do { try await server.setEnabled(!plugin.enabled, plugin: plugin) }
                        catch { report(pluginTileMessage(error.localizedDescription)) }
                    }
                }
                PluginRemovalButton(plugin: plugin, actionName: row.actionName) {
                    Task { await server.removePlugin(plugin) }
                }
                PluginTileButton("Show jar for plugin \(row.actionName) in Finder", navigates: true) {
                    NSWorkspace.shared.activateFileViewerSelecting([server.paths.plugins.appendingPathComponent(plugin.fileName)])
                }
            }
        }
    }

    private var policyBinding: Binding<PluginRecord.Policy> {
        Binding(get: { row.record.policy }, set: { policy in
            var updated = server.record(for: plugin)
            updated.policy = policy
            server.setRecord(updated, for: plugin)
        })
    }

    private var sourceControls: some View {
        let source = row.record.source
        return VStack(alignment: .leading, spacing: 8) {
            Fact(label: "Source", value: source.badge?.source ?? "No source", wraps: true)
            if let id = pluginSourceProject(source) { Fact(label: "Project", value: id, wraps: true) }
            VStack(alignment: .leading, spacing: 8 * Theme.textFactor) {
                if let page = source.pageURL.flatMap({ PluginLinks.clean($0.absoluteString) }).flatMap(URL.init(string:)) {
                    PluginTileButton("Open source page for plugin \(row.actionName)", navigates: true) { openURL(page) }
                }
                if source.isSet {
                    PluginTileButton("Check plugin \(row.actionName) for updates", icon: "arrow.clockwise") {
                        Task { await server.checkPlugin(plugin) }
                    }
                } else {
                    PluginTileButton("Find source for plugin \(row.actionName)", icon: "magnifyingglass") {
                        Task { suggestions = await SourceFinder.suggestions(for: plugin) }
                    }
                }
                PluginTileButton("Edit source for plugin \(row.actionName)…", icon: "pencil") { editing = plugin }
            }
            if let suggestions {
                if suggestions.isEmpty { Hint("Nothing found by name. Paste the plugin's page into Edit Source.") }
                ForEach(Array(suggestions.enumerated()), id: \.offset) { index, suggestion in
                    Fact(label: "Suggested source", value: suggestion.source.badge?.source ?? suggestion.source.kind.title, wraps: true)
                    if let id = pluginSourceProject(suggestion.source) { Fact(label: "Project", value: id, wraps: true) }
                    Hint(pluginTileMessage(suggestion.reason))
                    PluginTileButton("Use source option \(index + 1) for plugin \(row.actionName)", icon: "checkmark") {
                        var record = server.record(for: plugin)
                        record.source = suggestion.source
                        server.setRecord(record, for: plugin)
                        self.suggestions = nil
                        Task { await server.checkPlugin(plugin) }
                    }
                }
            }
        }
    }

    @ViewBuilder private var settingsControls: some View {
        let files = server.configs(for: plugin)
        if let first = files.first {
            Fact(label: "Settings", value: files.count == 1 ? first.listTitle : "\(files.count) files", wraps: true)
            PluginTileButton("Open settings for plugin \(row.actionName)", navigates: true) {
                model.configPath = first.path
                model.page = .configs
            }
        } else {
            Hint("Its settings files appear once it has run on this server.")
        }
    }
}

private func pluginSourceProject(_ source: PluginSource) -> String? {
    switch source {
    case .jenkins, .web: nil
    default: source.badge?.id
    }
}

package struct PluginRemovalConfirmation {
    package let title: String
    package let button = "Remove"
    package let message = "The jar moves to an archive you can restore from. The plugin's settings folder is left alone."
}

package func requiredPluginRemovalConfirmation(for plugin: InstalledPlugin) -> PluginRemovalConfirmation {
    PluginRemovalConfirmation(title: "Remove \(plugin.name)?")
}

package struct PluginRemovalButton: View {
    let plugin: InstalledPlugin
    let actionName: String
    let remove: () -> Void
    @State private var confirm = false

    package init(plugin: InstalledPlugin, actionName: String, remove: @escaping () -> Void) {
        self.plugin = plugin
        self.actionName = actionName
        self.remove = remove
    }

    package var body: some View {
        let confirmation = requiredPluginRemovalConfirmation(for: plugin)
        PluginTileButton("Remove plugin \(actionName)…", icon: "archivebox") { confirm = true }
            .confirmationDialog(confirmation.title, isPresented: $confirm, presenting: confirmation) { confirmation in
                Button(confirmation.button, role: .destructive, action: remove)
            } message: { confirmation in
                Text(confirmation.message)
            }
    }
}
