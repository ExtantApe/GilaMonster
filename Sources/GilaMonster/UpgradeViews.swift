import GilaMonsterCore
import SwiftUI

/// Shown until you decide what to do about a version change.
struct UpgradeBanner: View {
    let server: ServerController
    var onBackups = false
    @State private var confirmRollBack = false
    @State private var confirmKeep = false

    static func title(_ upgrade: UpgradeRecord) -> String {
        upgrade.isRename ? "\(upgrade.toLabel): done. Happy with it?" : "Upgraded to \(upgrade.toLabel). Happy with it?"
    }

    static func detail(_ upgrade: UpgradeRecord) -> String {
        "A verified restore point from just before is saved (\(Format.bytes(upgrade.size))). Try the server, then keep this or undo it."
    }

    static let rollbackBlocked = "Wait for the current operation to finish before rolling back."

    var body: some View {
        if let upgrade = server.activeUpgrade {
            Group {
                if onBackups {
                    TileSurface(hue: .amber, icon: "arrow.uturn.backward", title: "Upgrade", headingTrait: false) {
                        Fact(label: "Saved restore point", value: Format.bytes(upgrade.size))
                        BackupActions {
                            BackupTileButton("Roll back upgrade", icon: "arrow.uturn.backward",
                                             blocked: server.activity != nil || server.isBackingUp ? Self.rollbackBlocked : nil) {
                                confirmRollBack = true
                            }
                            BackupTileButton(upgrade.isRename ? "Keep server change" : "Keep upgrade", icon: "checkmark") {
                                confirmKeep = true
                            }
                        }
                    }
                } else {
                    Callout(tone: .warning, title: Self.title(upgrade), detail: Self.detail(upgrade)) {
                        HStack {
                            Button("Roll Back…") { confirmRollBack = true }
                                .buttonStyle(.themed).disabled(server.activity != nil || server.isBackingUp)
                            Button(upgrade.isRename ? "Keep It…" : "Keep This Upgrade…") { confirmKeep = true }.buttonStyle(.themed)
                        }
                    }
                }
            }
            .confirmationDialog("Undo: go back to how it was before?", isPresented: $confirmRollBack) {
                Button("Roll Back") { server.attempt { try await server.rollBackUpgrade() } }
            } message: {
                Text("The server stops if it's running and returns to how it was. Anything players did since then isn't in the restored world, but it isn't lost: the current state moves to the Shelf on the Backups page, and you can resume it later.")
            }
            .confirmationDialog("Keep \(upgrade.toLabel)?", isPresented: $confirmKeep) {
                Button("Keep") { server.keepUpgrade() }
            } message: {
                Text("This removes the undo option. The restore point becomes an ordinary backup, so your retention settings will eventually delete it. You can pin it on the Backups page to hold on to it.")
            }
        }
    }
}

/// Upgraded servers you stepped back from. Deliberately apart from backups.
struct ShelfCard: View {
    let server: ServerController
    @State private var resuming: ShelvedUpgrade?
    @State private var deleting: ShelvedUpgrade?

    var body: some View {
        if !server.shelved.isEmpty {
            TileSurface(hue: .neutral, icon: "tray.2", title: "Shelf", headingTrait: false) {
                Hint("Upgrades you rolled back, kept exactly as they were. These aren't backups: retention leaves them alone and they stay until you resume or delete them.")
                ForEach(server.shelved) { entry in
                    VStack(alignment: .leading, spacing: 8) {
                        Fact(label: entry.label, value: "Rolled back \(entry.date.formatted(date: .abbreviated, time: .shortened)) to \(entry.fromLabel) · \(Format.bytes(entry.size))")
                        BackupActions {
                            BackupTileButton("Resume upgrade", icon: "play",
                                             blocked: server.activity == nil ? nil : "Wait for the current operation to finish.") {
                                resuming = entry
                            }
                            .accessibilityLabel("Resume \(entry.label)")
                            BackupTileButton("Delete shelved upgrade", icon: "trash") { deleting = entry }
                                .accessibilityLabel("Delete \(entry.label) from the Shelf")
                        }
                    }
                }
            }
            .confirmationDialog("Resume \(resuming?.label ?? "")?", isPresented: resumingShown, presenting: resuming) { entry in
                Button("Resume") { server.attempt { try await server.resumeShelved(entry) } }
            } message: { _ in
                Text("The server stops if it's running, and this upgraded state replaces it. What's running now is saved as a verified restore point first, so you can roll back again.")
            }
            .confirmationDialog("Delete this shelved upgrade?", isPresented: deletingShown, presenting: deleting) { entry in
                Button("Delete", role: .destructive) { server.attempt { try server.deleteShelved(entry) } }
            } message: { entry in
                Text("\(entry.label), \(Format.bytes(entry.size)), will be permanently deleted. This can't be undone.")
            }
        }
    }

    private var resumingShown: Binding<Bool> {
        Binding(get: { resuming != nil }, set: { if !$0 { resuming = nil } })
    }
    private var deletingShown: Binding<Bool> {
        Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } })
    }
}
