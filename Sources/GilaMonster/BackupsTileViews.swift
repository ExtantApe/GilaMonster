import GilaMonsterCore
import SwiftUI

struct BackupOptionMenu<Value: Hashable>: View {
    let title: String
    @Binding var selection: Value
    let choices: [(Value, String)]
    var blocked: String?
    @Environment(\.tileContentColors) private var tile
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).type(.label())
            Menu {
                ForEach(choices, id: \.0) { choice in
                    Button {
                        selection = choice.0
                    } label: {
                        if selection == choice.0 {
                            Label(choice.1, systemImage: "checkmark")
                        } else {
                            Text(choice.1)
                        }
                    }
                }
            } label: {
                HStack {
                    Text(choices.first { $0.0 == selection }?.1 ?? String(describing: selection))
                        .fixedSize(horizontal: false, vertical: true)
                    Image(systemName: "chevron.up.chevron.down").accessibilityHidden(true)
                }
                .type(.tileHeading(16))
                .foregroundStyle(tile?.text(.control) ?? Theme.ink)
                .padding(.horizontal, 12 * Theme.textFactor)
                .frame(minHeight: TileButtonStyle.minimumHeight(textScale: Theme.textFactor))
                .background(tile?.fill(.control) ?? Theme.raised, in: shape)
                .overlay {
                    if let tile {
                        shape.strokeBorder(tile.color(tile.tokens.control), style: StrokeStyle(
                            lineWidth: Palette.tileButtonEdgeWidth(increased: tile.contrast == .increased),
                            dash: blocked == nil ? [] : [4, 3]
                        ))
                        .allowsHitTesting(false)
                        if focused {
                            shape.strokeBorder(tile.color(tile.tokens.focusRing), lineWidth: TileButtonStyle.focusRingWidth)
                                .padding(-4).allowsHitTesting(false)
                        }
                    }
                }
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize(horizontal: false, vertical: true)
            .focused($focused)
            .disabled(blocked != nil)
            .accessibilityLabel(title)
            .accessibilityValue(choices.first { $0.0 == selection }?.1 ?? String(describing: selection))
            if let blocked { Hint(blocked) }
        }
    }

    private var shape: RoundedRectangle { RoundedRectangle(cornerRadius: 10 * Theme.textFactor) }
}

struct BackupTileStepper: View {
    let title: String
    @Binding var value: Int
    let range: ClosedRange<Int>
    let step: Int

    init(_ title: String, value: Binding<Int>, in range: ClosedRange<Int>, step: Int = 1) {
        self.title = title
        _value = value
        self.range = range
        self.step = step
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).fixedSize(horizontal: false, vertical: true)
            BackupActions {
                BackupTileButton("Decrease", icon: "minus",
                                 blocked: value <= range.lowerBound ? "At minimum." : nil) {
                    value = max(range.lowerBound, value - step)
                }
                .accessibilityLabel("Decrease: \(title)")
                BackupTileButton("Increase", icon: "plus",
                                 blocked: value >= range.upperBound ? "At maximum." : nil) {
                    value = min(range.upperBound, value + step)
                }
                .accessibilityLabel("Increase: \(title)")
            }
        }
        .accessibilityRepresentation {
            Stepper(title, value: $value, in: range, step: step)
        }
    }
}

package struct BackupsTileLayoutWidth {
    package let sideBySide: Bool

    package init(width: CGFloat, textScale: CGFloat) {
        sideBySide = width >= 616 * textScale
    }
}

struct BackupsTilePair: Layout {
    private var gap: CGFloat { 16 * Theme.textFactor }

    private func proposals(_ width: CGFloat) -> [ProposedViewSize] {
        let beside = BackupsTileLayoutWidth(width: width, textScale: Theme.textFactor).sideBySide
        let wide = beside ? (width - gap) * 0.62 : width
        return [.init(width: wide, height: nil), .init(width: beside ? width - gap - wide : width, height: nil)]
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width.flatMap { $0.isFinite ? $0 : nil } ?? 940
        let sizes = zip(subviews, proposals(width)).map { $0.sizeThatFits($1) }
        let beside = BackupsTileLayoutWidth(width: width, textScale: Theme.textFactor).sideBySide
        let height = beside ? sizes.map(\.height).max() ?? 0 : sizes.reduce(gap) { $0 + $1.height }
        return CGSize(width: width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let sizes = proposals(bounds.width)
        let beside = BackupsTileLayoutWidth(width: bounds.width, textScale: Theme.textFactor).sideBySide
        var point = bounds.origin
        for (subview, size) in zip(subviews, sizes) {
            subview.place(at: point, anchor: .topLeading,
                          proposal: .init(width: size.width, height: beside ? bounds.height : nil))
            if beside {
                point.x += (size.width ?? 0) + gap
            } else {
                point.y += subview.sizeThatFits(size).height + gap
            }
        }
    }
}

struct BackupsMessage: View {
    let text: String

    var body: some View {
        Callout(tone: .warning, title: text, announces: false, spokenAsOne: true)
    }
}

package struct BackupTileDivider: View {
    package static let lineRole: TileContentRole = .muted
    @Environment(\.tileContentColors) private var tile

    package var body: some View {
        Rectangle()
            .fill(tile?.text(Self.lineRole) ?? Theme.muted)
            .frame(height: 1)
            .accessibilityHidden(true)
    }
}

package struct BackupsTileProgress: ViewModifier {
    package static let tintRole: TileContentRole = .text
    @Environment(\.tileContentColors) private var tile

    package func body(content: Content) -> some View {
        content.tint(tile?.text(Self.tintRole) ?? Theme.accent)
    }
}

struct BackupDrillProgress: View {
    var body: some View {
        ProgressView().controlSize(.small)
            .modifier(BackupsTileProgress())
            .accessibilityLabel("Testing the backup")
    }
}

struct BackupTileButton: View {
    let title: String
    let icon: String?
    let navigates: Bool
    let blocked: String?
    let spokenTitle: String?
    let action: () -> Void
    @Environment(\.tileContentColors) private var tile

    init(_ title: String, icon: String? = nil, navigates: Bool = false, blocked: String? = nil, spokenTitle: String? = nil,
         action: @escaping () -> Void) {
        self.title = title
        self.icon = icon
        self.navigates = navigates
        self.blocked = blocked
        self.spokenTitle = spokenTitle
        self.action = action
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let tile {
                button.buttonStyle(tile.buttonStyle)
            } else {
                button.buttonStyle(.themed)
            }
            if let blocked { Hint(blocked) }
        }
    }

    private var button: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                if let icon { Image(systemName: icon).accessibilityHidden(true) }
                Text(title).fixedSize(horizontal: false, vertical: true)
                if navigates { Image(systemName: "chevron.right").accessibilityHidden(true) }
            }
        }
        .disabled(blocked != nil)
        .accessibilityLabel(spokenTitle ?? title)
        .accessibilityHint(blocked ?? "")
    }
}

/// The same actions can fit in one line or stack, with each title free to wrap in the narrow layout.
struct BackupActions<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .top, spacing: 8) { content }.fixedSize(horizontal: true, vertical: false)
            VStack(alignment: .leading, spacing: 8) { content }
        }
    }
}

package struct BackupFact: View {
    package static let borderRole: TileContentRole = .muted
    let label: String
    let value: String
    @Environment(\.tileContentColors) private var tile

    package var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label).type(.label()).foregroundStyle(tile?.text(.muted) ?? Theme.muted)
            Text(value).type(.value(value)).fixedSize(horizontal: false, vertical: true)
        }
        .padding(8 * Theme.textFactor)
        .overlay {
            RoundedRectangle(cornerRadius: 8).strokeBorder(tile?.text(Self.borderRole) ?? Theme.muted)
                .allowsHitTesting(false)
        }
        .accessibilityElement(children: .combine)
    }
}

struct LatestBackupTile<Actions: View>: View {
    let tiles: BackupsTiles
    let backup: () -> Void
    @ViewBuilder var actions: (BackupsTiles.Row) -> Actions

    var body: some View {
        TileSurface(hue: .teal, icon: "archivebox", title: "Latest", headingTrait: false, fillsHeight: true) {
            if let latest = tiles.latest {
                VStack(alignment: .leading, spacing: 10) {
                    TimelineView(.everyMinute) { context in
                        BackupRowTime(row: latest, prominent: true,
                                      relativeTime: backupRelativeTime(latest.record.date, now: context.date))
                    }
                    BackupFact(label: "Size", value: latest.size)
                        .accessibilityHidden(true)
                    BackupRecordDetails(row: latest)
                    actions(latest)
                }
                .accessibilityElement(children: .contain)
                .accessibilityLabel(latest.accessibilityLabel)
            } else {
                Text(tiles.kept == 0 ? "No backups yet" : "No routine backups yet").type(.tileHeading())
            }
            BackupFact(label: "Kept (including restore points)", value: String(tiles.kept))
            BackupTileButton("Back up now", icon: "plus", blocked: tiles.backupBlocked, action: backup)
            if let point = tiles.restorePoint {
                BackupRestorePoint(row: point) { actions(point) }
            }
        }
    }
}

private struct BackupRestorePoint<Actions: View>: View {
    let row: BackupsTiles.Row
    @ViewBuilder var actions: Actions
    @Environment(\.tileContentColors) private var tile

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Restore point").type(.tileHeading())
                .accessibilityHidden(true)
            BackupRowTime(row: row)
            BackupRecordDetails(row: row)
            actions
        }
        .padding(12 * Theme.textFactor)
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay {
            RoundedRectangle(cornerRadius: 8)
                .strokeBorder(tile?.text(BackupFact.borderRole) ?? Theme.muted)
                .allowsHitTesting(false)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Restore point, \(row.accessibilityLabel)")
    }
}

struct BackupScheduleTile: View {
    let tiles: BackupsTiles
    let change: () -> Void

    var body: some View {
        TileSurface(hue: .orange, icon: "clock", title: "Schedule", headingTrait: false, fillsHeight: true) {
            Text(tiles.scheduleValue).type(.tileNumber(60)).fixedSize(horizontal: false, vertical: true)
            if let detail = tiles.scheduleDetail { BackupFact(label: "Timing", value: detail) }
            BackupTileButton("Change schedule", navigates: true, action: change)
        }
    }
}

struct EarlierBackupsTile<Actions: View>: View {
    let rows: [BackupsTiles.Row]
    @ViewBuilder var actions: (BackupsTiles.Row) -> Actions

    var body: some View {
        TileSurface(hue: .neutral, icon: "clock.arrow.circlepath", title: "Earlier", headingTrait: false) {
            if rows.isEmpty { Hint("No earlier backups") }
            LazyVStack(alignment: .leading, spacing: 14 * Theme.textFactor) {
                ForEach(rows) { row in
                    VStack(alignment: .leading, spacing: 8) {
                        VStack(alignment: .leading, spacing: 8) {
                            BackupRowTime(row: row)
                            BackupRecordDetails(row: row)
                        }
                        .accessibilityElement(children: .combine)
                        actions(row)
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityElement(children: .contain)
                    .accessibilityLabel(row.accessibilityLabel)
                    if row.id != rows.last?.id { BackupTileDivider() }
                }
            }
            Hint(BackupSeen.listNote)
        }
    }
}

private struct BackupRowTime: View {
    let row: BackupsTiles.Row
    var prominent = false
    var relativeTime: String?

    var body: some View {
        BackupActions {
            VStack(alignment: .leading, spacing: 4) {
                Text(relativeTime ?? row.relativeTime).type(prominent ? .tileNumber(46) : .tileHeading(19))
                Hint(row.exactTime)
            }
            if !prominent { Text(row.size).type(.value(row.size)) }
        }
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(relativeTime ?? row.relativeTime)
    }
}

private struct BackupRecordDetails: View {
    let row: BackupsTiles.Row

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if row.record.pinned { Label("Pinned", systemImage: "pin.fill") }
            if let warning = row.record.warning { Label(warning, systemImage: "exclamationmark.triangle") }
            if row.record.mapTilesLeftOut != nil {
                Label("Map left out", systemImage: "map")
                Hint("BlueMap's drawn maps were left out of this backup. A whole-folder restore keeps the maps on the server, and BlueMap has to draw the map again.")
            }
            Hint("\(row.record.scope.title) · \(row.record.software) · \(triggerTitle)")
            if let location = row.record.location {
                Hint("In \((location as NSString).abbreviatingWithTildeInPath)").textSelection(.enabled)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .combine)
    }

    private var triggerTitle: String {
        switch row.record.trigger {
        case "manual": "Manual"
        case "scheduled": "Scheduled"
        case "after-play": "After play"
        case "during-play": "During a long session"
        case "world-changed": "World changed"
        case "before-update": "Before an update"
        case "before-restore": "Before a restore"
        case "before-world-delete": "Before deleting a world"
        case "before-upgrade": "Restore point before a change"
        default: row.record.trigger
        }
    }
}

struct BackupRecordActions: View {
    let row: BackupsTiles.Row
    let blocked: String?
    let perform: (BackupRowAction) -> Void

    var body: some View {
        BackupActions {
            ForEach(BackupRowAction.allCases, id: \.self) { action in
                BackupTileButton(action.title(for: row), icon: icon(for: action),
                                 blocked: action == .restore ? blocked : nil, spokenTitle: action.spokenTitle(for: row)) {
                    perform(action)
                }
            }
        }
    }

    private func icon(for action: BackupRowAction) -> String {
        switch action {
        case .restore: "arrow.uturn.backward"
        case .compare: "arrow.left.arrow.right"
        case .pin: row.record.pinned ? "pin.slash" : "pin"
        case .delete: "trash"
        }
    }
}

package struct BackupsTilePreview: View {
    let tiles: BackupsTiles

    package init(tiles: BackupsTiles) { self.tiles = tiles }

    package var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            PageHeading(title: "Backups")
            ForEach(tiles.driveWarnings, id: \.self) { BackupsMessage(text: $0) }
            BackupsTilePair {
                LatestBackupTile(tiles: tiles, backup: {}, actions: rowActions)
                BackupScheduleTile(tiles: tiles, change: {})
            }
            EarlierBackupsTile(rows: tiles.earlier, actions: rowActions)
            TileSurface(hue: .neutral, icon: "externaldrive", title: "Storage", headingTrait: false) {
                ForEach(Tone.allCases, id: \.self) { tone in
                    Callout(tone: tone, title: "Backup storage status", announces: false)
                }
                Fact(label: "Saved to", value: "/Volumes/Backup Drive/GilaMonster/Backups")
                Toggle("Back up only to Backup Drive", isOn: .constant(true)).toggleStyle(TileAwareCheckboxStyle())
            }
        }
    }

    private func rowActions(_ row: BackupsTiles.Row) -> some View {
        BackupRecordActions(row: row, blocked: tiles.restoreBlocked) { _ in }
    }
}
