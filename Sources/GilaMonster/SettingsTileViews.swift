import AppKit
import GilaMonsterCore
import SwiftUI

package let settingsTileHues: [Palette.TileHue] = [.teal, .neutral]

package func settingsColumnLimit(textScale: CGFloat, maximum: Int) -> Int {
    textScale >= 2 ? 1 : maximum
}

package func confirmSettingsChange(_ change: SettingsConfirmation,
                                   present: (NSAlert) -> NSApplication.ModalResponse = { $0.runModal() },
                                   commit: () -> Void) {
    let alert = NSAlert()
    alert.messageText = change.title
    alert.informativeText = change.warning
    alert.alertStyle = .warning
    let confirm = alert.addButton(withTitle: change.button)
    let cancel = alert.addButton(withTitle: "Cancel")
    confirm.keyEquivalent = ""
    if case .clearChildrenMark = change { confirm.hasDestructiveAction = true }
    cancel.keyEquivalent = "\u{1B}"
    if present(alert) == .alertFirstButtonReturn { commit() }
}

package struct SettingsTileActions {
    var theme: (Palette.Flavor) -> Void
    var appearance: (SettingsAppearance) -> Void
    var pixelFont: (Bool) -> Void
    var updates: (Bool) -> Void
    var notifications: (Bool) -> Void
    var folder: () -> Void
    var rules: () -> Void
    var features: () -> Void
    var access: () -> Void
    var away: () -> Void

    package static var preview: Self {
        .init(theme: { _ in }, appearance: { _ in }, pixelFont: { _ in },
              updates: { _ in }, notifications: { _ in }, folder: {}, rules: {},
              features: {}, access: {}, away: {})
    }
}

package struct SettingsTileBoard: View {
    let tiles: SettingsTiles
    let actions: SettingsTileActions

    package init(tiles: SettingsTiles, actions: SettingsTileActions) {
        self.tiles = tiles
        self.actions = actions
    }

    package var body: some View {
        VStack(alignment: .leading, spacing: 16 * Theme.textFactor) {
            Text("Settings").type(.tileHeading(32)).foregroundStyle(Theme.ink)
                .accessibilityAddTraits(.isHeader)
            ForEach(Array(tiles.notices.enumerated()), id: \.offset) { _, notice in
                Callout(tone: .warning, title: notice, announces: false, spokenAsOne: true)
            }
            ForEach(tiles.messages, id: \.self) { error in
                Callout(tone: .danger, title: error, spokenAsOne: true, disclosureContext: "Settings")
            }
            if let reason = tiles.awayBlocked { Hint(reason) }
            TileGrid(maximum: settingsColumnLimit(textScale: Theme.textFactor, maximum: 4)) {
                tile(settingsTileHues[0], "paintpalette", "Theme") {
                    ForEach(Palette.Flavor.allCases, id: \.self) { flavor in
                        let name = flavor == .bold ? "Bold" : "Quiet"
                        choice("Use \(name) theme", selected: flavor == tiles.flavor) { actions.theme(flavor) }
                    }
                    Hint("Bold uses the red-orange and turquoise strongly. Quiet keeps them for what matters. Both meet the same contrast rules, in light and dark.")
                }
                tile(settingsTileHues[0], "circle.lefthalf.filled", "Appearance") {
                    ForEach(SettingsAppearance.allCases, id: \.self) { appearance in
                        choice("Use \(appearance.title) appearance", selected: appearance == tiles.appearance) {
                            actions.appearance(appearance)
                        }
                    }
                }
                tile(settingsTileHues[0], "textformat", "Font") {
                    settingSwitch("Pixel font", on: tiles.pixelFont, action: actions.pixelFont)
                    Hint(PixelType.settingHint)
                }
                tile(settingsTileHues[0], "arrow.clockwise", "Updates") {
                    settingSwitch("Check GitHub for GilaMonster updates", on: tiles.updates, action: actions.updates)
                    settingSwitch("Notify me about crashes, failed backups and low disk space",
                                  on: tiles.notifications, action: actions.notifications)
                    Hint("Version \(tiles.version)")
                }
            }
            TileGrid(maximum: settingsColumnLimit(textScale: Theme.textFactor, maximum: 3)) {
                tile(settingsTileHues[1], "folder", "Files") {
                    SettingsFolderPath(path: tiles.serversFolder, wrappingPath: tiles.wrappingServersFolder)
                    SettingsTileButton(title: "Change servers folder…", icon: "folder", action: actions.folder)
                        .accessibilityValue(tiles.serversFolder)
                    failure(.folder)
                    SettingsTileButton(title: "Show custom issue rules folder", icon: "folder", action: actions.rules)
                    failure(.rules)
                    Hint("Add your own log rules as JSON files in that folder. See the README for the format.")
                }
                tile(settingsTileHues[1], "switch.2", "Features") {
                    SettingsTileButton(title: "Manage features", action: actions.features)
                        .accessibilityValue("\(tiles.modules.count) of \(AppModule.allCases.count) on")
                }
                tile(settingsTileHues[1], "lock.shield", "Sessions") {
                    SettingsTileButton(title: "Manage session access", action: actions.access)
                        .accessibilityValue(tiles.sessionAccess ? "On" : "Off")
                    Hint(tiles.sessionAccess ? "Session access is on." : "Session access is off.")
                    failure(.access)
                    SettingsTileButton(title: "Manage away pass", action: actions.away)
                        .accessibilityValue(tiles.awayActive ? "Active" : "No active pass")
                    if let reason = tiles.awayBlocked { Hint(reason) }
                }
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func tile<Content: View>(_ hue: Palette.TileHue, _ icon: String, _ title: String,
                                    @ViewBuilder content: () -> Content) -> some View {
        TileSurface(hue: hue, icon: icon, title: title, headingTrait: false, fillsHeight: true, content: content)
    }

    private func choice(_ title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        SettingsTileButton(title: title, icon: selected ? "checkmark.circle.fill" : "circle", action: action)
            .accessibilityValue(selected ? "Selected" : "Not selected")
            .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func settingSwitch(_ title: String, on: Bool, action: @escaping (Bool) -> Void) -> some View {
        let value = Binding(get: { on }, set: action)
        return Toggle(title, isOn: value).toggleStyle(SettingsTileToggleStyle())
    }

    @ViewBuilder private func failure(_ action: SettingsAction) -> some View {
        if let message = tiles.failures[action] {
            Callout(tone: .danger, title: message, announces: false, spokenAsOne: true)
        }
    }
}

private struct SettingsFolderPath: View {
    let path: String
    let wrappingPath: String
    @Environment(\.tileContentColors) private var tile

    var body: some View {
        Text(wrappingPath)
            .type(.body).foregroundStyle(tile?.text(TileViewContentColors.factValue) ?? Theme.ink)
            .fixedSize(horizontal: false, vertical: true)
            .textSelection(.enabled).accessibilityLabel("Servers folder, \(path)").help(path)
    }
}

private struct SettingsTileButton: View {
    let title: String
    var icon: String?
    let action: () -> Void
    @Environment(\.tileContentColors) private var tile

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                if let icon { Image(systemName: icon).accessibilityHidden(true) }
                Text(title).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                if icon == nil { Image(systemName: "chevron.right").accessibilityHidden(true) }
            }
        }
        .buttonStyle(tile?.buttonStyle ?? TileButtonStyle(fill: Theme.ink, text: Theme.background, edge: Theme.ink, focus: Theme.ink))
    }
}

private struct SettingsTileToggleStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        SettingsTileSwitch(label: configuration.label, isOn: configuration.$isOn)
    }
}

private struct SettingsTileSwitch<Label: View>: View {
    let label: Label
    @Binding var isOn: Bool
    @Environment(\.tileContentColors) private var tile

    var body: some View {
        Button { isOn.toggle() } label: {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: isOn ? "checkmark.circle.fill" : "circle").accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    label.fixedSize(horizontal: false, vertical: true)
                    Text(isOn ? "On" : "Off")
                }
                Spacer(minLength: 0)
            }
        }
        .buttonStyle(tile?.buttonStyle ?? TileButtonStyle(fill: Theme.ink, text: Theme.background, edge: Theme.ink, focus: Theme.ink))
        .accessibilityRepresentation {
            Toggle(isOn: $isOn) { label }.toggleStyle(.switch)
        }
    }
}
