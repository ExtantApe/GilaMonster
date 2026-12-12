import GilaMonsterCore
import SwiftUI

// MARK: - Editing where a plugin comes from

struct SourceForm: View {
    @Binding var source: PluginSource
    @State private var paste = ""
    @State private var didParse = false

    var body: some View {
        Form {
            TextField("Paste a link", text: $paste, prompt: Text("A Modrinth, Hangar, SpigotMC, GitHub or Jenkins page"))
                .textFieldStyle(.growing)
                .onChange(of: paste) { _, text in
                    if let parsed = SourceParser.parse(text), text.contains(".") {
                        source = parsed
                        didParse = true
                    }
                }
            Picker("Watch", selection: kindBinding) {
                ForEach(SourceKind.allCases) { Text($0.title).tag($0) }
            }
            fields
            Hint(source.kind.evidence)
        }
        .formStyle(.columns)
    }

    private var kindBinding: Binding<SourceKind> {
        Binding(get: { source.kind }, set: { kind in
            guard kind != source.kind else { return }
            switch kind {
            case .none: source = .none
            case .modrinth: source = .modrinth(project: "", allowBeta: false)
            case .hangar: source = .hangar(project: "", channel: "Release")
            case .spigot: source = .spigot(resourceID: 0)
            case .github: source = .github(repo: "", assetPattern: "", prereleases: false)
            case .jenkins: source = .jenkins(jobURL: "", artifactPattern: "")
            case .web: source = .web(url: "", linkPattern: "")
            }
        })
    }

    @ViewBuilder private var fields: some View {
        switch source {
        case .none:
            EmptyView()
        case let .modrinth(project, beta):
            TextField("Project", text: Binding(get: { project }, set: { source = .modrinth(project: $0, allowBeta: beta) }), prompt: Text("such as luckperms"))
            Toggle("Include beta releases", isOn: Binding(get: { beta }, set: { source = .modrinth(project: project, allowBeta: $0) }))
        case let .hangar(project, channel):
            TextField("Project", text: Binding(get: { project }, set: { source = .hangar(project: $0, channel: channel) }), prompt: Text("such as Owner/Project"))
            TextField("Channel", text: Binding(get: { channel }, set: { source = .hangar(project: project, channel: $0) }), prompt: Text("Release"))
        case let .spigot(id):
            TextField("Resource number", value: Binding(get: { id }, set: { source = .spigot(resourceID: $0) }), format: .number.grouping(.never))
        case let .github(repo, pattern, pre):
            TextField("Repository", text: Binding(get: { repo }, set: { source = .github(repo: $0, assetPattern: pattern, prereleases: pre) }), prompt: Text("such as owner/name"))
            TextField("File pattern (optional)", text: Binding(get: { pattern }, set: { source = .github(repo: repo, assetPattern: $0, prereleases: pre) }), prompt: Text("Regular expression, such as Bukkit"))
            Toggle("Include pre-releases", isOn: Binding(get: { pre }, set: { source = .github(repo: repo, assetPattern: pattern, prereleases: $0) }))
        case let .jenkins(url, pattern):
            TextField("Job address", text: Binding(get: { url }, set: { source = .jenkins(jobURL: $0, artifactPattern: pattern) }), prompt: Text("Link to the Jenkins job"))
            TextField("File pattern (optional)", text: Binding(get: { pattern }, set: { source = .jenkins(jobURL: url, artifactPattern: $0) }), prompt: Text("Regular expression, such as Bukkit"))
        case let .web(url, pattern):
            TextField("Address", text: Binding(get: { url }, set: { source = .web(url: $0, linkPattern: pattern) }), prompt: Text("A direct link to a jar, or a downloads page"))
            TextField("Link pattern (for pages)", text: Binding(get: { pattern }, set: { source = .web(url: url, linkPattern: $0) }), prompt: Text("Regular expression, such as foo-.*\\.jar"))
        }
    }
}

private struct TestResult: View {
    let result: Result<SourceCheck, Error>
    var body: some View {
        switch result {
        case let .failure(error):
            Callout(tone: .danger, title: "That source didn't work", detail: pluginTileMessage(error.localizedDescription))
        case let .success(check):
            if let c = check.candidate {
                Callout(tone: c.compatibility.verdict.tone, title: "Found \(c.version): \(c.compatibility.verdict.title.lowercased())", detail: [c.compatibility.reason, check.skippedNote].compactMap { $0 }.map(pluginTileMessage).joined(separator: " "))
            } else {
                Callout(tone: .warning, title: "Nothing suitable found", detail: check.skippedNote.map(pluginTileMessage))
            }
        }
    }
}

struct SourceEditor: View {
    let server: ServerController
    let plugin: InstalledPlugin
    @Environment(\.dismiss) private var dismiss
    @State private var source: PluginSource = .none
    @State private var tested: Result<SourceCheck, Error>?
    @State private var testing = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            SheetTitle("Where \(plugin.name) comes from")
            SourceForm(source: $source).formStyle(.columns)
            if let tested { TestResult(result: tested) }
            if !source.isSet { Hint("Enter a source before testing.") }
            HStack {
                Button("Cancel") { dismiss() }.buttonStyle(.themed).keyboardShortcut(.cancelAction)
                Spacer()
                if testing { PluginTileProgress(title: "Testing source") }
                if testing { Hint("Wait for the source test to finish.") }
                Button("Test") { test() }.buttonStyle(.themed).disabled(!source.isSet || testing)
                Button("Save") {
                    var record = server.record(for: plugin)
                    record.source = source
                    server.setRecord(record, for: plugin)
                    dismiss()
                    Task { await server.checkPlugin(plugin) }
                }
                .buttonStyle(.themedPrimary).keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: Theme.sheet(560))
        .onAppear { source = server.record(for: plugin).source }
    }

    private func test() {
        testing = true
        Task {
            defer { testing = false }
            do {
                tested = .success(try await PluginSources.check(source, mc: server.profile.software.gameVersion, flavor: server.profile.software.flavor))
            } catch { tested = .failure(error) }
        }
    }
}

/// Suggestions for every plugin with no source. Nothing is set until you choose, since a name can match the wrong project.
struct FindSourcesSheet: View {
    let server: ServerController
    @Environment(\.dismiss) private var dismiss
    @State private var proposals: [SourceProposal]?
    @State private var chosen: [String: Int] = [:]

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            SheetTitle("Find plugin sources")
            Hint("A source is where a plugin's updates come from. These matches are by name, so check any that look wrong before using them.")
            if let proposals {
                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        ForEach(proposals) { proposal in row(proposal) }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 420)
            } else {
                HStack(spacing: 8) {
                    PluginTileProgress(title: "Looking up sources").accessibilityHidden(true)
                    Text("Looking up \(server.pluginsWithoutSource.count) plugins…").foregroundStyle(Theme.ink)
                }
            }
            HStack {
                Button("Cancel") { dismiss() }.buttonStyle(.themed).keyboardShortcut(.cancelAction)
                Spacer()
                if chosen.isEmpty { Hint("Choose a source to continue.") }
                Button("Use \(chosen.count) Source\(chosen.count == 1 ? "" : "s")") { apply() }.buttonStyle(.themedPrimary).disabled(chosen.isEmpty).keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: Theme.sheet(620))
        .task { proposals = await server.proposeSources() }
    }

    @ViewBuilder private func row(_ proposal: SourceProposal) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack {
                Text(proposal.plugin.name).type(.label(.semibold)).foregroundStyle(Theme.ink)
                Hint("You have \(proposal.plugin.version)")
            }
            if proposal.options.isEmpty {
                Hint("Nothing found by name. Paste its page into Edit Source on the plugin.")
            } else {
                Picker("Source for \(proposal.plugin.name)", selection: Binding(get: { chosen[proposal.id] ?? -1 }, set: { chosen[proposal.id] = $0 < 0 ? nil : $0 })) {
                    Text("Don't set").tag(-1)
                    ForEach(Array(proposal.options.enumerated()), id: \.offset) { index, option in
                        Text("\(sourceTitle(option.suggestion.source))\(option.newest.map { ", newest \($0)" } ?? "")").tag(index)
                    }
                }
                .labelsHidden().frame(maxWidth: 420)
            }
            if let index = chosen[proposal.id], proposal.options.indices.contains(index) {
                let option = proposal.options[index]
                if option.looksWrong {
                    Callout(tone: .warning, title: "This looks like a different project", detail: "Its newest release is older than yours, so an update from here could replace your plugin with something else.")
                } else {
                    Hint(option.suggestion.reason)
                }
            }
        }
    }

    private func sourceTitle(_ source: PluginSource) -> String {
        switch source {
        case .jenkins, .web: source.kind.title
        default: source.summary
        }
    }

    private func apply() {
        for proposal in proposals ?? [] {
            if let index = chosen[proposal.id], proposal.options.indices.contains(index) {
                server.useSource(proposal.options[index].suggestion.source, for: proposal.plugin)
            }
        }
        Task { await server.checkPluginUpdates() }
        dismiss()
    }
}

struct AddPluginSheet: View {
    let server: ServerController
    @Environment(\.dismiss) private var dismiss
    @State private var source: PluginSource = .modrinth(project: "", allowBeta: false)
    @State private var working = false
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            SheetTitle("Add a Plugin")
            SourceForm(source: $source).formStyle(.columns)
            Hint(server.state.canStart ? "It will be installed straight away." : "Plugins can't be added to a running server safely, so this waits for the next restart.")
            if let error { Callout(tone: .danger, title: pluginTileMessage(error)) }
            if !source.isSet { Hint("Enter a source before adding the plugin.") }
            HStack {
                Button("Cancel") { dismiss() }.buttonStyle(.themed).keyboardShortcut(.cancelAction)
                Spacer()
                if working { PluginTileProgress(title: "Adding plugin") }
                if working { Hint("Wait for installation to finish.") }
                Button("Add") { add() }.buttonStyle(.themedPrimary).keyboardShortcut(.defaultAction).disabled(!source.isSet || working)
            }
        }
        .padding(20)
        .frame(width: Theme.sheet(560))
    }

    private func add() {
        working = true
        error = nil
        Task {
            defer { working = false }
            do {
                try await server.addPlugin(source: source)
                dismiss()
            } catch { self.error = error.localizedDescription }
        }
    }
}

/// Update All shows exactly what would change and does nothing until confirmed (K917). Cancel is the default, and any
/// line can be taken off. Each install still checks the jar on disk again, and plugins kept at their version never appear.
struct UpdateAllSheet: View {
    let server: ServerController
    @State var items: [UpdateAllItem]
    var onInstall: (([UpdateAllItem]) -> Void)? = nil
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            SheetTitle("Update these plugins?")
            Hint("These install on \(server.displayName). Take off anything not cleared for this server. While it's running, the updates wait for the next restart.")
            if items.isEmpty {
                Hint("Nothing left to update.")
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(items) { item in row(item) }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 360)
            }
            HStack {
                if items.isEmpty { Hint("There are no updates left to install.") }
                Button("Install \(items.count) Update\(items.count == 1 ? "" : "s")") { install() }
                    .buttonStyle(.themed).disabled(items.isEmpty)
                Spacer()
                Button("Cancel") { dismiss() }.buttonStyle(.themedPrimary)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: Theme.sheet(520))
        .onExitCommand { dismiss() }
    }

    private func row(_ item: UpdateAllItem) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(item.plugin.name).type(.label(.semibold)).foregroundStyle(Theme.ink)
            Text("\(item.from) → \(item.to)").foregroundStyle(Theme.muted)
                .accessibilityLabel("from \(item.from) to \(item.to)")
            Spacer()
            Button("Remove") { items.removeAll { $0.id == item.id } }
                .buttonStyle(.themed)
                .accessibilityLabel("Take \(item.plugin.name) off the list")
        }
        .accessibilityElement(children: .contain)
    }

    private func install() {
        let chosen = items
        dismiss()
        if let onInstall {
            onInstall(chosen)
            return
        }
        server.attempt {
            // Each line installs only the version it showed; a changed offer is skipped and named (K919).
            let result = await server.installUpdates(chosen)
            if !result.problems.isEmpty { throw AppError(result.problems.joined(separator: "\n")) }
        }
    }
}
