import Foundation

// Several lines typed or pasted into the owner's own console (K1132, K1080, owner request 2026-12-07).
//
// Only the console page in GilaMonster's window uses this. A session's run call stays one command per call and still
// refuses any line break (ConsoleTiers.decide), and ServerController.send still refuses one too, so a block can only
// reach the server through ServerController.sendConsole, line by line, after the owner has seen every line of it.
//
// The block is split on line breaks (LF, CR, CRLF, and the Unicode line and paragraph separators a rich-text paste can
// carry). Each line is trimmed and blank lines are dropped. Any other control character, or an invisible format
// character such as a zero-width space or a bidi control, refuses the whole block, so nothing is sent. A line that
// stops or restarts the server ends the block: it goes last and the lines after it aren't sent.

public enum ConsoleBlock {
    /// The most lines one block may hold, after blank lines are dropped.
    public static let maxLines = 50
    /// The longest one line may be. Minecraft itself takes at most 32,500 characters in a command block, so no real
    /// command is longer.
    public static let maxLineLength = 32_500
    /// The most characters a block of several lines may hold in all, so the owner can read every line of it in full
    /// before saying yes (security review F1). A single line has only the line limit above.
    public static let maxBlockCharacters = 8_000
    /// The wait between lines. The console says nothing when a command is done, so a short gap keeps them in order
    /// without holding the owner up.
    public static let gap: Duration = .milliseconds(500)

    /// The scalars that end a line here. Everything else under 0x20, 0x7F and the C1 controls (0x80 to 0x9F, NEL among
    /// them) is refused.
    static let lineBreaks: Set<UInt32> = [0x0A, 0x0D, 0x2028, 0x2029]

    public enum Problem: Error, Equatable, Sendable {
        case control(line: Int)
        case format(line: Int)
        case tooLong(line: Int)
        case tooMany(Int)
        case tooLongToShow(Int)

        public var message: String {
            switch self {
            case let .control(line):
                "Not sent: line \(line) has a control character, such as a tab inside the command. Take it out and send again. Nothing in the block was sent."
            case let .format(line):
                "Not sent: line \(line) has an invisible character, such as a zero-width space or a text direction mark, so it may not be what it looks like. Type it again and send. Nothing in the block was sent."
            case let .tooLong(line):
                "Not sent: line \(line) is longer than \(ConsoleBlock.maxLineLength.formatted()) characters, more than Minecraft takes in one command. Nothing in the block was sent."
            case let .tooMany(n):
                "Not sent: the block has \(n) lines, and the console takes at most \(ConsoleBlock.maxLines) at once. Send it in smaller parts. Nothing was sent."
            case let .tooLongToShow(n):
                "Not sent: the block has \(n.formatted()) characters, too many to show you in full before it's sent. Blocks of several lines take at most \(ConsoleBlock.maxBlockCharacters.formatted()). Send it in smaller parts. Nothing was sent."
            }
        }
    }

    public struct Plan: Equatable, Sendable {
        /// The lines to send, in order, trimmed. When one stops or restarts the server it's the last one.
        public var lines: [String]
        /// Lines after a stop or restart, which won't be sent.
        public var afterEnd: [String]
        /// The ending line's number among `lines`, from 1, or nil.
        public var endAt: Int? { lines.last.map(ConsoleBlock.endsBlock) == true ? lines.count : nil }
        /// True when the text held more than one line, so the owner sees it all before it goes (security review F2).
        public var needsYes: Bool { lines.count + afterEnd.count > 1 }
    }

    /// Splits the text into lines on the line breaks above, keeping every line, blank ones included.
    public static func split(_ raw: String) -> [String] {
        var out: [String] = []
        var current = String.UnicodeScalarView()
        for scalar in raw.unicodeScalars {
            if lineBreaks.contains(scalar.value) {
                out.append(String(current))
                current = String.UnicodeScalarView()
            } else {
                current.append(scalar)
            }
        }
        out.append(String(current))
        return out
    }

    /// True for any scalar a console command can't hold: under 0x20, 0x7F, and 0x80 to 0x9F.
    public static func isControl(_ scalar: Unicode.Scalar) -> Bool {
        scalar.value < 0x20 || (0x7F...0x9F).contains(scalar.value)
    }

    /// True for an invisible format character (Unicode category Cf): zero-width spaces and joiners, bidi controls,
    /// the Arabic letter mark, the byte order mark and the like. They can make a line read differently from what's sent.
    public static func isFormat(_ scalar: Unicode.Scalar) -> Bool {
        scalar.properties.generalCategory == .format
    }

    /// A line that stops or restarts the server, under any namespace or capitalization and in any word, so
    /// `execute run stop` and `spigot:restart` count (ConsoleTiers.isPower). Nothing after it is sent.
    public static func endsBlock(_ line: String) -> Bool { ConsoleTiers.isPower(line) }

    /// What would be sent, or why nothing will be. Spaces and tabs at either end of a line are trimmed first, so an
    /// indented paste is fine; a control or format character inside a line refuses the block.
    public static func plan(_ raw: String) -> Result<Plan, Problem> {
        let lines = split(raw).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        guard lines.count <= maxLines else { return .failure(.tooMany(lines.count)) }
        for (i, line) in lines.enumerated() {
            if line.unicodeScalars.contains(where: isControl) { return .failure(.control(line: i + 1)) }
            if line.unicodeScalars.contains(where: isFormat) { return .failure(.format(line: i + 1)) }
            if line.count > maxLineLength { return .failure(.tooLong(line: i + 1)) }
        }
        let total = lines.reduce(0) { $0 + $1.count }
        if lines.count > 1, total > maxBlockCharacters { return .failure(.tooLongToShow(total)) }
        if let end = lines.firstIndex(where: endsBlock) {
            return .success(Plan(lines: Array(lines[...end]), afterEnd: Array(lines[(end + 1)...])))
        }
        return .success(Plan(lines: lines, afterEnd: []))
    }

    /// The note shown when a stop or restart ends the block early, or nil.
    public static func afterEndNote(_ plan: Plan) -> String? {
        guard let at = plan.endAt, !plan.afterEnd.isEmpty else { return nil }
        let n = plan.afterEnd.count
        return "Line \(at) stops or restarts the server, so it goes last and the \(n == 1 ? "line" : "\(n) lines") after it \(n == 1 ? "isn't" : "aren't") sent: \(plan.afterEnd.joined(separator: " / "))"
    }

    /// The question's title.
    public static func confirmTitle(_ plan: Plan, server: String) -> String {
        "Send \(plan.lines.count == 1 ? "1 line" : "\(plan.lines.count) lines") to \(server)?"
    }

    /// Every line that will be sent, numbered, in full and unchanged, as the question lists them.
    public static func confirmLines(_ plan: Plan) -> [String] {
        plan.lines.enumerated().map { "\($0.offset + 1). \($0.element)" }
    }

    /// What the question says under the lines.
    public static func confirmNote(_ plan: Plan) -> String {
        var parts = ["They go one at a time, half a second apart, and stop if the server stops."]
        if let note = afterEndNote(plan) { parts.append(note) }
        return parts.joined(separator: " ")
    }
}
