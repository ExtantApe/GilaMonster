import Foundation

extension ServerController {
    // MARK: Renames

    public func worldRenamePlan(_ world: WorldEntry, to new: String) -> RenamePlan {
        WorldRename.plan(world: world, to: new, paths: paths)
    }

    public func serverRenamePlan(name: String, folder: String?, motd: String? = nil) -> RenamePlan {
        ServerRename.plan(oldName: profile.name, newName: name, oldFolder: paths.root.lastPathComponent, newFolder: folder, motd: motd, paths: paths)
    }

    /// Makes the selected changes. Any failure part-way puts the files back from the restore point,
    /// so a rename either happens completely or not at all.
    /// `rebuild` works the plan out again once the server has stopped, because plugins save their files
    /// on the way down and the previewed text could be out of date. Choices made in the preview carry over.
    public func applyRename(_ previewed: RenamePlan, rebuild: (@MainActor () -> RenamePlan)? = nil, restart: Bool = true, afterwards: (@MainActor () throws -> Void)? = nil) async throws {
        if !isTrialCopy, hasWorld, let why = backupPlaceRefusal(Backups.destination(profile)) { throw AppError(why + " Nothing was renamed, and the server wasn't stopped.") }
        // The restore point is only put back after a step fails, so its restore's refusals must come now, before the
        // stop: later they'd leave the rename part-way (K1023 eighth review).
        if !isTrialCopy, hasWorld, let why = await restorePlaceRefusal(.everything, archive: nil, from: nil, lead: "The rename wasn't started", after: " Nothing was renamed, and the server wasn't stopped.") { throw AppError(why) }
        // Read after the wait for the place check, which can take a while over a big server (K1023 ninth review).
        let wasRunning = state == .running
        try beginBusy("Renaming")
        defer { endBusy() }
        try await stopAndWait("to rename a player or world")
        var plan = rebuild?() ?? previewed
        let unchosen = Set(previewed.items.filter { !$0.selected }.map(\.location))
        for i in plan.items.indices where unchosen.contains(plan.items[i].location) { plan.items[i].selected = false }
        let point: BackupRecord? = isTrialCopy || !hasWorld ? nil : try await afterStop("Nothing was renamed: the restore point couldn't be made.") { try await makeRestorePoint() }
        setActivity(plan.title + "…")
        defer { setActivity(nil) }
        let before = profile.software
        // As the restore point holds them, not as they'll be named afterwards.
        let worldsBefore = Backups.worldFolders(paths.root)
        do {
            for item in plan.items where item.selected { try apply(item) }
            try afterwards?()
        } catch {
            if let point {
                var kept: [String] = []
                let said = await Self.partWay("rename", error: error, point: point.fileName) {
                    kept = try await Backups.restore(point, profile: self.profile, root: self.paths.root)
                }
                noteKeptLive(kept)
                refreshConfigs()
                throw said
            }
            throw error
        }
        if let point {
            setActiveUpgrade(UpgradeRecord(
                from: before, toLabel: plan.title, toFileName: before.jarName, backupFile: point.fileName,
                backupFolder: Backups.destination(profile).path, worlds: worldsBefore, size: point.size, isRename: true))
        }
        refreshConfigs()
        await refreshWorlds()
        appendWrapper("\(plan.title): done.", level: .info)
        recordEvent(.rename, plan.title)
        endBusy()
        if wasRunning, restart { await start() }
    }

    private func apply(_ item: RenameItem) throws {
        switch item.action {
        case let .moveFolder(from, to):
            let source = paths.root.appendingPathComponent(from), target = paths.root.appendingPathComponent(to)
            guard FileOps.exists(source) else { return }
            guard !FileOps.exists(target) else { throw AppError("\(to) already exists.") }
            try FileOps.ensureDir(target.deletingLastPathComponent())
            try FileManager.default.moveItem(at: source, to: target)
        case let .replaceFile(path, text):
            try FileOps.writeAtomic(text, to: paths.root.appendingPathComponent(path))
        case let .levelName(path, name):
            let url = paths.root.appendingPathComponent(path)
            guard FileOps.exists(url) else { return }
            var doc = try NBT.read(url)
            guard var data = doc.root["Data"], data["LevelName"] != nil else { return }
            data["LevelName"] = .string(name)
            doc.root["Data"] = data
            try NBT.write(doc, to: url)
        }
    }

    // MARK: Test copies

    /// Tries a change on a throwaway copy of the server. The real server isn't touched.
    public func startTrial(_ change: TrialChange, keepOpen: Bool = false) async {
        guard !AppMode.isSnapshot else { return }
        guard trialPhase == nil || trialPhase == .finished else { return }
        if state == .running, profile.software.flavor == .folia {
            notice = "Folia can't pause saving, so stop the server before making a test copy."
            return
        }
        trialReport = nil
        trialChange = change
        trialPhase = .copying
        var report = TrialReport()
        do {
            let copy = TrialCopies.folder(besideServer: paths.root)
                .appendingPathComponent(TrialCopies.newName(TrialCopies.trialPrefix, forServer: paths.root), isDirectory: true)
            // The mark is what lets the next launch remove a copy that was cut short. Without it, no copy (K935).
            guard TrialCopies.begin(copy) else {
                throw AppError("GilaMonster couldn't make the test copy's folder and its mark in \(copy.deletingLastPathComponent().path), so nothing was copied.")
            }
            trialFolder = copy
            // A running server pauses saving only while its worlds are copied (K935).
            try await copyServerForTrial(to: copy)

            let child = try await prepareCopy(copy, report: &report)
            trialController = child

            trialPhase = .applying
            switch change {
            case let .software(build):
                try await child.installSoftware(build)
            case let .pluginUpdate(name):
                guard let plugin = child.plugins.first(where: { $0.name == name }), let record = records[plugin.key] else {
                    throw AppError("\(name) isn't in the copy.")
                }
                child.adoptRecord(record, key: plugin.key)
                try await child.installUpdate(for: plugin)
            case let .worldRename(worldName, to):
                await child.refreshWorlds()
                guard let world = child.worlds.first(where: { $0.name == worldName }) else { throw AppError("\(worldName) isn't in the copy.") }
                try await child.applyRename(child.worldRenamePlan(world, to: to), restart: false)
            case let .serverRename(to):
                try await child.applyRename(child.serverRenamePlan(name: to, folder: nil), restart: false)
            case let .custom(_, work):
                try await work(child)
            }
            if let held = child.pending.compactMap(\.conflict).first { throw AppError(held) }
            // The change can turn a switched-off plugin back on or add a new one, so the copy is checked again
            // before it starts, and doesn't start unless every plugin that reaches outside is off (K1007).
            try await keepOutwardPluginsOff(in: child, report: &report)

            trialPhase = .booting
            let started = Date()
            await child.start()
            if !child.blockers.isEmpty {
                report.blockers = child.blockers.map(\.title)
                finishTrial(report)
                return
            }
            for _ in 0..<(600 * 4) {
                if child.state == .running || child.state.canStart { break }
                try? await Task.sleep(for: .milliseconds(250))
            }
            report.booted = child.state == .running
            report.seconds = report.booted ? Date().timeIntervalSince(started) : nil
            if !report.booted {
                report.failure = "It didn't finish starting."
                report.problems = child.console.filter { $0.level >= .warn }.suffix(8).map(\.text)
            }

            trialPhase = .checking
            if report.booted { try? await Task.sleep(for: .seconds(isTrialFast ? 1 : 10)) }
            collect(into: &report, child: child)
            if keepOpen, report.booted {
                trialReport = report
                trialPhase = .open
                return
            }
            await stopChild(child)
            finishTrial(report)
        } catch {
            report.failure = error.localizedDescription
            if let child = trialController { await stopChild(child) }
            finishTrial(report)
        }
    }

    /// Turns off, in a test copy, the plugins that reach outside or share the real server's database. One that can't
    /// be turned off stops the copy before it starts, and the error says which, so it never runs live from a copy (K1003).
    /// The move never replaces a file (K1007). When a switched-off jar of the same name is already there, the jar goes
    /// to the next free name ("name (2).jar.disabled"), so the copy can still run (K1009). An enabled jar whose
    /// plugin.yml can't be read could be anything, so it's turned off too (K1009). The same goes for jars waiting in
    /// the plugin update folder, which Paper puts in place over a jar of the same name as it starts. A plugins or
    /// update folder that can't be read stops the copy, since nothing in it can be checked (K1009 review).
    func switchOffOutwardPlugins(in copyPaths: ServerPaths, launch: LaunchConfig? = nil, report: inout TrialReport) async throws {
        func switchOff(_ plugin: InstalledPlugin, in folder: URL, shown: String) throws {
            do {
                guard let jar = FileOps.child(plugin.fileName, of: folder) else { throw AppError("its file name can't be used") }
                let off = FileOps.freeName(plugin.fileName + ".disabled", in: folder)
                try movePluginFile(jar, to: folder.appendingPathComponent(off))
            } catch {
                throw AppError("\(plugin.name) (\(shown)) couldn't be switched off in the test copy, so the test copy was stopped before it started. \(Self.sentence(error.localizedDescription))")
            }
        }
        // Said once, even when the copy is checked again after the change.
        func note(_ text: String) { if !report.notes.contains(text) { report.notes.append(text) } }
        let keys = Self.outwardKeys(in: copyPaths)
        let pluginsFolder = try Self.pluginsFolder(copyPaths)
        for plugin in try await Self.listedPlugins(in: pluginsFolder, what: "plugins folder") where plugin.enabled {
            if plugin.descriptor == nil {
                try switchOff(plugin, in: copyPaths.plugins, shown: plugin.fileName)
                note("\(plugin.fileName) couldn't be read, so GilaMonster can't tell whether it reaches outside. It's off in the copy.")
            } else if Self.isOutward(plugin, keys: Trial.disabledInCopies) {
                try switchOff(plugin, in: copyPaths.plugins, shown: plugin.fileName)
                note("\(plugin.name) is off in the copy, so it can't reach anything outside.")
            } else if Self.isOutward(plugin, keys: keys) {
                // A plugin on an outside database would share it with the real server, and could change or migrate
                // it from the copy (K158 audit). It's turned off in the copy instead.
                try switchOff(plugin, in: copyPaths.plugins, shown: plugin.fileName)
                note("\(plugin.name) uses an outside database that the real server also uses, so it's off in the copy.")
            }
        }
        let update = try Self.updateFolder(copyPaths, launch: launch)
        for plugin in try await Self.listedPlugins(in: update, what: "plugin update folder") where plugin.enabled && Self.isOutward(plugin, keys: keys) {
            let shown = "\(update.lastPathComponent)/\(plugin.fileName)"
            try switchOff(plugin, in: update, shown: shown)
            note("\(shown) is waiting in the plugin update folder, and Paper would put it in place as the copy starts. It reaches outside or couldn't be read, so it's off in the copy.")
        }
    }

    /// The plugin names, in lower case, that a copy must never run: the ones that reach outside, and the ones whose
    /// settings point at an outside database the real server also uses.
    static func outwardKeys(in copyPaths: ServerPaths) -> Set<String> {
        Trial.disabledInCopies.union(Trial.databasePlugins(copyPaths).map { $0.lowercased() })
    }

    /// A plugin a copy must never run: one that can't be read, or one whose name, or a name it `provides:`, is in `keys`.
    static func isOutward(_ plugin: InstalledPlugin, keys: Set<String>) -> Bool {
        guard let descriptor = plugin.descriptor else { return true }
        return keys.contains(plugin.key) || descriptor.provides.contains { keys.contains($0.lowercased()) }
    }

    /// `keys`, plus the plugins in `all` that are outward only through a name they provide.
    static func expandOutward(_ keys: Set<String>, all: [InstalledPlugin]) -> Set<String> {
        keys.union(all.filter { $0.descriptor != nil && isOutward($0, keys: keys) }.map(\.key))
    }

    /// The jars in one of a copy's plugin folders. A folder that can't be listed throws: an empty answer there would
    /// read as all clear (K1009 review). A folder that isn't there has nothing in it.
    static func listedPlugins(in folder: URL, what: String) async throws -> [InstalledPlugin] {
        do {
            _ = try FileOps.listing(folder)
        } catch {
            throw AppError("The \(what) in the test copy couldn't be read, so GilaMonster can't tell what would run, and the test copy was stopped before it started. \(Self.sentence(error.localizedDescription))")
        }
        return await PluginScanner.scan(folder: folder)
    }

    /// The copy's plugins folder. One that leads outside the copy through a link refuses the start: switching a
    /// plugin off there would rename the real server's files (K1009 re-review).
    static func pluginsFolder(_ copyPaths: ServerPaths) throws -> URL {
        guard resolvesInside(copyPaths.plugins, root: copyPaths.root) else {
            throw AppError("The plugins folder in the test copy leads outside the copy, so GilaMonster could change another server's plugins, and the test copy was stopped before it started.")
        }
        return copyPaths.plugins
    }

    /// The folder Paper takes plugin updates from as it starts: `plugins/update`, or what the bukkit settings name.
    /// A setting that leaves the plugins folder, or settings that can't be read, stop the copy (K1009 review).
    static func updateFolder(_ copyPaths: ServerPaths, launch: LaunchConfig?) throws -> URL {
        let settings = CopyLaunchGuard.bukkitSettings(launch, root: copyPaths.root)
        var name = "update"
        if FileOps.exists(settings) {
            guard let text = try? String(contentsOf: settings, encoding: .utf8) else {
                throw AppError("\(settings.lastPathComponent) in the test copy couldn't be read, so GilaMonster can't tell where Paper looks for plugin updates, and the test copy was stopped before it started.")
            }
            do {
                if let value = try BukkitSettings.value(of: "update-folder", in: text) { name = value }
            } catch let e as BukkitSettings.Ambiguous {
                throw AppError("\(settings.lastPathComponent) in the test copy can't be read for its plugin update folder, because \(e.why), so GilaMonster can't tell where Paper looks for plugin updates, and the test copy was stopped before it started.")
            }
        }
        guard !name.isEmpty, name != ".", name != "..", !name.contains("/"), !name.contains("\\"), !name.hasPrefix("~") else {
            throw AppError("\(settings.lastPathComponent) in the test copy sets the plugin update folder to \"\(name)\", outside the plugins folder, so GilaMonster can't check what Paper would put in place, and the test copy was stopped before it started.")
        }
        let folder = try pluginsFolder(copyPaths).appendingPathComponent(name, isDirectory: true)
        // A link there could lead to another server's plugins, which the switch-off would then rename (K1009 re-review).
        guard resolvesInside(folder, root: copyPaths.root) else {
            throw AppError("The plugin update folder in the test copy leads outside the copy, so GilaMonster could change another server's plugins, and the test copy was stopped before it started.")
        }
        return folder
    }

    /// The plugins in a copy that are on and reach outside, share the real server's database, or can't be read,
    /// including any waiting in the plugin update folder. A folder that can't be read throws.
    func outwardPluginsOn(in copyPaths: ServerPaths, launch: LaunchConfig? = nil) async throws -> [InstalledPlugin] {
        let keys = Self.outwardKeys(in: copyPaths)
        var still = try await Self.listedPlugins(in: try Self.pluginsFolder(copyPaths), what: "plugins folder").filter { $0.enabled && Self.isOutward($0, keys: keys) }
        let update = try Self.updateFolder(copyPaths, launch: launch)
        for p in try await Self.listedPlugins(in: update, what: "plugin update folder") where p.enabled && Self.isOutward(p, keys: keys) {
            still.append(InstalledPlugin(fileName: "\(update.lastPathComponent)/\(p.fileName)", enabled: true, descriptor: p.descriptor, digests: nil, size: p.size))
        }
        return still
    }

    /// Names each plugin still on with its file, so the person can find it (K1009).
    static func stillOnMessage(_ still: [InstalledPlugin]) -> String {
        let names = still.map { "\($0.name) (\($0.fileName))" }.joined(separator: ", ")
        return "\(names) \(still.count == 1 ? "is" : "are") still on in the test copy and could reach outside it, so the test copy was stopped before it started."
    }

    /// The recommended flags a copy would start with that the Java allow-list leaves out. Empty when they aren't used.
    func recommendedFlagsLeftOut() -> [CopyLaunchGuard.Removed] {
        guard profile.launch.preset == .recommended, !profile.software.recommendedFlags.isEmpty else { return [] }
        return CopyLaunchGuard.jvm(profile.software.recommendedFlags, root: paths.root).removed
    }

    /// Why a copy's server jar can't be started, or nil. It must be a plain file name inside the copy (K1009 third
    /// review).
    static func copyJarProblem(_ jarName: String, root: URL) -> String? {
        guard !jarName.hasPrefix("-"), !jarName.hasPrefix("@"), !jarName.contains("/"), staysInside(jarName, base: root, root: root) else {
            return "The test copy is set to start \(jarName), which isn't a jar inside the copy, so the test copy was stopped before it started."
        }
        return nil
    }

    /// Names what a copy's start command still has that a copy can't start with, and why (K1009 review).
    static func launchRefusal(_ removed: [CopyLaunchGuard.Removed]) -> String {
        let what = removed.map { "\($0.text) (\($0.reason))" }.joined(separator: "; ")
        return "The test copy's start command has \(what), so the test copy was stopped before it started."
    }

    /// Runs once the change is in the copy and before it starts (K1007). An update applied to the copy can turn a
    /// switched-off plugin back on or add a new one, so they're switched off again. The copy doesn't start if a plugin
    /// or settings change is still waiting (it would apply as the copy starts, after this check), if a switch-off
    /// fails, or if anything that reaches outside is still on afterwards. Each says so in the error.
    func keepOutwardPluginsOff(in child: ServerController, report: inout TrialReport) async throws {
        let waiting = child.pending.filter {
            switch $0.kind {
            // A settings change can point a plugin at the real server's database (K1009).
            case .pluginInstall, .pluginToggle, .config: true
            default: false
            }
        }
        if !waiting.isEmpty {
            let what = waiting.map(\.summary).joined(separator: ", ")
            throw AppError("A change in the test copy was still waiting to be made (\(what)), and it could switch on a plugin that reaches outside or point one at the real server's database, so the test copy was stopped before it started.")
        }
        try await switchOffOutwardPlugins(in: child.paths, launch: child.profile.launch, report: &report)
        let still = try await outwardPluginsOn(in: child.paths, launch: child.profile.launch)
        if !still.isEmpty { throw AppError(Self.stillOnMessage(still)) }
        await child.refreshPlugins()
    }

    /// The last check before a copy of a server starts, whatever started it: a test copy, each boot of the culprit
    /// search, a backup drill, a test copy made from the Lab, or a later start of a copy left open (K1009). It runs
    /// after waiting changes are made and right before Java starts. The start command must hold nothing that points
    /// outside the copy or at another port. Then anything that reaches outside is switched off, and it looks again.
    /// Nil when the copy can start. Anything else refuses the start and says why, naming the plugin and its file.
    /// Only the Lab itself is left to its own checks: it's built from its recipe, never copied from a server. That's
    /// read from its folder as well as its settings, so a copy of the Lab is still checked (K1009 review).
    func copyStartBlocker() async -> Blocker? {
        guard isTrialCopy, !isLab else { return nil }
        func refuse(_ message: String) -> Blocker {
            appendWrapper(message, level: .warn)
            return Blocker(kind: .other, title: message, detail: "Nothing in the copy was started.")
        }
        let unsafe = CopyLaunchGuard.clean(profile.launch, root: paths.root).removed + recommendedFlagsLeftOut()
        if !unsafe.isEmpty { return refuse(Self.launchRefusal(unsafe)) }
        if let problem = Self.copyJarProblem(profile.software.jarName, root: paths.root) { return refuse(problem) }
        if let problem = Self.copyJavaProblem(resolvedJava()?.path) { return refuse(problem) }
        do {
            try Self.pinCopyAddress(paths)
            try Self.pinCopySettings(paths, launch: profile.launch)
            try Self.pinCopySpigot(paths, launch: profile.launch)
        } catch {
            return refuse(error.localizedDescription)
        }
        if let problem = Self.copyWorldsProblem(paths, launch: profile.launch) { return refuse(problem) }
        var report = TrialReport()
        do {
            try await switchOffOutwardPlugins(in: paths, launch: profile.launch, report: &report)
            for line in report.notes { appendWrapper("Before starting: \(line)", level: .info) }
            let still = try await outwardPluginsOn(in: paths, launch: profile.launch)
            if !still.isEmpty { return refuse(Self.stillOnMessage(still)) }
        } catch {
            return refuse(error.localizedDescription)
        }
        if !report.notes.isEmpty { await refreshPlugins() }
        return nil
    }

    /// Gives a copy its own identity, port and data, so it can't be mistaken for the real thing.
    private func prepareCopy(_ copy: URL, report: inout TrialReport) async throws -> ServerController {
        let copyPaths = ServerPaths(root: copy)
        try? FileManager.default.removeItem(at: copyPaths.meta)
        try? FileManager.default.removeItem(at: copy.appendingPathComponent("logs"))
        removeLocks(in: copy)
        var doc = PropertiesDocument((try? String(contentsOf: copyPaths.properties, encoding: .utf8)) ?? "")
        let port = Trial.freePort(after: serverPort)
        doc.set("server-port", String(port))
        doc.set("enable-rcon", "false")
        doc.set("enable-query", "false")
        // Observed on: the real server would be using this port already.
        doc.set("management-server-enabled", "false")
        doc.set("motd", "Test copy of \(displayName)")
        try FileOps.writeAtomic(doc.text, to: copyPaths.properties)
        // Only ever on this Mac, whatever address the real server listens on (K1009 re-review).
        try Self.pinCopyAddress(copyPaths)
        // The server's start command can name another plugins folder, worlds elsewhere or its own port. A copy keeps
        // only what stays inside it, and the report names what was left out (K1009 review).
        let (launch, leftOut) = CopyLaunchGuard.clean(profile.launch, root: copy)
        // The recommended flags join the start command too, so they go through the same list (K1009 third review).
        let flagsLeftOut = recommendedFlagsLeftOut()
        for item in leftOut + flagsLeftOut {
            let line = "\(item.text) was left out of the copy's start command, because \(item.reason)."
            if !report.notes.contains(line) { report.notes.append(line) }
        }
        // Paper takes plugin updates only from plugins/update in the copy, and keeps worlds where they were checked.
        try Self.pinCopySettings(copyPaths, launch: launch)
        // And never runs the real server's restart script (K1009 fourth review).
        try Self.pinCopySpigot(copyPaths, launch: launch)
        try await switchOffOutwardPlugins(in: copyPaths, launch: launch, report: &report)

        var p = profile
        p.id = UUID()
        p.launch = launch
        if !flagsLeftOut.isEmpty {
            p.software.recommendedFlags = CopyLaunchGuard.jvm(profile.software.recommendedFlags, root: copy).kept
        }
        // A copy of the Lab is a copy like any other, so it gets every copy check (K1009 review).
        p.isLab = false
        p.name = "Test copy of \(displayName)"
        p.customName = p.name
        p.customNameSettled = true
        p.backup.enabled = false
        p.backup.autoDrill = false
        p.backup.destination = copyPaths.meta.appendingPathComponent("backups").path
        p.restart.enabled = false
        p.launch.restartOnCrash = false
        p.launch.startWhenAppOpens = false
        p.launch.keepAwake = false
        p.launch.logGC = false
        p.launch.minMemoryMB = min(p.launch.minMemoryMB, 1024)
        p.launch.maxMemoryMB = min(p.launch.maxMemoryMB, 4096)
        p.lastPluginCheck = Date()
        p.software.lastCheck = Date()
        p.playerSnapshots.enabled = false
        try FileOps.ensureDir(copyPaths.meta)
        let child = ServerController(root: copy, profile: p)
        child.isTrialCopy = true
        child.requiresEULA = requiresEULA
        child.runtimes = runtimes
        await child.refreshPlugins()
        return child
    }

    // MARK: Backup drill

    /// Proves a backup restores: unpacks it to a throwaway folder, boots it, removes it. Touches nothing real.
    public func runBackupDrill(_ chosen: BackupRecord? = nil) async {
        guard !AppMode.isSnapshot else { return }
        guard !drillRunning, trialPhase == nil, !DrillCopies.isClosing else { return }
        guard let record = chosen ?? backups.first(where: { $0.scope == .everything }) else {
            notice = "A drill needs a whole-folder backup, and there isn't one yet."
            return
        }
        // Unpacks on the backup's own disk if it has room, else the usual place, else not at all (2026-11-14).
        let name = DrillCopies.newName(forServer: paths.root)
        let beside = DrillCopies.folder(besideBackups: Backups.folder(of: record, profile: profile))
        let usual = DrillCopies.folder(besideServer: paths.root)
        // Never onto the disk the server is using while it runs (2026-11-14): a full disk under a live world can corrupt it.
        let isRunning: Bool = { if case .external = state { return true }; return state.isLive }()
        let (candidates, excluded) = DiskGuard.drillCandidates([beside, usual], serverRoot: paths.root, serverRunning: isRunning)
        var (chosenFolder, reasons) = DiskGuard.drillFolder(candidates: candidates, needed: DiskGuard.unpackedEstimate(archive: record.size))
        reasons = excluded + reasons
        guard let base = chosenFolder else {
            let why = "No disk could take it while keeping space free, or it would be the running server's own disk. \(reasons.joined(separator: " "))"
            notice = "The backup drill was skipped. \(why)"
            appendWrapper(notice ?? "", level: .warn)
            recordEvent(.drill, "Backup drill skipped", detail: why)
            let now = Date()
            reportIssue(IssueRecord(
                id: "wrapper:drill-skipped", ruleID: "wrapper-drill-skipped", title: "A backup drill was skipped to protect the disk", severity: .warning, category: "Backups",
                explanation: why,
                steps: ["Add a storage drive with room on the Backups page, so drills can unpack there.", "Or run the drill while the server is stopped, if this disk has room then."],
                action: IssueAction(page: "backups", label: "Open Backups"), sample: why, firstSeen: now, lastSeen: now))
            return
        }
        drillRunning = true
        defer { drillRunning = false }
        var passed = false, detail = ""
        let folder = base.appendingPathComponent(name, isDirectory: true)
        // The copy is marked as GilaMonster's own and listed while the drill runs, so quitting can stop it and a launch
        // can clear one left behind (K813). Only the marked copy is removed, and its folder only once it's empty.
        defer {
            drillChild = nil
            DrillCopies.finish(folder)
            if base == beside { DrillCopies.removeIfEmpty(beside) }
        }
        do {
            guard DrillCopies.begin(folder) else {
                if DrillCopies.isClosing { return }
                throw AppError("The drill's folder couldn't be made and marked as GilaMonster's own, so nothing was unpacked.")
            }
            let archive = Backups.folder(of: record, profile: profile).appendingPathComponent(record.fileName)
            let result = try await Tool.run("/usr/bin/tar", ["-xzf", archive.path, "-C", folder.path], stopIf: DiskGuard.watch(folder),
                                            onStart: { DrillCopies.unpacking(folder, with: $0) })
            DrillCopies.unpacking(folder, with: nil)
            if DrillCopies.isClosing { return }
            if let stopped = result.stoppedBecause { throw AppError("The drill stopped unpacking and removed what it had unpacked. \(stopped)") }
            guard result.ok else { throw AppError("The archive couldn't be unpacked. \(result.err.prefix(200))") }
            var report = TrialReport()
            let child = try await prepareCopy(folder, report: &report)
            defer { child.stopTicker() }
            if let software = record.softwareState { child.profile.software = software }
            if let launch = record.launch { child.profile.launch.javaPath = launch.javaPath }
            drillChild = child
            await child.start()
            if !child.blockers.isEmpty { throw AppError("It couldn't start: \(child.blockers.map(\.title).joined(separator: ", ")).") }
            let started = Date()
            for _ in 0..<(600 * 4) {
                if child.state == .running || child.state.canStart { break }
                try? await Task.sleep(for: .milliseconds(250))
            }
            passed = child.state == .running
            let seconds = Int(Date().timeIntervalSince(started))
            let worlds = Backups.worldFolders(folder).count
            detail = passed ? "Started in \(seconds) seconds, with \(worlds) world folder\(worlds == 1 ? "" : "s")." : "It didn't finish starting. \(child.console.filter { $0.level >= .warn }.suffix(2).map(\.text).joined(separator: " "))"
            if child.state.isLive { child.stop(by: .app("to end a restore drill")) }
            for _ in 0..<(150 * 4) where child.state.isLive { try? await Task.sleep(for: .milliseconds(250)) }
            if child.state.isLive { child.forceStop(by: .app("to end a restore drill")) }
        } catch {
            detail = error.localizedDescription
        }
        // GilaMonster is quitting and stopped the drill itself: that says nothing about the backup, so nothing is recorded.
        if DrillCopies.isClosing { return }
        // Stopped by the disk guard: that says nothing about the backup, so it's a skip, not a failure.
        if detail.hasPrefix("The drill stopped unpacking") {
            appendWrapper(detail, level: .warn)
            recordEvent(.drill, "Backup drill stopped", detail: detail)
            let now = Date()
            reportIssue(IssueRecord(
                id: "wrapper:drill-skipped", ruleID: "wrapper-drill-skipped", title: "A backup drill was stopped to protect the disk", severity: .warning, category: "Backups",
                explanation: detail, steps: ["Add a storage drive with room on the Backups page, so drills can unpack there."],
                action: IssueAction(page: "backups", label: "Open Backups"), sample: detail, firstSeen: now, lastSeen: now))
            return
        }
        profile.lastDrill = DrillResult(date: Date(), backupDate: record.date, fileName: record.fileName, passed: passed, detail: detail)
        recordEvent(.drill, passed ? "Backup proven restorable" : "Backup drill failed", detail: detail)
        if !passed {
            raiseAlert("A backup of \(displayName) didn't restore in a test", detail)
            let now = Date()
            reportIssue(IssueRecord(
                id: "wrapper:drill-failed", ruleID: "wrapper-drill", title: "A backup didn't restore in a test", severity: .critical, category: "Backups",
                explanation: "The backup from \(record.date.formatted()) was unpacked on a test copy, and it didn't start. \(detail)",
                steps: ["Run the drill again on an older backup.", "Take a new backup now.", "Check the Issues panel for anything else that's wrong."],
                action: IssueAction(page: "backups", label: "Open Backups"), sample: detail, firstSeen: now, lastSeen: now))
        }
    }

    /// GilaMonster is quitting: the drill's throwaway server is stopped at once. It has nothing worth saving.
    public func stopDrill(by source: StopSource) {
        DrillCopies.close()
        drillChild?.forceStop(by: source)
    }

    private func removeLocks(in root: URL) {
        guard let walker = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil) else { return }
        for case let file as URL in walker {
            if file.lastPathComponent == "session.lock" { try? FileManager.default.removeItem(at: file) }
            if walker.level > 4 { walker.skipDescendants() }
        }
    }

    private func collect(into report: inout TrialReport, child: ServerController) {
        let known = Set(issues.map(\.id))
        let fresh = child.issues.filter { $0.status == .open && $0.severity >= .error && !known.contains($0.id) }
        report.problems += fresh.map { $0.count > 1 ? "\($0.title) (\($0.count) times)" : $0.title }
        let pluginRules: Set<String> = ["plugin-load-failed", "plugin-enable-failed", "plugin-unsupported-api", "plugin-unknown-dependency", "plugin-class-mismatch", "plugin-bad-file"]
        report.failedPlugins = fresh.filter { pluginRules.contains($0.ruleID ?? "") }.map { $0.plugin ?? $0.title }
        // Paper announces each plugin it enables, so a silent absence counts too.
        if report.booted, child.profile.software.flavor != .custom {
            for plugin in child.plugins where plugin.enabled && plugin.descriptor != nil {
                if !child.console.contains(where: { $0.text.contains("Enabling \(plugin.name)") }), !report.failedPlugins.contains(plugin.name) {
                    report.failedPlugins.append(plugin.name)
                }
            }
        }
    }

    private func stopChild(_ child: ServerController) async {
        if child.state == .running || child.state == .starting { child.stop(by: .app("to end a trial copy")) }
        for _ in 0..<(150 * 4) where child.state.isLive { try? await Task.sleep(for: .milliseconds(250)) }
        if child.state.isLive { child.forceStop(by: .app("to end a trial copy")) }
    }

    private func finishTrial(_ report: TrialReport) {
        trialReport = report
        trialPhase = .finished
    }

    /// Ends a test copy that was left running to try in game.
    public func finishOpenTrial() async {
        guard let child = trialController else { return }
        var report = trialReport ?? TrialReport()
        collect(into: &report, child: child)
        await stopChild(child)
        finishTrial(report)
    }

    /// What one boot of the culprit search showed.
    enum CulpritBoot: Equatable {
        case ok, problem
        /// The boot never ran, so it says nothing about the plugins: a start refused, or a plugin file that couldn't move.
        case couldNotRun(String)
    }

    /// The suspects a culprit search can test in a copy, and the ones it can't (K1009). A suspect that needs, through
    /// `depend` at any depth, a plugin that reaches outside or shares the real server's database can't run in a copy
    /// without it, so it's left out, with the plugin it needs. Only plugins that are on are suspects.
    static func culpritSuspects(_ all: [InstalledPlugin], outward given: Set<String>) -> (testable: [String], untestable: [(name: String, needs: String)]) {
        // A plugin that provides an outward plugin's name stands in for it, so it counts as outward too (K1009 review).
        let outward = expandOutward(given, all: all)
        var testable: [String] = [], untestable: [(name: String, needs: String)] = []
        for p in all where p.enabled && p.descriptor != nil && !outward.contains(p.key) {
            if let needs = withDependencies([p.key], all: all).sorted().first(where: outward.contains) {
                let shown = all.first { $0.key == needs }?.name ?? needs
                untestable.append((p.name, shown))
            } else {
                testable.append(p.key)
            }
        }
        return (Array(Set(testable)).sorted(), untestable.sorted { $0.name.lowercased() < $1.name.lowercased() })
    }

    /// The plugins named, with everything they need through `depend`, at any depth. Lower-case names. A need that no
    /// plugin is called, but that some plugins list under `provides:`, brings those plugins along (K1009 review).
    static func withDependencies(_ keys: Set<String>, all: [InstalledPlugin]) -> Set<String> {
        let named = Set(all.map(\.key))
        var providers: [String: [String]] = [:]
        for p in all {
            for alias in p.descriptor?.provides ?? [] { providers[alias.lowercased(), default: []].append(p.key) }
        }
        var wanted = keys
        var grew = true
        while grew {
            grew = false
            for p in all where wanted.contains(p.key) {
                for need in (p.descriptor?.depend ?? []).map({ $0.lowercased() }) {
                    if wanted.insert(need).inserted { grew = true }
                    if named.contains(need) { continue }
                    for provider in providers[need] ?? [] where wanted.insert(provider).inserted { grew = true }
                }
            }
        }
        return wanted
    }

    /// The jar the culprit search uses for each plugin name, when a copy has more than one jar of it: the shortest
    /// file name, ignoring `.disabled`, then the first in order. The same jar every round, whatever is on now.
    static func culpritJars(_ all: [InstalledPlugin]) -> [String: String] {
        func base(_ name: String) -> String { name.hasSuffix(".disabled") ? String(name.dropLast(".disabled".count)) : name }
        var chosen: [String: String] = [:]
        for p in all where p.descriptor != nil {
            if let current = chosen[p.key] {
                let a = base(p.fileName), b = base(current)
                if (a.count, a) < (b.count, b) { chosen[p.key] = p.fileName }
            } else {
                chosen[p.key] = p.fileName
            }
        }
        return chosen
    }

    /// Finds which plugin causes a problem by booting the copy with half of them, then halving again.
    /// Plugins can't be switched on reliably in a running server, so each step is a real boot. Plugins that reach
    /// outside or share the real server's database are never switched on, nor is a suspect that needs one (K1009).
    public func findTrialCulprit() async {
        guard let child = trialController, trialPhase == .finished, var report = trialReport else { return }
        await stopChild(child)
        func boot(_ enabled: Set<String>, step: String) async -> CulpritBoot {
            trialPhase = .searching(step)
            let all = await PluginScanner.scan(child.paths)
            // Whatever a plugin needs has to come along with it.
            let wanted = Self.withDependencies(enabled, all: all)
            // Never reached while the suspects are worked out as below, and checked here so a change there can't
            // switch one on. Nothing is moved.
            if let outward = wanted.intersection(Self.expandOutward(Self.outwardKeys(in: child.paths), all: all)).sorted().first {
                return .couldNotRun("This step would have needed \(outward), which is off in copies.")
            }
            // One jar per plugin name: two of the same plugin would both load, or clash (K1009 review).
            let jars = Self.culpritJars(all)
            for p in all where p.descriptor != nil {
                let on = wanted.contains(p.key) && jars[p.key] == p.fileName
                if on == p.enabled { continue }
                do {
                    guard let url = FileOps.child(p.fileName, of: child.paths.plugins) else { throw AppError("its file name can't be used") }
                    let target = on ? url.deletingPathExtension() : child.paths.plugins.appendingPathComponent(FileOps.freeName(p.fileName + ".disabled", in: child.paths.plugins))
                    try movePluginFile(url, to: target)
                } catch {
                    await child.refreshPlugins()
                    return .couldNotRun("\(p.name) (\(p.fileName)) couldn't be switched \(on ? "on" : "off") in the copy. \(Self.sentence(error.localizedDescription))")
                }
            }
            await child.refreshPlugins()
            child.clearIssues()
            child.clearConsole()
            await child.start()
            guard child.blockers.isEmpty else {
                return .couldNotRun("The copy didn't start: \(child.blockers.map(\.title).joined(separator: " "))")
            }
            for _ in 0..<(300 * 4) {
                if child.state == .running || child.state.canStart { break }
                try? await Task.sleep(for: .milliseconds(250))
            }
            let up = child.state == .running
            if up { try? await Task.sleep(for: .seconds(isTrialFast ? 1 : 5)) }
            var check = TrialReport()
            check.booted = up
            collect(into: &check, child: child)
            await stopChild(child)
            return up && check.failedPlugins.isEmpty ? .ok : .problem
        }

        let all = await PluginScanner.scan(child.paths)
        let (suspects, untestable) = Self.culpritSuspects(all, outward: Self.outwardKeys(in: child.paths))
        let jars = Self.culpritJars(all)
        for key in Set(all.filter { $0.descriptor != nil }.map(\.key)).sorted() {
            let files = all.filter { $0.descriptor != nil && $0.key == key }.map(\.fileName).sorted()
            guard files.count > 1, let used = jars[key] else { continue }
            let name = all.first { $0.key == key }?.name ?? key
            let line = "The copy has more than one jar of \(name). The search only ever turned on \(used), and left \(files.filter { $0 != used }.joined(separator: ", ")) off."
            if !report.notes.contains(line) { report.notes.append(line) }
        }
        for left in untestable {
            let line = "\(left.name) needs \(left.needs), which is off in copies, so it can't be tested in a copy. The search left it out."
            if !report.notes.contains(line) { report.notes.append(line) }
        }
        let untested = untestable.isEmpty ? "" : " The search couldn't test \(untestable.map(\.name).joined(separator: ", ")), so it may be one of those."
        func stopped(_ why: String) -> String { "The search stopped part-way and found nothing. \(why)" }
        switch await boot([], step: "Starting the copy with no plugins…") {
        case .couldNotRun(let why):
            report.culprit = stopped(why)
        case .problem:
            report.culprit = "It has the problem even with no plugins, so a plugin isn't the cause."
        case .ok:
            var remaining = suspects
            var round = 1
            var halted: String?
            while remaining.count > 1 {
                let half = Array(remaining.prefix(remaining.count / 2))
                let result = await boot(Set(half), step: "Search round \(round): trying \(half.count) of \(remaining.count) plugins…")
                if case .couldNotRun(let why) = result { halted = why; break }
                remaining = result == .ok ? Array(remaining.dropFirst(half.count)) : half
                round += 1
            }
            if let halted {
                report.culprit = stopped(halted)
            } else if let found = remaining.first {
                let result = await boot([found], step: "Confirming \(found)…")
                let name = await PluginScanner.scan(child.paths).first { $0.key == found }?.name ?? found
                switch result {
                case .couldNotRun(let why): report.culprit = stopped(why)
                case .ok: report.culprit = "No single plugin causes it alone. \(name) was the last suspect, so it may be a combination of plugins.\(untested)"
                case .problem: report.culprit = "\(name) causes it. It has the problem by itself, along with anything it depends on."
                }
            } else {
                report.culprit = untestable.isEmpty ? "There are no plugins to suspect." : "There are no plugins the search can test in a copy.\(untested)"
            }
        }
        finishTrial(report)
    }

    /// Removes the copy. The real server was never involved.
    public func collapseTrial() async {
        if let child = trialController {
            await stopChild(child)
            child.stopTicker()
        }
        if let folder = trialFolder { TrialCopies.finish(folder) }
        trialController = nil
        trialFolder = nil
        trialPhase = nil
        trialReport = nil
        trialChange = nil
    }

    /// The copy worked: remove it, and make the same change for real, with its restore point.
    public func proceedAfterTrial() async throws {
        guard let change = trialChange else { return }
        await collapseTrial()
        switch change {
        case let .software(build):
            try await installSoftware(build)
        case let .pluginUpdate(name):
            if let plugin = plugins.first(where: { $0.name == name }) { try await installUpdate(for: plugin) }
        case let .worldRename(worldName, to):
            await refreshWorlds()
            guard let world = worlds.first(where: { $0.name == worldName }) else { throw AppError("\(worldName) wasn't found.") }
            try await applyRename(worldRenamePlan(world, to: to), rebuild: { [self] in worldRenamePlan(world, to: to) })
        case let .serverRename(to):
            try await applyRename(serverRenamePlan(name: to, folder: nil), rebuild: { [self] in serverRenamePlan(name: to, folder: nil) })
        case .custom:
            break
        }
    }

    /// For quitting: a copy can't outlive the app.
    public func stopTrialCopy() { trialController?.stop(by: .app("to end a trial copy")) }
    public var trialIsLive: Bool { trialController?.state.isLive ?? false }

    // MARK: Players

    public func refreshPlayers() async {
        let p = paths
        let (found, history, merges) = await Task.detached(priority: .utility) {
            (PlayerFiles.list(p), PlayerHistory.read(p), PlayerMerge.suggestions(p))
        }.value
        knownPlayers = found
        playerHistory = history
        mergeSuggestions = merges
    }

    public func playerSnapshots(_ player: PlayerInfo) -> [PlayerSnapshot] {
        PlayerSnapshots.list(uuid: player.uuid, profile: profile)
    }

    @discardableResult
    public func snapshotPlayer(_ player: PlayerInfo) throws -> PlayerSnapshot {
        try PlayerSnapshots.take(uuid: player.uuid, name: player.title, trigger: "manual", paths: paths, profile: profile)
    }

    /// Takes the periodic snapshot for players online. Runs from the ticker.
    func tickPlayerSnapshots(elapsed: TimeInterval) {
        guard profile.playerSnapshots.enabled, Modules.shared.isOn(.players), !isTrialCopy, state == .running else { return }
        let interval = Double(max(1, profile.playerSnapshots.intervalMinutes)) * 60
        for name in players {
            playSeconds[name, default: 0] += elapsed
            guard playSeconds[name, default: 0] >= interval else { continue }
            playSeconds[name] = 0
            takeAutomaticSnapshot(name: name, trigger: "playing")
        }
    }

    func takeAutomaticSnapshot(name: String, trigger: String) {
        let names = PlayerFiles.userCache(paths)
        guard let uuid = playerUUIDs[name] ?? names.first(where: { $0.value == name })?.key else { return }
        do {
            try PlayerSnapshots.take(uuid: uuid, name: name, trigger: trigger, paths: paths, profile: profile, keep: profile.playerSnapshots.keep)
        } catch {
            appendWrapper("Couldn't snapshot \(name): \(error.localizedDescription)", level: .warn)
        }
    }

    /// Restores a player without touching the world. Waits for a restart whenever the server might overwrite it.
    public func restorePlayer(_ snapshot: PlayerSnapshot, inventoryOnly: Bool, containers: [String]) throws -> SaveOutcome {
        if PlayerSnapshots.isFromNewerVersion(snapshot, paths: paths, profile: profile) {
            throw AppError("This snapshot is from a newer Minecraft version than this server is on, so it can't be loaded here.")
        }
        let online = players.contains(snapshot.name)
        // Multiverse-Inventories keeps profiles in memory and can reapply them on join, so with it
        // installed a restore is only safe while the server is stopped.
        // Starting, stopping or running elsewhere, the player list can't be trusted, so it's staged then too (K158 audit).
        let needsStop = !state.canStart && (state != .running || online || PlayerPaths(paths).hasInventoriesPlugin)
        if needsStop {
            enqueue(PendingChange(
                kind: .playerRestore(folder: snapshot.folder, uuid: snapshot.uuid, name: snapshot.name, inventoryOnly: inventoryOnly, containers: containers),
                summary: "Restore \(snapshot.name) from \(snapshot.date.formatted(date: .abbreviated, time: .shortened))"))
            return .staged
        }
        try applyPlayerRestore(snapshot, inventoryOnly: inventoryOnly, containers: containers)
        return .saved
    }

    func applyPlayerRestore(_ snapshot: PlayerSnapshot, inventoryOnly: Bool, containers: [String]) throws {
        try PlayerSnapshots.take(uuid: snapshot.uuid, name: snapshot.name, trigger: "before-restore", paths: paths, profile: profile)
        try PlayerSnapshots.restore(snapshot, inventoryOnly: inventoryOnly, containers: containers, paths: paths, profile: profile)
        appendWrapper("Restored \(snapshot.name) from \(snapshot.date.formatted(date: .abbreviated, time: .shortened)).", level: .info)
    }

    /// What to say when a change stopped part-way and its restore point was put back. Says everything was put back
    /// only when the restore worked; otherwise it passes on the restore's own words, which name where the server's
    /// own copies were kept (K1023 sixth review).
    static func partWay(_ what: String, error: Error, point: String, putBack: () async throws -> Void) async -> AppError {
        do {
            try await putBack()
            return AppError("The \(what) stopped part-way, so everything was put back. \(error.localizedDescription)")
        } catch let undo {
            // The restore's own refusals end by saying the server's files weren't touched, which is true for the
            // restore but not here: the \(what) already changed some (K1023 seventh review).
            let said = undo.localizedDescription.replacingOccurrences(of: " " + Backups.untouchedNote, with: "").replacingOccurrences(of: Backups.untouchedNote, with: "")
            return AppError("The \(what) stopped part-way, and putting things back from the restore point \(point) didn't work either: \(said) What stopped the \(what): \(error.localizedDescription) The server's files are as the \(what) left them, part-way, and the server is stopped.")
        }
    }

    /// Merges two profiles, after a verified restore point.
    public func mergePlayers(_ plan: MergePlan) async throws {
        // Before the server is stopped or anything is made, so a refused merge costs nothing.
        if let why = PlayerMerge.refusal(plan, paths: paths) { throw AppError(why) }
        if hasWorld, let why = backupPlaceRefusal(Backups.destination(profile)) { throw AppError(why + " Nothing was merged, and the server wasn't stopped.") }
        if hasWorld, let why = await restorePlaceRefusal(.everything, archive: nil, from: nil, lead: "The merge wasn't started", after: " Nothing was merged, and the server wasn't stopped.") { throw AppError(why) }
        let wasRunning = state == .running
        try beginBusy("Merging players")
        defer { endBusy() }
        try await stopAndWait("to merge two players")
        let point: BackupRecord? = hasWorld ? try await afterStop("Nothing was merged: the restore point couldn't be made.") { try await makeRestorePoint() } : nil
        setActivity("Merging \(plan.from.title) into \(plan.to.title)…")
        defer { setActivity(nil) }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd_HH-mm-ss"
        let archive = Backups.destination(profile).appendingPathComponent("MergedPlayers/\(f.string(from: Date()))", isDirectory: true)
        do {
            try PlayerMerge.apply(plan, paths: paths, archive: archive)
        } catch {
            guard let point else { throw AppError("The merge stopped part-way. \(error.localizedDescription)") }
            var kept: [String] = []
            let said = await Self.partWay("merge", error: error, point: point.fileName) {
                kept = try await Backups.restore(point, profile: self.profile, root: self.paths.root)
            }
            noteKeptLive(kept)
            throw said
        }
        if let point {
            setActiveUpgrade(UpgradeRecord(
                from: profile.software, toLabel: "Merge \(plan.from.title) into \(plan.to.title)", toFileName: profile.software.jarName,
                backupFile: point.fileName, backupFolder: Backups.destination(profile).path, worlds: Backups.worldFolders(paths.root), size: point.size, isRename: true))
        }
        recordEvent(.player, "Merged \(plan.from.title) into \(plan.to.title)")
        await refreshPlayers()
        endBusy()
        if wasRunning { await start() }
    }

    // MARK: Cleanup

    public func scanForCleanup() async {
        let (profile, paths, plugins) = (self.profile, self.paths, self.plugins)
        let found = await Task.detached(priority: .utility) { Cleanup.scan(profile, paths: paths, plugins: plugins) }.value
        cleanupItems = found
        cleanupBatches = Cleanup.batches(profile)
    }

    public func cleanUp(_ items: [CleanupItem]) async throws {
        guard state.canStart else { throw AppError("Stop the server before cleaning up its folder.") }
        _ = try Cleanup.apply(items, profile: profile, paths: paths)
        recordEvent(.cleanup, "Moved \(items.count) leftover\(items.count == 1 ? "" : "s") aside")
        await refreshPlugins()
        await scanForCleanup()
    }

    public func undoCleanup(_ batch: CleanupBatch) async throws {
        guard state.canStart else { throw AppError("Stop the server first.") }
        try Cleanup.undo(batch, profile: profile, paths: paths)
        await refreshPlugins()
        await scanForCleanup()
    }

    public func discardCleanup(_ batch: CleanupBatch) async throws {
        try Cleanup.discard(batch, profile: profile)
        await scanForCleanup()
    }

    // MARK: TPS, connection, disk

    /// Observed: a fresh 26.x server turns the allowlist on by default, and an empty list locks everyone out.
    public var allowlistSurprise: Bool {
        let text = (try? String(contentsOf: paths.properties, encoding: .utf8)) ?? ""
        guard PropertiesDocument(text).value("white-list") == "true" else { return false }
        let list = (try? String(contentsOf: paths.root.appendingPathComponent("whitelist.json"), encoding: .utf8)) ?? "[]"
        return PlayerList.entries(list).isEmpty
    }

    /// Asks a Paper-family server for its ticks per second. The answer is kept out of the console view.
    public func requestTPS() {
        // Observed: Folia's `mspt` reads 0.0 and its `tps` is per region, so there's nothing honest to chart.
        guard state == .running, profile.software.flavor != .folia, let process else { return }
        if profile.software.flavor == .vanilla {
            awaitingMSPT = 1
            process.send("tick query")
            return
        }
        awaitingTPS = true
        awaitingMSPT = 1
        process.send("tps")
        process.send("mspt")
    }

    // MARK: Analytics

    public func recordEvent(_ kind: ServerEvent.Kind, _ title: String, detail: String? = nil) {
        guard !isTrialCopy else { return }
        let event = ServerEvent(kind: kind, title: title, detail: detail)
        History.record(event, paths: paths)
        timeline.insert(event, at: 0)
        if timeline.count > 500 { timeline.removeLast() }
    }

    public func refreshHistory() async {
        let p = paths
        let (events, samples, days, stops) = await Task.detached(priority: .utility) {
            (History.read(ServerEvent.self, from: History.events(p)), History.read(MetricSample.self, from: History.samples(p)), History.read(DailySizes.self, from: History.days(p)),
             StopLog.read(StopLog.file(p)))
        }.value
        if let last = StopLog.last(stops) { lastStop = last }
        timeline = Array(events.reversed())
        metricHistory = samples
        sizeHistory = days
    }

    public func refreshStats() async {
        let p = paths
        let (stats, sessions) = await Task.detached(priority: .utility) { (PlayerStatsReader.read(p), PlayerHistory.read(p)) }.value
        playerStats = stats
        playerActivity = Activity.summarize(sessions)
    }

    /// Runs every five seconds, and does its real work only every minute or few.
    func tickAnalytics(now: Date) {
        guard state == .running || state.canStart else { return }
        let keepingHistory = Modules.shared.isOn(.history)
        if state == .running {
            if keepingHistory, let m = metrics {
                bucket.memory.append(Double(m.memoryBytes) / 1_048_576)
                bucket.cpu.append(m.cpuPercent)
            }
            if keepingHistory { bucket.players = max(bucket.players, players.count) }
            // Once a minute, and hidden from the console.
            if now.timeIntervalSince(lastTPSRequest) >= 60 {
                lastTPSRequest = now
                requestTPS()
            }
            if keepingHistory, now.timeIntervalSince(bucket.started) >= 300 { closeBucket(now: now) }
        }
        // The slow things, once a day.
        if keepingHistory, now.timeIntervalSince(lastSizeCheck) >= 86_400 {
            lastSizeCheck = now
            let (p, profile) = (paths, self.profile)
            Task.detached(priority: .background) {
                let worlds = Backups.worldFolders(p.root).reduce(Int64(0)) { $0 + FileOps.directorySize(p.root.appendingPathComponent($1)) }
                let dest = Backups.destination(profile)
                let row = DailySizes(date: now, worldBytes: worlds, backupBytes: FileOps.directorySize(dest), freeBytes: FileOps.freeSpace(at: p.root) ?? 0)
                History.record(row, paths: p)
            }
        }
        // A drill now and then, when nobody's playing and it can't touch a shared database.
        if profile.backup.autoDrill, Modules.shared.isOn(.backupDrill), !drillRunning, trialPhase == nil, players.isEmpty, activity == nil,
           now.timeIntervalSince(profile.lastDrill?.date ?? .distantPast) > 7 * 86_400,
           now.timeIntervalSince(startedAt ?? .distantPast) > 600 || state.canStart,
           backups.contains(where: { $0.scope == .everything }), Trial.databasePlugins(paths).isEmpty {
            Task { await runBackupDrill() }
        }
    }

    private func closeBucket(now: Date) {
        func mean(_ v: [Double]) -> Double? { v.isEmpty ? nil : v.reduce(0, +) / Double(v.count) }
        let gc = readNewGCPauses()
        let sample = MetricSample(
            date: now, tps: bucket.tps.min(), mspt: mean(bucket.mspt), memoryMB: bucket.memory.max(), cpu: mean(bucket.cpu),
            players: bucket.players, gcPauseMS: gc)
        History.record(sample, paths: paths)
        metricHistory.append(sample)
        if metricHistory.count > 2000 { metricHistory.removeFirst(metricHistory.count - 2000) }
        if let tps = sample.tps, tps < 15, !lagging {
            lagging = true
            recordEvent(.lag, "Lag began", detail: String(format: "%.1f ticks per second", tps))
        } else if let tps = sample.tps, tps >= 18, lagging {
            lagging = false
            recordEvent(.lag, "Lag ended")
        }
        bucket = MetricBucket()
        bucket.started = now
    }

    private func readNewGCPauses() -> Double? {
        let file = GCLog.file(paths)
        guard let handle = try? FileHandle(forReadingFrom: file) else { return nil }
        defer { try? handle.close() }
        let size = (try? handle.seekToEnd()) ?? 0
        if size < gcReadOffset { gcReadOffset = 0 }   // The log rotated.
        try? handle.seek(toOffset: gcReadOffset)
        guard let data = try? handle.readToEnd() else { return nil }
        gcReadOffset = size
        return GCLog.longestPause(in: String(decoding: data, as: UTF8.self))
    }

    public func checkConnection() async throws {
        connectResult = try await ConnectCheck.run(port: serverPort)
    }

    public func clearConnectionResult() { connectResult = nil }

    func tickDisk() {
        guard !isTrialCopy else { return }
        #if DEBUG
        if previewingBanners { return }
        #endif
        var worst: (message: String, critical: Bool)?
        for (url, name) in [(paths.root, "this server"), (Backups.destination(profile), "its backups")] {
            guard let free = FileOps.freeSpace(at: url), let warning = DiskCheck.warning(free: free, name: name) else { continue }
            if worst == nil || (warning.critical && !(worst?.critical ?? false)) { worst = warning }
        }
        let wasWarning = diskWarning
        diskWarning = worst?.message
        if let worst, worst.critical, wasWarning != worst.message { raiseAlert("\(displayName) is nearly out of disk space", worst.message) }
        if let worst, worst.critical, state.isLive {
            let now = Date()
            reportIssue(IssueRecord(
                id: "wrapper:disk-low", ruleID: "wrapper-disk-low", title: "The disk is nearly full", severity: .critical, category: "System",
                explanation: worst.message, steps: ["Free up space on the drive.", "Keep fewer backups, or move them to another drive."],
                action: IssueAction(page: "backups", label: "Open Backups"), sample: worst.message, firstSeen: now, lastSeen: now))
        }
    }
}

// MARK: - Finding plugin sources in one go

public struct SourceProposal: Identifiable, Equatable, Sendable {
    public struct Option: Equatable, Sendable {
        public var suggestion: SourceSuggestion
        public var newest: String?
        /// Its newest release is older than what's installed, so it's probably a different project with a similar name.
        public var looksWrong: Bool
    }
    public var id: String { plugin.key }
    public var plugin: InstalledPlugin
    public var options: [Option]
}

extension SourceProposal.Option {
    /// Observed: name matches for real plugins included a "LumberJack" at 1.0 for one at 5.4.0, and a "Vault" at 1.1 for 1.7.3.
    public static func looksWrong(installed: String, newest: String?) -> Bool {
        guard let newest, let have = LooseVersion(installed), let there = LooseVersion(newest) else { return false }
        return there < have
    }
}

extension ServerController {
    public var pluginsWithoutSource: [InstalledPlugin] { plugins.filter { $0.enabled && $0.descriptor != nil && !record(for: $0).source.isSet } }

    /// Looks for where each unidentified plugin comes from. Changes nothing: names can match the wrong project, so you choose.
    public func proposeSources() async -> [SourceProposal] {
        var out: [SourceProposal] = []
        let mc = profile.software.gameVersion, flavor = profile.software.flavor
        for plugin in pluginsWithoutSource {
            var seen = Set<String>()
            var options: [SourceProposal.Option] = []
            for suggestion in await SourceFinder.suggestions(for: plugin) where seen.insert(suggestion.source.summary).inserted {
                let newest = (try? await PluginSources.check(suggestion.source, mc: mc, flavor: flavor))?.candidate?.version
                options.append(.init(suggestion: suggestion, newest: newest, looksWrong: SourceProposal.Option.looksWrong(installed: plugin.version, newest: newest)))
            }
            // Likely ones first, and among those, any that could actually report a version.
            options.sort { ($0.looksWrong ? 1 : 0, $0.newest == nil ? 1 : 0) < ($1.looksWrong ? 1 : 0, $1.newest == nil ? 1 : 0) }
            out.append(SourceProposal(plugin: plugin, options: options))
        }
        return out
    }

    public func useSource(_ source: PluginSource, for plugin: InstalledPlugin) {
        var updated = record(for: plugin)
        updated.source = source
        setRecord(updated, for: plugin)
    }
}
