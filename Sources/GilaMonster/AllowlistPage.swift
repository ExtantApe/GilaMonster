import GilaMonsterCore
import SwiftUI

/// Add someone before they've joined, with their groups. Each server is its own list.
struct AllowlistPage<Players: View>: View {
    @Bindable var server: ServerController
    let title: String
    let movePlayer: (String, Int) -> Void
    let openPlayer: (String) -> (() -> Void)?
    @ViewBuilder var players: Players
    @State private var typed = ""
    @State private var looking = false
    @State private var outcome: AccountLookup.Outcome?
    @State private var chosen = Set<String>()
    @State private var settings = PlayerAccessSettings()
    @State private var waiting: [AccessChange] = []
    @State private var entries: [AllowlistEntry] = []
    @State private var message: String?
    @State private var working = false
    @State private var pendingWarnings: [String] = []
    @State private var showAllAttempts = false
    @State private var search = ""
    @State private var showAllEntries = false
    @State private var removing: AllowlistEntry?
    @State private var editing: AllowlistEntry?
    @State private var conflictA = ""
    @State private var conflictB = ""
    @State private var sheriff: SheriffStatus?
    @State private var attempts: [SheriffAttempt] = []
    @State private var sheriffEditing: AllowlistEntry?
    @State private var modules = Modules.shared

    private var running: Bool { server.state == .running }
    private var accountFound: Bool {
        if case .found = outcome { return true }
        return false
    }

    private func tiles(at date: Date = .now) -> PlayersTiles {
        playersTiles(.init(running: running, online: server.players, secondsOnline: server.playerSecondsOnline(at: date),
                           allowed: entries, typed: typed))
    }

    var body: some View {
        let contents = tiles()
        Page(title: title, subtitle: "This only changes this server") {
            if let blocked = server.playerAccessBlocked { Callout(tone: .warning, title: "Adding players is off here", detail: blocked) }
            if let message { Callout(tone: .danger, title: message) }
            if server.hasSheriff { sheriffNote }

            PlayersTileLayout {
                TimelineView(.periodic(from: .now, by: 60)) { context in
                    PlayerOnlineTile(rows: tiles(at: context.date).online, select: openPlayer, move: movePlayer)
                }
                listTile(entries: contents.allowed)
            } add: {
                addTile(contents)
            }

            if server.hasWelcomeWagon { InvitesCard(server: server, profiles: server.hasSheriff ? sheriffProfiles : nil) }
            if !waiting.isEmpty { waitingCard }
            if sheriffProfiles != nil, !attempts.isEmpty { attemptsCard }
            if server.hasLuckPerms, !server.hasSheriff { groupsCard }
            players
        }
        .task(id: "\(server.state)-\(modules.isOn(.pluginCommands))") { await readSheriff() }
        .task {
            await server.refreshPlugins()
            reload()
            await server.refreshGroups()
            reload()
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(5)) } catch { break }
                entries = server.allowlist
                waiting = server.waitingAccess
            }
        }
        .sheet(item: $sheriffEditing) { entry in
            SheriffProfileSheet(server: server, entry: entry, profiles: sheriffProfiles ?? []) { reload() }
        }
        .sheet(item: $editing) { entry in
            GroupEditor(server: server, entry: entry, settings: settings) { reload() }
        }
        .confirmationDialog("Take \(removing?.name ?? "") off the allowlist?",
                            isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
                            presenting: removing) { entry in
            Button("Remove player", role: .destructive) { remove(entry) }
                .accessibilityLabel("Remove player \(entry.name)")
        } message: { _ in
            Text("They can't join after this, and any page sign-in ends. Their groups stay, so adding them back restores what they had.")
        }
    }

    private func addTile(_ contents: PlayersTiles) -> some View {
        let blocked = server.playerAccessBlocked
        let lookupReason: String?
        if let blocked {
            lookupReason = blocked
        } else if contents.alreadyAllowed {
            lookupReason = "This player is already allowed."
        } else if contents.invalidName {
            lookupReason = "Names are 1 to 16 letters, numbers or underscores."
        } else if contents.nameToAdd == nil {
            lookupReason = "Enter a player name to look it up."
        } else {
            lookupReason = nil
        }

        return PlayerAddTile(typed: $typed, looking: looking,
                             canAdd: !looking && !working && !accountFound && lookupReason == nil,
                             showLookup: !accountFound, disabledReason: lookupReason,
                             add: lookUp) {
            switch outcome {
            case let .found(account): found(account)
            case .noAccount: Callout(tone: .danger, title: "No Minecraft account has that name", detail: "Check the spelling. Nothing was added.")
            case .invalid: Callout(tone: .danger, title: "That can't be a Minecraft name", detail: "Names are 1 to 16 letters, numbers or underscores.")
            case let .unreachable(why): Callout(tone: .warning, title: "Couldn't check that name", detail: "Nothing was added. \(why)")
            case nil: EmptyView()
            }
        }
        .onChange(of: typed) { outcome = nil; pendingWarnings = [] }
    }

    @ViewBuilder private func found(_ account: MojangAccount) -> some View {
        Text("Account: \(account.name)").fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
        if server.hasSheriff {
            if let profiles = sheriffProfiles {
                SheriffApproval(server: server, uuid: account.uuid, name: account.name, profiles: profiles) { _ in
                    reload()
                    Task { await readAttempts() }
                }
            } else {
                Hint("Sheriff looks after who can join this server, so they can be approved once GilaMonster can reach it.")
            }
        } else {
            rawFound(account)
        }
    }

    @ViewBuilder private func rawFound(_ account: MojangAccount) -> some View {
        if server.hasLuckPerms {
            let offered = settings.knownGroups.filter(settings.grantable.contains)
            if offered.isEmpty {
                Hint("No groups can be chosen yet. Mark some below. Without one they get what the default group gives.")
            } else {
                Text("Groups").type(.label(.semibold))
                ForEach(offered, id: \.self) { group in
                    Toggle(group, isOn: Binding(get: { chosen.contains(group) }, set: { on in
                        if on { chosen.insert(group) } else { chosen.remove(group) }
                        pendingWarnings = []
                    }))
                    .toggleStyle(TileAwareCheckboxStyle())
                }
            }
        }
        ForEach(pendingWarnings, id: \.self) { Callout(tone: .warning, title: $0) }
        let blocked = server.playerAccessBlocked
        PlayerTileButton(PlayerTileActions.addTitle(name: account.name, working: working, warnings: pendingWarnings),
                         icon: "person.badge.plus") { add(account) }
            .disabled(working || looking || blocked != nil)
        if let blocked { Hint(blocked) }
        Text(running ? "Happens now, with the groups first." : "The server isn't running, so this waits until it is. They can't join until then.")
            .fixedSize(horizontal: false, vertical: true)
    }

    private var waitingCard: some View {
        Card(title: "Not finished", systemImage: "clock") {
            ForEach(waiting) { change in
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text(change.name).type(.label(.semibold)).foregroundStyle(Theme.ink).rowName(change.name)
                        Hint(change.summary)
                        Spacer()
                        if change.problem != nil {
                            Button("Try Again") { Task { await server.retryAccess(change.id); reload() } }.buttonStyle(.themed).disabled(!running)
                        }
                        Button("Cancel") { server.cancelAccess(change.id); reload() }.buttonStyle(.themed)
                    }
                    if let problem = change.problem {
                        Callout(tone: .danger, title: problem)
                    } else {
                        Hint("Waiting for the server to be running.")
                    }
                }
            }
            Hint("Anything already done stays done, and doing it again is safe.")
        }
    }

    private func listTile(entries: [AllowlistEntry]) -> some View {
        let searching = Overflow.showsAllowlistSearch(entries: entries.count)
        let matches = searching ? Overflow.matching(entries, search) { $0.name } : entries
        let cut = Overflow.slice(matches, limit: Overflow.Limit.allowlistShown, expanded: showAllEntries)
        return PlayerAllowedTile {
            if entries.isEmpty { Text("Nobody is allowed yet.") }
            if searching {
                PlayerTileField("Search names on the allowlist", text: $search)
                if matches.isEmpty { Text("No name matches “\(search)”.").fixedSize(horizontal: false, vertical: true) }
                else if !search.isEmpty { Text("\(matches.count) of \(entries.count) match.") }
            }
            ForEach(cut.shown) { entry in
                PlayerAllowedRow(name: entry.name, canRemove: PlayerTileActions.removeEnabled(server.state),
                                 remove: { removing = entry }) {
                    if server.hasSheriff {
                        PlayerTileButton("Edit profiles", icon: "person.crop.circle", accessibilityLabel: "Edit profiles for \(entry.name)") {
                            sheriffEditing = entry
                        }
                        .disabled(sheriffProfiles == nil)
                    } else if server.hasLuckPerms {
                        PlayerTileButton("Edit groups", icon: "person.3", accessibilityLabel: "Edit groups for \(entry.name)") {
                            editing = entry
                        }
                        .disabled(!running || server.playerAccessBlocked != nil)
                    }
                }
            }
            if cut.hidden > 0 || showAllEntries {
                PlayerTileButton(showAllEntries ? "Show fewer players" : "Show all players (\(matches.count))",
                                 icon: showAllEntries ? "chevron.up" : "chevron.down") { showAllEntries.toggle() }
            }
            if server.hasSheriff, sheriffProfiles == nil { Text("Profiles can be changed once GilaMonster can reach Sheriff.") }
            else if server.hasLuckPerms, !server.hasSheriff, !running { Text("Groups can only be changed while the server runs.") }
        }
    }

    private var groupsCard: some View {
        Card(title: "Groups", systemImage: "person.3") {
            Hint("Tick the groups this screen may hand out. A new group stays off until you tick it, so leave staff and admin groups off.")
            if settings.knownGroups.isEmpty {
                Hint(running ? "Reading groups from the server…" : "Start the server once to read its groups.")
            }
            ForEach(settings.knownGroups, id: \.self) { group in
                Toggle(group, isOn: Binding(get: { settings.grantable.contains(group) }, set: { on in
                    if on { settings.grantable.insert(group) } else { settings.grantable.remove(group) }
                    save()
                }))
                .toggleStyle(.checkbox)
            }
            if settings.knownGroups.count >= 2 {
                Text("Don't combine").type(.label(.semibold)).foregroundStyle(Theme.ink)
                Hint("Choosing both groups in a pair warns you before saving. It doesn't stop you.")
                ForEach(settings.conflicts, id: \.self) { pair in
                    HStack {
                        Text(pair.joined(separator: " and ")).foregroundStyle(Theme.ink)
                        Spacer()
                        Button("Remove") {
                            settings.conflicts.removeAll { $0 == pair }
                            save()
                        }
                        .buttonStyle(.themed)
                        .accessibilityLabel("Remove the pair \(pair.joined(separator: " and "))")
                        .accessibilityLabel("Remove the pair \(pair.joined(separator: " and "))")
                    }
                }
                HStack {
                    Picker("First group", selection: $conflictA) {
                        Text("Choose…").tag("")
                        ForEach(settings.knownGroups, id: \.self) { Text($0).tag($0) }
                    }
                    Picker("Second group", selection: $conflictB) {
                        Text("Choose…").tag("")
                        ForEach(settings.knownGroups, id: \.self) { Text($0).tag($0) }
                    }
                    Button("Add Pair") {
                        let pair = [conflictA, conflictB].sorted()
                        if !settings.conflicts.contains(pair) { settings.conflicts.append(pair) }
                        conflictA = ""; conflictB = ""
                        save()
                    }
                    .buttonStyle(.themed).disabled(conflictA.isEmpty || conflictB.isEmpty || conflictA == conflictB)
                }
            }
        }
    }

    private var sheriffProfiles: [SheriffProfile]? {
        if case .ready(_, let profiles, _, _) = sheriff { profiles } else { nil }
    }

    @ViewBuilder private var sheriffNote: some View {
        switch sheriff {
        case .unavailable(let why)?:
            Callout(tone: .warning, title: "Sheriff can't be reached", detail: why + " GilaMonster won't add anyone or change groups around it.") {
                if !modules.isOn(.pluginCommands) {
                    Button("Turn On Plugin Commands") { modules.set(.pluginCommands, on: true) }.buttonStyle(.themed)
                }
            }
        case .ready(let version, _, let luckPerms, let problems)?:
            Callout(tone: .info, title: "Approvals go through Sheriff \(version)", detail: "Profiles, questions and the change log are Sheriff's. This works only while GilaMonster runs this server, because it types Sheriff's commands into the console.") {
                EmptyView()
            }
            if !luckPerms { Callout(tone: .warning, title: "LuckPerms isn't running", detail: "Sheriff refuses every change without it, saying why.") }
            ProblemList(tone: .warning, what: "Sheriff's settings", problems: problems)
        default:
            Hint("Checking Sheriff…")
        }
    }

    private var attemptsCard: some View {
        let cut = Overflow.slice(attempts, limit: Overflow.Limit.turnedAway, expanded: showAllAttempts)
        return Card(title: "Turned away recently (\(attempts.count))", systemImage: "hand.raised",
                    subtitle: "People the allowlist stopped, newest first. Approving still looks the name up first.") {
            ForEach(cut.shown) { attempt in
                HStack {
                    Text(attempt.name).foregroundStyle(Theme.ink).textSelection(.enabled).lineLimit(1).truncationMode(.middle).help(attempt.name)
                    Hint(attempt.count == 1 ? "once" : "\(attempt.count) times")
                    Spacer()
                    Button("Approve…") { lookUpAttempt(attempt.name) }.buttonStyle(.themed)
                        .accessibilityLabel("Approve \(attempt.name)")
                }
            }
            ShowMoreButton(hidden: cut.hidden, expanded: $showAllAttempts)
        }
    }

    private func readSheriff() async {
        await server.refreshPlugins()
        guard server.hasSheriff else { sheriff = .notInstalled; return }
        sheriff = nil
        sheriff = await server.sheriffStatus()
        await readAttempts()
    }

    private func readAttempts() async {
        guard sheriffProfiles != nil, case .success(let list) = await server.sheriffAttempts() else { attempts = []; return }
        attempts = list
    }

    private func reload() {
        settings = server.playerAccessSettings
        waiting = server.waitingAccess
        entries = server.allowlist
    }

    private func save() { server.playerAccessSettings = settings }

    private func lookUp() {
        if case .found = outcome { return }
        guard let name = tiles().nameToAdd else { return }
        lookUp(name)
    }

    private func lookUpAttempt(_ name: String) {
        guard !looking, !working, server.playerAccessBlocked == nil else { return }
        typed = name
        lookUp(name)
    }

    private func lookUp(_ name: String) {
        guard server.playerAccessBlocked == nil, !looking, !working else { return }
        looking = true
        outcome = nil
        message = nil
        chosen = []
        Task {
            let result = await AccountLookup.lookUp(name)
            looking = false
            if typed.trimmingCharacters(in: .whitespaces) == name { outcome = result }
        }
    }

    private func add(_ account: MojangAccount) {
        working = true
        message = nil
        Task {
            defer { working = false }
            // Warned once. Pressing again means they've read it.
            if pendingWarnings.isEmpty {
                let existing = await server.currentGroups(uuid: account.uuid) ?? []
                let warnings = settings.warnings(adding: chosen, alreadyHas: existing)
                if !warnings.isEmpty {
                    pendingWarnings = warnings
                    return
                }
            }
            message = await server.requestAccess(AccessChange(uuid: account.uuid, name: account.name, addGroups: chosen.sorted()))
            if message == nil {
                typed = ""
                outcome = nil
                chosen = []
                pendingWarnings = []
            }
            reload()
        }
    }

    private func remove(_ entry: AllowlistEntry) {
        guard PlayerTileActions.canRemove(server.state, confirmed: removing == entry) else { return }
        removing = nil
        Task {
            message = await server.removeFromAllowlist(entry)
            reload()
        }
    }
}

private struct GroupEditor: View {
    let server: ServerController
    let entry: AllowlistEntry
    let settings: PlayerAccessSettings
    let changed: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var current: Set<String>?
    @State private var chosen = Set<String>()
    @State private var signIn = SignInAccess.unknown
    @State private var warnings: [String] = []
    @State private var problem: String?
    @State private var working = false

    private var offered: [String] { settings.knownGroups.filter(settings.grantable.contains) }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            SheetTitle("Groups for \(entry.name)")
            if let current {
                ForEach(offered, id: \.self) { group in
                    Toggle(group, isOn: Binding(get: { chosen.contains(group) }, set: { on in
                        if on { chosen.insert(group) } else { chosen.remove(group) }
                        warnings = []
                    }))
                    .toggleStyle(.checkbox)
                }
                let others = current.subtracting(offered).sorted()
                if !others.isEmpty { Hint("Also has \(others.joined(separator: ", ")), which this screen doesn't change.") }
                if offered.isEmpty { Hint("No groups are marked as ones this screen can change.") }
            } else {
                Hint("Reading from the server…")
            }
            Fact(label: "Can sign in to the plugin page", value: signInText)
            ForEach(warnings, id: \.self) { Callout(tone: .warning, title: $0) }
            if let problem { Callout(tone: .danger, title: problem) }
            if server.hasWelcomeWagon { Divider(); WebSignInSection(server: server, name: entry.name) }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.buttonStyle(.themed).keyboardShortcut(.cancelAction)
                Button(warnings.isEmpty ? "Save" : "Save Anyway", action: save).buttonStyle(.themedPrimary).disabled(current == nil || working)
            }
        }
        .padding(20)
        .frame(width: Theme.sheet(460))
        .task {
            current = await server.currentGroups(uuid: entry.uuid)
            if let current { chosen = current.intersection(offered) } else { problem = "LuckPerms didn't answer." }
            signIn = await server.signInAccess(uuid: entry.uuid)
        }
    }

    private var signInText: String {
        switch signIn {
        case .yes: "Yes"
        case .no: "No"
        case .noGroupGivesIt: "No group gives it. Operators still can."
        case .unknown: "Unknown"
        }
    }

    private func save() {
        guard let current else { return }
        let before = current.intersection(offered)
        let adding = chosen.subtracting(before), removing = before.subtracting(chosen)
        if warnings.isEmpty {
            warnings = settings.warnings(adding: adding, alreadyHas: current.subtracting(removing))
            if !warnings.isEmpty { return }
        }
        working = true
        Task {
            defer { working = false }
            problem = await server.requestAccess(AccessChange(uuid: entry.uuid, name: entry.name, addGroups: adding.sorted(), removeGroups: removing.sorted(), addToAllowlist: false))
            changed()
            if problem == nil { dismiss() }
        }
    }
}
