import Foundation

// Several lines typed or pasted into the owner's own console (K1132, K1080, owner request 2026-12-07).
//
// Only the console page in GilaMonster's window uses this. A session's run call stays one command per call and still
// refuses any line break (ConsoleTiers.decide), and ServerController.send still refuses one too, so a block can only
// reach the server through ServerController.sendConsole, line by line.
//
// The block is split on line breaks (LF, CR, CRLF, and the Unicode line and paragraph separators a rich-text paste can
// carry). Each line is trimmed and blank lines are dropped. Any other control character left in a line refuses the
// whole block, so nothing is sent. A stop line ends the block: it goes last and the lines after it aren't sent.

public enum ConsoleBlock {
    /// The most lines one block may hold, after blank lines are dropped.
    public static let maxLines = 50
    /// The longest one line may be. Minecraft itself takes at most 32,500 characters in a command block, so no real
    /// command is longer.
    public static let maxLineLength = 32_500
    /// The wait between lines. The console says nothing when a command is done, so a short gap keeps them in order
    /// without holding the owner up.
    public static let gap: Duration = .milliseconds(500)
    /// A block of more lines than this is shown to the owner, line by line, before it's sent.
    public static let confirmAbove = 3

    /// The scalars that end a line here. Everything else under 0x20, 0x7F and the C1 controls (0x80 to 0x9F, NEL among
    /// them) is refused.
    static let lineBreaks: Set<UInt32> = [0x0A, 0x0D, 0x2028, 0x2029]

    public enum Problem: Error, Equatable, Sendable {
        case control(line: Int)
        case tooLong(line: Int)
        case tooMany(Int)

        public var message: String {
            switch self {
            case let .control(line):
                "Not sent: line \(line) has a control character, such as a tab inside the command. Take it out and send again. Nothing in the block was sent."
            case let .tooLong(line):
                "Not sent: line \(line) is longer than \(ConsoleBlock.maxLineLength.formatted()) characters, more than Minecraft takes in one command. Nothing in the block was sent."
            case let .tooMany(n):
                "Not sent: the block has \(n) lines, and the console takes at most \(ConsoleBlock.maxLines) at once. Send it in smaller parts. Nothing was sent."
            }
        }
    }

    public struct Plan: Equatable, Sendable {
        /// The lines to send, in order, trimmed. When there's a stop it's the last one.
        public var lines: [String]
        /// Lines after a stop, which won't be sent.
        public var afterStop: [String]
        /// The stop line's number among `lines`, from 1, or nil.
        public var stopAt: Int? { lines.last.map(ConsoleBlock.isStop) == true ? lines.count : nil }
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

    /// A stop under any namespace or capitalization, as ServerController.send sees it.
    public static func isStop(_ line: String) -> Bool { ConsoleTiers.root(line) == "stop" }

    /// What would be sent, or why nothing will be. Spaces and tabs at either end of a line are trimmed first, so an
    /// indented paste is fine; a control character inside a line refuses the block.
    public static func plan(_ raw: String) -> Result<Plan, Problem> {
        let lines = split(raw).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        guard lines.count <= maxLines else { return .failure(.tooMany(lines.count)) }
        for (i, line) in lines.enumerated() {
            if line.unicodeScalars.contains(where: isControl) { return .failure(.control(line: i + 1)) }
            if line.count > maxLineLength { return .failure(.tooLong(line: i + 1)) }
        }
        if let stop = lines.firstIndex(where: isStop) {
            return .success(Plan(lines: Array(lines[...stop]), afterStop: Array(lines[(stop + 1)...])))
        }
        return .success(Plan(lines: lines, afterStop: []))
    }

    /// The note shown when a stop ends the block early, or nil.
    public static func afterStopNote(_ plan: Plan) -> String? {
        guard let at = plan.stopAt, !plan.afterStop.isEmpty else { return nil }
        let n = plan.afterStop.count
        return "Line \(at) stops the server, so it goes last and the \(n == 1 ? "line" : "\(n) lines") after it \(n == 1 ? "isn't" : "aren't") sent: \(plan.afterStop.joined(separator: " / "))"
    }
}
