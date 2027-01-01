import GilaMonsterCore
import SwiftUI

package struct HomeTileGrid: View {
    private let contents: [HomeTileContent]
    private let navigate: (HomeTileContent.Destination) -> Void
    private let stop: () -> Void
    private let restart: () -> Void
    private let backUpNow: () -> Void

    package init(contents: [HomeTileContent], navigate: @escaping (HomeTileContent.Destination) -> Void,
                 stop: @escaping () -> Void, restart: @escaping () -> Void, backUpNow: @escaping () -> Void) {
        self.contents = contents
        self.navigate = navigate
        self.stop = stop
        self.restart = restart
        self.backUpNow = backUpNow
    }

    package var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            if let server = contents.first { tileView(server) }
            TileGrid {
                ForEach(contents.dropFirst(), id: \.destination) { tile in
                    tileView(tile)
                }
            }
        }
    }

    package func tileView(_ tile: HomeTileContent) -> TileView<HomeTileDetails> {
        if let destination = tile.destination {
            let (hue, icon) = appearance(destination)
            return TileView(hue: hue, icon: icon, title: tile.title, value: tile.value, unit: tile.unit,
                            button: tile.buttonLabel, display: HomeTileDetails(content: tile), headingTrait: false,
                            secondaryAction: tile.backUpNow.map {
                                .init(label: $0.label, icon: $0.icon, enabled: $0.enabled, perform: backUpNow)
                            }) { navigate(destination) }
        }
        return TileView(hue: .neutral, icon: "server.rack", title: tile.title, value: tile.value,
                        unit: tile.unit, button: tile.buttonLabel, buttonIcon: "stop.fill", navigates: false,
                        display: HomeTileDetails(content: tile), headingTrait: false, buttonEnabled: tile.canStop,
                        secondaryAction: .init(label: "Restart", icon: "arrow.clockwise", enabled: tile.canRestart,
                                               perform: restart), tips: tile.tips, action: stop)
    }

    private func appearance(_ destination: HomeTileContent.Destination) -> (Palette.TileHue, String) {
        switch destination {
        case .players: (.teal, "person.2")
        case .backups: (.amber, "archivebox")
        case .plugins: (.orange, "puzzlepiece.extension")
        case .worlds: (.teal, "globe")
        case .configs: (.amber, "gearshape")
        case .console: (.orange, "terminal")
        }
    }
}

package struct HomeTileDetails: TileDisplay {
    let content: HomeTileContent

    package var summary: String {
        guard !content.days.isEmpty else { return content.summary }
        return DayBars(values: content.days).summary + ". " + content.summary
    }

    package var body: some View {
        VStack(alignment: .leading, spacing: 8 * Theme.textFactor) {
            if !content.days.isEmpty { DayBars(values: content.days) }
            if !content.avatars.isEmpty { AvatarRow(names: content.avatars, slots: content.avatars.count) }
            if !content.meters.isEmpty {
                TileGrid {
                    ForEach(content.meters, id: \.label) { meter in
                        VStack(alignment: .leading, spacing: 6 * Theme.textFactor) {
                            if let status = meter.status {
                                WrapRow(spacing: 8 * Theme.textFactor) {
                                    Text(meter.label).type(.tileLabel(15))
                                    Badge(text: meter.value, tone: status == .good ? .good : .warning)
                                }
                            } else {
                                SubTile(label: meter.label, value: meter.value)
                            }
                            SegmentBar(filled: meter.filled, total: meter.total)
                        }
                    }
                }
            }
            if content.destination == nil {
                Text(content.rows.map { row in row.value.map { "\(row.label) \($0)" } ?? row.label }
                    .joined(separator: " · "))
                    .type(.tileLabel(15)).fixedSize(horizontal: false, vertical: true)
            } else {
                ForEach(Array(content.rows.enumerated()), id: \.offset) { _, row in
                    SubTile(label: row.label, value: row.value, style: style(row.style))
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func style(_ style: HomeTileContent.Row.Style) -> SubTile.Style {
        switch style {
        case .empty: .empty
        case .normal: .normal
        case .update: .update
        }
    }
}
