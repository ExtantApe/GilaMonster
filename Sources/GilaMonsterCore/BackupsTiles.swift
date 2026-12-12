import Foundation

package struct BackupsTileSnapshot {
    package var records: [BackupRecord] = []
    package var config = BackupConfig()
    package var backingUp = false
    package var restoring = false
    package var canRestore = true
    package var backupUnavailable: String?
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
        package let size: String
        package var id: String { record.id }
    }

    package let latest: Row?
    package let earlier: [Row]
    package let kept: Int
    package let scheduleValue: String
    package let scheduleDetail: String?
    package let backupBlocked: String?
    package let restoreBlocked: String?
    package let progress: String?
    package let driveWarnings: [String]
}

package func backupsTiles(_ snapshot: BackupsTileSnapshot, now: Date = .now,
                          calendar: Calendar = .current, locale: Locale = .current) -> BackupsTiles {
    let formatter = RelativeDateTimeFormatter()
    formatter.locale = locale
    formatter.calendar = calendar
    formatter.dateTimeStyle = .named
    formatter.formattingContext = .beginningOfSentence
    let exact = Date.FormatStyle(date: .abbreviated, time: .shortened, locale: locale,
                                 calendar: calendar, timeZone: calendar.timeZone)
    let rows = snapshot.records.sorted { $0.date > $1.date }.map { record in
        BackupsTiles.Row(record: record, relativeTime: formatter.localizedString(for: record.date, relativeTo: now),
                         exactTime: record.date.formatted(exact), size: Format.bytes(record.size))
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
    return BackupsTiles(latest: rows.first, earlier: Array(rows.dropFirst()), kept: rows.count,
                        scheduleValue: snapshot.config.enabled ? "Auto" : "Off", scheduleDetail: scheduleDetail,
                        backupBlocked: activeReason ?? snapshot.paused ?? snapshot.backupUnavailable,
                        restoreBlocked: activeReason ?? snapshot.paused ?? snapshot.restoreUnavailable
                            ?? (snapshot.canRestore ? nil : "Stop the server to restore a backup."),
                        progress: progress, driveWarnings: snapshot.driveWarnings)
}
