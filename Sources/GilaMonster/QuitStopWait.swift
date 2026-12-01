import AppKit
import GilaMonsterCore
import SwiftUI

// K943 review: a quit can wait up to 2 minutes (30 s at a Mac shutdown, 10 s at a signal) for another backup tool's
// copy. With the main window closed nothing would show that, so this small panel says what the quit waits for and
// until when, with Stop Anyway and Quit. It shows only while a stop waits, and goes away when none does.
// Second review: its timer fires in the common modes, since a quit that answers .terminateLater runs the loop in the
// modal-panel mode, and stopAll looks again in its own wait too. A wait that starts while it's up is said aloud; a
// changed time is said by the server itself (stopWaitEnded), so the main window's banner gets it as well.

struct QuitStopWaitView: View {
    let servers: [ServerController]
    @AppStorage("appearance", store: AppDefaults.store) private var appearance = "auto"
    /// Stop Anyway and Quit has the focus when the panel opens, so Space presses it with keyboard navigation on, and
    /// Command-Delete presses it either way, as for a dialog's destructive choice. Return never does: it's easy to
    /// press by accident, and it cuts another tool's copy short.
    @FocusState private var stopFocused: Bool

    private var scheme: ColorScheme? {
        switch appearance {
        case "light": .light
        case "dark": .dark
        default: nil
        }
    }

    private var waiting: [(name: String, wait: StopWait, server: ServerController)] {
        servers.compactMap { server in server.stopWait.map { (server.displayName, $0, server) } }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Quitting when the other backup tool finishes copying").type(.title(15, .title3)).foregroundStyle(Theme.ink)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
            ForEach(waiting, id: \.wait.id) { item in
                Text(QuitStopWait.sentence(server: item.name, wait: item.wait))
                    .foregroundStyle(Theme.ink).fixedSize(horizontal: false, vertical: true)
            }
            Text("Stop Anyway and Quit stops now, and the other tool's copy may be cut short.")
                .foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button("Stop Anyway and Quit") { waiting.forEach { $0.server.stopAnyway() } }.buttonStyle(.themed).fixedSize()
                    .focused($stopFocused)
                    .keyboardShortcut(.delete, modifiers: .command)
                    .accessibilityHint("Stops every waiting server now, then GilaMonster quits. The other tool's copy may be cut short.")
            }
        }
        .padding(20)
        .frame(width: Theme.sheet(440))
        .background(Theme.background)
        .typeRoot()
        .preferredColorScheme(scheme)
        .onAppear { stopFocused = true }
    }
}

/// Watches the servers while GilaMonster quits, and shows the panel while any stop waits for another tool's copy.
@MainActor final class QuitStopWait {
    private let servers: [ServerController]
    private var panel: NSPanel?
    private var timer: Timer?
    /// The waits already said aloud, so a new one is said once.
    private var said: Set<UUID> = []

    private init(servers: [ServerController]) { self.servers = servers }

    /// "Quitting when PlayBackup finishes copying Survival, by 3:42 PM at the latest."
    static func sentence(server: String, wait: StopWait) -> String {
        let by = wait.deadline.map { ", by \(StopWait.clock($0)) at the latest" } ?? ""
        return "Quitting when \(wait.holder) finishes copying \(server)\(by)."
    }

    static func watch(_ servers: [ServerController]) -> QuitStopWait {
        let watcher = QuitStopWait(servers: servers)
        watcher.look()
        // Only while GilaMonster quits, and ended by stopAll; it reads the servers and starts nothing.
        watcher.timer = CommonModeTimer.every(0.25) { [weak watcher] in watcher?.look() }
        return watcher
    }

    /// Shows, resizes or hides the panel. Also called from stopAll's own wait, in case the timer is held up.
    func look() {
        let waiting = servers.contains { $0.stopWait != nil }
        if waiting, panel == nil { show() }
        else if !waiting, let panel { panel.orderOut(nil); self.panel = nil }
        else if let panel, let host = panel.contentView {
            panel.setContentSize(host.fittingSize)
            let new = servers.compactMap { s in s.stopWait.flatMap { said.contains($0.id) ? nil : Self.sentence(server: s.displayName, wait: $0) } }
            if !new.isEmpty { Announcer.say(new.joined(separator: " "), urgent: true, force: true, always: true) }
        }
        said.formUnion(servers.compactMap { $0.stopWait?.id })
    }

    private func show() {
        let host = NSHostingView(rootView: QuitStopWaitView(servers: servers).tint(Theme.accent))
        let panel = NSPanel(contentRect: NSRect(origin: .zero, size: host.fittingSize), styleMask: [.titled], backing: .buffered, defer: false)
        panel.title = "Quit GilaMonster"
        panel.contentView = host
        panel.isReleasedWhenClosed = false
        panel.level = .modalPanel
        panel.center()
        NSApp.activate()
        panel.makeKeyAndOrderFront(nil)
        self.panel = panel
        let words = servers.compactMap { s in s.stopWait.map { Self.sentence(server: s.displayName, wait: $0) } }.joined(separator: " ")
        Announcer.say(words, urgent: true, force: true, always: true)
    }

    func end() {
        timer?.invalidate()
        timer = nil
        panel?.orderOut(nil)
        panel = nil
    }
}
