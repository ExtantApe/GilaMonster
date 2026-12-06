import AppKit
import GilaMonsterCore
import SwiftUI

/// The owner's switch, the console tiers, and the record of every call for session access. See SessionAccess.swift and
/// ConsoleTiers.swift (K1024).
struct SessionAccessSection: View {
    @State private var settings = SessionAccess.loadSettings()
    @State private var adding = ""
    @State private var problem: String?
    @State private var log: [SessionAccess.LogEntry] = []
    @State private var confirmNewToken = false
    @State private var clearing: ServerController?
    @State private var marks: [UUID: SessionPermission] = [:]
    @State private var markError: String?
    @State private var confirmTurnOn = false
    private let service = SessionAccessService.shared

    var body: some View {
        Section {
            ForEach(service.sealNotices, id: \.self) { notice in
                Label { Text(notice).type(.body).foregroundStyle(Theme.ink).fixedSize(horizontal: false, vertical: true) } icon: {
                    Image(systemName: "exclamationmark.shield.fill").foregroundStyle(Theme.danger).accessibilityHidden(true)
                }
            }
            if !service.sealNotices.isEmpty {
                Button("Dismiss These Notices") { service.dismissSealNotices() }
            }
            Toggle("Let sessions on this Mac check status and run console commands from the lists below", isOn: Binding(get: { settings.enabled }, set: { on in
                if on { confirmTurnOn = true } else { service.turnOff(); settings = SessionAccess.loadSettings() }
            }))
            if let error = service.error { Text(error).foregroundStyle(Theme.danger).type(.body) }
            if settings.enabled {
                Text(service.waitingForKeychain ? "Waiting for Keychain access. macOS may be asking you to allow GilaMonster. Until you answer, sessions are told to wait." : service.isListening ? "Listening on this Mac only." : "Not listening yet.").type(.body).foregroundStyle(Theme.muted)
                Button("Turn Off Session Access") { service.turnOff(); settings = SessionAccess.loadSettings() }
                    .accessibilityHint("Closes the connection, says no to every waiting ask, and ends every grant. Turning it back on is here.")
            }
            if let summary = service.refusedSummary {
                HStack(alignment: .firstTextBaseline) {
                    Text(summary).type(.body).foregroundStyle(Theme.ink).fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    Button("Dismiss") { service.dismissRefusedSummary() }
                }
            }
            VStack(alignment: .leading, spacing: 6) {
                Text("Console commands").type(.label(.semibold)).foregroundStyle(Theme.ink)
                Text("Sessions can run these without asking. They're fixed, so they can't be changed here.")
                    .type(.body).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
                tier("Read", ConsoleTiers.read, note: "Their replies come back cut down to the command's own answer, with player names taken out.")
                tier("Saves and reloads", ConsoleTiers.reversible, note: nil)
                Text("Ask first").type(.label(.semibold)).foregroundStyle(Theme.muted).padding(.top, 4).accessibilityAddTraits(.isHeader)
                Text("Each opens a GilaMonster window with the command, and runs only after you press Allow. Exactly as written. Stop and restart can't go here; sessions use the stop and restart asks.")
                    .type(.body).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
                if settings.askFirst.isEmpty { Text("None.").type(.body).foregroundStyle(Theme.muted) }
                ForEach(settings.askFirst, id: \.self) { command in
                    HStack(alignment: .firstTextBaseline) {
                        Text(command).type(.mono).foregroundStyle(Theme.ink).textSelection(.enabled)
                        Spacer()
                        Button("Remove") { settings.askFirst.removeAll { $0 == command }; save() }
                            .accessibilityLabel("Remove \(command) from the ask-first list")
                    }
                }
                HStack {
                    TextField("Add a command, such as rewild scan world", text: $adding).textFieldStyle(.growing)
                        .onSubmit(add).accessibilityLabel("Command to add to the ask-first list")
                    Button("Add", action: add).disabled(adding.trimmingCharacters(in: .whitespaces).isEmpty)
                }
                if let problem { Text(problem).foregroundStyle(Theme.danger).type(.body) }
                if !settings.waitingToMove.isEmpty {
                    Text("From the old list").type(.label(.semibold)).foregroundStyle(Theme.muted).padding(.top, 4).accessibilityAddTraits(.isHeader)
                    Text("These were on the single list before the tiers. None of them runs until you move it to Ask first or remove it.")
                        .type(.body).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
                    ForEach(settings.waitingToMove, id: \.self) { command in
                        HStack(alignment: .firstTextBaseline) {
                            Text(command).type(.mono).foregroundStyle(Theme.ink).textSelection(.enabled)
                            Spacer()
                            Button("Move to Ask First") { move(command) }
                                .disabled(because: SessionAccess.problem(adding: command))
                                .accessibilityLabel("Move \(command) to the ask-first list")
                            Button("Remove") { settings.waitingToMove.removeAll { $0 == command }; save() }
                                .accessibilityLabel("Remove \(command)")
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
                            if on { setMark(server, true) } else { clearing = server }
                        }))
                        Toggle("Let sessions do these without asking, apart from console commands", isOn: Binding(get: { mark.standing && !mark.childrenMayPlay }, set: { on in
                            do { try server.setStandingPermission(on); markError = nil } catch { markError = error.localizedDescription }
                            reloadMarks()
                        }))
                        .disabled(because: mark.childrenMayPlay ? "Not while children may play here. Every change asks first." : nil)
                    }
                    .padding(.vertical, 2)
                }
                if let markError { Text(markError).foregroundStyle(Theme.danger).type(.body) }
            }
            Button("Make a New Token…") { confirmNewToken = true }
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
            Text("Session access")
        } footer: {
            Text("For assistant sessions on this Mac, through gilamonster-session. They can read each server's status and known server lines from its log, with chat, addresses and player names taken out, run the console commands above, add packs and build recipes, and ask for the changes above. A filter can't be proven to catch every private message, so treat what sessions see as shared. Anything running as your macOS account could use this, and the token only proves a program can run the client, so the lists rely on these settings being sealed and on the sessions' own sandbox. Every call is recorded here for 90 days, allowed or not.")
                .type(.body).foregroundStyle(Theme.muted)
        }
        .onAppear { reload(); reloadMarks(); service.refreshSealNotices() }
        .onChange(of: service.calls) { reload() }
        .onChange(of: service.epoch) { settings = SessionAccess.loadSettings() }
        .confirmationDialog("Turn on session access?", isPresented: $confirmTurnOn) {
            Button("Turn On") { settings.enabled = true; save() }
        } message: {
            Text("Programs running as your macOS account can then check status and run the console commands listed here. You can turn it off from the menu bar at any time.")
        }
        .confirmationDialog("Clear \"Children may play here\" for \(clearing?.displayName ?? "this server")?", isPresented: Binding(get: { clearing != nil }, set: { if !$0 { clearing = nil } })) {
            Button("Clear the Mark", role: .destructive) { if let s = clearing { setMark(s, false) }; clearing = nil }
        } message: {
            Text("Only clear it if no child ever plays here. Cleared, the server can be given standing permission, so sessions could start, stop or change its packs without asking. The change is written to the server's log.")
        }
        .confirmationDialog("Make a new token?", isPresented: $confirmNewToken) {
            Button("Make New Token") { Task { try? await service.newToken() } }
        } message: {
            Text("Anything holding the old token is refused from now on. Sessions read the new one from the Keychain, and macOS may ask you to allow that again.")
        }
    }

    private func describe(_ e: SessionAccess.LogEntry) -> String {
        var text = "\(e.at.formatted(date: .omitted, time: .shortened)) \(e.caller): \(e.call)"
        if let c = e.command { text += " \(c)" }
        if let s = e.server, !s.isEmpty { text += " on \(s)" }
        if !e.allowed || !e.note.isEmpty { text += ". \(e.note)" }
        return text
    }

    private func tier(_ name: String, _ commands: [String], note: String?) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(name).type(.label(.semibold)).foregroundStyle(Theme.muted).padding(.top, 4).accessibilityAddTraits(.isHeader)
            Text(commands.joined(separator: ", ")).type(.mono).foregroundStyle(Theme.ink).textSelection(.enabled)
            if let note { Text(note).type(.body).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true) }
        }
    }

    private func add() {
        if let why = SessionAccess.problem(adding: adding) { problem = why; return }
        let command = SessionAccess.normalize(adding)
        if !settings.askFirst.contains(command) { settings.askFirst.append(command) }
        settings.waitingToMove.removeAll { $0 == command }
        adding = ""; problem = nil
        save()
    }

    private func move(_ command: String) {
        if let why = SessionAccess.problem(adding: command) { problem = why; return }
        settings.waitingToMove.removeAll { $0 == command }
        if !settings.askFirst.contains(command) { settings.askFirst.append(command) }
        save()
    }

    /// Saves sealed. If the save fails, nothing that was asked for takes effect: the switch follows what's on disk.
    private func save() {
        do { try SessionAccess.saveSettings(settings); problem = nil } catch {
            problem = error.localizedDescription
            settings = SessionAccess.loadSettings()
        }
        Task { await service.apply(settings) }
    }

    private func reload() { log = SessionAccess.recentLog(30) }

    private func reloadMarks() {
        marks = Dictionary(uniqueKeysWithValues: service.servers().filter { !$0.isLab }.map { ($0.profile.id, $0.sessionPermission) })
    }

    private func setMark(_ server: ServerController, _ on: Bool) {
        do { try server.setChildrenMayPlay(on); markError = nil } catch { markError = error.localizedDescription }
        reloadMarks()
    }
}
