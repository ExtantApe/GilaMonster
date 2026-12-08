import AppKit
import GilaMonsterCore
import SwiftUI

struct ConsolePage: View {
    let server: ServerController
    @State private var filter = ""
    @State private var minimumLevel: LogLevel = .debug
    @State private var follow = true
    @State private var command = ""
    @State private var history: [String] = []
    @State private var historyIndex: Int?
    /// Text of more than one line, shown in full before it's sent (K1132, security review F1 and F2).
    @State private var confirming: ConsoleBlock.Plan?
    @FocusState private var commandFocused: Bool
    @AppStorage(TextZoom.key, store: AppDefaults.store) private var textSize = TextZoom.standard

    var body: some View {
        VStack(spacing: 0) {
            FlowRow(spacing: 10) {
                TextField("Filter", text: $filter, prompt: ThemedPrompt("Filter lines"))
                    .textFieldStyle(.themed).frame(width: 200, height: Theme.controlHeight)
                Picker("Show", selection: $minimumLevel) {
                    Text("All").tag(LogLevel.debug)
                    Text("Warnings").tag(LogLevel.warn)
                    Text("Errors").tag(LogLevel.error)
                }
                .pickerStyle(.segmented).labelsHidden().frame(width: 210, height: Theme.controlHeight)
                .accessibilityLabel("Show")
                Toggle("Follow", isOn: $follow).toggleStyle(.checkbox).fixedSize()
                    .frame(height: Theme.controlHeight)
                    .helped("Keep the newest output in view")
                TextSizeButtons(size: $textSize)
                Button("Copy All") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(server.console.map(\.text).joined(separator: "\n"), forType: .string)
                }
                .buttonStyle(.themed)
                Button("Clear") { server.clearConsole() }.buttonStyle(.themed)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(12)

            ConsoleTextView(lines: visible, signature: "\(filter)|\(minimumLevel.rawValue)|\(textSize)", follow: follow, size: textSize)
                .overlay { Rectangle().strokeBorder(Theme.border, lineWidth: 1) }
                .overlay {
                    if visible.isEmpty {
                        if server.console.isEmpty {
                            EmptyMessage(icon: "terminal", title: server.state.isLive ? "Waiting for output" : "The server is stopped",
                                         detail: server.state.isLive ? "Lines appear here as the server writes them." : "Its output appears here when it starts.")
                        } else {
                            EmptyMessage(icon: "line.3.horizontal.decrease", title: "No lines match", detail: "Clear the filter or choose All to see every line.")
                        }
                    }
                }

            HStack(spacing: 8) {
                Image(systemName: "chevron.right").foregroundStyle(Theme.accent).accessibilityHidden(true)
                TextField("Command", text: $command, prompt: Text(server.state.isLive ? "Type a command, such as list or say Hello" : "Start the server to send commands"))
                    .textFieldStyle(.plain)
                    .type(.mono)
                    .focused($commandFocused)
                    .disabled(!server.state.isLive)
                    .onSubmit(send)
                    // History steps while the field holds one line, or a block recalled from history and left as it
                    // was, so a freshly pasted block isn't swapped out and a recalled one doesn't trap the arrows.
                    .onKeyPress(.upArrow) { guard canStep else { return .ignored }; step(-1); return .handled }
                    .onKeyPress(.downArrow) { guard canStep else { return .ignored }; step(1); return .handled }
                    .accessibilityLabel("Server command")
                    .accessibilityHint("Paste several lines to send them in order, up to \(ConsoleBlock.maxLines). You'll see every line before they go.")
                if !server.consoleBlockLeft.isEmpty {
                    Text("\(server.consoleBlockLeft.count) to go").type(.mono).foregroundStyle(Theme.muted)
                        .accessibilityHidden(true)
                    Button("Stop Sending") { server.cancelConsoleBlock() }.buttonStyle(.themed)
                        .accessibilityHint("\(server.consoleBlockLeft.count) lines of the block are still to be sent.")
                }
                Button("Send", action: send).buttonStyle(.themed).disabled(command.isEmpty || !server.state.isLive)
            }
            .padding(12)
            .background(Theme.surface)
        }
        .onAppear { commandFocused = server.state.isLive }
        .sheet(item: $confirming) { plan in
            ConsoleBlockSheet(plan: plan, server: server.displayName) { yes in
                confirming = nil
                if yes { deliver(approved: plan) }
            }
        }
    }

    private var canStep: Bool {
        !command.contains(where: \.isNewline) || historyIndex.map { history.indices.contains($0) && history[$0] == command } == true
    }

    private var visible: [ConsoleLine] {
        let needle = filter.lowercased()
        return server.console.filter {
            $0.level >= minimumLevel && (needle.isEmpty || $0.text.lowercased().contains(needle))
        }
    }

    private func send() {
        guard !command.isEmpty else { return }
        // Text of more than one line is shown in full first; a refused one goes straight on, so the console says why.
        if case let .success(plan) = ConsoleBlock.plan(command), plan.needsYes, server.consoleBlockLeft.isEmpty {
            confirming = plan
            return
        }
        deliver(approved: nil)
    }

    private func deliver(approved: ConsoleBlock.Plan?) {
        // The core sends text of several lines only when it still reads as the plan the owner said yes to.
        guard !command.isEmpty, server.sendConsole(command, approved: approved) else { return }
        if history.last != command { history.append(command) }
        if history.count > 100 { history.removeFirst() }
        command = ""
        historyIndex = nil
    }

    private func step(_ delta: Int) {
        guard !history.isEmpty else { return }
        let next = (historyIndex ?? history.count) + delta
        if next >= history.count {
            historyIndex = nil
            command = ""
        } else {
            historyIndex = max(0, next)
            command = history[historyIndex!]
        }
    }
}

/// AppKit text view: selectable across lines, cheap to append to, and read properly by VoiceOver.
struct ConsoleTextView: NSViewRepresentable {
    let lines: [ConsoleLine]
    let signature: String
    let follow: Bool
    var size = TextZoom.standard

    final class Coordinator {
        var lastID = -1
        var signature = ""
        var firstID = -1
        var drawn = 0
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSTextView.scrollableTextView()
        let text = scroll.documentView as! NSTextView
        text.isEditable = false
        text.setAccessibilityLabel("Server output")
        text.setAccessibilityRole(.textArea)
        text.isRichText = false
        text.usesFontPanel = false
        text.drawsBackground = true
        text.backgroundColor = NSColor(Theme.surface)
        text.textContainerInset = NSSize(width: 8, height: 8)
        text.layoutManager?.allowsNonContiguousLayout = true
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let text = scroll.documentView as? NSTextView, let storage = text.textStorage else { return }
        let c = context.coordinator
        // Rebuild when the filter changes or trimming has left too much behind; otherwise just append.
        let trimmedAway = (lines.first?.id ?? -1) != c.firstID && c.drawn > lines.count + 500
        let reset = c.signature != signature || lines.last.map { $0.id < c.lastID } ?? (c.lastID >= 0) || trimmedAway
        if reset {
            storage.setAttributedString(NSAttributedString())
            c.lastID = -1
            c.drawn = 0
            c.signature = signature
        }
        let fresh = lines.drop { $0.id <= c.lastID }
        guard !fresh.isEmpty else { return }
        let block = NSMutableAttributedString()
        for line in fresh { block.append(Self.render(line, size: size)) }
        storage.beginEditing()
        storage.append(block)
        storage.endEditing()
        c.lastID = lines.last?.id ?? -1
        c.firstID = lines.first?.id ?? -1
        c.drawn += fresh.count
        if follow { text.scrollToEndOfDocument(nil) }
    }

    private static func render(_ line: ConsoleLine, size: Double) -> NSAttributedString {
        let font = NSFont.monospacedSystemFont(ofSize: size, weight: .regular)
        let color: Color
        switch (line.origin, line.level) {
        case (_, .error): color = Theme.danger
        case (_, .warn): color = Theme.warning
        case (.command, _): color = Theme.accent
        case (.wrapper, _): color = Theme.info
        default: color = Theme.ink
        }
        return NSAttributedString(string: line.displayText + "\n", attributes: [.font: font, .foregroundColor: NSColor(color)])
    }
}

/// Smaller and larger text, with Command-minus and Command-plus. Larger answers both + and = so it works without Shift.
struct TextSizeButtons: View {
    @Binding var size: Double
    var body: some View {
        HStack(spacing: 4) {
            Button { size = TextZoom.smaller(size) } label: { Image(systemName: "textformat.size.smaller") }
                .buttonStyle(.themed).keyboardShortcut("-", modifiers: .command)
                .disabled(size <= TextZoom.range.lowerBound)
                .helped("Smaller text (Command-minus)").accessibilityLabel("Smaller text")
            Button { size = TextZoom.larger(size) } label: { Image(systemName: "textformat.size.larger") }
                .buttonStyle(.themed).keyboardShortcut("+", modifiers: .command)
                .disabled(size >= TextZoom.range.upperBound)
                .helped("Larger text (Command-plus)").accessibilityLabel("Larger text")
            Button("") { size = TextZoom.larger(size) }.keyboardShortcut("=", modifiers: .command)
                .frame(width: 0, height: 0).opacity(0).accessibilityHidden(true)
        }
        .accessibilityElement(children: .contain)
    }
}

extension ConsoleBlock.Plan: @retroactive Identifiable {
    public var id: [String] { lines + ["\u{0}"] + afterEnd }
}

/// Every line of a block, in full, wrapping, selectable and scrolling, before any of it is sent (security review F1).
/// Esc or Cancel keeps the text in the field. Send has no Return shortcut, so the Return that opened this can't also
/// answer it.
private struct ConsoleBlockSheet: View {
    let plan: ConsoleBlock.Plan
    let server: String
    let answer: (Bool) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            SheetTitle(ConsoleBlock.confirmTitle(plan, server: server))
            // Each line's number sits in a column of its own and the line wraps beside it, so a wrapped part hangs
            // under its own text and can't pass for a numbered line. Each line is set apart left to right, so
            // right-to-left letters can't reorder it on screen (K1004).
            ScrollView {
                Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 8, verticalSpacing: 6) {
                    ForEach(Array(ConsoleBlock.confirmRows(plan).enumerated()), id: \.offset) { _, row in
                        GridRow {
                            Text(verbatim: row.number)
                                .type(.mono)
                                .foregroundStyle(Theme.muted)
                                .gridColumnAlignment(.trailing)
                                .accessibilityHidden(true)
                            // VoiceOver reads each line once, from its text cell, as "Line N: ..."; the number cell
                            // is hidden, so the number isn't read twice (K1004 review).
                            Text(verbatim: row.text)
                                .type(.mono)
                                .foregroundStyle(Theme.ink)
                                .fixedSize(horizontal: false, vertical: true)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .environment(\.layoutDirection, .leftToRight)
                                .accessibilityLabel(row.spoken)
                        }
                    }
                }
                .textSelection(.enabled)
                .padding(10)
            }
            .frame(minHeight: 120, maxHeight: 360 * Theme.textFactor)
            .background(Theme.surface)
            .accessibilityElement(children: .contain)
            .accessibilityLabel("The lines to send")
            Text(ConsoleBlock.confirmNote(plan))
                .foregroundStyle(Theme.muted)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button("Cancel") { answer(false) }.buttonStyle(.themed).keyboardShortcut(.cancelAction)
                Button(plan.lines.count == 1 ? "Send 1 Line" : "Send \(plan.lines.count) Lines") { answer(true) }
                    .buttonStyle(.themedPrimary)
            }
        }
        .padding(20)
        .frame(width: Theme.sheet(560))
    }
}
