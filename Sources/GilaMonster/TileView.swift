import GilaMonsterCore
import SwiftUI

package protocol TileDisplay: View {
    var summary: String { get }
}

package struct TileView<Display: TileDisplay>: View {
    let hue: Palette.TileHue
    let icon, title: String
    let value, unit: String?
    let button: String
    let buttonIcon: String?
    let navigates: Bool
    let display: Display?
    let action: () -> Void
    private var headingTrait = true
    private var buttonEnabled = true
    private var secondaryAction: Action?
    private var tips: [HomeTileContent.Tip] = []

    package struct Action {
        let label: String
        let icon: String
        let enabled: Bool
        let perform: () -> Void
    }

    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast

    package init(hue: Palette.TileHue, icon: String, title: String, value: String? = nil, unit: String? = nil,
                 button: String, buttonIcon: String? = nil, navigates: Bool = true,
                 display: Display, headingTrait: Bool = true, buttonEnabled: Bool = true,
                 secondaryAction: Action? = nil, tips: [HomeTileContent.Tip] = [], action: @escaping () -> Void) {
        self.init(hue: hue, icon: icon, title: title, value: value, unit: unit, button: button,
                  buttonIcon: buttonIcon, navigates: navigates, content: display, action: action)
        self.headingTrait = headingTrait
        self.buttonEnabled = buttonEnabled
        self.secondaryAction = secondaryAction
        self.tips = tips
    }

    fileprivate init(hue: Palette.TileHue, icon: String, title: String, value: String?, unit: String?,
                     button: String, buttonIcon: String?, navigates: Bool,
                     content: Display?, action: @escaping () -> Void) {
        self.hue = hue
        self.icon = icon
        self.title = title
        self.value = value
        self.unit = unit
        self.button = button
        self.buttonIcon = buttonIcon
        self.navigates = navigates
        display = content
        self.action = action
    }

    private var spokenValue: String? {
        value.map { [$0, unit].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " ") }
    }

    private enum Part: Int, CaseIterable {
        case title, value, display, button
    }

    package var accessibilityGroupLabel: String { title }

    private func accessibilityPriority(_ part: Part) -> Double {
        Double(Part.allCases.count - part.rawValue)
    }

    package var accessibilityReadingOrder: [String] {
        let primary: [String] = Part.allCases.sorted { accessibilityPriority($0) > accessibilityPriority($1) }.compactMap { part in
            switch part {
            case .title: title
            case .value: spokenValue
            case .display: display?.summary
            case .button: button
            }
        }
        // The help buttons come after the details and before the tile's own buttons.
        let head = primary.dropLast(), tail = primary.suffix(1)
        return Array(head) + tips.map(\.label) + Array(tail) + (secondaryAction.map { [$0.label] } ?? [])
    }

    package var body: some View {
        let colors = Palette.tile(hue, increased: contrast == .increased)
        let scale = Theme.textFactor
        TileSurface(hue: hue, icon: icon, title: title, headingTrait: headingTrait) {
            if value != nil || display != nil {
                VStack(alignment: .leading, spacing: 12 * scale) {
                    if let value, let spokenValue {
                        ViewThatFits(in: .horizontal) {
                            HStack(alignment: .firstTextBaseline, spacing: 12 * scale) {
                                number(value)
                                if let unit { unitLabel(unit) }
                            }
                            .fixedSize(horizontal: true, vertical: true)

                            VStack(alignment: .leading, spacing: 2 * scale) {
                                number(value)
                                if let unit { unitLabel(unit) }
                            }
                        }
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(spokenValue)
                        .accessibilitySortPriority(accessibilityPriority(.value))
                    }

                    if let display {
                        ZStack(alignment: .leading) {
                            display.environment(\.tileDisplayColors, colors).accessibilityHidden(true)
                        }
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(display.summary)
                        .accessibilitySortPriority(accessibilityPriority(.display))
                    }
                }
                .frame(maxHeight: .infinity, alignment: .topLeading)
            }

            if !tips.isEmpty {
                WrapRow(spacing: 8 * scale) {
                    ForEach(tips, id: \.label) { tip in
                        TileTipButton(tip: tip, style: TileButtonStyle(fill: color(colors.buttonFill), text: color(colors.buttonText),
                                                                       edge: color(colors.control), focus: color(colors.focusRing)))
                    }
                }
                // Between the details and the tile's own buttons, without moving either.
                .accessibilitySortPriority((accessibilityPriority(.display) + accessibilityPriority(.button)) / 2)
            }

            let primary = Action(label: button, icon: buttonIcon ?? "", enabled: buttonEnabled, perform: action)
            if let secondaryAction {
                WrapRow(spacing: 8 * scale) {
                    tileButton(primary, colors: colors, showsCaret: navigates)
                    tileButton(secondaryAction, colors: colors)
                }
                .accessibilitySortPriority(accessibilityPriority(.button))
            } else {
                tileButton(primary, colors: colors, showsCaret: navigates)
                    .accessibilitySortPriority(accessibilityPriority(.button))
            }
        }
    }

    private func color(_ swatch: Palette.Swatch) -> Color {
        Theme.tileColor(swatch, scheme: scheme, contrast: contrast)
    }

    private func tileButton(_ item: Action, colors: Palette.TileColors, showsCaret: Bool = false) -> some View {
        Button(action: item.perform) {
            HStack(spacing: 8 * Theme.textFactor) {
                if !item.icon.isEmpty { buttonSymbol(item.icon) }
                Text(item.label).fixedSize(horizontal: false, vertical: true)
                if showsCaret {
                    Spacer(minLength: 0)
                    buttonSymbol("chevron.right")
                }
            }
            .frame(maxWidth: secondaryAction == nil ? .infinity : nil, alignment: .leading)
        }
        .buttonStyle(TileButtonStyle(fill: color(colors.buttonFill), text: color(colors.buttonText),
                                     edge: color(colors.control), focus: color(colors.focusRing)))
        .disabled(!item.enabled)
        .accessibilityLabel(item.label)
    }

    private func number(_ value: String) -> some View {
        Text(value).type(.tileNumber(60)).fixedSize(horizontal: false, vertical: true)
    }

    private func unitLabel(_ unit: String) -> some View {
        Text(unit).type(.tileLabel(19)).foregroundStyle(color(Palette.tile(hue, increased: contrast == .increased).muted))
            .fixedSize(horizontal: false, vertical: true)
    }

    private func buttonSymbol(_ symbol: String) -> some View {
        Image(systemName: symbol).font(Theme.tileSymbol(20)).accessibilityHidden(true)
    }
}

/// A help tip on a tile: the words show as a tooltip on hover, are read as the hint by VoiceOver, and open in a
/// popover when the button is pressed, so keyboard users get them too.
private struct TileTipButton: View {
    let tip: HomeTileContent.Tip
    let style: TileButtonStyle
    @State private var shown = false

    var body: some View {
        Button { shown.toggle() } label: {
            HStack(spacing: 6 * Theme.textFactor) {
                Image(systemName: "questionmark.circle").font(Theme.tileSymbol(18)).accessibilityHidden(true)
                Text(tip.label).lineLimit(1).fixedSize()
            }
        }
        .buttonStyle(style)
        .helped(tip.text)
        .accessibilityLabel(tip.label)
        .popover(isPresented: $shown, arrowEdge: .bottom) {
            Text(tip.text).type(.body).foregroundStyle(Theme.ink)
                .fixedSize(horizontal: false, vertical: true)
                .frame(width: 280 * Theme.grow, alignment: .leading)
                .padding(14)
        }
    }
}

package enum TileContentRole {
    case text, muted, control

    package func pair(in colors: Palette.TileColors) -> (text: Palette.Swatch, fill: Palette.Swatch) {
        switch self {
        case .text: (colors.text, colors.fill)
        case .muted: (colors.muted, colors.fill)
        case .control: (colors.buttonText, colors.buttonFill)
        }
    }
}

struct TileContentColors {
    let tokens: Palette.TileColors
    let scheme: ColorScheme
    let contrast: ColorSchemeContrast

    func color(_ swatch: Palette.Swatch) -> Color {
        Theme.tileColor(swatch, scheme: scheme, contrast: contrast)
    }

    func text(_ role: TileContentRole) -> Color { color(role.pair(in: tokens).text) }
    func fill(_ role: TileContentRole) -> Color { color(role.pair(in: tokens).fill) }

    var buttonStyle: TileButtonStyle {
        let role = TileViewContentColors.control
        return TileButtonStyle(fill: fill(role), text: text(role),
                               edge: color(tokens.control), focus: color(tokens.focusRing))
    }
}

extension EnvironmentValues {
    @Entry var tileContentColors: TileContentColors? = nil
}

struct TileAwareDisclosure: View {
    let title: String
    let icon: String
    let action: () -> Void
    @Environment(\.tileContentColors) private var tile

    var body: some View {
        if let tile {
            Button(action: action) {
                Label(title, systemImage: icon).fixedSize(horizontal: false, vertical: true)
            }
            .buttonStyle(tile.buttonStyle)
        } else {
            Button(title, action: action).buttonStyle(.disclosureLink(icon)).type(.body)
        }
    }
}

struct TileSurface<Content: View>: View {
    let hue: Palette.TileHue
    let icon, title: String
    var headingTrait = true
    var fillsHeight = false
    @ViewBuilder var content: Content
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        let colors = Palette.tile(hue, increased: contrast == .increased)
        let scale = Theme.textFactor
        let shape = RoundedRectangle(cornerRadius: 22 * scale)
        VStack(alignment: .leading, spacing: 14 * scale) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 14 * scale) {
                    iconChip(colors, scale: scale)
                    heading
                }
                .fixedSize(horizontal: true, vertical: true)

                VStack(alignment: .leading, spacing: 14 * scale) {
                    iconChip(colors, scale: scale)
                    heading
                }
            }
            .accessibilitySortPriority(4)

            content
        }
        .environment(\.tileDisplayColors, colors)
        .environment(\.tileContentColors, TileContentColors(tokens: colors, scheme: scheme, contrast: contrast))
        .foregroundStyle(color(colors.text))
        .padding(22 * scale)
        .frame(maxWidth: .infinity, maxHeight: fillsHeight ? .infinity : nil, alignment: .topLeading)
        .background(color(colors.fill), in: shape)
        .overlay { shape.strokeBorder(color(colors.edge), lineWidth: Palette.tileEdgeWidth(increased: contrast == .increased)).allowsHitTesting(false) }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(title)
    }

    private func color(_ swatch: Palette.Swatch) -> Color {
        Theme.tileColor(swatch, scheme: scheme, contrast: contrast)
    }

    private var heading: some View {
        Text(title).type(.tileHeading())
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityAddTraits(headingTrait ? .isHeader : [])
    }

    private func iconChip(_ colors: Palette.TileColors, scale: CGFloat) -> some View {
        let shape = RoundedRectangle(cornerRadius: 14 * scale)
        return Image(systemName: icon)
            .font(Theme.tileSymbol(28))
            .foregroundStyle(color(colors.chipGlyph))
            .frame(width: 48 * scale, height: 48 * scale)
            .background(color(colors.chipFill), in: shape)
            .overlay { shape.strokeBorder(color(colors.display), lineWidth: 2) }
            .accessibilityHidden(true)
    }

}

package struct NoTileDisplay: TileDisplay {
    package var summary: String { "" }
    package var body: some View { EmptyView() }
}

extension TileView where Display == NoTileDisplay {
    package init(hue: Palette.TileHue, icon: String, title: String, value: String? = nil, unit: String? = nil,
                 button: String, buttonIcon: String? = nil, navigates: Bool = true, action: @escaping () -> Void) {
        self.init(hue: hue, icon: icon, title: title, value: value, unit: unit, button: button,
                  buttonIcon: buttonIcon, navigates: navigates, content: nil, action: action)
    }
}

package struct TileButtonStyle: ButtonStyle {
    let fill, text, edge, focus: Color

    package static let minimumHeight: CGFloat = 44
    package static let focusRingWidth: CGFloat = 2

    package static func minimumHeight(textScale: CGFloat) -> CGFloat {
        minimumHeight * textScale
    }

    package func makeBody(configuration: Configuration) -> some View {
        StyledButton(configuration: configuration, style: self)
    }

    private struct StyledButton: View {
        let configuration: Configuration
        let style: TileButtonStyle
        @Environment(\.isFocused) private var focused
        @Environment(\.isEnabled) private var enabled
        @Environment(\.colorSchemeContrast) private var contrast

        var body: some View {
            let scale = Theme.textFactor
            let shape = RoundedRectangle(cornerRadius: 10 * scale)
            configuration.label
                .type(.tileHeading(16))
                .foregroundStyle(style.text)
                .padding(.horizontal, 12 * scale)
                .padding(.vertical, 6 * scale)
                .frame(minHeight: TileButtonStyle.minimumHeight(textScale: scale))
                .background(style.fill, in: shape)
                .overlay {
                    shape.strokeBorder(style.edge, style: StrokeStyle(lineWidth: Palette.tileButtonEdgeWidth(increased: contrast == .increased),
                                                                          dash: enabled ? [] : [4, 3]))
                }
                .overlay {
                    if focused {
                        RoundedRectangle(cornerRadius: 10 * scale + 4)
                            .strokeBorder(style.focus, lineWidth: TileButtonStyle.focusRingWidth)
                            .padding(-4)
                    }
                }
                .offset(y: configuration.isPressed ? 1 : 0)
                .contentShape(Rectangle())
        }

    }
}

package struct TileGridColumns {
    package let minimum: CGFloat
    package let count: Int
    package let width: CGFloat
    fileprivate static let gap: CGFloat = 16

    fileprivate static func minimumWidth(textScale: CGFloat) -> CGFloat { 280 * textScale }

    package init(width: CGFloat, textScale: CGFloat, maximum: Int = 3) {
        minimum = Self.minimumWidth(textScale: textScale)
        let gap = Self.gap
        count = max(1, min(maximum, Int((width + gap) / (minimum + gap))))
        self.width = max(0, (width - gap * CGFloat(count - 1)) / CGFloat(count))
    }
}

package struct TileGrid<Content: View>: View {
    let content: Content
    let maximum: Int

    package init(maximum: Int = 3, @ViewBuilder content: () -> Content) {
        self.maximum = maximum
        self.content = content()
    }

    package var body: some View {
        Columns(textScale: Theme.textFactor, maximum: maximum) { content }
    }

    private struct Columns: Layout {
        let textScale: CGFloat
        let maximum: Int
        let gap = TileGridColumns.gap

        func rows(_ subviews: Subviews, width: CGFloat) -> (column: CGFloat, rows: [[Int]], heights: [CGFloat]) {
            let column = TileGridColumns(width: width, textScale: textScale, maximum: maximum).width
            let rows = Overflow.flowRows(Array(repeating: Double(column), count: subviews.count),
                                         spacing: Double(gap), available: Double(width) + 0.001)
            let heights = rows.map { row in
                row.map { subviews[$0].sizeThatFits(ProposedViewSize(width: column, height: nil)).height }.max() ?? 0
            }
            return (column, rows, heights)
        }

        func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
            let idealWidth = CGFloat(maximum) * TileGridColumns.minimumWidth(textScale: textScale) + CGFloat(maximum - 1) * gap
            let requested = proposal.width ?? idealWidth
            let width = requested.isFinite ? requested : idealWidth
            let layout = rows(subviews, width: width)
            return CGSize(width: width, height: layout.heights.reduce(0, +) + gap * CGFloat(max(0, layout.rows.count - 1)))
        }

        func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
            let layout = rows(subviews, width: bounds.width)
            var y = bounds.minY
            for (row, height) in zip(layout.rows, layout.heights) {
                for (column, index) in row.enumerated() {
                    subviews[index].place(at: CGPoint(x: bounds.minX + CGFloat(column) * (layout.column + gap), y: y),
                                          anchor: .topLeading, proposal: ProposedViewSize(width: layout.column, height: height))
                }
                y += height + gap
            }
        }
    }
}

@MainActor package func withTilePreviewSettings(flavor: Palette.Flavor, textFactor: Double, perform: () -> Void) {
    let oldFlavor = Theme.flavor
    let oldBodySize = TypeState.shared.bodySize
    defer {
        Theme.flavor = oldFlavor
        TypeState.shared.bodySize = oldBodySize
    }
    BrandFonts.register()
    Theme.flavor = flavor
    TypeState.shared.bodySize = PixelType.defaultBody * textFactor
    perform()
}
