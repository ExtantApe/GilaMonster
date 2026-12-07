import AppKit
import GilaMonsterCore
import SwiftUI

/// The window where the owner makes an away pass (K1024 slice 2). It opens only from the owner's click, in the menu
/// bar or Settings, and nothing else calls `show`. The pass itself is made by `SessionAccessService.makeAwayPass`,
/// which checks everything again at the moment of the click; this window only gathers the choices and shows what the
/// service said. Make Pass first has macOS check the owner's Mac password (K1115), so a program that can only press
/// buttons or reach this window can't make a pass. Code running inside the app, or a changed copy of it, isn't stopped.
@MainActor final class AwayPassWindow {
    static let shared = AwayPassWindow()
    private var window: NSWindow?

    /// A window whose Escape key closes it, like Cancel.
    private final class PassWindow: NSWindow {
        override func cancelOperation(_ sender: Any?) { close() }
    }

    /// Opens the window, fresh each time, in front and with keyboard focus. Only for the owner's click.
    func show() {
        let p: NSWindow
        if let window { p = window } else {
            p = PassWindow(contentRect: NSRect(x: 0, y: 0, width: 540, height: 560), styleMask: [.titled, .closable],
                           backing: .buffered, defer: false)
            p.title = "Make an Away Pass"
            p.isReleasedWhenClosed = false
            p.collectionBehavior = [.fullScreenAuxiliary]
            p.setAccessibilityLabel("Make an away pass")
            window = p
        }
        // A new form each time, so a pass made or cancelled earlier leaves nothing behind.
        let host = NSHostingController(rootView: AwayPassForm(close: { [weak self] in self?.close() }))
        host.sizingOptions = [.preferredContentSize]
        p.contentViewController = host
        if !p.isVisible { p.center() }
        NSApp.activate()
        p.makeKeyAndOrderFront(nil)
        NSAccessibility.post(element: p as Any, notification: .windowCreated)
    }

    func close() { window?.close() }
}

/// The form inside the window: server, end, most actions, what the owner should know, then Cancel and Make Pass.
struct AwayPassForm: View {
    let close: () -> Void
    private let service = SessionAccessService.shared
    @AppStorage("appearance", store: AppDefaults.store) private var appearance = "auto"
    @State private var serverID: UUID?
    @State private var ends = AwayPassWords.defaultEnd(now: Date())
    @State private var cap = AwayPass.defaultCap
    @State private var error: String?
    @State private var making = false
    @State private var stage = ""
    /// The Mac password, only until it's checked. Cleared as soon as Make Pass takes it, when the window closes, when
    /// the app goes to the background, when the screen locks or sleeps, and after a minute without typing.
    @State private var password = ""
    @State private var lastTyped: Date?
    @State private var idleClear: Task<Void, Never>?
    @State private var clearedNote: String?
    @State private var spoken: Task<Void, Never>?
    @FocusState private var pickerFocused: Bool
    @FocusState private var passwordFocused: Bool

    private var offered: [ServerController] { AwayPass.offerable(service.servers()) }
    private var chosen: ServerController? { offered.first { $0.profile.id == serverID } }
    private var accessOn: Bool { service.switchedOn }

    private var scheme: ColorScheme? {
        switch appearance {
        case "light": .light
        case "dark": .dark
        default: nil
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            BeadBandView(height: 6)
            VStack(alignment: .leading, spacing: 14) {
                SheetTitle("Make an Away Pass")
                Text(AwayPassWords.intro).type(.body).foregroundStyle(Theme.ink).fixedSize(horizontal: false, vertical: true)
                if !accessOn {
                    note("exclamationmark.triangle.fill", Theme.warning,
                         "Session access is off, so a pass would have nothing to allow. Turn it on in Settings first.")
                }
                if offered.isEmpty {
                    note("info.circle.fill", Theme.info, "There's no server an away pass can be made for. The Lab and test copies are never offered.")
                } else {
                    choices
                }
                if let error {
                    // Said in words as well as in red: the icon and the opening words carry it without the colour.
                    Label { Text(AwayPassWords.error(error)).type(.body).foregroundStyle(Theme.danger).fixedSize(horizontal: false, vertical: true) } icon: {
                        Image(systemName: "xmark.octagon.fill").foregroundStyle(Theme.danger).accessibilityHidden(true)
                    }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(AwayPassWords.error(error))
                }
                HStack {
                    if making {
                        ProgressView().controlSize(.small).accessibilityLabel("Making the pass")
                        Text(stage).type(.body).foregroundStyle(Theme.muted)
                    }
                    Spacer()
                    Button("Cancel", action: close).buttonStyle(.themed).fixedSize()
                        .keyboardShortcut(.cancelAction)
                        .accessibilityHint("Closes this window. No pass is made.")
                    Button("Make Pass", action: make).buttonStyle(.themedPrimary).fixedSize()
                        .keyboardShortcut(.defaultAction)
                        .disabled(because: makeBlocked)
                }
            }
            .padding(.horizontal, 20).padding(.top, 16).padding(.bottom, 18)
        }
        .frame(width: 540 * Theme.grow)
        .fixedSize(horizontal: false, vertical: true)
        .background(Theme.surface)
        .typeRoot()
        .tint(Theme.accent)
        .preferredColorScheme(scheme)
        .onAppear {
            serverID = offered.first?.id
            pickerFocused = true
        }
        .onDisappear { clearPassword() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in clearPassword() }
        .onReceive(DistributedNotificationCenter.default().publisher(for: OwnerPasswordField.screenLocked)) { _ in clearPassword() }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.screensDidSleepNotification)) { _ in clearPassword() }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.sessionDidResignActiveNotification)) { _ in clearPassword() }
    }

    /// Why Make Pass is greyed out, said as its hint. The end isn't checked here: it's checked at the click.
    private var makeBlocked: String? {
        if making { return "A pass is being made." }
        if !service.switchedOn { return "Turn on session access in Settings first." }
        if service.awayPass != nil { return "An away pass is already running. End it first." }
        if offered.isEmpty { return "There's no server to make a pass for." }
        if chosen == nil { return "Pick a server first." }
        return nil
    }

    @ViewBuilder private var choices: some View {
        Picker("Server", selection: $serverID) {
            ForEach(offered, id: \.profile.id) { server in
                Text(AwayPassWords.shown(server.displayName)).tag(Optional(server.profile.id))
            }
        }
        .focused($pickerFocused)
        .accessibilityHint("The one server the pass covers.")
        .onChange(of: serverID) { error = nil }

        // The range and the spoken line follow the clock while the window is open.
        TimelineView(.periodic(from: .now, by: 30)) { context in
            let now = context.date
            VStack(alignment: .leading, spacing: 6) {
                DatePicker("Ends", selection: $ends,
                           in: now.addingTimeInterval(AwayPass.shortest)...max(now.addingTimeInterval(AwayPass.longest), ends),
                           displayedComponents: [.date, .hourAndMinute])
                    .accessibilityHint("Between 5 minutes and 12 hours from now.")
                HStack(spacing: 8) {
                    Text("Quick:").type(.body).foregroundStyle(Theme.muted).accessibilityHidden(true)
                    ForEach(AwayPassWords.quickHours, id: \.self) { hours in
                        Button(AwayPassWords.quickTitle(hours)) {
                            ends = AwayPassWords.quickEnd(hours: hours, now: Date())
                            Announcer.say(AwayPassWords.endLine(ends: ends, now: Date()), force: true, always: true)
                        }
                        .buttonStyle(.themed).fixedSize()
                        .accessibilityLabel("End in \(AwayPassWords.quickTitle(hours).lowercased())")
                    }
                }
                Text(AwayPassWords.endLine(ends: ends, now: now)).type(.body).foregroundStyle(Theme.ink)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.updatesFrequently)
            }
        }
        .onChange(of: ends) { error = nil; speakEnd() }

        Stepper(AwayPassWords.capLabel(cap), value: $cap, in: AwayPass.caps)
            .accessibilityLabel("Most actions")
            .accessibilityValue("\(cap)")
            .accessibilityHint("How many starts, stops or restarts the pass allows, from 1 to 10.")

        if let server = chosen {
            VStack(alignment: .leading, spacing: 8) {
                Text("Before you make it").type(.label(.semibold)).foregroundStyle(Theme.ink).accessibilityAddTraits(.isHeader)
                let mayPlay = server.sessionPermission.childrenMayPlay
                line(mayPlay ? "figure.and.child.holdinghands" : "person.fill", AwayPassWords.children(server: server.displayName, mayPlay: mayPlay))
                let waiting = AwayPassWords.waiting(server: server.displayName, summaries: server.pending.map(\.summary))
                VStack(alignment: .leading, spacing: 2) {
                    line("tray.full", waiting.line)
                    ForEach(Array(waiting.items.enumerated()), id: \.offset) { _, item in
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Text("•").foregroundStyle(Theme.muted).accessibilityHidden(true)
                            Text(item).type(.body).foregroundStyle(Theme.ink).fixedSize(horizontal: false, vertical: true)
                        }
                        .padding(.leading, 24)
                    }
                }
                line("clock.badge.xmark", AwayPassWords.earlyEnd)
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.raised, in: RoundedRectangle(cornerRadius: Theme.cardRadius))
            .overlay { RoundedRectangle(cornerRadius: Theme.cardRadius).strokeBorder(Theme.border, lineWidth: 1) }
            .accessibilityElement(children: .contain)
        }

        passwordField
    }

    /// The Mac password, last before the buttons, so Return in the field presses Make Pass.
    @ViewBuilder private var passwordField: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(OwnerPasswordWords.label).type(.label(.semibold)).foregroundStyle(Theme.ink).accessibilityHidden(true)
            Text(OwnerPasswordWords.prompt).type(.body).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
                .accessibilityHidden(true)
            // SecureField turns on macOS secure input while it's focused, so other programs can't read the keys typed.
            SecureField(OwnerPasswordWords.label, text: $password, prompt: ThemedPrompt(OwnerPasswordWords.label))
                .labelsHidden().textFieldStyle(.themed).frame(maxWidth: 320)
                .textContentType(.password)
                .focused($passwordFocused)
                .disabled(making)
                .accessibilityLabel(OwnerPasswordWords.label)
                .accessibilityHint(OwnerPasswordWords.hint)
                .onChange(of: password) { typedChanged() }
            if let clearedNote {
                Text(clearedNote).type(.body).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    /// Empties the field and stops the idle timer. Used for every clear except Make Pass taking the password.
    private func clearPassword() {
        idleClear?.cancel()
        idleClear = nil
        lastTyped = nil
        password = ""
    }

    /// Each keystroke restarts the minute. If it runs out with something typed, the field is cleared and the owner told.
    private func typedChanged() {
        idleClear?.cancel()
        guard !password.isEmpty else { lastTyped = nil; return }
        error = nil
        clearedNote = nil
        lastTyped = Date()
        idleClear = Task { @MainActor in
            try? await Task.sleep(for: .seconds(OwnerPasswordField.idle))
            guard !Task.isCancelled, OwnerPasswordField.idleExpired(lastTyped: lastTyped, now: Date()) else { return }
            clearPassword()
            clearedNote = OwnerPasswordWords.clearedIdle
            Announcer.say(OwnerPasswordWords.clearedIdle, force: true)
        }
    }

    private func line(_ symbol: String, _ text: String) -> some View {
        Label { Text(text).type(.body).foregroundStyle(Theme.ink).fixedSize(horizontal: false, vertical: true) } icon: {
            Image(systemName: symbol).foregroundStyle(Theme.muted).accessibilityHidden(true)
        }
    }

    private func note(_ symbol: String, _ color: Color, _ text: String) -> some View {
        Label { Text(text).type(.body).foregroundStyle(Theme.ink).fixedSize(horizontal: false, vertical: true) } icon: {
            Image(systemName: symbol).foregroundStyle(color).accessibilityHidden(true)
        }
    }

    /// Says the end line once the picker has settled, so stepping through minutes doesn't chatter.
    private func speakEnd() {
        spoken?.cancel()
        spoken = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(700))
            guard !Task.isCancelled else { return }
            Announcer.say(AwayPassWords.endLine(ends: ends, now: Date()), force: true)
        }
    }

    private func fail(_ message: String, refocusPassword: Bool = false) {
        error = message
        Announcer.say(AwayPassWords.error(message), urgent: true, force: true, always: true)
        if refocusPassword { passwordFocused = true }
    }

    /// Make Pass. The 5-minute minimum is checked again now, as the service checks it at this moment too. Then macOS
    /// checks the Mac password, the field is cleared, and the proof goes to the service with the choices. The
    /// service's own refusals come back in its words. A refused password puts the focus back in the field.
    private func make() {
        guard !making else { return }
        guard let server = chosen else { fail("Pick a server first."); return }
        if let problem = AwayPassWords.endProblem(ends: ends, now: Date()) { fail(problem); return }
        guard !password.isEmpty else { fail(OwnerPasswordWords.needed, refocusPassword: true); return }
        error = nil
        making = true
        stage = OwnerPasswordWords.checking
        let (end, most, typed) = (ends, cap, password)
        password = ""
        idleClear?.cancel()
        Task { @MainActor in
            defer { making = false }
            let proof: OwnerPassProof
            do {
                proof = try await service.checkOwnerPassword(typed)
            } catch let refusal as AwayPassRefusal {
                fail(refusal.message, refocusPassword: true); return
            } catch {
                fail(OwnerPasswordWords.unavailable, refocusPassword: true); return
            }
            stage = "Reading the server's jars…"
            do {
                try await service.makeAwayPass(server: server, ends: end, cap: most, proof: proof)
                close()
            } catch let refusal as AwayPassRefusal {
                fail(refusal.message)
            } catch {
                fail(error.localizedDescription)
            }
        }
    }
}

/// The away pass in Settings: what it is, the pass now running with its actions, or a button to make one, and how the
/// last one ended.
struct AwayPassSection: View {
    private let service = SessionAccessService.shared

    var body: some View {
        Section {
            Text(AwayPassWords.intro).type(.body).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
            // Only while there's something to say, so the form has no empty row.
            if service.awayPass != nil || service.lastAwayPass != nil {
            TimelineView(.periodic(from: .now, by: 30)) { context in
                let last = service.lastAwayPass.map { (serverName: $0.pass.serverName, why: $0.why, at: $0.at) }
                let menu = AwayPassWords.menu(pass: service.awayPass, last: last, accessOn: service.switchedOn, now: context.date)
                VStack(alignment: .leading, spacing: 6) {
                    if let status = menu.status {
                        Label { Text(status).type(.body).foregroundStyle(Theme.ink).fixedSize(horizontal: false, vertical: true) } icon: {
                            Image(systemName: "figure.walk.departure").foregroundStyle(Theme.accent).accessibilityHidden(true)
                        }
                        if !menu.actions.isEmpty {
                            Text("Went ahead under the pass, newest first:").type(.label(.semibold)).foregroundStyle(Theme.ink)
                            ForEach(Array(menu.actions.enumerated()), id: \.offset) { _, a in
                                Text(a).type(.body).foregroundStyle(Theme.ink)
                            }
                        }
                    } else if let ended = menu.ended {
                        Text(ended).type(.body).foregroundStyle(Theme.ink).fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            }
            if service.awayPass != nil {
                Button(AwayPassWords.endTitle) { service.endAwayPass(.revoked) }
                    .accessibilityHint("Ends the pass now. Sessions ask again before starting, stopping or restarting.")
            } else {
                Button(AwayPassWords.makeButton) { AwayPassWindow.shared.show() }
                    .disabled(because: service.switchedOn ? nil : "Turn on session access above first.")
                if !service.switchedOn {
                    // Said on screen too, since a greyed-out button doesn't say why by itself.
                    Text("Turn on session access above first.").type(.body).foregroundStyle(Theme.muted)
                }
            }
        } header: {
            Text("Away pass")
        } footer: {
            Text("One pass at a time, for one server, from 5 minutes to 12 hours. It's kept in memory only, never in a file, and every action it lets through is in the record of calls above, with a notice.")
                .type(.body).foregroundStyle(Theme.muted)
        }
    }
}
