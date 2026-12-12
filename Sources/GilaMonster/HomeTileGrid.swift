import GilaMonsterCore
import SwiftUI

package struct HomeTileGrid: View {
    private let contents: [HomeTileContent]
    private let navigate: (HomeTileContent.Destination) -> Void
    private let stop: () -> Void
    private let restart: () -> Void

    package init(contents: [HomeTileContent], navigate: @escaping (HomeTileContent.Destination) -> Void,
                 stop: @escaping () -> Void, restart: @escaping () -> Void) {
        self.contents = contents
        self.navigate = navigate
        self.stop = stop
        self.restart = restart
    }

    package var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            if let server = contents.first {
                TileView(hue: .neutral, icon: "server.rack", title: server.title, value: server.value,
                         unit: server.unit, button: server.buttonLabel, buttonIcon: "stop.fill", navigates: false,
                         display: HomeTileDetails(content: server), headingTrait: false, buttonEnabled: server.canStop,
                         secondaryAction: .init(label: "Restart", icon: "arrow.clockwise", enabled: server.canRestart,
                                                perform: restart), action: stop)
            }
            TileGrid {
                ForEach(contents.dropFirst(), id: \.destination) { tile in
                    if let destination = tile.destination {
                        let (hue, icon) = appearance(destination)
                        TileView(hue: hue, icon: icon, title: tile.title, value: tile.value, unit: tile.unit,
                                 button: tile.buttonLabel, display: HomeTileDetails(content: tile),
                                 headingTrait: false) { navigate(destination) }
                    }
                }
            }
        }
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

private struct HomeTileDetails: TileDisplay {
    let content: HomeTileContent

    var summary: String {
        let days = content.days.isEmpty ? nil : DayBars(values: content.days).summary
        let avatars = content.avatars.isEmpty ? nil : "Shown players: " + content.avatars.joined(separator: ", ")
        return [days, avatars, content.summary].compactMap { $0 }.joined(separator: ". ")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8 * Theme.textFactor) {
            if !content.days.isEmpty { DayBars(values: content.days) }
            if !content.avatars.isEmpty { AvatarRow(names: content.avatars, slots: content.avatars.count) }
            if !content.meters.isEmpty {
                TileGrid {
                    ForEach(content.meters, id: \.label) { meter in
                        VStack(alignment: .leading, spacing: 6 * Theme.textFactor) {
                            SubTile(label: meter.label, value: meter.value)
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
