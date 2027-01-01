import Foundation

package struct HomeTileSnapshot {
    package var state: ServerState
    package var heapMB: Int
    package var macMemoryMB: Int
    package var port: Int
    package var software: String
    package var isLab = false
    package var networkHost: String?
    package var serverMessage: String?
    package var java: String?
    package var softwareStatus: String?
    package var startedAt: Date?
    package var players: [String] = []
    package var playerStarts: [String: Date] = [:]
    package var tps: (one: Double, five: Double, fifteen: Double)?
    package var mspt: Double?
    package var memoryBytes: Int64?
    package var cpuPercent: Double?
    package var backups: [(date: Date, size: Int64)] = []
    package var backupSchedule = "Off"
    package var backupDrill: (date: Date, passed: Bool)?
    package var isBackingUp = false
    package var pluginCount = 0
    package var enabledPluginCount = 0
    package var pluginUpdates: [String] = []
    package var pluginsWithoutSource = 0
    package var worlds: [String] = []
    package var worldCount = 0
    package var consoleCount = 0

    package init(state: ServerState, heapMB: Int, macMemoryMB: Int, port: Int, software: String) {
        self.state = state
        self.heapMB = heapMB
        self.macMemoryMB = macMemoryMB
        self.port = port
        self.software = software
    }
}

package struct HomeTileContent {
    package enum Destination: Hashable { case players, backups, plugins, worlds, configs, console }

    package struct Row {
        package enum Style { case normal, empty, update }
        package let label: String
        package let value: String?
        package let style: Style
        let spokenValue: String?

        init(_ label: String, _ value: String? = nil, style: Style = .normal, spokenValue: String? = nil) {
            self.label = label
            self.value = value
            self.style = style
            self.spokenValue = spokenValue ?? value
        }
    }

    package struct Meter {
        package enum Status { case good, slow }

        package let label: String
        package let value: String
        package let filled: Int
        package let total = 10
        package let status: Status?

        init(_ label: String, _ value: String, fraction: Double, status: Status? = nil) {
            self.label = label
            self.value = value
            self.status = status
            filled = fraction.isFinite ? Int((min(1, max(0, fraction)) * 10).rounded(.toNearestOrAwayFromZero)) : 0
        }
    }

    package struct Action {
        package let label: String
        package let icon: String
        package let enabled: Bool
    }

    /// An explanation kept out of the tile's text, behind a help button that the keyboard and VoiceOver reach.
    package struct Tip: Equatable {
        package let label: String
        package let text: String
    }

    package let title: String
    package let value: String
    package var unit: String?
    package let buttonLabel: String
    package var destination: Destination?
    package var rows: [Row] = []
    package var meters: [Meter] = []
    package var tips: [Tip] = []
    package var avatars: [String] = []
    package var days: [Int] = []
    package var canStop = false
    package var canRestart = false
    package var backUpNow: Action?

    package var summary: String {
        let facts = rows.map { [$0.label, $0.spokenValue, $0.style == .update ? "Update ready" : nil].compactMap { $0 }.joined(separator: ", ") }
        return (meters.map { "\($0.label), \($0.value)" } + facts).joined(separator: ". ")
    }
}

package func homeTiles(_ s: HomeTileSnapshot, now: Date, calendar: Calendar = .current,
                       locale: Locale = .current) -> [HomeTileContent] {
    typealias Row = HomeTileContent.Row
    let running = s.state == .running
    let players = running ? s.players.sorted() : []
    let shownPlayers = Array(players.prefix(6))
    let heap = Format.memory(mb: s.heapMB)
    var server = HomeTileContent(title: "Server", value: s.state.title, buttonLabel: "Stop",
                                 canStop: running || s.state == .starting, canRestart: running)
    server.rows = [Row("Players online", String(players.count)), Row("Heap limit", heap)]
    if s.macMemoryMB > 0 { server.rows.append(Row("This Mac", Format.memory(mb: s.macMemoryMB))) }
    if s.state.isLive, let start = s.startedAt, start <= now {
        server.rows.insert(Row("Uptime", Duration.seconds(now.timeIntervalSince(start)).formatted(.units(allowed: [.days, .hours, .minutes, .seconds], width: .abbreviated, maximumUnitCount: 2))), at: 0)
    }
    if running, let tps = s.tps {
        let healthy = tps.one >= 18
        let five = decimal(tps.five, locale: locale)
        let fifteen = decimal(tps.fifteen, locale: locale)
        server.meters.append(.init("Ticks per second", "\(healthy ? "Good" : "Slow") · \(decimal(tps.one, locale: locale))",
                                   fraction: tps.one / 20, status: healthy ? .good : .slow))
        server.rows.append(Row("5 minutes", "\(five) TPS"))
        server.rows.append(Row("15 minutes", "\(fifteen) TPS"))
        server.tips.append(.init(label: "About TPS", text: "20 is perfect. Below about 18, players start to notice lag."))
    }
    if running, let mspt = s.mspt { server.rows.append(Row("Time per tick", "\(decimal(mspt, locale: locale)) ms of 50")) }
    if running, let bytes = s.memoryBytes {
        let used = Format.bytes(bytes)
        if s.heapMB > 0 {
            server.meters.append(.init("Memory in use", "\(used) of \(heap)", fraction: Double(bytes) / (Double(s.heapMB) * 1_048_576)))
        } else {
            server.rows.append(Row("Memory in use", used))
        }
        if let cpu = s.cpuPercent { server.rows.append(Row("CPU", "\(Int(cpu))%")) }
        server.tips.append(.init(label: "About CPU", text: "100% is one CPU core. Memory includes Java overhead and can exceed the heap limit."))
    } else {
        server.rows.append(Row("Live figures appear while the server runs."))
    }

    var playerRows = shownPlayers.map { name in
        guard let start = s.playerStarts[name], start <= now else { return Row(name) }
        let minutes = max(1, Int(now.timeIntervalSince(start) / 60))
        let hours = minutes / 60
        let remainder = minutes % 60
        if hours == 0 {
            return Row(name, "\(minutes) min", spokenValue: "on for \(minutes) \(minutes == 1 ? "minute" : "minutes")")
        }
        let spokenHours = "\(hours) \(hours == 1 ? "hour" : "hours")"
        let spokenMinutes = remainder == 0 ? "" : " \(remainder) \(remainder == 1 ? "minute" : "minutes")"
        return Row(name, "\(hours) h \(remainder) m", spokenValue: "on for \(spokenHours)\(spokenMinutes)")
    }
    if players.isEmpty {
        playerRows = [Row(running ? "Nobody yet" : "The server isn't running.", style: .empty)]
    }
    if players.count > shownPlayers.count { playerRows.append(Row("And \(players.count - shownPlayers.count) more")) }
    let playerTile = HomeTileContent(title: "Players", value: String(players.count), unit: "online",
                                     buttonLabel: "See players", destination: .players, rows: playerRows, avatars: shownPlayers)

    let today = calendar.startOfDay(for: now)
    let counts = Dictionary(grouping: s.backups.filter { $0.date <= now }) { calendar.startOfDay(for: $0.date) }
    let days = (-6...0).map { offset in
        calendar.date(byAdding: .day, value: offset, to: today).map { counts[$0]?.count ?? 0 } ?? 0
    }
    let latest = s.backups.max { $0.date < $1.date }
    var backupRows = latest.map { [Row("Size", Format.bytes($0.size)),
                                   Row(BackupSeen.latestLabel, $0.date.formatted(date: .abbreviated, time: .shortened))] }
        ?? [Row("No backups yet", style: .empty)]
    backupRows += [Row("Kept", String(s.backups.count)), Row("Automatic", s.backupSchedule)]
    if let drill = s.backupDrill {
        backupRows.append(drill.passed ? Row("Last proven", backupAge(drill.date, now: now, calendar: calendar, locale: locale))
                                       : Row("Last drill", "Failed"))
    }
    backupRows.append(Row(BackupSeen.cardNote))
    let backupValue = latest.map { backupAge($0.date, now: now, calendar: calendar, locale: locale) } ?? "None yet"
    let backupTile = HomeTileContent(title: "Backups", value: backupValue, buttonLabel: "See backups",
                                    destination: .backups, rows: backupRows, days: days,
                                    backUpNow: .init(label: "Back Up Now", icon: "plus", enabled: !s.isBackingUp))

    var pluginRows = s.pluginUpdates.prefix(4).map { Row($0, style: .update) }
    if s.pluginCount == 0 { pluginRows.append(Row("No plugins yet", style: .empty)) }
    pluginRows += [Row("Enabled", String(s.enabledPluginCount)), Row("Plugin updates", String(s.pluginUpdates.count)),
                   Row("Plugins without a source", String(s.pluginsWithoutSource))]
    let pluginTile = HomeTileContent(title: "Plugins", value: String(s.pluginCount), unit: "installed",
                                    buttonLabel: "See plugins", destination: .plugins, rows: pluginRows)
    var worldRows = s.worlds.prefix(6).map { Row($0) }
    if s.worlds.isEmpty {
        worldRows.append(Row(s.worldCount == 0 ? "No worlds yet" : "None load at startup", style: .empty))
    }
    if s.worlds.count > 6 { worldRows.append(Row("And \(s.worlds.count - 6) more")) }
    let worldTile = HomeTileContent(title: "Worlds", value: String(s.worlds.count), unit: "load at startup",
                                   buttonLabel: "See worlds", destination: .worlds, rows: worldRows)

    func address(_ host: String) -> String { s.port == 25565 ? host : "\(host):\(s.port)" }
    var settingsRows = [Row("On this Mac", address("localhost")), Row("Server message", s.serverMessage ?? "Not set"),
                        Row("Software", s.software)]
    if !s.isLab, let network = s.networkHost { settingsRows.insert(Row("On your network", address(network)), at: 1) }
    if let java = s.java { settingsRows.append(Row("Java", java)) }
    if let status = s.softwareStatus { settingsRows.append(Row(status)) }
    var settings = HomeTileContent(title: "Settings", value: heap, unit: "heap limit", buttonLabel: "See settings",
                                   destination: .configs, rows: settingsRows)
    if s.macMemoryMB > 0 {
        settings.meters.append(.init("Heap limit", "\(heap) of \(Format.memory(mb: s.macMemoryMB)) on this Mac",
                                     fraction: Double(s.heapMB) / Double(s.macMemoryMB)))
    }
    let console = HomeTileContent(title: "Console", value: String(s.consoleCount),
                                  unit: s.consoleCount == 1 ? "line in buffer" : "lines in buffer",
                                  buttonLabel: "Open console", destination: .console,
                                  rows: [s.consoleCount == 0 ? Row("Empty", style: .empty) : Row("Buffered")])
    return [server, playerTile, backupTile, pluginTile, worldTile, settings, console]
}

private func backupAge(_ date: Date, now: Date, calendar: Calendar, locale: Locale) -> String {
    let formatter = RelativeDateTimeFormatter()
    formatter.locale = locale
    formatter.calendar = calendar
    formatter.dateTimeStyle = .named
    formatter.formattingContext = .beginningOfSentence
    return formatter.localizedString(for: date, relativeTo: now)
}

private func decimal(_ value: Double, locale: Locale) -> String {
    value.formatted(.number.precision(.fractionLength(1)).locale(locale))
}
