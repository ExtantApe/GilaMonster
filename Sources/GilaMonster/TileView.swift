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

    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast

    package init(hue: Palette.TileHue, icon: String, title: String, value: String? = nil, unit: String? = nil,
                 button: String, buttonIcon: String? = nil, navigates: Bool = true,
                 display: Display, action: @escaping () -> Void) {
        self.init(hue: hue, icon: icon, title: title, value: value, unit: unit, button: button,
                  buttonIcon: buttonIcon, navigates: navigates, content: display, action: action)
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
        var priority: Double { Double(Self.allCases.count - rawValue) }
    }

    package var accessibilityReadingOrder: [String] {
        Part.allCases.compactMap { part in
            switch part {
            case .title: title
            case .value: spokenValue
            case .display: display?.summary
            case .button: button
            }
        }
    }

    package var body: some View {
        let colors = Palette.tile(hue)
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
            .accessibilitySortPriority(Part.title.priority)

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
                        .accessibilitySortPriority(Part.value.priority)
                    }

                    if let display {
                        ZStack(alignment: .leading) {
                            display.environment(\.tileDisplayColors, colors).accessibilityHidden(true)
                        }
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(display.summary)
                        .accessibilitySortPriority(Part.display.priority)
                    }
                }
                .frame(maxHeight: .infinity, alignment: .topLeading)
            }

            Button(action: action) {
                HStack(spacing: 8 * scale) {
                    if let buttonIcon { buttonSymbol(buttonIcon) }
                    Text(button).fixedSize(horizontal: false, vertical: true)
                    if navigates {
                        Spacer(minLength: 0)
                        buttonSymbol("chevron.right")
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .buttonStyle(TileButtonStyle(fill: color(colors.buttonFill), text: color(colors.buttonText),
                                         edge: color(colors.control), focus: color(colors.text)))
            .accessibilityLabel(button)
            .accessibilitySortPriority(Part.button.priority)
        }
        .foregroundStyle(color(colors.text))
        .padding(22 * scale)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(color(colors.fill), in: shape)
        .overlay { shape.strokeBorder(color(colors.edge), lineWidth: 1).allowsHitTesting(false) }
        .accessibilityElement(children: .contain)
    }

    private func color(_ swatch: Palette.Swatch) -> Color {
        Theme.tileColor(swatch, scheme: scheme, contrast: contrast)
    }

    private var heading: some View {
        Text(title).type(.tileHeading())
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityAddTraits(.isHeader)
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

    private func number(_ value: String) -> some View {
        Text(value).type(.tileNumber(60)).fixedSize(horizontal: false, vertical: true)
    }

    private func unitLabel(_ unit: String) -> some View {
        Text(unit).type(.tileLabel(19)).foregroundStyle(color(Palette.tile(hue).muted))
            .fixedSize(horizontal: false, vertical: true)
    }

    private func buttonSymbol(_ symbol: String) -> some View {
        Image(systemName: symbol).font(Theme.tileSymbol(20)).accessibilityHidden(true)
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

    package static func focusStroke(focused: Bool) -> CGFloat { focused ? 2 : 0 }

    package func makeBody(configuration: Configuration) -> some View {
        StyledButton(configuration: configuration, style: self)
    }

    private struct StyledButton: View {
        let configuration: Configuration
        let style: TileButtonStyle
        @Environment(\.isFocused) private var focused
        @Environment(\.isEnabled) private var enabled

        var body: some View {
            let scale = Theme.textFactor
            let shape = RoundedRectangle(cornerRadius: 10 * scale)
            configuration.label
                .type(.tileHeading(16))
                .foregroundStyle(style.text)
                .padding(.horizontal, 12 * scale)
                .padding(.vertical, 6 * scale)
                .frame(minHeight: 44 * scale)
                .background(style.fill, in: shape)
                .overlay {
                    shape.strokeBorder(style.edge, style: StrokeStyle(lineWidth: 2, dash: enabled ? [] : [4, 3]))
                }
                .overlay {
                    let width = TileButtonStyle.focusStroke(focused: focused)
                    if width > 0 {
                        RoundedRectangle(cornerRadius: 10 * scale + 4)
                            .strokeBorder(style.focus, lineWidth: width)
                            .padding(-4)
                    }
                }
                .offset(y: configuration.isPressed ? 1 : 0)
                .contentShape(Rectangle())
        }

    }
}

package struct TileGrid<Content: View>: View {
    let content: Content

    package init(@ViewBuilder content: () -> Content) { self.content = content() }

    package var body: some View {
        Columns(minimum: 280 * Theme.textFactor) { content }
    }

    private struct Columns: Layout {
        let minimum: CGFloat
        let gap: CGFloat = 16

        func rows(_ subviews: Subviews, width: CGFloat) -> (column: CGFloat, rows: [[Int]], heights: [CGFloat]) {
            let cols = max(1, min(3, Int((width + gap) / (minimum + gap))))
            let column = max(0, (width - gap * CGFloat(cols - 1)) / CGFloat(cols))
            let rows = Overflow.flowRows(Array(repeating: Double(column), count: subviews.count),
                                         spacing: Double(gap), available: Double(width) + 0.001)
            let heights = rows.map { row in
                row.map { subviews[$0].sizeThatFits(ProposedViewSize(width: column, height: nil)).height }.max() ?? 0
            }
            return (column, rows, heights)
        }

        func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
            let idealWidth = 3 * minimum + 2 * gap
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
