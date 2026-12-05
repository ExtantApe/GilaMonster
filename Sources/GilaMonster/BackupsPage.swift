import AppKit
import GilaMonsterCore
import SwiftUI

struct BackupsPage: View {
    @Bindable var server: ServerController
    @State private var restoring: BackupRecord?
    @State private var deleting: BackupRecord?
    @State private var comparing: BackupRecord?

    var body: some View {
        Page(title: "Backups", subtitle: "Worlds and settings, saved safely even while the server runs.") {
            HStack {
                Button("Back Up Now") { server.attempt { try await server.backupNow() } }
                    .buttonStyle(.themedPrimary).disabled(server.isBackingUp || server.state == .starting || server.state == .stopping)
                Button("Show Folder") {
                    let folder = Backups.destination(server.profile)
                    try? FileOps.ensureDir(folder)
                    NSWorkspace.shared.open(folder)
                }
                .buttonStyle(.themed)
                if server.isBackingUp { ProgressView().controlSize(.small).accessibilityLabel("Backing up") }
            }
            UpgradeBanner(server: server)
            if Modules.shared.isOn(.backupDrill) { drillCard }
            settingsCard
            listCard
            ShelfCard(server: server)
        }
        .onAppear { server.refreshBackups() }
        .sheet(item: $comparing) { BackupDiffSheet(server: server, record: $0) }
        .confirmationDialog("Restore this backup?", isPresented: restoreShown, presenting: restoring) { record in
            Button("Restore") { server.attempt { try await server.restoreBackup(record) } }
        } message: { record in
            Text("\(record.scope == .everything ? "The whole server returns to this state, and anything added since is removed." : "The items in this backup replace the current ones.") A safety copy of the current state is saved and pinned first.\(record.mapTilesLeftOut == nil ? "" : " This backup left out BlueMap's drawn maps, so the maps on the server now are kept, and BlueMap has to draw the map again.")\n\nMade \(record.date.formatted()) on \(record.software).")
        }
        .confirmationDialog("Delete this backup?", isPresented: deleteShown, presenting: deleting) { record in
            Button("Delete", role: .destructive) { server.attempt { try server.deleteBackup(record) } }
        } message: { record in
            Text("\(record.fileName) will be permanently deleted. This can't be undone.")
        }
    }

    /// What the BlueMap switch does, said where it's set (K1023 part F).
    private var mapTilesHint: String {
        let base = "Off keeps everything. On leaves out \(Backups.mapTileFolders.joined(separator: ", ")), where BlueMap keeps the maps it has drawn. Its settings and the rest of the server are still backed up. After a restore from one of these backups, the map has to be drawn again from the world, which can take hours on a big world. The maps already on the server are kept in place, so until it's redrawn, parts may show the world as it was before the restore."
        let found = Backups.mapTileFolders.contains { FileOps.isDirectory(server.paths.root.appendingPathComponent($0)) }
        return found ? base : base + " This server has no BlueMap maps there now, so it makes no difference yet."
    }

    private var restoreShown: Binding<Bool> {
        Binding(get: { restoring != nil }, set: { if !$0 { restoring = nil } })
    }
    private var deleteShown: Binding<Bool> {
        Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } })
    }

    private var drillCard: some View {
        Card(title: "Backup drill", systemImage: "checkmark.shield") {
            if let drill = server.profile.lastDrill {
                Callout(tone: drill.passed ? .good : .danger, title: drill.passed ? "Last proven \(drill.date.formatted(.relative(presentation: .named)))" : "The last drill failed", detail: "Backup from \(drill.backupDate.formatted(date: .abbreviated, time: .shortened)). \(drill.detail)")
            } else {
                Hint("A backup you've never restored is a backup you hope works. A drill unpacks one to a throwaway folder, starts it on its own port, then removes it.")
            }
            HStack {
                Button(server.drillRunning ? "Testing…" : "Test Latest Backup") { Task { await server.runBackupDrill() } }
                    .buttonStyle(.themed).disabled(server.drillRunning)
                    .disabled(because: server.drillRunning ? nil : server.backups.isEmpty ? "Make a backup first." : server.trialPhase != nil ? "Wait for the test copy to finish." : nil)
                if server.drillRunning { ProgressView().controlSize(.small).accessibilityLabel("Testing the backup") }
                Toggle("Test automatically each week, when nobody's on", isOn: $server.profile.backup.autoDrill).toggleStyle(.checkbox)
            }
            Hint("Your real server keeps running. Plugins that reach outside are off in the test, and it won't run automatically if a plugin uses an outside database.")
        }
    }

    private var settingsCard: some View {
        Card(title: "Schedule", systemImage: "calendar") {
            Toggle("Back up automatically while the server runs", isOn: $server.profile.backup.enabled)
            if server.profile.backup.enabled {
            Picker("When", selection: $server.profile.backup.smart.timing) {
                Text("After people play").tag(BackupTiming.afterPlay)
                Text("On a fixed schedule").tag(BackupTiming.interval)
            }
            if server.profile.backup.smart.timing == .afterPlay {
                Stepper("Once the server's been empty \(server.profile.backup.smart.idleMinutes) minutes", value: $server.profile.backup.smart.idleMinutes, in: 1...240)
                Stepper("At least \(server.profile.backup.smart.minimumGapMinutes) minutes apart", value: $server.profile.backup.smart.minimumGapMinutes, in: 5...1440, step: 5)
                Stepper("During a long session, every \(server.profile.backup.smart.duringPlayHours) hours", value: $server.profile.backup.smart.duringPlayHours, in: 1...48)
                Hint("Backs up only when the world has changed: after people have played, and at most once a day when it changes with nobody on.")
                if let plan = server.backupPlan { Text("Now: \(plan)").type(.body).foregroundStyle(Theme.ink) }
            }
            Picker("How often", selection: $server.profile.backup.intervalHours) {
                Text("Every hour").tag(1)
                Text("Every 3 hours").tag(3)
                Text("Every 6 hours").tag(6)
                Text("Every 12 hours").tag(12)
                Text("Every day").tag(24)
                Text("Every week").tag(168)
            }
            .disabled(server.profile.backup.smart.timing == .afterPlay)
            }
            Picker("What to include", selection: $server.profile.backup.scope) {
                ForEach(BackupScope.allCases) { Text($0.title).tag($0) }
            }
            if server.profile.backup.scope == .everything {
                Hint("Restoring puts the server back exactly as it was, ready to start, even without internet: jar, libraries, plugins, worlds, settings and logs. Anything added since is removed.")
                Toggle("Leave BlueMap's drawn maps out of backups", isOn: $server.profile.backup.leavesOutMapTiles)
                    .accessibilityHint("Off by default. When on, backups are smaller, and after a restore the map has to be drawn again.")
                Hint(mapTilesHint)
            }
            Toggle("Keep a spread: everything recent, then one a day, then one a week", isOn: $server.profile.backup.smart.tiered)
            if server.profile.backup.smart.tiered {
                Stepper("Everything from the last \(server.profile.backup.smart.recentHours) hours", value: $server.profile.backup.smart.recentHours, in: 1...168)
                Stepper("Then one a day for \(server.profile.backup.smart.dailyDays) days", value: $server.profile.backup.smart.dailyDays, in: 0...60)
                Stepper("Then one a week for \(server.profile.backup.smart.weeklyWeeks) weeks", value: $server.profile.backup.smart.weeklyWeeks, in: 0...104)
                Hint("Older ones are deleted. Never a pinned backup, the server's very first backup, or anything GilaMonster didn't make.")
            } else {
                Stepper("Always keep the latest \(server.profile.backup.keepLast)", value: $server.profile.backup.keepLast, in: 1...100)
                Stepper(keepDaysLabel, value: $server.profile.backup.keepDays, in: 0...365)
                Hint("Older backups are deleted automatically. Pinned ones never are, including restore points for upgrades you haven't decided on.")
            }
            Toggle("Back up before plugin and server updates", isOn: $server.profile.backup.beforeUpdates)
            Divider()
            targetsSection
            Divider()
            DriveCapsSection(server: server)
            Divider()
            mirrorSection
            LabeledContent("Saved to") {
                HStack {
                    Text(Backups.destination(server.profile).path).foregroundStyle(Theme.ink).lineLimit(1).truncationMode(.middle)
                    Button("Change…") { chooseDestination() }.buttonStyle(.themed)
                    if !Backups.isDefaultLocation(Backups.destination(server.profile)) {
                        Button("Use Default") { server.useDefaultBackupFolder() }.buttonStyle(.themed)
                    }
                }
            }
            Hint("By default, backups sit beside your servers in GilaMonster/backups. That's the same drive, so a copy on another drive is what protects you if that one fails. Changing this doesn't move backups you've already made.")
            if DriveCheck.volumeRoot(Backups.destination(server.profile)) != nil {
                Divider()
                driveOnlySection
            }
        }
    }

    /// Back up to the chosen drive only. While it's missing, backups are skipped and reported (D250, 2026-11-21).
    @ViewBuilder private var driveOnlySection: some View {
        let dest = Backups.destination(server.profile)
        let drive = DriveCheck.name(dest)
        Toggle("Back up only to \(drive)", isOn: Binding(
            get: { server.profile.backup.fallback != nil },
            set: { on in
                server.profile.backup.fallback = on
                    ? BackupFallback(path: AppPaths.backups.deletingLastPathComponent().appendingPathComponent("fallback-backups", isDirectory: true).path)
                    : nil
                server.noteBackupDrive()
            }))
        if server.profile.backup.fallback != nil {
            if DriveCheck.isConnected(dest) {
                Badge(text: "\(drive) is connected", tone: .good)
            } else if let since = server.profile.backup.driveMissingSince {
                Badge(text: "\(drive) missing since \(since.formatted(date: .abbreviated, time: .shortened))", tone: .warning)
            }
            Hint("While \(drive) is missing, each backup is skipped with a warning, and nothing is written to another drive or the Mac's disk. A backup that would take \(drive) over its cap is skipped the same way. Storage in the list above is passed over while this is on.")
        } else {
            Hint("Off: backups use the storage list above, then this folder.")
        }
    }

    private var keepDaysLabel: String {
        server.profile.backup.keepDays == 0 ? "Don't keep extras by age" : "Also keep anything newer than \(server.profile.backup.keepDays) days"
    }

    private func chooseDestination() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "Choose"
        if panel.runModal() == .OK, let url = panel.url {
            do { try server.chooseBackupFolder(url) } catch { server.notice = error.localizedDescription }
        }
    }

    /// Storage in the owner's order. The first that's connected and has room takes each routine backup.
    @ViewBuilder private var targetsSection: some View {
        Text("Storage, in order").type(.label(.semibold)).foregroundStyle(Theme.ink)
        let targets = server.profile.backup.smart.targets
        let folders = targets.map { Backups.targetFolder($0, for: server.profile).path }
        let checked = SmartBackup.check(folders, needed: 0)
        let newest = BackupSeen.newestByFolder(server.backups)
        ForEach(Array(targets.enumerated()), id: \.offset) { index, path in
            HStack {
                Badge(text: checked[index].usable ? "Ready" : "Not available", tone: checked[index].usable ? .good : .warning)
                Text((path as NSString).abbreviatingWithTildeInPath).foregroundStyle(Theme.ink).lineLimit(1).truncationMode(.middle)
                Spacer()
                Button { moveTarget(index, by: -1) } label: { Image(systemName: "arrow.up") }.buttonStyle(.themed).disabled(index == 0)
                    .accessibilityLabel("Use \((path as NSString).lastPathComponent) earlier")
                Button { moveTarget(index, by: 1) } label: { Image(systemName: "arrow.down") }.buttonStyle(.themed).disabled(index == targets.count - 1)
                    .accessibilityLabel("Use \((path as NSString).lastPathComponent) later")
                Button("Remove") { server.profile.backup.smart.targets.remove(at: index); server.refreshBackups() }.buttonStyle(.themed)
                    .accessibilityLabel("Remove \((path as NSString).lastPathComponent) from storage")
            }
            if !checked[index].usable { Hint(checked[index].reason) }
            // Each storage folder's own newest backup (K823). Nothing is said about a drive that isn't connected.
            if let line = BackupSeen.storageLine(newest: newest[folders[index]], readable: DriveCheck.isConnected(URL(fileURLWithPath: folders[index], isDirectory: true))) { Hint(line) }
        }
        HStack {
            Text("Then: this server's own folder").foregroundStyle(Theme.muted)
            Spacer()
            Button("Add Storage…") { chooseTarget() }.buttonStyle(.themed)
        }
        Hint("Each routine backup goes to the first one that's connected, can be written to, and would still have 20 GB or more free. Restore points stay in the server's own folder. A backup on a drive that's unplugged shows again when it's back.")
        if let last = server.lastBackupWhere { Hint("Last backup went to \((last as NSString).abbreviatingWithTildeInPath)") }
    }

    private func moveTarget(_ index: Int, by step: Int) {
        var t = server.profile.backup.smart.targets
        let to = index + step
        guard t.indices.contains(to) else { return }
        t.swapAt(index, to)
        server.profile.backup.smart.targets = t
    }

    private func chooseTarget() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "Use for Backups"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let path = url.standardizedFileURL.path
        if !server.profile.backup.smart.targets.contains(path) { server.profile.backup.smart.targets.append(path) }
        server.refreshBackups()
    }

    @ViewBuilder private var mirrorSection: some View {
        LabeledContent("Also copy to") {
            HStack {
                Text(server.profile.backup.mirror ?? "Nowhere yet").foregroundStyle(Theme.ink).lineLimit(1).truncationMode(.middle)
                Button("Choose…") { chooseMirror() }.buttonStyle(.themed)
                if server.profile.backup.mirror != nil { Button("Stop") { server.profile.backup.mirror = nil }.buttonStyle(.themed) }
            }
        }
        if server.profile.backup.mirror == nil {
            Hint("If the drive holding your server fails, the backups beside it go too. A second location, on another drive, protects against that. Each copy is checked against the original.")
        } else if let last = server.profile.backup.lastMirrored {
            Hint("Last copied \(last.formatted(.relative(presentation: .named))). It keeps the same number of backups as the main folder.")
        }
        if let path = server.profile.backup.mirror {
            let folder = URL(fileURLWithPath: path, isDirectory: true)
            let missing = Backups.onlyInMirror(server.profile, folder: folder)
            if !missing.isEmpty {
                Callout(tone: .info, title: "\(missing.count) backup\(missing.count == 1 ? " is" : "s are") only at your second location") {
                    Button("Copy Back") {
                        server.attempt {
                            for record in missing { try await Backups.copyBack(record, profile: server.profile, from: folder) }
                            server.refreshBackups()
                        }
                    }
                    .buttonStyle(.themed)
                }
            }
        }
    }

    private func chooseMirror() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "Copy Backups Here"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let main = Backups.destination(server.profile).standardizedFileURL.path
        if url.standardizedFileURL.path == main { server.notice = "That's the main backup folder, so it wouldn't add any protection."; return }
        server.profile.backup.mirror = url.appendingPathComponent(server.paths.root.lastPathComponent, isDirectory: true).path
        if !FileOps.sameVolume(url, Backups.destination(server.profile)) { return }
        server.notice = "That's on the same drive as your main backups, so it won't help if the drive fails. Another drive is better."
    }

    private var listCard: some View {
        Card(title: "Saved backups", systemImage: "archivebox") {
            if server.backups.isEmpty {
                EmptyMessage(icon: "archivebox", title: "No backups yet")
            }
            ForEach(server.backups) { record in
                BackupRow(record: record, canRestore: server.state.canStart && !server.isBackingUp) {
                    restoring = record
                } onDelete: {
                    deleting = record
                } onPin: {
                    server.setPinned(record, pinned: !record.pinned)
                } onCompare: {
                    comparing = record
                }
                if record.id != server.backups.last?.id { Divider() }
            }
            if !server.state.canStart, !server.backups.isEmpty {
                Hint("Stop the server to restore a backup.")
            }
            Hint(BackupSeen.listNote)
        }
    }
}

private struct BackupRow: View {
    let record: BackupRecord
    let canRestore: Bool
    let onRestore: () -> Void
    let onDelete: () -> Void
    let onPin: () -> Void
    let onCompare: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(record.date.formatted(date: .abbreviated, time: .shortened)).foregroundStyle(Theme.ink)
                    if record.pinned { Badge(text: "Pinned", tone: .info, icon: "pin.fill") }
                    if let warning = record.warning { Badge(text: "Note", tone: .warning).helped(warning) }
                    if record.mapTilesLeftOut != nil {
                        Badge(text: "Map left out", tone: .info, icon: "map").helped("BlueMap's drawn maps were left out of this backup. A whole-folder restore keeps the maps on the server, and BlueMap has to draw the map again.")
                    }
                }
                Hint("\(Format.bytes(record.size)) · \(record.scope.title) · \(record.software) · \(triggerTitle)")
                if let location = record.location {
                    Text("In \((location as NSString).abbreviatingWithTildeInPath)").type(.body).foregroundStyle(Theme.muted)
                        .lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                }
            }
            Spacer()
            Button("Compare…", action: onCompare).buttonStyle(.themed)
            Button(record.pinned ? "Unpin" : "Pin", action: onPin).buttonStyle(.themed)
            Button("Restore…", action: onRestore).buttonStyle(.themed).disabled(!canRestore)
            Button("Delete…", action: onDelete).buttonStyle(.themedDanger)
        }
    }

    private var triggerTitle: String {
        switch record.trigger {
        case "manual": "Manual"
        case "scheduled": "Scheduled"
        case "after-play": "After play"
        case "during-play": "During a long session"
        case "world-changed": "World changed"
        case "before-update": "Before an update"
        case "before-restore": "Before a restore"
        case "before-world-delete": "Before deleting a world"
        case "before-upgrade": "Restore point before a change"
        default: record.trigger
        }
    }
}

/// A cap per drive on what GilaMonster's backups may take there (D213), for drives shared with other things.
struct DriveCapsSection: View {
    @Bindable var server: ServerController
    @State private var drafts: [String: String] = [:]
    @State private var problem: String?
    @State private var version = 0

    var body: some View {
        let drives = { _ = version; return server.driveUse() }()
        Text("Space on each drive").type(.label(.semibold)).foregroundStyle(Theme.ink)
        ForEach(drives) { drive in
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    Text(drive.name).foregroundStyle(Theme.ink)
                    Text(usage(drive)).foregroundStyle(drive.warning == nil ? Theme.muted : Theme.ink)
                    Spacer()
                    TextField("No cap", text: binding(drive))
                        .frame(width: 70).multilineTextAlignment(.trailing)
                        .accessibilityLabel("Backup cap for \(drive.name), in gigabytes")
                        .onSubmit { save(drive) }
                    Text("GB").foregroundStyle(Theme.muted).accessibilityHidden(true)
                    Button("Set Cap") { save(drive) }.buttonStyle(.themed)
                        .accessibilityLabel("Set the backup cap for \(drive.name)")
                    if drive.cap != nil {
                        Button("No Cap") { apply(nil, drive) }.buttonStyle(.themed)
                            .accessibilityLabel("Remove the backup cap for \(drive.name)")
                    }
                }
                if let cap = drive.cap {
                    ProgressView(value: Double(min(drive.used, cap)), total: Double(cap))
                        .tint(drive.warning == nil ? Theme.accent : Theme.warning)
                        .accessibilityLabel("\(drive.name) backups")
                        .accessibilityValue(usage(drive))
                }
                if let warning = drive.warning { Hint(warning) }
            }
        }
        if let problem { Hint(problem) }
        Hint("A cap limits what GilaMonster's backups, from every server, may take on a drive you share with other things. Before a backup would go over, this server's oldest backups there are removed first, starting with the ones its keeping rules would drop anyway. Pinned backups and the newest are always kept. If that isn't enough, the backup goes to the next storage, or is skipped and you're told. You're warned at 85%.")
    }

    private func usage(_ d: ServerController.DriveUse) -> String {
        d.cap.map { "\(Format.bytes(d.used)) of \(Format.bytes($0)) cap" } ?? "\(Format.bytes(d.used)) of backups, no cap"
    }

    private func binding(_ d: ServerController.DriveUse) -> Binding<String> {
        Binding(get: { drafts[d.id] ?? d.cap.map { String($0 / 1_000_000_000) } ?? "" }, set: { drafts[d.id] = $0 })
    }

    private func save(_ d: ServerController.DriveUse) {
        let text = (drafts[d.id] ?? "").trimmingCharacters(in: .whitespaces)
        if text.isEmpty { apply(nil, d); return }
        guard let gb = Int64(text), gb > 0, gb <= 1_000_000 else { problem = "Type the cap as a whole number of gigabytes, such as 150."; return }
        apply(gb * 1_000_000_000, d)
    }

    private func apply(_ bytes: Int64?, _ d: ServerController.DriveUse) {
        do {
            try BackupCaps.set(bytes, for: d.folder)
            problem = nil
            drafts[d.id] = nil
            version += 1
        } catch { problem = error.localizedDescription }
    }
}
