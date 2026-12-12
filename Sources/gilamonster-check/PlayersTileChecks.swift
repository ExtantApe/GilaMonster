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
    equal(running.allowed, [alex], "allowed rows retain the entry for confirmed removal")
    equal(running.nameToAdd, "Riley", "valid names use the old whitespace rule")
    snapshot.running = false
    equal(playersTiles(snapshot).online, [], "stopped server hides stale online names")
    equal(playersTiles(snapshot).allowed, [alex], "offline access remains available")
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
    for mode in Palette.Mode.allCases {
        section("Tile contrast: \(mode.rawValue)")
        equal(Palette.tileEdgeWidth(increased: mode.isContrast), mode.isContrast ? 2 : 1, "tile edge width")
        equal(Palette.tileButtonEdgeWidth(increased: mode.isContrast), mode.isContrast ? 3 : 2, "button outline width")
        for flavor in Palette.Flavor.allCases {
            for hue in Palette.TileHue.allCases {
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
