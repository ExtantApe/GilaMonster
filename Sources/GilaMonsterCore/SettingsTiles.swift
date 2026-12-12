import Foundation

package enum SettingsAppearance: String, CaseIterable {
    case system = "auto"
    case light, dark

    package var title: String {
        switch self {
        case .system: "Match System"
        case .light: "Light"
        case .dark: "Dark"
        }
    }
}

package enum SettingsAction: CaseIterable {
    case folder, rules, access
}

package struct SettingsTileSnapshot {
    package var flavor: Palette.Flavor = .bold
    package var appearance: SettingsAppearance = .system
    package var pixelFont = true
    package var updates = true
    package var notifications = true
    package var sessionAccess = false
    package var awayActive = false
    package var modules = Set(AppModule.allCases.filter { !$0.startsOff })
    package var serversFolder = ""
    package var version = ""
    package var notices: [String] = []
    package var failures: [SettingsAction: String] = [:]

    package init() {}
}

package struct SettingsTiles {
    private let state: SettingsTileSnapshot
    package let awayBlocked: String?
    package let messages: [String]

    fileprivate init(state: SettingsTileSnapshot) {
        self.state = state
        awayBlocked = settingsAwayBlocked(active: state.awayActive, accessOn: state.sessionAccess)
        messages = SettingsAction.allCases.compactMap { state.failures[$0] }
    }

    package var flavor: Palette.Flavor { state.flavor }
    package var appearance: SettingsAppearance { state.appearance }
    package var pixelFont: Bool { state.pixelFont }
    package var updates: Bool { state.updates }
    package var notifications: Bool { state.notifications }
    package var sessionAccess: Bool { state.sessionAccess }
    package var awayActive: Bool { state.awayActive }
    package var modules: Set<AppModule> { state.modules }
    package var serversFolder: String { state.serversFolder }
    package var wrappingServersFolder: String { state.serversFolder.replacingOccurrences(of: "/", with: "/\u{200B}") }
    package var version: String { state.version }
    package var notices: [String] { state.notices }
    package var failures: [SettingsAction: String] { state.failures }
}

package func settingsTiles(_ snapshot: SettingsTileSnapshot) -> SettingsTiles {
    SettingsTiles(state: snapshot)
}

package func settingsAwayBlocked(active: Bool, accessOn: Bool) -> String? {
    active || accessOn ? nil : "Turn on session access first."
}

package func settingsStandingBlocked(childrenMayPlay: Bool) -> String? {
    childrenMayPlay ? "Not while children may play here. Every change asks first." : nil
}

package enum SettingsConfirmation {
    case enableAccess, clearChildrenMark(String), renewToken

    package var title: String {
        switch self {
        case .enableAccess: "Turn on session access?"
        case .clearChildrenMark(let name): "Clear \"Children may play here\" for \(name)?"
        case .renewToken: "Make a new token?"
        }
    }

    package var button: String {
        switch self {
        case .enableAccess: "Turn On Session Access"
        case .clearChildrenMark: "Clear the Children Mark"
        case .renewToken: "Make New Token"
        }
    }

    package var warning: String {
        switch self {
        case .enableAccess:
            "Programs running as your macOS account can then check status and run the console commands listed here. You can turn it off from the menu bar at any time."
        case .clearChildrenMark:
            "Only clear it if no child ever plays here. Cleared, the server can be given standing permission, so sessions could start, stop or change its packs without asking. The change is written to the server's log."
        case .renewToken:
            "Anything holding the old token is refused from now on. Sessions read the new one from the Keychain, and macOS may ask you to allow that again."
        }
    }
}
