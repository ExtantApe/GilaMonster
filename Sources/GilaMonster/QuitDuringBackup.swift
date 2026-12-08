import AppKit
import GilaMonsterCore
import SwiftUI

// Quitting during a backup (owner, 2026-11-15, D215): "if you quit, restart, log out or shut down while a backup runs,
// GilaMonster asks first and shows progress and time left." Wait quits when it's done; Cancel and quit stops it and
// deletes only that run's unfinished file; Keep using cancels the quit.

enum QuitChoice: Equatable { case wait, cancelAndQuit, keepUsing }

/// The question's three buttons, and the empty space Wait leaves once it's clicked.
enum QuitButton: Hashable { case keepUsing, cancelAndQuit, wait, waitSpace }

extension QuitReason {
    /// The question's heading.
    var backupHeading: String { heading(for: "a backup is still running") }
    /// The heading when only a test copy is being made (K935).
    var testCopyHeading: String { heading(for: "a test copy is still being made") }

    /// The heading for what's still going on, as a whole clause.
    func heading(for still: String) -> String {
        switch self {
        case .user: return still.prefix(1).uppercased() + still.dropFirst()
        case .shutdown: return "Your Mac is shutting down, but \(still)"
        case .restart: return "Your Mac is restarting, but \(still)"
        case .logout: return "You're logging out, but \(still)"
        }
    }
}

@MainActor @Observable final class QuitDuringBackupState {
    var reason: QuitReason
    var progress: [BackupProgress] = []
    /// A test copy is being made of a server (K935).
    var testCopy = false
    var waiting = false
    /// Why the last press was ignored, shown above the buttons until the next press (K903 review): the announcement
    /// alone reaches only VoiceOver, so a keyboard user who sees the screen saw nothing happen.
    var refusal: String?
    /// While the quit is held after a refused Keep Using (K1004): the line saying how long is left.
    var holding: String?
    var now = Date()
    init(reason: QuitReason, progress: [BackupProgress] = []) { self.reason = reason; self.progress = progress }
}

struct QuitDuringBackupView: View {
    let state: QuitDuringBackupState
    let choose: (QuitChoice) -> Void
    /// Told where each button is in the window, for the snapshot's check that nothing slides into Wait's place.
    var buttonFrames: ((QuitButton, CGRect) -> Void)? = nil
    /// Where the keyboard focus and the VoiceOver cursor go once Wait is clicked: Keep Using, the safe button, so a
    /// second key or VoiceOver press can't land on Cancel Backup and Quit (K860 review).
    @FocusState private var focus: QuitButton?
    @AccessibilityFocusState private var voiceOver: QuitButton?
    /// Each button's width as drawn, so the panel is never narrower than its widest button (K903).
    @State private var buttonWidths: [QuitButton: CGFloat] = [:]

    private func reported(_ button: QuitButton) -> some ViewModifier { FrameReport(button: button, report: buttonFrames) }
    private func measured(_ button: QuitButton) -> some ViewModifier { WidthReport { [button] width in buttonWidths[button] = width } }

    /// Only a test copy is running, no backup (K935).
    private var testCopyOnly: Bool { state.progress.isEmpty && state.testCopy }

    /// The sentence at the top: a test copy says so when no backup is running (K935).
    private var heading: String {
        testCopyOnly ? state.reason.testCopyHeading : state.reason.backupHeading
    }

    /// One of the three buttons, drawn and keyed as its QuitButtonSpec says. A destructive one is drawn in the danger
    /// colour and outline colour, the same shape and size as the others.
    private func quitButton(_ spec: QuitButtonSpec, _ choice: QuitChoice) -> some View {
        Button(spec.label, role: spec.role == .destructive ? .destructive : nil) { choose(choice) }
            .buttonStyle(ThemeButtonStyle(kind: spec.role.kind)).keyboardShortcut(spec.key.shortcut).fixedSize()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            // A whole sentence, so it is set as written and wraps (K820 review): never in capitals.
            Text(heading).type(.title(15, .title3)).foregroundStyle(Theme.ink).fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
            ForEach(Array(state.progress.enumerated()), id: \.offset) { _, p in
                VStack(alignment: .leading, spacing: 6) {
                    Text(p.words(now: state.now)).foregroundStyle(Theme.ink)
                    if let f = p.fraction { ProgressView(value: f) } else { ProgressView().progressViewStyle(.linear) }
                }
                .accessibilityElement(children: .combine)
            }
            if state.testCopy {
                Text("A test copy of a server is being made. Cancelling it deletes the unfinished copy and turns the server's saving back on.")
                    .foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
            }
            if let holding = state.holding {
                Text(holding).foregroundStyle(Theme.ink).fixedSize(horizontal: false, vertical: true)
            } else if state.waiting {
                Text(QuitButtons.waiting(backups: !state.progress.isEmpty, testCopy: state.testCopy, reason: state.reason))
                    .foregroundStyle(Theme.ink).fixedSize(horizontal: false, vertical: true)
            } else if state.progress.isEmpty, state.testCopy {
                Text("Quitting now would stop it part way. Wait to finish it, then quit. Or cancel it. Either way, running servers are stopped with a save.")
                    .foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
            } else {
                Text("Quitting now would stop it part way. Wait to finish it, then quit. Or cancel it: only this backup's unfinished file is deleted, and your earlier backups stay. Either way, running servers are stopped with a save.")
                    .foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
            }
            // Each button is as wide as its label, and the row wraps when the three don't fit (K820 review: two of
            // them were cut short at the default text size). They are GilaMonster's own buttons, which grow with the
            // text in height, padding and font (K903): the system's buttons kept one height at every text size. The
            // panel is at least as wide as the widest of them, so no label is cut.
            // Once Wait is clicked its place stays, empty and the same size (K860 review). The row hugs the trailing
            // edge, so without it Cancel Backup and Quit slid into Wait's spot, and a second click on the same place
            // cancelled the backup and quit. The empty place can't be pressed, focused or read out. While a done quit
            // is held (K1004), Wait is back in its place, live, since the hold line says Wait quits now.
            // The words, kinds and keys come from QuitButtons in GilaMonsterCore, where the check holds them (K903
            // review): Cancel and Quit is destructive and has no key, so it is never the default; Return presses Wait,
            // and Escape presses Keep Using.
            // A refused press says why on screen as well as out loud. It sits above the buttons, not under them:
            // the panel keeps its bottom edge when it grows, so a line here never moves a button under the pointer.
            if let refusal = state.refusal {
                Label(refusal, systemImage: "exclamationmark.circle").foregroundStyle(Theme.ink).fixedSize(horizontal: false, vertical: true)
            }
            WrapRow(trailing: true) {
                quitButton(QuitButtons.keepUsing, .keepUsing).modifier(reported(.keepUsing)).modifier(measured(.keepUsing))
                    .focused($focus, equals: .keepUsing).accessibilityFocused($voiceOver, equals: .keepUsing)
                quitButton(QuitButtons.cancel(testCopyOnly: testCopyOnly), .cancelAndQuit).modifier(reported(.cancelAndQuit)).modifier(measured(.cancelAndQuit))
                if state.waiting, state.holding == nil {
                    Button(QuitButtons.wait.label) {}.buttonStyle(.themedPrimary).fixedSize().hidden().disabled(true).accessibilityHidden(true).modifier(reported(.waitSpace)).modifier(measured(.waitSpace))
                } else {
                    quitButton(QuitButtons.wait, .wait).modifier(reported(.wait)).modifier(measured(.wait))
                }
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
            .onChange(of: state.waiting) { _, waiting in
                if waiting { focus = .keepUsing; voiceOver = .keepUsing }
            }
        }
        .padding(QuitPanelPlacement.padding)
        .frame(width: QuitPanelPlacement.width(sheet: Theme.sheet(480), widestButton: buttonWidths.values.max() ?? 0))
        // The buttons keep their place when the words above get shorter: the content sits at the bottom of the
        // window until the window is fitted to it, which keeps its bottom edge (K860 review).
        .frame(maxHeight: .infinity, alignment: .bottom)
        .background(Theme.background)
        .typeRoot()
    }
}

extension QuitRole {
    /// The app's button drawing for each kind.
    var kind: ThemeButtonStyle.Kind {
        switch self {
        case .plain: .secondary
        case .primary: .primary
        case .destructive: .danger
        }
    }
}

extension QuitKey {
    /// The key that presses the button, or none.
    var shortcut: KeyboardShortcut? {
        switch self {
        case .none: nil
        case .escape: .cancelAction
        case .returnKey: .defaultAction
        }
    }
}

/// Reports a button's width as drawn.
private struct WidthReport: ViewModifier {
    let report: (CGFloat) -> Void
    func body(content: Content) -> some View {
        content.onGeometryChange(for: CGFloat.self, of: { $0.size.width }) { report($0) }
    }
}

/// Reports a button's frame in the window, when someone asked for it.
private struct FrameReport: ViewModifier {
    let button: QuitButton
    let report: ((QuitButton, CGRect) -> Void)?
    func body(content: Content) -> some View {
        if let report {
            content.onGeometryChange(for: CGRect.self, of: { $0.frame(in: .global) }) { report(button, $0) }
        } else {
            content
        }
    }
}

/// The question's panel. In the snapshot it can sit far off every real screen.
private final class QuitPanel: NSPanel {
    #if DEBUG
    var unconstrained = false
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        unconstrained ? frameRect : super.constrainFrameRect(frameRect, to: screen)
    }
    #endif
}

/// Shows the question in a panel of its own, keeps the progress current, and answers once.
@MainActor final class QuitDuringBackup {
    private static var current: QuitDuringBackup?
    private let state: QuitDuringBackupState
    private var panel: NSPanel?
    private var timer: Timer?
    private var answers: [(QuitChoice) -> Void]
    /// What Cancel Backup and Quit stops. The real backups, except in the snapshot's made-up question.
    private let cancelBackups: () -> Void
    /// When Wait was clicked, on the uptime clock (which never jumps with the Mac's clock), for the guard on Cancel
    /// Backup and Quit. Minus infinity until then, so the guard holds nothing back before Wait.
    private var waitChosen = -TimeInterval.infinity
    /// A Keep Using press was refused by the guard and nothing has been pressed since (K1004).
    private var keepUsingRefused = false
    /// When a held quit goes ahead, on the uptime clock, or nil when the quit isn't held (K1004).
    private var holdUntil: TimeInterval?
    #if DEBUG
    /// Set for the snapshot's made-up question: where the panel goes, far off every real screen. With it set the panel
    /// is invisible, takes no clicks, starts no timer and never becomes the current question, and its answer leaves a
    /// real question alone.
    private var previewOrigin: CGPoint?
    private(set) var previewFrames: [QuitButton: CGRect] = [:]
    var previewPanel: NSPanel? { panel }
    #endif

    private init(state: QuitDuringBackupState, cancelBackups: @escaping () -> Void, done: @escaping (QuitChoice) -> Void) {
        self.state = state
        self.cancelBackups = cancelBackups
        answers = [done]
    }

    /// Asks, unless no backup is running, which answers `.cancelAndQuit` at once (there's nothing to cancel).
    /// `.wait` is answered only once every backup has finished. A second quit while it's open joins the first.
    static func ask(_ reason: QuitReason, done: @escaping (QuitChoice) -> Void) {
        guard Backups.writing || TrialCopies.copying else { done(.cancelAndQuit); return }
        if let current {
            current.answers.append(done)
            current.panel?.makeKeyAndOrderFront(nil)
            return
        }
        let state = QuitDuringBackupState(reason: reason, progress: Backups.running())
        state.testCopy = TrialCopies.copying
        let asker = QuitDuringBackup(state: state,
                                     cancelBackups: { _ = Backups.cancelInFlight() }, done: done)
        current = asker
        asker.show()
    }

    private func show() {
        var frames: ((QuitButton, CGRect) -> Void)? = nil
        #if DEBUG
        if previewOrigin != nil { frames = { [weak self] button, frame in self?.previewFrames[button] = frame } }
        #endif
        let host = NSHostingView(rootView: QuitDuringBackupView(state: state, choose: { [weak self] in self?.chose($0) }, buttonFrames: frames).tint(Theme.accent))
        let panel = QuitPanel(contentRect: NSRect(origin: .zero, size: host.fittingSize), styleMask: [.titled], backing: .buffered, defer: false)
        panel.title = "Quit GilaMonster"
        panel.contentView = host
        panel.isReleasedWhenClosed = false
        panel.level = .modalPanel
        self.panel = panel
        #if DEBUG
        if let previewOrigin {
            panel.level = .normal; panel.alphaValue = 0; panel.ignoresMouseEvents = true; panel.unconstrained = true
            panel.setFrameOrigin(previewOrigin)
            panel.orderBack(nil)
            return
        }
        #endif
        panel.center()
        NSApp.activate()
        panel.makeKeyAndOrderFront(nil)
        // Once the buttons have been measured, the panel fits them, on the screen.
        DispatchQueue.main.async { [weak self] in self?.fit() }
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
    }

    private func tick() {
        state.now = Date()
        state.progress = Backups.running()
        state.testCopy = TrialCopies.copying
        // Done: the quit that was asked for goes ahead, whether or not Wait was clicked. A Keep Using press refused
        // just before holds it a few seconds, so a deliberate press can be made again (K1004). A backup that starts
        // again during the hold ends the hold, so Wait goes back to waiting for it.
        guard TrialCopies.waitIsOver(backupsRunning: state.progress.count) else {
            holdUntil = nil
            state.holding = nil
            fit()
            return
        }
        let now = ProcessInfo.processInfo.systemUptime
        let length = QuitButtons.holdLength(voiceOver: NSWorkspace.shared.isVoiceOverEnabled)
        switch QuitButtons.afterDone(now: now, holding: holdUntil, keepUsingRefused: keepUsingRefused, length: length) {
        case .quit: finish(.wait)
        case let .hold(until):
            let first = holdUntil == nil
            holdUntil = until
            state.refusal = nil
            state.holding = QuitButtons.doneHolding(secondsLeft: Int((until - now).rounded(.up)))
            // Said once, at the normal priority, so it queues after the refusal that was just said urgently instead
            // of cutting it off (K1004 review).
            if first, let holding = state.holding { Announcer.say(holding, force: true) }
            fit()
        }
    }

    /// Fits the panel to its content, keeping its bottom edge, so the buttons stay where they are (K860 review). It
    /// moves only as far as it must to stay on the screen's usable area (K903): grown taller or wider by larger text,
    /// it never runs off the top or the side.
    private func fit() {
        guard let panel, let host = panel.contentView else { return }
        var frame = panel.frameRect(forContentRect: NSRect(origin: .zero, size: host.fittingSize))
        frame.origin = panel.frame.origin
        frame = QuitPanelPlacement.fitted(frame, to: frame.size, visible: visibleArea)
        if frame != panel.frame { panel.setFrame(frame, display: true) }
    }

    /// The usable area of the screen the panel is on, clear of the menu bar and the Dock. None for the snapshot's
    /// made-up question, which sits off every screen on purpose.
    private var visibleArea: CGRect? {
        #if DEBUG
        if previewOrigin != nil { return nil }
        #endif
        return (panel?.screen ?? NSScreen.main)?.visibleFrame
    }

    /// Answers a button. Says whether the press counted: a press of Cancel Backup and Quit or Keep Using in the moment
    /// after Wait was clicked is ignored, so a double click, a second key press or a second VoiceOver press on Wait can
    /// never cancel the backup or drop the quit. Every press is held to the Allow prompt's 0.8 second guard, whatever it
    /// came from, and an ignored one is said out loud and shown above the buttons.
    @discardableResult
    func chose(_ choice: QuitChoice) -> Bool {
        state.refusal = nil
        keepUsingRefused = false
        switch choice {
        case .wait:
            // While a done quit is held, Wait quits now (K1004), but only if everything is still done at the press:
            // a backup that started since the last tick ends the hold, and Wait goes back to waiting for it.
            if holdUntil != nil {
                switch QuitButtons.waitInHold(waitIsOver: TrialCopies.waitIsOver(backupsRunning: Backups.running().count)) {
                case .quitNow: finish(.wait)
                case .backToWaiting:
                    holdUntil = nil
                    state.holding = nil
                    fit()
                }
                return true
            }
            if !state.waiting {
                waitChosen = ProcessInfo.processInfo.systemUptime
                // Said, as Cancel's refusal is, so a VoiceOver user hears what Wait did (K903 review).
                // Urgent, so the focus moving to Keep Using straight after doesn't cut it off.
                Announcer.say(QuitButtons.waitChosen(backups: !state.progress.isEmpty, testCopy: state.testCopy, reason: state.reason), urgent: true, force: true)
            }
            state.waiting = true
            DispatchQueue.main.async { [weak self] in self?.fit() }   // after this layout pass, not during it
        case .cancelAndQuit:
            guard SessionAskPlacement.acceptsAnyPress(sinceChange: ProcessInfo.processInfo.systemUptime - waitChosen) else {
                refuse(QuitButtons.cancelIgnored(backups: !state.progress.isEmpty, testCopy: state.testCopy))
                return false
            }
            cancelBackups()
            finish(.cancelAndQuit)
        case .keepUsing:
            // Focus moves to Keep Using after Wait, so a quick second press of Wait would land here and silently drop
            // the quit. It waits out the same guard, and says so (K903 review).
            guard SessionAskPlacement.acceptsAnyPress(sinceChange: ProcessInfo.processInfo.systemUptime - waitChosen) else {
                refuse(QuitButtons.keepUsingIgnored(backups: !state.progress.isEmpty, testCopy: state.testCopy, reason: state.reason))
                keepUsingRefused = true
                return false
            }
            finish(.keepUsing)
        }
        return true
    }

    /// An ignored press, said out loud and shown above the buttons until the next press. The panel grows upward to
    /// fit it, keeping its bottom edge, so the buttons stay where they were.
    private func refuse(_ why: String) {
        Announcer.say(why, urgent: true, force: true)
        state.refusal = why
        DispatchQueue.main.async { [weak self] in self?.fit() }
    }

    #if DEBUG
    /// The snapshot's made-up question (K860 review): the real panel and its real answers, far off every real screen,
    /// with a made-up backup and nothing to cancel. `cancelled` is called where Cancel Backup and Quit would stop the
    /// backups.
    static func preview(_ state: QuitDuringBackupState, origin: CGPoint, cancelled: @escaping () -> Void) -> QuitDuringBackup {
        let asker = QuitDuringBackup(state: state, cancelBackups: cancelled, done: { _ in })
        asker.previewOrigin = origin
        asker.show()
        return asker
    }

    func previewClose() { panel?.orderOut(nil) }
    #endif

    private func finish(_ choice: QuitChoice) {
        timer?.invalidate()
        panel?.orderOut(nil)
        // Only this question stops being the current one: a snapshot's made-up question never was (K860 review).
        if Self.current === self { Self.current = nil }
        let all = answers
        answers = []
        all.forEach { $0(choice) }
    }
}
