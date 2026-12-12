import Foundation

package struct BackupsTileSnapshot {
    package var records: [BackupRecord] = []
    package var config = BackupConfig()
    package var backingUp = false
    package var restoring = false
    package var canRestore = true
    package var backupUnavailable: String?
    package var driveMissing: String?
    package var restoreUnavailable: String?
    package var paused: String?
    package var driveWarnings: [String] = []

    package init() {}
}

package struct BackupsTiles {
    package struct Row: Identifiable {
        package let record: BackupRecord
        package let relativeTime: String
        package let exactTime: String
        package let spokenTime: String
        package let size: String
        package var id: String { record.id }
        package var accessibilityLabel: String { "\(spokenTime), \(size)" }
    }

    package let latest: Row?
    package let restorePoint: Row?
    package let earlier: [Row]
    package let kept: Int
    package let scheduleValue: String
    package let scheduleDetail: String?
    package let backupBlocked: String?
    package let restoreBlocked: String?
    package let progress: String?
    package let driveWarnings: [String]
}

package func backupRelativeTime(_ date: Date, now: Date, calendar: Calendar = .current,
                                locale: Locale = .current) -> String {
    let formatter = RelativeDateTimeFormatter()
    formatter.locale = locale
    formatter.calendar = calendar
    formatter.dateTimeStyle = .named
    formatter.formattingContext = .beginningOfSentence
    if abs(now.timeIntervalSince(date)) < 60 {
        return formatter.localizedString(from: DateComponents(second: 0))
    }
    return formatter.localizedString(for: date, relativeTo: now)
}

package func backupsTiles(_ snapshot: BackupsTileSnapshot, now: Date = .now,
                          calendar: Calendar = .current, locale: Locale = .current) -> BackupsTiles {
    let exact = Date.FormatStyle(date: .abbreviated, time: .shortened, locale: locale,
                                 calendar: calendar, timeZone: calendar.timeZone)
    let precise = Date.FormatStyle(date: .abbreviated, time: .standard, locale: locale,
                                   calendar: calendar, timeZone: calendar.timeZone)
    let sorted = snapshot.records.sorted { $0.date > $1.date }
    let byMinute = Dictionary(grouping: sorted) { $0.date.formatted(exact) }
    let bySecond = Dictionary(grouping: sorted) { $0.date.formatted(precise) }
    let rows = sorted.map { record in
        let minute = record.date.formatted(exact)
        let second = record.date.formatted(precise)
        let time = (byMinute[minute]?.count ?? 0) > 1 ? second : minute
        let spoken = (bySecond[second]?.count ?? 0) > 1 ? "\(time), \(record.fileName)" : time
        return BackupsTiles.Row(record: record,
                                relativeTime: backupRelativeTime(record.date, now: now, calendar: calendar, locale: locale),
                                exactTime: time, spokenTime: spoken, size: Format.bytes(record.size))
    }

    let scheduleDetail: String?
    if !snapshot.config.enabled {
        scheduleDetail = nil
    } else if snapshot.config.smart.timing == .afterPlay {
        scheduleDetail = "After play"
    } else {
        switch snapshot.config.intervalHours {
        case 1: scheduleDetail = "Every hour"
        case 24: scheduleDetail = "Every day"
        case 168: scheduleDetail = "Every week"
        default: scheduleDetail = "Every \(snapshot.config.intervalHours) hours"
        }
    }

    let progress = snapshot.paused ?? (snapshot.restoring ? "Restoring a backup…" : snapshot.backingUp ? "Backing up…" : nil)
    let activeReason = snapshot.restoring ? "Wait for the restore to finish."
        : snapshot.backingUp ? "Wait for the backup to finish." : nil
    let latest = rows.first { $0.record.trigger != "before-restore" }
    let restorePoint = rows.first.flatMap { $0.record.trigger == "before-restore" ? $0 : nil }
    return BackupsTiles(latest: latest, restorePoint: restorePoint,
                        earlier: rows.filter { $0.id != latest?.id && $0.id != restorePoint?.id }, kept: rows.count,
                        scheduleValue: snapshot.config.enabled ? "Auto" : "Off", scheduleDetail: scheduleDetail,
                        backupBlocked: snapshot.paused ?? activeReason ?? snapshot.backupUnavailable ?? snapshot.driveMissing,
                        restoreBlocked: snapshot.paused ?? activeReason ?? snapshot.restoreUnavailable
                            ?? (snapshot.canRestore ? nil : "Stop the server to restore a backup."),
                        progress: progress, driveWarnings: snapshot.driveWarnings)
}

package enum BackupRowAction: CaseIterable {
    case restore, compare, pin, delete

    package func title(for row: BackupsTiles.Row) -> String {
        switch self {
        case .restore: "Restore backup"
        case .compare: "Compare backup"
        case .pin: row.record.pinned ? "Unpin backup" : "Pin backup"
        case .delete: "Delete backup"
        }
    }

    package func spokenTitle(for row: BackupsTiles.Row) -> String {
        "\(title(for: row)), \(row.spokenTime)"
    }

    package struct Confirmation {
        package let action: BackupRowAction
        package let record: BackupRecord
        package let title: String
        package let button: String
        package let message: String
    }

    package func confirmation(for record: BackupRecord) -> Confirmation? {
        switch self {
        case .restore:
            let scope = record.scope == .everything
                ? "The whole server returns to this state, and anything added since is removed."
                : "The items in this backup replace the current ones."
            let maps = record.mapTilesLeftOut == nil ? "" : " This backup left out BlueMap's drawn maps, so the maps on the server now are kept, and BlueMap has to draw the map again."
            return Confirmation(action: self, record: record, title: "Restore this backup?", button: "Restore",
                                message: "\(scope) A safety copy of the current state is saved and pinned first.\(maps)\n\nMade \(record.date.formatted()) on \(record.software).")
        case .delete:
            return Confirmation(action: self, record: record, title: "Delete this backup?", button: "Delete",
                                message: "\(record.fileName) will be permanently deleted. This can't be undone.")
        case .compare, .pin:
            return nil
        }
    }
}
