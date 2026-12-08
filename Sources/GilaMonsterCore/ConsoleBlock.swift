import Foundation

// Several lines typed or pasted into the owner's own console (K1132, K1080, owner request 2026-12-07).
//
// Only the console page in GilaMonster's window uses this. A session's run call stays one command per call and still
// refuses any line break (ConsoleTiers.decide), and ServerController.send still refuses one too, so a block can only
// reach the server through ServerController.sendConsole, line by line, after the owner has seen every line of it.
//
// The block is split on line breaks (LF, CR, CRLF, and the Unicode line and paragraph separators a rich-text paste can
// carry). Each line is trimmed and blank lines are dropped. Any other control character, or an invisible character
// (a format character such as a zero-width space or a bidi control, any other default-ignorable code point such as a
// Hangul filler, U+034F or a variation selector, or the braille blank U+2800), refuses the whole block, so nothing is
// sent. A line that stops or restarts the server ends the block: it goes last and the lines after it aren't sent.
// Lengths are counted in Unicode scalars, so stacked accent marks count one by one (K1004).

public enum ConsoleBlock {
    /// The most lines one block may hold, after blank lines are dropped.
    public static let maxLines = 50
    /// The longest one line may be, in Unicode scalars. Minecraft itself takes at most 32,500 characters in a command
    /// block, so no real command is longer. Scalars, not characters: one character can stack any number of accent marks
    /// (K1004), so a count of characters bounds nothing.
    public static let maxLineLength = 32_500
    /// The most Unicode scalars a block of several lines may hold in all, so the owner can read every line of it in
    /// full before saying yes (security review F1). A single line has only the line limit above.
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
                "Not sent: line \(line) has an invisible character, such as a zero-width space, a text direction mark, an unusual space, a blank filler or an emoji style mark, so it may not be what it looks like. Type it again and send. Nothing in the block was sent."
            case let .tooLong(line):
                "Not sent: line \(line) is longer than \(ConsoleBlock.maxLineLength.formatted()) characters (each accent mark counts as one), more than Minecraft takes in one command. Nothing in the block was sent."
            case let .tooMany(n):
                "Not sent: the block has \(n) lines, and the console takes at most \(ConsoleBlock.maxLines) at once. Send it in smaller parts. Nothing was sent."
            case let .tooLongToShow(n):
                "Not sent: the block has \(n.formatted()) characters (each accent mark counts as one), too many to show you in full before it's sent. Blocks of several lines take at most \(ConsoleBlock.maxBlockCharacters.formatted()). Send it in smaller parts. Nothing was sent."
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

    /// True for a character that draws nothing, or nothing that tells it apart from a space, and so can make a line
    /// read differently from what's sent (K1004): every format character (`isFormat`), every other default-ignorable
    /// code point (Hangul fillers U+115F, U+1160, U+3164 and U+FFA0, the combining grapheme joiner U+034F, variation
    /// selectors, the Mongolian free variation selectors and the like), and the braille blank U+2800, which isn't
    /// default-ignorable but draws as an empty cell. Also the object replacement character U+FFFC, and every space
    /// other than the plain one (no-break, ideographic, the en and em spaces U+2000 to U+200A and the rest of Zs),
    /// which look like a space but aren't one to Minecraft (K1004 review).
    public static func isInvisible(_ scalar: Unicode.Scalar) -> Bool {
        isFormat(scalar) || scalar.properties.isDefaultIgnorableCodePoint || scalar.value == 0x2800 || scalar.value == 0xFFFC
            || (scalar.properties.generalCategory == .spaceSeparator && scalar.value != 0x20)
    }

    /// A line as the question shows it: set apart left to right (U+2066 to U+2069), so strong right-to-left letters
    /// can't reorder the line on screen or pull in its number or a neighbour (K1004). A line holding its own bidi
    /// control is refused before it gets here, so nothing inside can close the isolate early. Only what's shown gets
    /// the marks: the line sent is the line as typed.
    public static func isolated(_ line: String) -> String { "\u{2066}\(line)\u{2069}" }

    /// A line without the one left-to-right isolate `isolated` put round it, so a line copied from the question and
    /// pasted back is taken as the line it shows (K1004 review). SwiftUI's text selection copies the text as drawn,
    /// marks included, and gives no way to change what's copied. Only one pair round the whole line comes off; any
    /// other bidi control, an unmatched mark or a second pair is still refused by the invisible-character check.
    public static func unwrapped(_ line: String) -> String {
        let scalars = line.unicodeScalars
        guard scalars.count >= 2, scalars.first?.value == 0x2066, scalars.last?.value == 0x2069 else { return line }
        var inner = String.UnicodeScalarView()
        inner.append(contentsOf: scalars.dropFirst().dropLast())
        return String(inner)
    }

    /// The length a line counts for, in Unicode scalars (K1004).
    public static func length(_ line: String) -> Int { line.unicodeScalars.count }

    /// A line that stops or restarts the server, under any namespace or capitalization and in any word, so
    /// `execute run stop` and `spigot:restart` count (ConsoleTiers.isPower). Nothing after it is sent.
    public static func endsBlock(_ line: String) -> Bool { ConsoleTiers.isPower(line) }

    /// What would be sent, or why nothing will be. Spaces and tabs at either end of a line are trimmed first, so an
    /// indented paste is fine; a control or format character inside a line refuses the block.
    public static func plan(_ raw: String) -> Result<Plan, Problem> {
        let lines = split(raw).map { unwrapped($0.trimmingCharacters(in: .whitespaces)).trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        guard lines.count <= maxLines else { return .failure(.tooMany(lines.count)) }
        for (i, line) in lines.enumerated() {
            if line.unicodeScalars.contains(where: isControl) { return .failure(.control(line: i + 1)) }
            if line.unicodeScalars.contains(where: isInvisible) { return .failure(.format(line: i + 1)) }
            if length(line) > maxLineLength { return .failure(.tooLong(line: i + 1)) }
        }
        let total = lines.reduce(0) { $0 + length($1) }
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
        return "Line \(at) stops or restarts the server, so it goes last and the \(n == 1 ? "line" : "\(n) lines") after it \(n == 1 ? "isn't" : "aren't") sent: \(plan.afterEnd.map(isolated).joined(separator: " / "))"
    }

    /// The question's title.
    public static func confirmTitle(_ plan: Plan, server: String) -> String {
        "Send \(plan.lines.count == 1 ? "1 line" : "\(plan.lines.count) lines") to \(server)?"
    }

    /// Every line that will be sent, numbered, in full and unchanged, as the question lists them.
    public static func confirmLines(_ plan: Plan) -> [String] {
        plan.lines.enumerated().map { "\($0.offset + 1). \($0.element)" }
    }

    /// One listed line in the question: its number in a column of its own, and the line isolated left to right, so a
    /// wrapped line hangs under its own text and never starts at the left edge where a number would be (K1004).
    public struct Row: Equatable, Sendable {
        /// "1." and so on, drawn in the number column.
        public let number: String
        /// The line, isolated left to right, drawn beside the number.
        public let text: String
        /// What VoiceOver reads for the row: "Line 1: ..." with the line as sent.
        public let spoken: String
    }

    /// The question's rows, in order: every line that will be sent, in full.
    public static func confirmRows(_ plan: Plan) -> [Row] {
        plan.lines.enumerated().map { Row(number: "\($0.offset + 1).", text: isolated($0.element), spoken: "Line \($0.offset + 1): \($0.element)") }
    }

    /// What the question says under the lines.
    public static func confirmNote(_ plan: Plan) -> String {
        var parts = ["They go one at a time, half a second apart, and stop if the server stops."]
        if let note = afterEndNote(plan) { parts.append(note) }
        return parts.joined(separator: " ")
    }
}
