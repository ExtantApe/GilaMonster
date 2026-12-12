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
    let locale = Locale(identifier: "en_US")
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(secondsFromGMT: 0)!
    var snapshot = BackupsTileSnapshot()
    snapshot.config.enabled = false
    var tiles = backupsTiles(snapshot, now: now)
    equal(tiles.latest?.record, nil, "no latest backup")
    equal(tiles.restorePoint?.record, nil, "no restore point")
    equal(tiles.earlier.count, 0, "no earlier backups")
    equal(tiles.kept, 0, "no backups kept")
    equal(tiles.scheduleValue, "Off", "automatic backups off")
    equal(tiles.scheduleDetail, nil, "off has no frequency")
    equal(tiles.backupBlocked, nil, "off still allows manual backups")

    snapshot.records = [backupFixture(1, now: now)]
    tiles = backupsTiles(snapshot, now: now, calendar: calendar, locale: locale)
    equal(tiles.latest?.record, snapshot.records.first, "latest carries its safety metadata")
    equal(tiles.earlier.count, 0, "latest is shown once")
    equal(tiles.latest?.size, "412 MB", "actual backup size")
    equal(tiles.latest?.relativeTime, "1 hour ago", "relative time")
    equal(tiles.restorePoint?.record, nil, "routine backup has no restore point")
    for (age, expected) in [(59, "Now"), (60, "1 minute ago"), (3599, "59 minutes ago"),
                            (3600, "1 hour ago"), (86400, "Yesterday"), (172800, "2 days ago")] {
        equal(backupRelativeTime(now.addingTimeInterval(-Double(age)), now: now, calendar: calendar, locale: locale),
              expected, "relative time at \(age) seconds")
    }

    var safety = backupFixture(0, now: now)
    safety.trigger = "before-restore"
    let routine = backupFixture(1, now: now)
    var pinned = backupFixture(2, now: now)
    pinned.pinned = true
    snapshot.records = [pinned, routine, safety]
    tiles = backupsTiles(snapshot, now: now, calendar: calendar, locale: locale)
    equal(tiles.latest?.record, routine, "safety copy does not replace latest routine backup")
    equal(tiles.restorePoint?.record, safety, "newest safety copy has its own tile")
    equal(tiles.earlier.map(\.record), [pinned], "headline and restore point appear once each")
    equal(tiles.kept, 3, "kept includes restore points")
    let rows = [tiles.latest, tiles.restorePoint].compactMap { $0 } + tiles.earlier
    let labels = rows.flatMap { row in BackupRowAction.allCases.map { $0.spokenTitle(for: row) } }
    equal(Set(labels).count, 12, "all actions on three rows have distinct labels")
    for row in rows {
        for action in BackupRowAction.allCases {
            equal(action.spokenTitle(for: row), "\(action.title(for: row)), \(row.exactTime)", "action includes its row time")
        }
        equal(row.accessibilityLabel, "\(row.exactTime), 412 MB", "row identifies time and size")
    }
    equal(tiles.earlier.first.map { BackupRowAction.pin.title(for: $0) }, "Unpin backup", "pinned backup offers Unpin")
    let close = [0, 0, 1].enumerated().map { index, seconds in
        var record = backupFixture(index, now: now)
        record.date = now.addingTimeInterval(Double(seconds))
        return record
    }
    snapshot.records = close
    tiles = backupsTiles(snapshot, now: now, calendar: calendar, locale: locale)
    let closeRows = [tiles.latest].compactMap { $0 } + tiles.earlier
    let closeLabels = closeRows.flatMap { row in BackupRowAction.allCases.map { $0.spokenTitle(for: row) } }
    equal(Set(closeLabels).count, 12, "actions are distinct even for backups made in the same minute")

    var olderSafety = safety
    olderSafety.fileName = "older-safety"
    olderSafety.date = now.addingTimeInterval(-7200)
    snapshot.records = [olderSafety, safety]
    tiles = backupsTiles(snapshot, now: now)
    equal(tiles.latest?.record, nil, "only safety copies leaves latest routine empty")
    equal(tiles.restorePoint?.record, safety, "only safety copy is still shown")
    equal(tiles.earlier.map(\.record), [olderSafety], "older safety copy remains available in Earlier")
    equal(tiles.kept, 2, "both safety copies are counted")

    section("Backup confirmations")
    let restore = BackupRowAction.restore.confirmation(for: routine)
    equal(restore?.title, "Restore this backup?", "restore requires confirmation")
    equal(restore?.action, .restore, "restore dialog runs Restore")
    equal(restore?.button, "Restore", "restore dialog's button is named")
    check(restore?.message.contains("A safety copy of the current state is saved and pinned first.") == true,
          "restore confirmation explains the pinned safety copy")
    check(restore?.message.contains("This backup left out BlueMap's drawn maps, so the maps on the server now are kept, and BlueMap has to draw the map again.") == true,
          "restore confirmation explains how omitted maps are handled")
    var withMaps = routine
    withMaps.mapTilesLeftOut = nil
    check(BackupRowAction.restore.confirmation(for: withMaps)?.message.contains("left out BlueMap") == false,
          "restore confirmation mentions omitted maps only when applicable")
    let delete = BackupRowAction.delete.confirmation(for: routine)
    equal(delete?.title, "Delete this backup?", "delete requires confirmation")
    equal(delete?.action, .delete, "delete dialog runs Delete")
    equal(delete?.button, "Delete", "delete dialog's button is named")
    equal(delete?.message, "backup-1 will be permanently deleted. This can't be undone.", "delete names the backup and consequence")
    check(BackupRowAction.compare.confirmation(for: routine) == nil && BackupRowAction.pin.confirmation(for: routine) == nil,
          "compare and pin do not require confirmation")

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
    let missing = "The backup drive is missing."
    snapshot.backupUnavailable = nil
    snapshot.driveMissing = missing
    equal(backupsTiles(snapshot, now: now).backupBlocked, missing, "missing drive blocks manual backup")
    snapshot.driveMissing = nil
    snapshot.backingUp = true
    tiles = backupsTiles(snapshot, now: now)
    equal(tiles.backupBlocked, "Wait for the backup to finish.", "backing up blocks another backup")
    equal(tiles.restoreBlocked, "Wait for the backup to finish.", "backing up blocks restore")
    snapshot.paused = "Waiting for another copy to finish."
    tiles = backupsTiles(snapshot, now: now)
    equal(tiles.backupBlocked, snapshot.paused, "paused backup shows its wait reason beside Back up now")
    equal(tiles.progress, snapshot.paused, "paused backup shows its wait reason at the top")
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
                    ("Callout details button", .control),
                    ("Backup labels", .text), ("Backup buttons, toggles and fields", .control),
                ]
                func verify(_ name: String, _ foreground: Palette.Swatch, _ background: Palette.Swatch, _ minimum: Double) {
                    let ratio = Palette.contrast(foreground.hex(mode, flavor), background.hex(mode, flavor))
                    check(ratio >= minimum, "\(mode) \(flavor) \(hue) \(name): \(ratio) >= \(minimum)")
                }
                for (name, role) in content {
                    let pair = role.pair(in: colors)
                    verify(name, pair.text, pair.fill, 4.5)
                }
                for tone in Tone.allCases {
                    let pair = TileContentRole.text.pair(in: colors)
                    verify("\(tone) Callout title, icon and detail", pair.text, pair.fill, 4.5)
                    verify("\(tone) Callout border", pair.text, colors.fill, 3)
                }
                verify("BackupFact border", BackupFact.borderRole.pair(in: colors).text, colors.fill, 3)
                verify("BackupTileDivider", BackupTileDivider.lineRole.pair(in: colors).text, colors.fill, 3)
                verify("Progress tint", BackupsTileProgress.tintRole.pair(in: colors).text, colors.fill, 3)
                verify("Control outline", colors.control, colors.fill, 3)
                verify("Focus ring", colors.focusRing, colors.fill, 3)
            }
        }
    }
}

@MainActor func backupsTileReflowChecks() {
    section("Backups tile reflow")
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    var snapshot = BackupsTileSnapshot()
    var safety = backupFixture(0, now: now)
    safety.trigger = "before-restore"
    snapshot.records = [safety, backupFixture(1, now: now), backupFixture(2, now: now)]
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
