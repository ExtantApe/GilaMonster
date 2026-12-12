import AppKit
import GilaMonsterCore
import SwiftUI

struct BackupsPage<Banners: View>: View {
    @Bindable var server: ServerController
    @ViewBuilder var banners: Banners
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AccessibilityFocusState private var timingFocused: Bool
    @FocusState private var timingKeyboardFocused: Bool
    @State private var driveCapProblem: String?
    @State private var driveCapVersion = 0
    @State private var restoring: BackupRecord?
    @State private var deleting: BackupRecord?
    @State private var comparing: BackupRecord?

    var body: some View {
        let destination = Backups.destination(server.profile)
        let missing = DriveCheck.volumeRoot(destination) != nil && server.profile.backup.fallback != nil
            && !DriveCheck.isConnected(destination)
        let folders = server.profile.backup.smart.targets.map { Backups.targetFolder($0, for: server.profile).path }
        let targets = SmartBackup.check(folders, needed: 0)
        let drives = driveUses
        let tiles = contents(destination: destination, missing: missing, targets: targets, drives: drives)

        ScrollViewReader { scroll in
            Page(title: "Backups") {
                banners
                ForEach(tiles.driveWarnings, id: \.self) { BackupsMessage(text: $0) }
                if let driveCapProblem { BackupsMessage(text: driveCapProblem) }
                if let drill = server.profile.lastDrill, !drill.passed, Modules.shared.isOn(.backupDrill) {
                    Callout(tone: .danger, title: "The last drill failed", detail: drillDetail(drill))
                }
                if let upgrade = server.activeUpgrade {
                    Callout(tone: .warning, title: UpgradeBanner.title(upgrade), detail: UpgradeBanner.detail(upgrade))
                    if server.activity != nil || server.isBackingUp { Hint(UpgradeBanner.rollbackBlocked) }
                }
                if let reason = tiles.backupBlocked, reason != tiles.progress { Hint(reason) }
                if tiles.kept > 0, let reason = tiles.restoreBlocked, reason != tiles.backupBlocked { Hint(reason) }
                if Modules.shared.isOn(.backupDrill), let drillBlocked { Hint(drillBlocked) }
                if server.profile.backup.enabled, server.profile.backup.smart.timing == .afterPlay { Hint(intervalBlocked) }
                if !server.shelved.isEmpty, server.activity != nil { Hint("Wait for the current operation to finish before resuming an upgrade.") }
                if let progress = tiles.progress, server.copyWait?.what != "a backup" {
                    HStack(alignment: .top) {
                        ProgressView().controlSize(.small).accessibilityHidden(true)
                        Hint(progress)
                    }
                    .accessibilityElement(children: .combine)
                }
                BackupsTilePair {
                    LatestBackupTile(tiles: tiles, backup: { server.attempt { try await server.backupNow() } }) {
                        backupActions($0, blocked: tiles.restoreBlocked)
                    }
                    BackupScheduleTile(tiles: tiles) {
                        if reduceMotion {
                            scroll.scrollTo("timing", anchor: .top)
                        } else {
                            withAnimation { scroll.scrollTo("timing", anchor: .top) }
                        }
                        timingFocused = true
                        timingKeyboardFocused = true
                    }
                }
                EarlierBackupsTile(rows: tiles.earlier) { backupActions($0, blocked: tiles.restoreBlocked) }
                settingsCard.id("timing")
                retentionTile
                storageTile(destination: destination, missing: missing, folders: folders, targets: targets, drives: drives)
                if Modules.shared.isOn(.backupDrill) { drillCard }
                UpgradeBanner(server: server, onBackups: true)
                ShelfCard(server: server)
            }
        }
        .onAppear { server.refreshBackups() }
        .task(id: server.backups.first?.date) { await server.refreshDriveWarning() }
        .onChange(of: driveCapVersion) { Task { await server.refreshDriveWarning() } }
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

    private func contents(destination: URL, missing: Bool, targets: [SmartBackup.Target],
                          drives: [ServerController.DriveUse]) -> BackupsTiles {
        var snapshot = BackupsTileSnapshot()
        snapshot.records = server.backups
        snapshot.config = server.profile.backup
        snapshot.backingUp = server.isBackingUp
        snapshot.restoring = server.busyWith == "Restoring a backup"
        snapshot.canRestore = server.state.canStart
        if let busy = server.busyWith, !snapshot.restoring {
            snapshot.restoreUnavailable = "Wait for this operation to finish: \(busy)."
        }
        if server.state == .starting || server.state == .stopping {
            snapshot.backupUnavailable = "Wait until the server has finished starting or stopping."
        }
        if server.copyWait?.what == "a backup" { snapshot.paused = server.copyWait?.words }
        var warnings = drives.compactMap(\.warning)
        if let warning = server.backupDriveWarning { warnings.append(warning) }
        if missing {
            let drive = DriveCheck.name(destination)
            let since = server.profile.backup.driveMissingSince.map { " since \($0.formatted(date: .abbreviated, time: .shortened))" } ?? ""
            warnings.append("\(drive) is missing\(since). Backups to this drive are skipped while it is missing.")
        }
        for target in targets where !target.usable {
            warnings.append("\((target.path as NSString).abbreviatingWithTildeInPath): \(target.reason)")
        }
        snapshot.driveWarnings = Array(Set(warnings)).sorted()
        return backupsTiles(snapshot)
    }

    private var driveUses: [ServerController.DriveUse] {
        _ = driveCapVersion
        return server.driveUse()
    }

    private let intervalBlocked = "Choose a fixed schedule to set an interval."

    private func backupActions(_ row: BackupsTiles.Row, blocked: String?) -> some View {
        BackupRecordActions(row: row, blocked: blocked) {
            restoring = row.record
        } compare: {
            comparing = row.record
        } pin: {
            server.setPinned(row.record, pinned: !row.record.pinned)
        } delete: {
            deleting = row.record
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

    private var drillBlocked: String? {
        if server.drillRunning { return "Wait for the backup test to finish." }
        if server.backups.isEmpty { return "Make a backup first." }
        if server.trialPhase != nil { return "Wait for the test copy to finish." }
        return nil
    }

    private func drillDetail(_ drill: DrillResult) -> String {
        "Backup from \(drill.backupDate.formatted(date: .abbreviated, time: .shortened)). \(drill.detail)"
    }

    private var drillCard: some View {
        TileSurface(hue: .amber, icon: "checkmark.shield", title: "Drill", headingTrait: false) {
            if let drill = server.profile.lastDrill {
                if drill.passed {
                    Callout(tone: .good, title: "Last proven \(drill.date.formatted(.relative(presentation: .named)))",
                            detail: drillDetail(drill))
                }
            } else {
                Hint("A backup you've never restored is a backup you hope works. A drill unpacks one to a throwaway folder, starts it on its own port, then removes it.")
            }
            BackupTileButton(server.drillRunning ? "Testing backup…" : "Test latest backup",
                             icon: "checkmark.shield", blocked: drillBlocked) {
                Task { await server.runBackupDrill() }
            }
            if server.drillRunning { BackupDrillProgress() }
            Toggle("Test automatically each week, when nobody's on", isOn: $server.profile.backup.autoDrill)
                .toggleStyle(TileAwareCheckboxStyle())
            Hint("Your real server keeps running. Plugins that reach outside are off in the test, and it won't run automatically if a plugin uses an outside database.")
        }
    }

    private var settingsCard: some View {
        TileSurface(hue: .orange, icon: "calendar", title: "Timing", headingTrait: false) {
            Toggle("Back up automatically while the server runs", isOn: $server.profile.backup.enabled)
                .accessibilityFocused($timingFocused)
                .focused($timingKeyboardFocused)
            if server.profile.backup.enabled {
                BackupOptionMenu(title: "When", selection: $server.profile.backup.smart.timing, choices: [
                    (.afterPlay, "After people play"), (.interval, "On a fixed schedule"),
                ])
                if server.profile.backup.smart.timing == .afterPlay {
                    BackupTileStepper("Once the server's been empty \(server.profile.backup.smart.idleMinutes) minutes", value: $server.profile.backup.smart.idleMinutes, in: 1...240)
                    BackupTileStepper("At least \(server.profile.backup.smart.minimumGapMinutes) minutes apart", value: $server.profile.backup.smart.minimumGapMinutes, in: 5...1440, step: 5)
                    BackupTileStepper("During a long session, every \(server.profile.backup.smart.duringPlayHours) hours", value: $server.profile.backup.smart.duringPlayHours, in: 1...48)
                    Hint("Backs up only when the world has changed: after people have played, and at most once a day when it changes with nobody on.")
                    if let plan = server.backupPlan { Fact(label: "Now", value: plan) }
                }
                BackupOptionMenu(title: "How often", selection: $server.profile.backup.intervalHours, choices: [
                    (1, "Every hour"), (3, "Every 3 hours"), (6, "Every 6 hours"), (12, "Every 12 hours"),
                    (24, "Every day"), (168, "Every week"),
                ], blocked: server.profile.backup.smart.timing == .afterPlay ? intervalBlocked : nil)
            }
        }
        .toggleStyle(TileAwareCheckboxStyle())
    }

    private var retentionTile: some View {
        TileSurface(hue: .neutral, icon: "archivebox", title: "Retention", headingTrait: false) {
            BackupOptionMenu(title: "What to include", selection: $server.profile.backup.scope,
                             choices: BackupScope.allCases.map { ($0, $0.title) })
            if server.profile.backup.scope == .everything {
                Hint("Restoring puts the server back exactly as it was, ready to start, even without internet: jar, libraries, plugins, worlds, settings and logs. Anything added since is removed.")
                Toggle("Leave BlueMap's drawn maps out of backups", isOn: $server.profile.backup.leavesOutMapTiles)
                    .accessibilityHint("Off by default. When on, backups are smaller, and after a restore the map has to be drawn again.")
                Hint(mapTilesHint)
            }
            Toggle("Keep a spread: everything recent, then one a day, then one a week", isOn: $server.profile.backup.smart.tiered)
            if server.profile.backup.smart.tiered {
                BackupTileStepper("Everything from the last \(server.profile.backup.smart.recentHours) hours", value: $server.profile.backup.smart.recentHours, in: 1...168)
                BackupTileStepper("Then one a day for \(server.profile.backup.smart.dailyDays) days", value: $server.profile.backup.smart.dailyDays, in: 0...60)
                BackupTileStepper("Then one a week for \(server.profile.backup.smart.weeklyWeeks) weeks", value: $server.profile.backup.smart.weeklyWeeks, in: 0...104)
                Hint("Older ones are deleted. Never a pinned backup, the server's very first backup, or anything GilaMonster didn't make.")
            } else {
                BackupTileStepper("Always keep the latest \(server.profile.backup.keepLast)", value: $server.profile.backup.keepLast, in: 1...100)
                BackupTileStepper(keepDaysLabel, value: $server.profile.backup.keepDays, in: 0...365)
                Hint("Older backups are deleted automatically. Pinned ones never are, including restore points for upgrades you haven't decided on.")
            }
            Toggle("Back up before plugin and server updates", isOn: $server.profile.backup.beforeUpdates)
        }
        .toggleStyle(TileAwareCheckboxStyle())
    }

    private func storageTile(destination: URL, missing: Bool, folders: [String], targets: [SmartBackup.Target],
                             drives: [ServerController.DriveUse]) -> some View {
        TileSurface(hue: .neutral, icon: "externaldrive", title: "Storage", headingTrait: false) {
            targetsSection(folders: folders, checked: targets)
            BackupTileDivider()
            DriveCapsSection(drives: drives, problem: $driveCapProblem) { driveCapVersion += 1 }
            BackupTileDivider()
            mirrorSection
            Fact(label: "Saved to", value: destination.path)
            BackupActions {
                BackupTileButton("Show backup folder", icon: "folder") {
                    try? FileOps.ensureDir(destination)
                    NSWorkspace.shared.open(destination)
                }
                BackupTileButton("Change backup folder", icon: "folder.badge.gearshape") { chooseDestination() }
                if !Backups.isDefaultLocation(destination) {
                    BackupTileButton("Use default folder", icon: "arrow.uturn.backward") { server.useDefaultBackupFolder() }
                }
            }
            Hint("By default, backups sit beside your servers in GilaMonster/backups. That's the same drive, so a copy on another drive is what protects you if that one fails. Changing this doesn't move backups you've already made.")
            if DriveCheck.volumeRoot(destination) != nil {
                BackupTileDivider()
                driveOnlySection(missing: missing)
            }
        }
        .toggleStyle(TileAwareCheckboxStyle())
    }

    /// Back up to the chosen drive only. While it's missing, backups are skipped and reported (D250, 2026-11-21).
    @ViewBuilder private func driveOnlySection(missing: Bool) -> some View {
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
            if !missing { Label("\(drive) is connected", systemImage: "checkmark.circle") }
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
    @ViewBuilder private func targetsSection(folders: [String], checked: [SmartBackup.Target]) -> some View {
        Text("Storage, in order").type(.label(.semibold))
        let targets = server.profile.backup.smart.targets
        let newest = BackupSeen.newestByFolder(server.backups)
        ForEach(Array(targets.enumerated()), id: \.offset) { index, path in
            Fact(label: checked[index].usable ? "Ready" : "Not available", value: (path as NSString).abbreviatingWithTildeInPath)
            BackupActions {
                BackupTileButton("Use earlier", icon: "arrow.up", blocked: index == 0 ? "Already first." : nil) { moveTarget(index, by: -1) }
                    .accessibilityLabel("Use \((path as NSString).lastPathComponent) earlier")
                BackupTileButton("Use later", icon: "arrow.down", blocked: index == targets.count - 1 ? "Already last." : nil) { moveTarget(index, by: 1) }
                    .accessibilityLabel("Use \((path as NSString).lastPathComponent) later")
                BackupTileButton("Remove storage", icon: "minus.circle") {
                    server.profile.backup.smart.targets.remove(at: index)
                    server.refreshBackups()
                }
                .accessibilityLabel("Remove \((path as NSString).lastPathComponent) from storage")
            }
            // Each storage folder's own newest backup (K823). Nothing is said about a drive that isn't connected.
            if let line = BackupSeen.storageLine(newest: newest[folders[index]], readable: DriveCheck.isConnected(URL(fileURLWithPath: folders[index], isDirectory: true))) { Hint(line) }
        }
        Hint("Then: this server's own folder")
        BackupTileButton("Add storage", icon: "plus") { chooseTarget() }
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
        Fact(label: "Also copy to", value: server.profile.backup.mirror ?? "Nowhere yet")
        BackupActions {
            BackupTileButton("Choose copy folder", icon: "folder") { chooseMirror() }
            if server.profile.backup.mirror != nil {
                BackupTileButton("Stop copying backups", icon: "stop.circle") { server.profile.backup.mirror = nil }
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
                Callout(tone: .info, title: "\(missing.count) backup\(missing.count == 1 ? " is" : "s are") only at your second location")
                BackupTileButton("Copy back backups", icon: "arrow.down.to.line") {
                    server.attempt {
                        for record in missing { try await Backups.copyBack(record, profile: server.profile, from: folder) }
                        server.refreshBackups()
                    }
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
}

/// A cap per drive on what GilaMonster's backups may take there (D213), for drives shared with other things.
struct DriveCapsSection: View {
    let drives: [ServerController.DriveUse]
    @Binding var problem: String?
    let changed: () -> Void
    @Environment(\.tileContentColors) private var tile
    @State private var drafts: [String: String] = [:]

    var body: some View {
        Text("Space on each drive").type(.label(.semibold))
        ForEach(drives) { drive in
            Fact(label: drive.name, value: usage(drive))
            PlayerTileField("Cap (GB)", text: binding(drive))
                .accessibilityLabel("Backup cap for \(drive.name), in gigabytes")
                .onSubmit { save(drive) }
            BackupActions {
                BackupTileButton("Set backup cap", icon: "checkmark") { save(drive) }
                    .accessibilityLabel("Set the backup cap for \(drive.name)")
                if drive.cap != nil {
                    BackupTileButton("Remove backup cap", icon: "minus.circle") { apply(nil, drive) }
                        .accessibilityLabel("Remove the backup cap for \(drive.name)")
                }
            }
            if let cap = drive.cap {
                ProgressView(value: Double(min(drive.used, cap)), total: Double(cap))
                    .tint(tile?.text(.text) ?? Theme.accent)
                    .accessibilityLabel("\(drive.name) backups")
                    .accessibilityValue(usage(drive))
            }
        }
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
            changed()
        } catch { problem = error.localizedDescription }
    }
}
