import AppKit
import GilaMonsterCore
import SwiftUI

package enum SessionAccessChange {
    case enableAccess, clearChildrenMark(String), renewToken
}

@MainActor package func confirmSessionAccessChange(
    _ action: SessionAccessChange,
    present: (NSAlert) -> NSApplication.ModalResponse = { $0.runModal() },
    commit: () -> Void
) {
    let confirmation: SettingsConfirmation = switch action {
    case .enableAccess: .enableAccess
    case .clearChildrenMark(let name): .clearChildrenMark(name)
    case .renewToken: .renewToken
    }
    confirmSettingsChange(confirmation, present: present, commit: commit)
}

/// The owner's switch, the console tiers, and the record of every call for session access. See SessionAccess.swift and
/// ConsoleTiers.swift (K1024).
struct SessionAccessSection: View {
    @State private var settings = SessionAccess.loadSettings()
    @State private var adding = ""
    @State private var listErrors: [ListControl: String] = [:]
    @State private var log: [SessionAccess.LogEntry] = []
    var showsTitle = true
    @State private var tokenError: String?
    @State private var makingToken = false
    @State private var saveError: String?
    @State private var marks: [UUID: SessionPermission] = [:]
    @State private var markErrors: [UUID: String] = [:]
    private let service = SessionAccessService.shared

    private enum ListControl: Hashable {
        case add, remove(String), move(String), removeOld(String)
    }

    var body: some View {
        Section {
            if let addBlocked { Hint(addBlocked) }
            if marks.values.contains(where: \.childrenMayPlay) {
                Hint("Every change asks first on servers where children may play.")
            }
            if makingToken { Hint("Wait for the new session token.") }
            if saveError != nil || service.error != nil { Hint("There is a problem with session access.") }
            if !listErrors.isEmpty { Hint("A change to the command lists failed.") }
            if !markErrors.isEmpty { Hint("A change to server permissions failed.") }
            if tokenError != nil { Hint("The new session token could not be made.") }
            ForEach(service.sealNotices, id: \.self) { notice in
                Label { Text(notice).type(.body).foregroundStyle(Theme.ink).fixedSize(horizontal: false, vertical: true) } icon: {
                    Image(systemName: "exclamationmark.shield.fill").foregroundStyle(Theme.danger).accessibilityHidden(true)
                }
            }
            if !service.sealNotices.isEmpty {
                Button("Dismiss These Notices") { service.dismissSealNotices() }
            }
            Toggle("Allow session commands", isOn: Binding(get: { settings.enabled }, set: { on in
                if on {
                    confirmSessionAccessChange(.enableAccess) { settings.enabled = true; save() }
                } else {
                    service.turnOff()
                    settings = SessionAccess.loadSettings()
                    saveError = nil
                }
            }))
            .helped("Sessions on this Mac only can check server status and run console commands from the lists below.")
            if let error = saveError ?? service.error {
                Callout(tone: .danger, title: "Session access could not be changed", detail: error,
                        spokenAsOne: true, disclosureContext: "session access")
            }
            if settings.enabled {
                Text(service.waitingForKeychain ? "Waiting for Keychain access. macOS may be asking you to allow GilaMonster. Until you answer, sessions are told to wait." : service.isListening ? "Listening on this Mac only." : "Not listening yet.").type(.body).foregroundStyle(Theme.muted)
                Button("Turn Off Session Access") { service.turnOff(); settings = SessionAccess.loadSettings() }
                    .accessibilityHint("Closes the connection, says no to every waiting ask, and ends every grant. Turning it back on is here.")
            }
            if let summary = service.refusedSummary {
                VStack(alignment: .leading, spacing: 4) {
                    Text(summary).type(.body).foregroundStyle(Theme.ink).fixedSize(horizontal: false, vertical: true)
                    Button("Dismiss Notice") { service.dismissRefusedSummary() }
                        .accessibilityLabel("Dismiss Refused Commands Notice")
                }
            }
            VStack(alignment: .leading, spacing: 6) {
                Text("Console commands").type(.label(.semibold)).foregroundStyle(Theme.ink)
                Text("Sessions can run these without asking. They're fixed, so they can't be changed here.")
                    .type(.body).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
                tier("Read", ConsoleTiers.read, note: "Their replies come back cut down to the command's own answer, with player names taken out.")
                tier("Saves and reloads", ConsoleTiers.reversible, note: nil)
                Text("Ask first").type(.label(.semibold)).foregroundStyle(Theme.muted).padding(.top, 4)
                    .accessibilityAddTraits(.isHeader)
                Text("Each opens a GilaMonster window with the command, and runs only after you press Allow. Exactly as written. Stop and restart can't go here; sessions use the stop and restart asks.")
                    .type(.body).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
                if settings.askFirst.isEmpty { Text("None.").type(.body).foregroundStyle(Theme.muted) }
                ForEach(settings.askFirst, id: \.self) { command in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(command).type(.mono).foregroundStyle(Theme.ink).textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                        Button("Remove from Ask First") {
                            settings.askFirst.removeAll { $0 == command }
                            save(for: .remove(command))
                        }
                            .accessibilityLabel("Remove \(command) from the ask-first list")
                        listFailure(.remove(command))
                    }
                }
                VStack(alignment: .leading, spacing: 4) {
                    TextField("Add a command, such as rewild scan world", text: $adding).textFieldStyle(.growing)
                        .onSubmit(add).accessibilityLabel("Command to add to the ask-first list")
                    Button("Add command to Ask First", action: add).disabled(because: addBlocked)
                    if let addBlocked { Hint(addBlocked) }
                    listFailure(.add)
                }
                if !settings.waitingToMove.isEmpty {
                    Text("From the old list").type(.label(.semibold)).foregroundStyle(Theme.muted).padding(.top, 4)
                        .accessibilityAddTraits(.isHeader)
                    Text("These were on the single list before the tiers. None of them runs until you move it to Ask first or remove it.")
                        .type(.body).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
                    ForEach(settings.waitingToMove, id: \.self) { command in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(command).type(.mono).foregroundStyle(Theme.ink).textSelection(.enabled)
                                .fixedSize(horizontal: false, vertical: true)
                            Button("Move to Ask First") { move(command) }
                                .disabled(because: SessionAccess.problem(adding: command))
                                .accessibilityLabel("Move \(command) to the ask-first list")
                            if let reason = SessionAccess.problem(adding: command) { Hint(reason) }
                            listFailure(.move(command))
                            Button("Remove from Old List") {
                                settings.waitingToMove.removeAll { $0 == command }
                                save(for: .removeOld(command))
                            }
                                .accessibilityLabel("Remove \(command)")
                            listFailure(.removeOld(command))
                        }
                    }
                }
            }
            if !service.waiting.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Waiting for you").type(.label(.semibold)).foregroundStyle(Theme.ink)
                    SessionAskList(service: service)
                }
            }
            VStack(alignment: .leading, spacing: 8) {
                Text("Starting, stopping and pack changes").type(.label(.semibold)).foregroundStyle(Theme.ink)
                Text("Sessions can ask to start, stop or restart a server, publish a pack, change pack serving, or check a named player against the pack gate. Ask-first console commands ask the same way, every time. Each ask opens a small GilaMonster window with Allow and Deny, shows a count on the menu bar leaf, and sends a notification when macOS allows one. No answer in 2 minutes means no, and nothing is done while a backup is being written.")
                    .type(.body).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
                ForEach(service.servers().filter { !$0.isLab }, id: \.profile.id) { server in
                    let mark = marks[server.profile.id] ?? server.sessionPermission
                    VStack(alignment: .leading, spacing: 4) {
                        Text(server.displayName).type(.label(.semibold)).foregroundStyle(Theme.ink)
                        Toggle("Children may play here", isOn: Binding(get: { mark.childrenMayPlay }, set: { on in
                            if on { setMark(server, true) }
                            else {
                                confirmSessionAccessChange(.clearChildrenMark(server.displayName)) { setMark(server, false) }
                            }
                        }))
                        .accessibilityLabel("Children may play on \(server.displayName)")
                        let blocked = settingsStandingBlocked(childrenMayPlay: mark.childrenMayPlay)
                        Toggle("Run these without asking", isOn: Binding(get: { mark.standing && !mark.childrenMayPlay }, set: { on in
                            changeMark(server) { try server.setStandingPermission(on) }
                        }))
                        .accessibilityLabel("Standing session permission for \(server.displayName)")
                        .helped("Starts, stops, restarts, pack changes and named-player checks on this server go ahead without a prompt. Ask-first console commands still ask every time, and so does stopping a copy GilaMonster didn't start.")
                        .disabled(because: blocked)
                        if let blocked { Hint(blocked) }
                        if let error = markErrors[server.profile.id] {
                            Callout(tone: .danger, title: "Could not change permissions for \(server.displayName)",
                                    detail: error, spokenAsOne: true, disclosureContext: "server permissions")
                        }
                    }
                    .padding(.vertical, 2)
                }
            }
            Button("Make a New Session Token…") {
                confirmSessionAccessChange(.renewToken) {
                    makingToken = true
                    tokenError = nil
                    Task {
                        defer { makingToken = false }
                        do { try await service.newToken() } catch { tokenError = error.localizedDescription }
                    }
                }
            }
            .disabled(because: makingToken ? "Wait for the new session token." : nil)
            if makingToken { Hint("Wait for the new session token.") }
            if let tokenError {
                Callout(tone: .danger, title: "Could not make a session token", detail: tokenError,
                        spokenAsOne: true, disclosureContext: "session token")
            }
            VStack(alignment: .leading, spacing: 4) {
                Text("Recent calls").type(.label(.semibold)).foregroundStyle(Theme.ink)
                if log.isEmpty { Text("None yet.").type(.body).foregroundStyle(Theme.muted) }
                ForEach(log.prefix(30)) { entry in
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Image(systemName: entry.allowed ? "checkmark.circle.fill" : "xmark.octagon.fill")
                            .foregroundStyle(entry.allowed ? Theme.accent : Theme.danger).accessibilityHidden(true)
                        Text(describe(entry)).type(.body).foregroundStyle(Theme.ink).textSelection(.enabled)
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityLabel((entry.allowed ? "Allowed: " : "Refused: ") + describe(entry))
                }
            }
        } header: {
            if showsTitle { Text("Session access") }
        } footer: {
            Text("For assistant sessions on this Mac, through gilamonster-session. They can read each server's status and known server lines from its log, with chat, addresses and player names taken out, run the console commands above, add packs and build recipes, and ask for the changes above. A filter can't be proven to catch every private message, so treat what sessions see as shared. Anything running as your macOS account could use this, and the token only proves a program can run the client, so the lists rely on these settings being sealed and on the sessions' own sandbox. Every call is recorded here for 90 days, allowed or not.")
                .type(.body).foregroundStyle(Theme.muted)
        }
        .onAppear { reload(); reloadMarks(); service.refreshSealNotices() }
        .onChange(of: service.calls) { reload() }
        .onChange(of: service.epoch) { settings = SessionAccess.loadSettings() }
    }

    private var addBlocked: String? {
        adding.trimmingCharacters(in: .whitespaces).isEmpty ? "Enter a command to add it to Ask First." : nil
    }

    @ViewBuilder private func listFailure(_ control: ListControl) -> some View {
        if let problem = listErrors[control] {
            Callout(tone: .danger, title: "Could not change the command list", detail: problem,
                    spokenAsOne: true, disclosureContext: "command lists")
        }
    }

    private func describe(_ e: SessionAccess.LogEntry) -> String {
        // The caller's own name goes last, in quotes (K1004): first, it could pass for an entry about another server.
        "\(e.at.formatted(date: .omitted, time: .shortened)) \(e.summary)"
    }

    private func tier(_ name: String, _ commands: [String], note: String?) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(name).type(.label(.semibold)).foregroundStyle(Theme.muted).padding(.top, 4)
                .accessibilityAddTraits(.isHeader)
            Text(commands.joined(separator: ", ")).type(.mono).foregroundStyle(Theme.ink).textSelection(.enabled)
            if let note { Text(note).type(.body).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true) }
        }
    }

    private func add() {
        if let why = SessionAccess.problem(adding: adding) { listErrors[.add] = why; return }
        let command = SessionAccess.normalize(adding)
        if !settings.askFirst.contains(command) { settings.askFirst.append(command) }
        settings.waitingToMove.removeAll { $0 == command }
        save(for: .add)
        if listErrors[.add] == nil { adding = "" }
    }

    private func move(_ command: String) {
        if let why = SessionAccess.problem(adding: command) { listErrors[.move(command)] = why; return }
        settings.waitingToMove.removeAll { $0 == command }
        if !settings.askFirst.contains(command) { settings.askFirst.append(command) }
        save(for: .move(command))
    }

    /// Saves sealed. If the save fails, nothing that was asked for takes effect: the switch follows what's on disk.
    private func save(for control: ListControl? = nil) {
        let failure: String?
        do {
            try SessionAccess.saveSettings(settings)
            failure = nil
        } catch {
            failure = error.localizedDescription
            settings = SessionAccess.loadSettings()
        }
        if let control {
            if let failure { listErrors[control] = failure } else { listErrors.removeAll() }
        } else {
            saveError = failure
        }
        Task { await service.apply(settings) }
    }

    private func reload() { log = SessionAccess.recentLog(30) }

    private func reloadMarks() {
        marks = Dictionary(uniqueKeysWithValues: service.servers().filter { !$0.isLab }.map { ($0.profile.id, $0.sessionPermission) })
    }

    private func setMark(_ server: ServerController, _ on: Bool) {
        changeMark(server) { try server.setChildrenMayPlay(on) }
    }

    private func changeMark(_ server: ServerController, perform: () throws -> Void) {
        do {
            try perform()
            markErrors[server.profile.id] = nil
        } catch {
            markErrors[server.profile.id] = error.localizedDescription
        }
        reloadMarks()
    }
}
