import GilaMonsterCore
import SwiftUI

package struct PlayersTileLayout<Lists: View, Add: View>: View {
    let lists: Lists
    let add: Add

    package init(@ViewBuilder lists: () -> Lists, @ViewBuilder add: () -> Add) {
        self.lists = lists()
        self.add = add()
    }

    package var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            TileGrid(maximum: 2) { lists }
            add
        }
    }
}

package struct PlayerOnlineTile: View {
    let rows: [PlayersTiles.OnlineRow]
    let select: (String) -> (() -> Void)?

    let move: (String, Int) -> Void

    package init(rows: [PlayersTiles.OnlineRow], select: @escaping (String) -> (() -> Void)?,
                 move: @escaping (String, Int) -> Void = { _, _ in }) {
        self.rows = rows
        self.select = select
        self.move = move
    }

    package var body: some View {
        TileSurface(hue: .teal, icon: "person.2", title: "Online") {
            if rows.isEmpty { Text("Nobody is online.") }
            ForEach(rows, id: \.name) { row in
                if let open = select(row.name) {
                    PlayerTileButton(label: row.spokenLabel, navigates: true, action: open) {
                        summary(row)
                    }
                    .playerRosterKeys { move(row.name, $0) }
                } else {
                    summary(row)
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(row.spokenLabel)
                }
            }
            Spacer(minLength: 0)
        }
    }

    private func summary(_ row: PlayersTiles.OnlineRow) -> some View {
        HStack(alignment: .top, spacing: 8) {
            FaceView(name: row.name, size: 28 * Theme.textFactor).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(row.name).type(.body).fixedSize(horizontal: false, vertical: true)
                if let duration = row.duration {
                    Text(duration).type(.body).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

package struct PlayerAllowedTile<Content: View>: View {
    let content: Content

    package init(@ViewBuilder content: () -> Content) { self.content = content() }

    package var body: some View {
        TileSurface(hue: .amber, icon: "checkmark.shield", title: "Allowed") {
            content
            Spacer(minLength: 0)
        }
    }
}

package struct PlayerAllowedRow<Options: View>: View {
    let name: String
    let canRemove: Bool
    let remove: () -> Void
    let options: Options

    package init(name: String, canRemove: Bool, remove: @escaping () -> Void,
                 @ViewBuilder options: () -> Options) {
        self.name = name
        self.canRemove = canRemove
        self.remove = remove
        self.options = options()
    }

    package var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) {
                nameLabel
                Spacer(minLength: 8)
                options
                removeButton
            }
            .fixedSize(horizontal: true, vertical: false)
            .frame(maxWidth: .infinity, alignment: .leading)

            VStack(alignment: .leading, spacing: 6) {
                nameLabel
                options
                removeButton
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .accessibilityElement(children: .contain)
    }

    private var nameLabel: some View {
        Text(name).type(.body).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
    }

    private var removeButton: some View {
        PlayerTileButton("Remove player", icon: "person.badge.minus",
                         accessibilityLabel: "Remove player \(name)", action: remove)
            .disabled(!canRemove)
    }
}

package struct PlayerAddTile<Feedback: View>: View {
    @Binding var typed: String
    let looking, canAdd, showLookup: Bool
    let disabledReason: String?
    let add: () -> Void
    let feedback: Feedback

    package init(typed: Binding<String>, looking: Bool, canAdd: Bool, showLookup: Bool = true,
                 disabledReason: String? = nil,
                 add: @escaping () -> Void,
                 @ViewBuilder feedback: () -> Feedback) {
        _typed = typed
        self.looking = looking
        self.canAdd = canAdd
        self.showLookup = showLookup
        self.disabledReason = disabledReason
        self.add = add
        self.feedback = feedback()
    }

    package var body: some View {
        TileSurface(hue: .orange, icon: "person.badge.plus", title: "Add") {
            if showLookup {
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .bottom, spacing: 12) {
                        field.frame(minWidth: 180 * Theme.textFactor)
                        addButton.fixedSize(horizontal: true, vertical: false)
                    }
                    VStack(alignment: .leading, spacing: 8) {
                        field
                        addButton
                    }
                }
                if let disabledReason { Hint(disabledReason) }
            } else {
                field
            }
            Text("Java accounts only. Looking up a player sends their name to Mojang.")
                .fixedSize(horizontal: false, vertical: true)
            feedback
        }
    }

    private var field: some View {
        PlayerTileField("Player name", text: $typed).onSubmit(add)
    }

    private var addButton: some View {
        PlayerTileButton(PlayerTileActions.lookupTitle(looking: looking), icon: "magnifyingglass", action: add)
            .disabled(!canAdd)
    }
}

struct PlayerTileField: View {
    let label: String
    @Binding var text: String
    @FocusState private var focused: Bool
    @Environment(\.tileDisplayColors) private var colors
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast

    init(_ label: String, text: Binding<String>) {
        self.label = label
        _text = text
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 10 * Theme.textFactor)
        VStack(alignment: .leading, spacing: 6) {
            Text(label).accessibilityHidden(true)
            TextField(label, text: $text, prompt: Text(""))
                .labelsHidden()
                .accessibilityLabel(label)
                .textFieldStyle(.plain)
                .type(.body)
                .foregroundStyle(color(colors.buttonText))
                .padding(.horizontal, 12 * Theme.textFactor)
                .frame(minHeight: TileButtonStyle.minimumHeight(textScale: Theme.textFactor))
                .background(color(colors.buttonFill), in: shape)
                .overlay {
                    shape.strokeBorder(color(colors.control), lineWidth: Palette.tileButtonEdgeWidth(increased: contrast == .increased))
                        .allowsHitTesting(false)
                }
                .overlay {
                    if focused {
                        shape.strokeBorder(color(colors.focusRing), lineWidth: TileButtonStyle.focusRingWidth)
                            .padding(-4).allowsHitTesting(false)
                    }
                }
                .focused($focused)
        }
    }

    private func color(_ swatch: Palette.Swatch) -> Color {
        Theme.tileColor(swatch, scheme: scheme, contrast: contrast)
    }
}

struct PlayerTileButton<Label: View>: View {
    let label: String
    var icon: String? = nil
    var navigates = false
    let action: () -> Void
    @ViewBuilder var content: Label
    @Environment(\.tileContentColors) private var tile
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        let colors = tile ?? TileContentColors(tokens: Palette.tile(.neutral, increased: contrast == .increased),
                                              scheme: scheme, contrast: contrast)
        Button(action: action) {
            HStack(spacing: 8 * Theme.textFactor) {
                if let icon { symbol(icon) }
                content.fixedSize(horizontal: false, vertical: true)
                if navigates { symbol("chevron.right") }
            }
        }
        .buttonStyle(colors.buttonStyle)
        .accessibilityLabel(label)
    }

    private func symbol(_ name: String) -> some View {
        Image(systemName: name).font(Theme.tileSymbol(16)).accessibilityHidden(true)
    }
}

extension PlayerTileButton where Label == Text {
    init(_ title: String, icon: String? = nil, navigates: Bool = false,
         accessibilityLabel: String? = nil, action: @escaping () -> Void) {
        self.init(label: accessibilityLabel ?? title, icon: icon, navigates: navigates, action: action) {
            Text(title)
        }
    }
}

struct TileAwareCheckboxStyle: ToggleStyle {
    @Environment(\.tileContentColors) private var tile

    func makeBody(configuration: Configuration) -> some View {
        if let tile {
            Button {
                configuration.isOn.toggle()
            } label: {
                HStack {
                    Image(systemName: configuration.isOn ? "checkmark.square" : "square")
                        .accessibilityHidden(true)
                    configuration.label.fixedSize(horizontal: false, vertical: true)
                }
            }
            .buttonStyle(tile.buttonStyle)
            .accessibilityRepresentation {
                Toggle(isOn: configuration.$isOn) { configuration.label }
                    .toggleStyle(.checkbox)
            }
        } else {
            Toggle(configuration).toggleStyle(.checkbox)
        }
    }
}

extension View {
    func playerRosterKeys(_ move: @escaping (Int) -> Void) -> some View {
        onKeyPress(.upArrow) { move(-1); return .handled }
            .onKeyPress(.downArrow) { move(1); return .handled }
    }
}
