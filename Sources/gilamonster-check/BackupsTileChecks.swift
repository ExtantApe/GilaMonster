import AppKit
@testable import GilaMonsterCore
import GilaMonsterUI
import SwiftUI

private func backupFixture(_ index: Int, now: Date) -> BackupRecord {
    var record = BackupRecord(fileName: "backup-\(index)", date: now.addingTimeInterval(Double(-index * 3600)),
                              size: 412_000_000, scope: .everything, trigger: "manual",
                              software: "Paper 26.3", mcVersion: "26.3", serverName: "Test")
    record.warning = "Files could not be read when this backup was made."
    record.mapTilesLeftOut = ["bluemap/web/maps"]
    return record
}

@MainActor func backupsTileChecks() {
    section("Backups tile contents")
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    var snapshot = BackupsTileSnapshot()
    snapshot.config.enabled = false
    var tiles = backupsTiles(snapshot, now: now)
    equal(tiles.latest?.record, nil, "no latest backup")
    equal(tiles.earlier.count, 0, "no earlier backups")
    equal(tiles.kept, 0, "no backups kept")
    equal(tiles.scheduleValue, "Off", "automatic backups off")
    equal(tiles.scheduleDetail, nil, "off has no frequency")
    equal(tiles.backupBlocked, nil, "off still allows manual backups")

    snapshot.records = [backupFixture(1, now: now)]
    tiles = backupsTiles(snapshot, now: now)
    equal(tiles.latest?.record, snapshot.records.first, "latest carries its safety metadata")
    equal(tiles.earlier.count, 0, "latest is shown once")
    equal(tiles.latest?.size, Format.bytes(412_000_000), "actual backup size")
    check(tiles.latest?.relativeTime != tiles.latest?.exactTime, "relative and exact times")

    snapshot.records = (1...100).reversed().map { backupFixture($0, now: now) }
    snapshot.config.enabled = true
    snapshot.config.smart.timing = .interval
    snapshot.config.intervalHours = 4
    tiles = backupsTiles(snapshot, now: now)
    equal(tiles.latest?.record.id, "backup-1", "newest dated backup is latest")
    equal(tiles.earlier.map(\.record.id), (2...100).map { "backup-\($0)" }, "all older backups in descending order")
    equal(tiles.kept, 100, "actual count")
    equal(tiles.scheduleValue, "Auto", "automatic backups on")
    equal(tiles.scheduleDetail, "Every 4 hours", "configured interval")
    snapshot.config.smart.timing = .afterPlay
    equal(backupsTiles(snapshot, now: now).scheduleDetail, "After play", "smart schedule")

    snapshot.canRestore = false
    equal(backupsTiles(snapshot, now: now).restoreBlocked, "Stop the server to restore a backup.",
          "a running server has a visible restore reason")
    snapshot.canRestore = true
    snapshot.backupUnavailable = "Wait until the server has finished starting or stopping."
    equal(backupsTiles(snapshot, now: now).backupBlocked, snapshot.backupUnavailable, "server transition blocks backup")
    snapshot.backupUnavailable = nil
    snapshot.backingUp = true
    tiles = backupsTiles(snapshot, now: now)
    check(tiles.backupBlocked != nil && tiles.restoreBlocked != nil, "backup in progress has both reasons")
    snapshot.paused = "Waiting for another copy to finish."
    equal(backupsTiles(snapshot, now: now).progress, snapshot.paused, "paused backup keeps its wait reason")
    snapshot.driveWarnings = ["Drive is missing", "Drive is near its cap"]
    equal(backupsTiles(snapshot, now: now).driveWarnings, snapshot.driveWarnings, "drive warnings are preserved")
    snapshot.backingUp = false
    snapshot.paused = nil
    snapshot.restoring = true
    tiles = backupsTiles(snapshot, now: now)
    check(tiles.restoreBlocked?.contains("restore") == true && tiles.progress?.contains("Restoring") == true,
          "restore in progress is visible and blocks another restore")

    section("Backups tile content contrast")
    let app = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("GilaMonster")
    func source(_ name: String) -> String {
        (try? String(contentsOf: app.appendingPathComponent(name), encoding: .utf8)) ?? ""
    }
    let page = source("BackupsPage.swift")
    let views = source("BackupsTileViews.swift")
    let shelf = source("UpgradeViews.swift")
    check(page.contains("PlayerTileField(\"Cap (GB)\"") && page.contains(".toggleStyle(TileAwareCheckboxStyle())")
          && page.contains("Callout(tone: .good") && views.contains("Hint(row.exactTime)")
          && page.contains("Fact(label: \"Saved to\"") && shelf.contains("Fact(label: entry.label"),
          "the Backups views use the tile-aware field, toggle, Callout, Hint and Fact")
    let player = source("PlayersTileViews.swift")
    check(player.contains(".foregroundStyle(color(colors.buttonText))")
          && player.contains(".background(color(colors.buttonFill), in: shape)")
          && player.contains(".buttonStyle(tile.buttonStyle)") && views.contains("button.buttonStyle(tile.buttonStyle)"),
          "buttons, the reused field and checkbox use the tile control pairs")

    for mode in Palette.Mode.allCases {
        for flavor in Palette.Flavor.allCases {
            for hue in Palette.TileHue.allCases {
                let colors = Palette.tile(hue, increased: mode.isContrast)
                let content: [(String, TileContentRole)] = [
                    ("Hint", .muted), ("Fact label", .muted), ("Fact value", .text),
                    ("Callout title and detail", .text), ("Callout details button", .control),
                    ("Backup labels", .text), ("Backup buttons, toggles and fields", .control),
                ]
                for (name, role) in content {
                    let pair = role.pair(in: colors)
                    let ratio = Palette.contrast(pair.text.hex(mode, flavor), pair.fill.hex(mode, flavor))
                    check(ratio >= 4.5, "\(mode) \(flavor) \(hue) \(name): \(ratio) >= 4.5")
                }
            }
        }
    }
}

@MainActor func backupsTileReflowChecks() {
    section("Backups tile reflow")
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    var snapshot = BackupsTileSnapshot()
    snapshot.records = [backupFixture(1, now: now), backupFixture(2, now: now)]
    snapshot.driveWarnings = ["The backup drive is missing. Connect it to keep backing up to this drive."]
    snapshot.canRestore = false
    let tiles = backupsTiles(snapshot, now: now)
    for factor in [1.0, 1.5, 2.0] {
        withTilePreviewSettings(flavor: .bold, textFactor: factor) {
            for width in [CGFloat(320), 940] {
                equal(BackupsTileLayoutWidth(width: width, textScale: factor).sideBySide,
                      width == 940 && factor != 2, "Backups columns at \(width) points and \(factor)x")
                let preview = BackupsTilePreview(tiles: tiles)
                    .frame(width: width)
                    .padding(8)
                    .background(Color(nsColor: .windowBackgroundColor))
                guard let image = ImageRenderer(content: preview).cgImage,
                      image.width == Int(width + 16), image.height > 0 else {
                    check(false, "Backups renders at \(width) points and \(factor)x")
                    continue
                }
                let bitmap = NSBitmapImageRep(cgImage: image)
                for x in [7, Int(width) + 8] {
                    // A fractional point height can leave a partially transparent outer pixel in the raster.
                    let verticalRange = 1..<(image.height - 1)
                    let pixels = verticalRange.compactMap { y in
                        bitmap.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB).map {
                            (Int($0.redComponent * 255), Int($0.greenComponent * 255), Int($0.blueComponent * 255))
                        }
                    }
                    check(pixels.count == verticalRange.count && !Overflow.edgeHasContent(pixels),
                          "Backups warning and restore content stay inside the edge at \(width) points and \(factor)x")
                }
            }
        }
    }
}
