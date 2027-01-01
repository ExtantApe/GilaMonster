import Foundation
import GilaMonsterCore
import GilaMonsterUI
import SwiftUI

@MainActor func homeTileChecks() {
    section("Home tile snapshots")
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(secondsFromGMT: 0)!
    var snapshot = HomeTileSnapshot(state: .running, heapMB: 4096, macMemoryMB: 16384,
                                    port: 25570, software: "Paper")
    snapshot.networkHost = "192.0.2.1"
    snapshot.serverMessage = "Welcome"
    snapshot.java = "25"
    snapshot.softwareStatus = "Build 42 available"
    snapshot.players = ["Alex", "Riley"]
    snapshot.playerStarts = ["Alex": now.addingTimeInterval(-600)]
    snapshot.tps = (19.8, 19.9, 20)
    snapshot.mspt = 12.5
    snapshot.memoryBytes = 1_073_741_824
    snapshot.cpuPercent = 25
    snapshot.backups = [(now.addingTimeInterval(-8 * 86_400), 512), (now, 1024),
                        (now.addingTimeInterval(-6 * 86_400), 2048), (now.addingTimeInterval(-600), 4096)]
    snapshot.pluginCount = 3
    snapshot.enabledPluginCount = 2
    snapshot.pluginUpdates = ["Example"]
    snapshot.pluginsWithoutSource = 1
    snapshot.worlds = ["Overworld"]
    snapshot.worldCount = 2
    snapshot.consoleCount = 15

    func tiles() -> [HomeTileContent] { homeTiles(snapshot, now: now, calendar: calendar, locale: Locale(identifier: "en_US")) }
    let running = tiles()
    equal(running.map(\.title), ["Server", "Players", "Backups", "Plugins", "Worlds", "Settings", "Console"], "Home reading order")
    equal(running.map(\.destination), [nil, .players, .backups, .plugins, .worlds, .configs, .console], "Home destinations")
    equal(running.map(\.buttonLabel), ["Stop", "See players", "See backups", "See plugins", "See worlds", "See settings", "Open console"], "Home button copy")
    equal(running[0].value, "Running", "running state")
    check(running[0].canStop && running[0].canRestart, "running controls are enabled")
    equal(running[0].meters.map(\.filled), [10, 3], "live meters use TPS and process memory")
    equal(running[1].avatars, ["Alex", "Riley"], "only real player avatars")
    equal(running[1].rows.map(\.value), ["10 min", nil], "only known session durations")
    equal(running[2].days, [1, 0, 0, 0, 0, 0, 2], "seven calendar days in chronological order")
    equal(running[3].value, "3", "plugin count includes disabled installs")
    equal(running[4].rows.map(\.label), ["Overworld"], "world names are real")
    equal(running[6].value, "15", "console shows the actual buffer size")
    if CommandLine.arguments.contains("--look") { homeTileReflowChecks(running) }

    func spoken(_ tile: HomeTileContent) -> [String] {
        HomeTileGrid(contents: [tile], navigate: { _ in }, stop: {}, restart: {}, backUpNow: {})
            .tileView(tile).accessibilityReadingOrder
    }
    for (index, label, value) in [
        (0, "Players online", "2"), (0, "5 minutes", "19.9 TPS"), (0, "15 minutes", "20.0 TPS"),
        (0, "Time per tick", "12.5 ms of 50"), (0, "CPU", "25%"),
        (0, "Heap limit", Format.memory(mb: 4096)), (0, "This Mac", Format.memory(mb: 16384)),
        (1, "Alex", "10 min"), (3, "Enabled", "2"), (3, "Plugin updates", "1"),
        (3, "Plugins without a source", "1"), (5, "On this Mac", "localhost:25570"),
        (5, "On your network", "192.0.2.1:25570"), (5, "Server message", "Welcome"),
        (5, "Software", "Paper"), (5, "Java", "25")
    ] {
        check(running[index].rows.contains { $0.label == label && $0.value == value }, "row pairs \(label) with \(value)")
    }
    equal(running[0].meters.map(\.label), ["Ticks per second", "Memory in use"], "server meter labels")
    equal(running[0].meters.first?.status, .good, "healthy TPS uses the good badge")
    check(running[3].rows.contains { $0.label == "Example" && $0.style == .update }, "plugin update row")
    check(running[5].rows.contains { $0.label == "Build 42 available" && $0.value == nil }, "software update row")
    equal(spoken(running[1]), ["Players", "2 online", "Alex, on for 10 minutes. Riley", "See players"], "player names are spoken once")
    equal(spoken(running[3]), ["Plugins", "3 installed", "Example, Update ready. Enabled, 2. Plugin updates, 1. Plugins without a source, 1", "See plugins"], "installed and enabled counts are spoken separately")
    for index in [0, 4, 5] {
        let tile = running[index]
        let details = spoken(tile)[2]
        for row in tile.rows {
            check(details.contains([row.label, row.value].compactMap { $0 }.joined(separator: ", ")), "spoken row \(row.label)")
        }
        for meter in tile.meters {
            check(details.contains("\(meter.label), \(meter.value)"), "spoken meter \(meter.label)")
        }
    }

    let overview = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("GilaMonster/OverviewPage.swift")
    let source = (try? String(contentsOf: overview, encoding: .utf8)) ?? ""
    let consoleReads = source.split(separator: "\n").filter { $0.contains("server.console") }
    equal(consoleReads.map { $0.trimmingCharacters(in: .whitespaces) },
          ["snapshot.consoleCount = server.console.count"], "Home reads only the console count")
    let console = [
        "<Alex> Meet at the treehouse",
        "Riley[/192.0.2.24:54321] logged in with entity id 42",
        "Saved the game"
    ].enumerated().map { ConsoleLine(id: $0.offset, text: $0.element, level: .info, origin: .server) }
    for count in 0...console.count {
        let buffer = console.prefix(count)
        snapshot.consoleCount = buffer.count
        let tile = tiles()[6]
        var fields = ""
        dump(tile, to: &fields)
        let speech = spoken(tile)
        for line in console {
            check(!fields.contains(line.text) && !speech.joined().contains(line.text), "console tile excludes buffer text")
        }
        let unit = count == 1 ? "line in buffer" : "lines in buffer"
        equal(speech, ["Console", "\(count) \(unit)", count == 0 ? "Empty" : "Buffered", "Open console"], "console speaks only count and state")
    }

    for state in [ServerState.running, .stopped, .starting, .stopping, .crashed(code: 1), .external(pid: 1)] {
        snapshot.state = state
        for backingUp in [false, true] {
            snapshot.isBackingUp = backingUp
            let backup = tiles()[2]
            equal(backup.backUpNow?.label, "Back Up Now", "backup action exists for \(state)")
            equal(backup.backUpNow?.enabled, !backingUp, "backup action depends only on backup progress")
            equal(Array(spoken(backup).suffix(2)), ["See backups", "Back Up Now"], "both backup controls are spoken")
            check(backup.rows.contains { $0.label == BackupSeen.cardNote }, "backup count explains its scope")
        }
    }
    snapshot.state = .running
    snapshot.isBackingUp = false
    for (age, phrase) in [(600.0, "10 minutes ago"), (7200, "2 hours ago"),
                          (86400, "Yesterday"), (5 * 86400, "5 days ago")] {
        let date = now.addingTimeInterval(-age)
        snapshot.backups = [(date, 1024)]
        let backup = tiles()[2]
        equal(backup.value, phrase, "backup headline uses relative time")
        equal(spoken(backup)[1], phrase, "backup headline is spoken verbatim")
        check(backup.rows.contains {
            $0.label == BackupSeen.latestLabel && $0.value == date.formatted(date: .abbreviated, time: .shortened)
        }, "backup row preserves exact date and time")
    }
    for backups in [snapshot.backups, []] {
        snapshot.backups = backups
        for schedule in ["Off", "After play", "Every 24 h"] {
            snapshot.backupSchedule = schedule
            for drill in [nil, (date: now, passed: true), (date: now, passed: false)] {
                snapshot.backupDrill = drill
                check(!tiles()[2].rows.contains { $0.label == "Next" }, "backup rows never include Next")
            }
        }
    }

    snapshot.players = ["Alex", "Riley", "Sam"]
    snapshot.playerStarts = ["Alex": now.addingTimeInterval(-41 * 60),
                             "Riley": now.addingTimeInterval(-135 * 60), "Sam": now]
    let durations = tiles()[1]
    equal(durations.rows.map(\.value), ["41 min", "2 h 15 m", "1 min"], "player durations use the original wording")
    equal(spoken(durations)[2], "Alex, on for 41 minutes. Riley, on for 2 hours 15 minutes. Sam, on for 1 minute", "player durations are spoken in full")

    snapshot.tps = (17.9, 19.9, 20)
    let slow = tiles()[0]
    equal(slow.meters.first?.status, .slow, "slow TPS uses the warning badge")
    equal(slow.meters.first?.value, "Slow · 17.9", "slow TPS shows a word with the reading")
    // The explanations are help tips now, reachable by keyboard and VoiceOver, and the 5 and 15 minute figures show once.
    equal(slow.tips.map { [$0.label, $0.text] }, [["About TPS", "20 is perfect. Below about 18, players start to notice lag."],
                                                  ["About CPU", "100% is one CPU core. Memory includes Java overhead and can exceed the heap limit."]],
          "the TPS and CPU explanations are help tips")
    check(!slow.rows.contains { $0.label.contains("20 is perfect") || $0.label.contains("100% is one CPU core") }, "the explanations are out of the tile's text")
    equal(slow.rows.filter { ($0.value ?? "").hasSuffix("TPS") }.map(\.label), ["5 minutes", "15 minutes"], "the 5 and 15 minute figures show once each")
    check(!slow.summary.contains("Last 5 and 15 minutes"), "the figures aren't repeated in what VoiceOver reads")
    let slowSpeech = spoken(slow)
    equal(Array(slowSpeech.suffix(4)), ["About TPS", "About CPU", "Stop", "Restart"], "the help tips are read after the details and before Stop")
    check(spoken(slow)[2].contains("Slow · 17.9"), "slow TPS is spoken")
    snapshot.macMemoryMB = 0
    check(!tiles()[0].rows.contains { $0.label == "This Mac" } && tiles()[5].meters.isEmpty, "unknown Mac memory is omitted")

    snapshot.state = .stopped
    snapshot.backups = []
    let stopped = tiles()
    equal(stopped[0].value, "Stopped", "stopped state")
    check(!stopped[0].canStop && !stopped[0].canRestart && stopped[0].meters.isEmpty, "stopped server has no live meters or actions")
    check(stopped[0].tips.isEmpty, "a stopped server has no help tips for figures it doesn't show")
    equal(stopped[1].rows.first?.label, "The server isn't running.", "stale players stay off Home")
    equal(stopped[1].rows.first?.style, .empty, "stopped message uses a dashed tile")
    equal(spoken(stopped[1])[2], "The server isn't running.", "stopped message is spoken")
    equal(stopped[2].value, "None yet", "backup empty value")
    equal(stopped[2].days, Array(repeating: 0, count: 7), "no backup days are zero")
    check(!stopped[2].rows.contains { $0.label == "Size" }, "unknown backup size is omitted")
    equal(spoken(stopped[2])[1], "None yet", "empty backup headline is spoken")

    snapshot.state = .starting
    let starting = tiles()[0]
    equal(starting.value, "Starting", "starting state")
    check(starting.canStop && !starting.canRestart, "starting allows Stop only")
    snapshot.state = .running
    snapshot.players = []
    snapshot.worlds = []
    equal(tiles()[4].rows.first?.label, "None load at startup", "existing worlds can all skip startup")
    equal(tiles()[4].value, "0", "no startup worlds are counted")
    equal(tiles()[4].unit, "load at startup", "world headline specifies what is counted")
    snapshot.worldCount = 0
    equal(tiles()[4].rows.first?.label, "No worlds yet", "empty world list")
    snapshot.pluginCount = 0
    snapshot.enabledPluginCount = 0
    snapshot.pluginUpdates = []
    snapshot.tps = nil
    snapshot.memoryBytes = nil
    snapshot.mspt = nil
    equal(tiles()[1].rows.first?.label, "Nobody yet", "running with no players is empty")
    check(tiles()[4].rows.first?.style == .empty && tiles()[3].rows.first?.style == .empty, "empty world and plugin lists are dashed")
    check(tiles()[0].meters.isEmpty, "running before any measurement has no meters")
    snapshot.players = (1...12).map { "Player\($0)" }
    equal(tiles()[1].value, "12", "all online players are counted")
    equal(tiles()[1].avatars.count, 6, "avatars are capped at six")
    snapshot.isLab = true
    check(!tiles()[5].summary.contains("On your network"), "Lab only shows the loopback address")
}

@MainActor private func homeTileReflowChecks(_ contents: [HomeTileContent]) {
    for (factor, columns) in [(1.0, 3), (1.5, 2), (2.0, 1)] {
        equal(TileGridColumns(width: 1080, textScale: factor).count, columns, "Home columns at \(factor)x")
        withTilePreviewSettings(flavor: .bold, textFactor: factor) {
            for width in [360, 1080] {
                let view = HomeTileGrid(contents: contents, navigate: { _ in }, stop: {}, restart: {}, backUpNow: {})
                    .frame(width: CGFloat(width))
                let image = ImageRenderer(content: view).cgImage
                check(image?.width == width && (image?.height ?? 0) > 0, "Home snapshot renders at \(width) points and \(factor)x")
            }
        }
    }
}
