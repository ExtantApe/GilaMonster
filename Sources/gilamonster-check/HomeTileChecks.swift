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
    snapshot.consoleLine = String(repeating: "A long console line with a player message. ", count: 4)
    snapshot.consoleCount = 15

    func tiles() -> [HomeTileContent] { homeTiles(snapshot, now: now, calendar: calendar) }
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
    equal(running[2].value, now.formatted(date: .omitted, time: .shortened), "latest backup uses locale time")
    equal(running[3].value, "3", "plugin count includes disabled installs")
    equal(running[4].rows.map(\.label), ["Overworld"], "world names are real")
    equal(running[6].value, "15", "console shows the actual buffer size")
    if CommandLine.arguments.contains("--look") { homeTileReflowChecks(running) }

    for (index, facts) in [
        (0, ["Players online", "Ticks per second", "5 minutes", "15 minutes", "Time per tick",
             "Memory in use", "CPU", "Heap limit", "This Mac"]),
        (1, ["Alex", "10 min", "Riley"]),
        (3, ["Plugins installed", "2 enabled", "Plugin updates", "Example", "Update ready", "Plugins without a source"]),
        (5, ["On this Mac", "localhost:25570", "On your network", "192.0.2.1:25570",
             "Server message", "Welcome", "Software", "Paper", "Java", "25", "Build 42 available"])
    ] {
        for fact in facts {
            check(running[index].summary.contains(fact), "\(running[index].title) preserves \(fact)")
        }
    }

    snapshot.state = .stopped
    snapshot.backups = []
    let stopped = tiles()
    equal(stopped[0].value, "Stopped", "stopped state")
    check(!stopped[0].canStop && !stopped[0].canRestart && stopped[0].meters.isEmpty, "stopped server has no live meters or actions")
    equal(stopped[1].rows.first?.label, "Nobody yet", "stale players stay off Home")
    equal(stopped[2].value, "None yet", "backup empty value")
    equal(stopped[2].days, Array(repeating: 0, count: 7), "no backup days are zero")
    check(!stopped[2].rows.contains { $0.label == "Size" || $0.label == "Next" }, "unknown backup facts are omitted")

    snapshot.state = .starting
    let starting = tiles()[0]
    equal(starting.value, "Starting", "starting state")
    check(starting.canStop && !starting.canRestart, "starting allows Stop only")
    snapshot.state = .running
    snapshot.players = []
    snapshot.worlds = []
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
                let view = HomeTileGrid(contents: contents, navigate: { _ in }, stop: {}, restart: {})
                    .frame(width: CGFloat(width))
                let image = ImageRenderer(content: view).cgImage
                check(image?.width == width && (image?.height ?? 0) > 0, "Home snapshot renders at \(width) points and \(factor)x")
            }
        }
    }
}
