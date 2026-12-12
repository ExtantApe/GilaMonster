import Foundation
import GilaMonsterCore
import SwiftUI

extension EnvironmentValues {
    @Entry var tileDisplayColors = Palette.tile(.neutral)
}

private struct TileDisplayInk: DynamicProperty {
    @Environment(\.tileDisplayColors) var colors
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast

    func callAsFunction(_ swatch: Palette.Swatch) -> Color {
        Theme.tileColor(swatch, scheme: scheme, contrast: contrast)
    }
}

private func spokenCount(_ count: Int) -> String {
    let formatter = NumberFormatter()
    formatter.locale = .current
    formatter.numberStyle = .spellOut
    return formatter.string(from: NSNumber(value: count)) ?? String(count)
}

private func initialCapital(_ text: String) -> String {
    text.prefix(1).uppercased() + text.dropFirst()
}

package struct SegmentBar: TileDisplay {
    let filled, total: Int
    private var count: Int { min(total, max(0, filled)) }
    private var ink = TileDisplayInk()

    package init(filled: Int, total: Int) {
        self.filled = filled
        self.total = max(0, total)
    }

    package var summary: String {
        guard total > 0 else { return "No segments" }
        return "\(initialCapital(spokenCount(count))) of \(spokenCount(total)) segments filled"
    }

    package var body: some View {
        let scale = Theme.textFactor
        let tone = ink(ink.colors.display)
        Canvas { context, size in
            guard total > 0 else { return }
            let step = size.width / CGFloat(total)
            let gap = min(3 * scale, step / 3)
            for i in 0..<total {
                let rect = CGRect(x: CGFloat(i) * step + gap / 2, y: 1, width: step - gap, height: size.height - 2)
                let path = Path(roundedRect: rect.insetBy(dx: min(0.75, rect.width / 4), dy: 0),
                                cornerRadius: 3 * scale)
                if i < count {
                    context.fill(path, with: .color(tone))
                } else {
                    context.stroke(path, with: .color(tone), lineWidth: min(1.5, rect.width / 2))
                }
            }
        }
        .frame(height: 16 * scale)
        .accessibilityHidden(true)
    }
}

package struct DayBars: TileDisplay {
    let values: [Int]
    private var ink = TileDisplayInk()

    package init(values: [Int]) {
        let days = values.suffix(7).map { max(0, $0) }
        self.values = Array(repeating: 0, count: 7 - days.count) + days
    }

    package var summary: String {
        "Backups over seven days: " + values.map(spokenCount).joined(separator: ", ")
    }

    package var body: some View {
        let scale = Theme.textFactor
        let maximum = CGFloat(values.max() ?? 0)
        let tone = ink(ink.colors.display)
        Canvas { context, size in
            let step = min(19 * scale, size.width / CGFloat(values.count))
            let width = min(14 * scale, step * 0.8)
            for (i, value) in values.enumerated() {
                let height = value == 0 ? 6 * scale : max(6 * scale, size.height * CGFloat(value) / maximum)
                let rect = CGRect(x: CGFloat(i) * step, y: size.height - height, width: width, height: height)
                let path = Path(roundedRect: rect, cornerRadius: 3 * scale)
                if value == 0 {
                    context.fill(Path(roundedRect: CGRect(x: rect.minX, y: size.height - 2,
                                                         width: width, height: 2), cornerRadius: 1),
                                 with: .color(tone))
                } else {
                    context.fill(path, with: .color(tone))
                }
            }
        }
        .frame(height: 40 * scale)
        .accessibilityHidden(true)
    }
}

package struct AvatarRow: TileDisplay {
    let names: [String]
    let slots: Int
    private var ink = TileDisplayInk()

    package init(names: [String], slots: Int) {
        self.names = names
        self.slots = max(names.count, slots)
    }

    package var summary: String {
        let occupied = "\(initialCapital(spokenCount(names.count))) of \(spokenCount(slots)) player slots occupied"
        return names.isEmpty ? occupied : occupied + ": " + names.joined(separator: ", ")
    }

    package var body: some View {
        let scale = Theme.textFactor
        let tone = ink(ink.colors.display)
        WrapRow(spacing: 6 * scale) {
            ForEach(0..<slots, id: \.self) { index in
                if index < names.count {
                    Text(names[index].prefix(1).uppercased())
                        .type(.tileHeading(17))
                        .foregroundStyle(ink(ink.colors.displayText))
                        .frame(width: 36 * scale, height: 36 * scale)
                        .background(tone, in: Circle())
                } else {
                    Circle()
                        .strokeBorder(tone, style: StrokeStyle(lineWidth: 2, dash: [4, 3]))
                        .frame(width: 36 * scale, height: 36 * scale)
                }
            }
        }
        .accessibilityHidden(true)
    }
}

package struct PipRow: TileDisplay {
    let filled, total, updates: Int
    private var ink = TileDisplayInk()

    package init(filled: Int, total: Int, updates: Int = 0) {
        self.total = max(0, total)
        self.filled = min(self.total, max(0, filled))
        self.updates = min(self.filled, max(0, updates))
    }

    package var summary: String {
        let noun = updates == 1 ? "update" : "updates"
        return "\(initialCapital(spokenCount(filled))) of \(spokenCount(total)) slots filled, \(spokenCount(updates)) \(noun) ready"
    }

    package var body: some View {
        let scale = Theme.textFactor
        let tone = ink(ink.colors.display)
        WrapRow(spacing: 6 * scale) {
            ForEach(0..<total, id: \.self) { index in
                ZStack {
                    if index < updates {
                        Circle().strokeBorder(tone, lineWidth: 3)
                        Image(systemName: "arrow.up").font(Theme.tileSymbol(9, weight: .bold))
                            .foregroundStyle(tone)
                    } else if index < filled {
                        Circle().fill(tone)
                    } else {
                        Circle().strokeBorder(tone, style: StrokeStyle(lineWidth: 2, dash: [3, 2]))
                    }
                }
                .frame(width: 18 * scale, height: 18 * scale)
            }
        }
        .accessibilityHidden(true)
    }
}

package struct SubTile: TileDisplay {
    package enum Style {
        case normal, empty, update

        package var stroke: StrokeStyle {
            StrokeStyle(lineWidth: self == .update ? 3 : 2, dash: self == .empty ? [5, 4] : [])
        }

        fileprivate var state: String? {
            switch self {
            case .normal: nil
            case .empty: "Empty"
            case .update: "Update ready"
            }
        }
    }

    let label: String
    let value: String?
    package let style: Style
    let stateLabel: String?
    private var ink = TileDisplayInk()

    package init(label: String, value: String? = nil, style: Style = .normal, stateLabel: String? = nil) {
        self.label = label
        self.value = value
        self.style = style
        self.stateLabel = stateLabel
    }

    package var summary: String {
        let spokenValue = value.map { value in
            let text = value.hasPrefix("> ") ? String(value.dropFirst(2)) : value
            let parts = text.split(separator: " ", maxSplits: 1)
            guard let first = parts.first else { return text }
            let percent = first.hasSuffix("%")
            let token = percent ? first.dropLast() : first
            let components = token.split(separator: ".", omittingEmptySubsequences: false)
            guard let head = components.first.flatMap({ Int($0) }) else { return text }
            let tail = components.dropFirst()
            guard tail.allSatisfy({ !$0.isEmpty && $0.allSatisfy { $0.wholeNumberValue != nil } }) else {
                return text
            }
            var spoken = percent ? "\(token) percent" : spokenCount(head)
            if !percent {
                for component in tail {
                    let words = component.compactMap(\.wholeNumberValue).map(spokenCount)
                    spoken += " point " + words.joined(separator: " ")
                }
            }
            if parts.count == 2 { spoken += " " + parts[1] }
            return spoken
        }
        return [label, spokenValue, stateLabel ?? style.state].compactMap { $0 }.joined(separator: ", ")
    }

    package var body: some View {
        let scale = Theme.textFactor
        let shape = RoundedRectangle(cornerRadius: 12 * scale)
        let colors = ink.colors
        let border = ink(style == .normal ? colors.statusBorder : colors.text)
        VStack(alignment: .leading, spacing: 2 * scale) {
            Text(label).type(.tileLabel(15))
            if let value { Text(value).type(.tileNumber(24)) }
            if let state = stateLabel ?? style.state { Text(state).type(.tileLabel(15)) }
        }
        .fixedSize(horizontal: false, vertical: true)
        .foregroundStyle(ink(colors.text))
        .padding(.horizontal, 12 * scale)
        .padding(.vertical, 9 * scale)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            if style != .empty {
                shape.fill(ink(style == .update ? colors.statusUpdateFill : colors.statusFill))
            }
        }
        .overlay { shape.strokeBorder(border, style: style.stroke) }
    }
}
