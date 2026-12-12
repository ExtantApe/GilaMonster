import AppKit
import GilaMonsterCore
import GilaMonsterUI
import SwiftUI

@MainActor func playersTileChecks() {
    section("Players tile contents")
    let long = String(repeating: "LongName", count: 8)
    let alex = AllowlistEntry(uuid: "alex-id", name: "Alex")
    var snapshot = PlayersTileSnapshot(running: true, online: ["Alex", long],
                                       secondsOnline: ["Alex": 2460], allowed: [alex], typed: " Riley ")
    let running = playersTiles(snapshot)
    equal(running.online.map(\.name), ["Alex", long], "online names preserve full names")
    equal(running.online.first?.spokenLabel, "Alex, on for 41 minutes", "duration is spoken with units")
    equal(running.online.last?.spokenLabel, "\(long), online", "missing timing does not invent a start")
    check(!PlayerTileActions.canRemove(.running, confirmed: false), "Remove requires confirmation")
    check(PlayerTileActions.canRemove(.running, confirmed: true), "confirmed removal can run")
    check(PlayerTileActions.removeEnabled(.stopped), "Remove stays enabled when stopped")
    for state in [ServerState.starting, .stopping] {
        check(!PlayerTileActions.canRemove(state, confirmed: true), "Remove is disabled during a transition")
    }
    equal(PlayerTileActions.lookupTitle(looking: false), "Look up player", "lookup has its own title")
    equal(PlayerTileActions.addTitle(name: "Alex", working: false, warnings: []), "Add player Alex", "Add names the account")
    equal(PlayerTileActions.addTitle(name: "Alex", working: true, warnings: ["Group conflict"]), "Adding player", "working title takes priority")
    equal(PlayerTileActions.addTitle(name: "Alex", working: false, warnings: ["Group conflict"]), "Add anyway Alex. Group conflict", "override names the account and warning")
    equal(running.nameToAdd, "Riley", "valid names use the old whitespace rule")
    snapshot.running = false
    equal(playersTiles(snapshot).online, [], "stopped server hides stale online names")
    snapshot.running = true
    snapshot.online = []
    snapshot.allowed = []
    equal(playersTiles(snapshot).online, [], "running server can have nobody online")
    equal(playersTiles(snapshot).allowed, [], "allowlist can be empty")
    snapshot.online = Set((0..<100).map { "Player\($0)" })
    equal(playersTiles(snapshot).online.count, 100, "large rosters retain every name")
    snapshot.allowed = [alex]
    for name in ["", "Alex!", " alex ", "abcdefghijklmnopq"] {
        snapshot.typed = name
        equal(playersTiles(snapshot).nameToAdd, nil, "invalid or duplicate name is ineligible")
    }
}

@MainActor func increasedTileContrastChecks() {
    let app = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .deletingLastPathComponent().appendingPathComponent("GilaMonster")
    func source(_ file: String) -> String {
        (try? String(contentsOf: app.appendingPathComponent(file), encoding: .utf8)) ?? ""
    }
    let theme = source("Theme.swift")
    let sheriff = source("SheriffViews.swift")
    let allowlist = source("AllowlistPage.swift")
    let tile = source("TileView.swift")
    check(tile.contains(#".environment(\.tileContentColors, TileContentColors(tokens: colors"#),
          "the tile provides the same colors used to paint its fill")
    check(theme.contains("Text(text).type(.body).foregroundStyle(tile?.text(.muted) ?? Theme.muted)")
          && theme.contains("Text(label).type(.label()).foregroundStyle(tile?.text(.muted) ?? Theme.muted)")
          && theme.contains("Text(value).type(.value(value)).foregroundStyle(tile?.text(.text) ?? Theme.ink)"),
          "Hint and Fact use the computed tile pairs")
    check(theme.contains("Text(text.title).type(.label(.semibold)).foregroundStyle(tile?.text(.text) ?? Theme.ink)")
          && theme.contains(".background(tile?.fill(.text) ?? tone.wash"),
          "callout content uses its tile text and fill")
    check(sheriff.contains("Fact(label: \"On the allowlist\"") && sheriff.contains("Hint(\"Goes through Sheriff")
          && sheriff.contains("Button(title, action: apply).buttonStyle(tile.buttonStyle)")
          && sheriff.contains(".toggleStyle(TileAwareCheckboxStyle())")
          && allowlist.contains("SheriffApproval(server:") && allowlist.contains("Hint(\"Sheriff looks after")
          && allowlist.contains("Hint(\"No groups can be chosen") && allowlist.contains("Callout(tone: .warning, title: $0)"),
          "the Add tile routes found accounts, hints and warnings through the checked views")
    check(tile.contains("lineWidth: Palette.tileEdgeWidth(increased:")
          && tile.contains("lineWidth: Palette.tileButtonEdgeWidth(increased:")
          && source("PlayersTileViews.swift").contains("lineWidth: Palette.tileButtonEdgeWidth(increased:"),
          "surfaces, controls and fields use the shared outline widths")
    for mode in Palette.Mode.allCases {
        section("Tile contrast: \(mode.rawValue)")
        equal(Palette.tileEdgeWidth(increased: mode.isContrast), mode.isContrast ? 2 : 1, "tile edge width")
        equal(Palette.tileButtonEdgeWidth(increased: mode.isContrast), mode.isContrast ? 3 : 2, "control outline width")
        for flavor in Palette.Flavor.allCases {
            for hue in Palette.TileHue.allCases {
                let colors = Palette.tile(hue, increased: mode.isContrast)
                let contents: [(String, TileContentRole)] = [
                    ("Sheriff approval fact label", .muted), ("Sheriff approval fact value", .text),
                    ("Sheriff approval profile and question headings", .text),
                    ("Sheriff approval checkboxes and actions", .control),
                    ("Sheriff hint", .muted), ("LuckPerms groups hint", .muted),
                    ("LuckPerms group checkboxes", .control),
                    ("Warning title and detail", .text), ("Warning disclosure", .control),
                ]
                for (label, role) in contents {
                    let pair = role.pair(in: colors)
                    let ratio = Palette.contrast(pair.text.hex(mode, flavor), pair.fill.hex(mode, flavor))
                    check(ratio >= 4.5, "\(flavor) \(hue) \(label): \(ratio) >= 4.5")
                }
                for pair in Palette.tileChecks(hue, mode, flavor) {
                    let minimum = pair.use.minimum(mode)
                    check(pair.ratio >= minimum, "\(flavor) \(hue) \(pair.label): \(pair.ratio) >= \(minimum)")
                }
            }
        }
    }
}

@MainActor func playersTileReflowChecks() {
    section("Players tile reflow")
    let long = String(repeating: "LongName", count: 8)
    for factor in [1.0, 1.5, 2.0] {
        withTilePreviewSettings(flavor: .bold, textFactor: factor) {
            for width in [CGFloat(320), 940] {
                let columns = TileGridColumns(width: width, textScale: factor, maximum: 2)
                equal(columns.count, width == 320 || factor == 2 ? 1 : 2, "Players columns at \(width) points and \(factor)x")
                let preview = PlayersTileLayout {
                    PlayerOnlineTile(rows: [.init(name: long, minutes: 41)], select: { _ in {} })
                    PlayerAllowedTile {
                        PlayerAllowedRow(name: long, canRemove: true, remove: {}) { EmptyView() }
                    }
                } add: {
                    PlayerAddTile(typed: .constant("Alex"), looking: false, canAdd: true, add: {}) { EmptyView() }
                }
                .frame(width: width)
                .padding(8)
                .background(Color(nsColor: .windowBackgroundColor))
                guard let image = ImageRenderer(content: preview).cgImage,
                      image.width == Int(width + 16), image.height > 0 else {
                    check(false, "Players renders at \(width) points and \(factor)x")
                    continue
                }
                let bitmap = NSBitmapImageRep(cgImage: image)
                for x in [7, Int(width) + 8] {
                    let pixels = (0..<image.height).compactMap { y in
                        bitmap.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB).map {
                            (Int($0.redComponent * 255), Int($0.greenComponent * 255), Int($0.blueComponent * 255))
                        }
                    }
                    check(pixels.count == image.height && !Overflow.edgeHasContent(pixels),
                          "Players content stays inside the edge at \(width) points and \(factor)x")
                }
            }
        }
    }
}
