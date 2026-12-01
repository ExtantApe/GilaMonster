import AppKit
import GilaMonsterCore
import SwiftUI

// K943 review: a quit can wait up to 2 minutes (30 s at a Mac shutdown, 10 s at a signal) for another backup tool's
// copy. With the main window closed nothing would show that, so this small panel says what the quit waits for and
// until when, with Stop Anyway. It shows only while a stop waits, and goes away when none does.

struct QuitStopWaitView: View {
    let servers: [ServerController]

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
            Text("Stop Anyway stops now, and the other tool's copy may be cut short.")
                .foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button("Stop Anyway") { waiting.forEach { $0.server.stopAnyway() } }.buttonStyle(.themed).fixedSize()
                    .accessibilityHint("Stops every waiting server now, then GilaMonster quits.")
            }
        }
        .padding(20)
        .frame(width: Theme.sheet(440))
        .background(Theme.background)
    }
}

/// Watches the servers while GilaMonster quits, and shows the panel while any stop waits for another tool's copy.
@MainActor final class QuitStopWait {
    private let servers: [ServerController]
    private var panel: NSPanel?
    private var timer: Timer?

    private init(servers: [ServerController]) { self.servers = servers }

    /// "Quitting when PlayBackup finishes copying Survival, by 3:42 PM."
    static func sentence(server: String, wait: StopWait) -> String {
        let by = wait.deadline.map { ", by \(StopWait.clock($0)) at the latest" } ?? ""
        return "Quitting when \(wait.holder) finishes copying \(server)\(by)."
    }

    static func watch(_ servers: [ServerController]) -> QuitStopWait {
        let watcher = QuitStopWait(servers: servers)
        watcher.look()
        // Only while GilaMonster quits, and ended by stopAll; it reads the servers and starts nothing.
        watcher.timer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak watcher] _ in
            MainActor.assumeIsolated { watcher?.look() }
        }
        return watcher
    }

    private func look() {
        let waiting = servers.contains { $0.stopWait != nil }
        if waiting, panel == nil { show() }
        else if !waiting, let panel { panel.orderOut(nil); self.panel = nil }
        else if let panel, let host = panel.contentView { panel.setContentSize(host.fittingSize) }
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
