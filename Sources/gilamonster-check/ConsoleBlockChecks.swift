import Foundation
@testable import GilaMonsterCore

/// A stand-in for a server's process: /bin/cat, started in the check's own scratch folder, which writes back every
/// line it's sent, so a check can see exactly what reached the process and in what order. It's never Java, opens no
/// port, and each check ends it.
@MainActor final class ConsoleEcho {
    final class Box: @unchecked Sendable {
        private let lock = NSLock()
        private var lines: [String] = []
        func add(_ line: String) { lock.lock(); lines.append(line); lock.unlock() }
        var all: [String] { lock.lock(); defer { lock.unlock() }; return lines }
    }
    let process: ServerProcess
    private let box = Box()

    init?(_ directory: URL) {
        process = ServerProcess(java: "/bin/cat", arguments: [], directory: directory)
        process.onLine = { [box] in box.add($0) }
        do { try process.start() } catch { return nil }
    }

    /// What reached the process, leaving out GilaMonster's own tps and mspt polling,
    /// which can land between two lines on a slow machine. The blocks under test never send those.
    var received: [String] { box.all.filter { $0 != "tps" && $0 != "mspt" } }

    /// Ends cat and waits for it to go, so nothing is left running.
    func end() async {
        process.terminate()
        _ = await until(5) { !process.isRunning }
    }
}

/// The owner's console takes a block of lines (K1132, K1080): split, trimmed, blank lines dropped, control characters
/// refused, at most 50 lines, sent one at a time in order, a stop going last, and the rest held back when the server
/// stops or its process goes. Offline: made-up servers that never start, with /bin/cat standing in for the process.
@MainActor func consoleBlockChecks() async {
    section("Owner's console: how a block is read (K1132)")
    func lines(_ raw: String) -> [String]? { if case let .success(p) = ConsoleBlock.plan(raw) { return p.lines }; return nil }
    func problem(_ raw: String) -> ConsoleBlock.Problem? { if case let .failure(p) = ConsoleBlock.plan(raw) { return p }; return nil }
    equal(lines("list\n/say one\nsay two"), ["list", "/say one", "say two"], "lines keep their order, and a leading slash stays until each is sent")
    equal(lines("\n\nlist\n   \n\t\nsay one\n\n"), ["list", "say one"], "blank lines and lines of only spaces or tabs are dropped")
    equal(lines("list\r\nsay one\rsay two\nsay three"), ["list", "say one", "say two", "say three"], "CRLF, CR and LF each end a line")
    equal(lines("list\u{2028}say one\u{2029}say two"), ["list", "say one", "say two"], "the Unicode line and paragraph separators a rich-text paste carries end a line too")
    equal(lines("   list  \n\tsay one\t"), ["list", "say one"], "spaces and tabs at either end of a line are trimmed")
    equal(lines("list"), ["list"], "one line is a plan of one")
    equal(lines("\n \n"), [], "a block of only blank lines sends nothing")
    for (bad, label) in [("list\nsay a\u{0007}b", "a bell"), ("list\nsay a\tb", "a tab inside a line"), ("list\nsay \u{0000}", "NUL"),
                         ("list\nsay a\u{007F}", "DEL"), ("list\nsay a\u{0085}op MadeUpKid", "NEL (U+0085), which is refused, never split on"),
                         ("list\nsay \u{009B}31m", "a C1 control"), ("list\nsay \u{001B}[31m", "an escape"),
                         ("list\nsay a\u{000B}op MadeUpKid", "a vertical tab"), ("list\nsay a\u{000C}op MadeUpKid", "a form feed")] {
        equal(problem(bad), .control(line: 2), "\(label) refuses the whole block, naming line 2")
    }
    let fifty = (1...ConsoleBlock.maxLines).map { "say line \($0)" }
    equal(lines(fifty.joined(separator: "\n"))?.count, ConsoleBlock.maxLines, "\(ConsoleBlock.maxLines) lines are taken")
    equal(lines(fifty.joined(separator: "\n\n\n"))?.count, ConsoleBlock.maxLines, "blank lines don't count toward the cap")
    equal(problem((fifty + ["say one more"]).joined(separator: "\n")), .tooMany(ConsoleBlock.maxLines + 1), "\(ConsoleBlock.maxLines + 1) lines are refused")
    check(ConsoleBlock.Problem.tooMany(51).message.contains("at most \(ConsoleBlock.maxLines)"), "and the refusal says what the cap is: \(ConsoleBlock.Problem.tooMany(51).message)")
    equal(problem("list\nsay " + String(repeating: "a", count: ConsoleBlock.maxLineLength)), .tooLong(line: 2), "a line longer than Minecraft takes in one command is refused")
    if case let .success(plan) = ConsoleBlock.plan("say a\nminecraft:STOP\nsay b\nsay c") {
        equal(plan.lines, ["say a", "minecraft:STOP"], "a stop in the middle ends the block and goes last")
        equal(plan.afterEnd, ["say b", "say c"], "and the lines after it are held back")
        equal(plan.endAt, 2, "the stop's line number is known")
        check(ConsoleBlock.afterEndNote(plan)?.contains("2 lines after it aren't sent: \u{2066}say b\u{2069} / \u{2066}say c\u{2069}") == true, "the note names them: \(ConsoleBlock.afterEndNote(plan) ?? "none")")
    } else { check(false, "a block with a stop in the middle is planned") }
    for stop in ["stop", "/stop", "STOP", "/Minecraft:Stop", "bukkit:stop now"] {
        equal(lines("say a\n\(stop)\nsay b"), ["say a", stop], "a stop under any namespace or case ends the block: \(stop)")
    }
    for power in ["restart", "spigot:restart", "execute run stop", "execute as @p run minecraft:restart", "/Minecraft:RESTART now"] {
        equal(lines("say a\n\(power)\nsay b"), ["say a", power], "a line that restarts or stops the server in any word ends the block: \(power)")
    }
    equal(lines("say stop\nsay b"), ["say stop"], "stop as any word ends the block too, failing closed as the session tiers do")
    if case let .success(plan) = ConsoleBlock.plan("say a\nsay b") { check(plan.endAt == nil && ConsoleBlock.afterEndNote(plan) == nil, "no stop, no note") }

    section("Owner's console: invisible characters, the yes and the listing (K1132 review F1 to F3)")
    for (cf, label) in [("\u{200B}", "a zero-width space"), ("\u{200E}", "a left-to-right mark"), ("\u{202E}", "a right-to-left override"),
                        ("\u{2066}", "a left-to-right isolate"), ("\u{061C}", "the Arabic letter mark"), ("\u{FEFF}", "a byte order mark"),
                        ("\u{00AD}", "a soft hyphen"), ("\u{2060}", "a word joiner")] {
        equal(problem("list\nsay a\(cf)b"), .format(line: 2), "\(label) refuses the whole block, naming line 2")
        equal(problem("op Made\(cf)UpKid"), .format(line: 1), "and one line with \(label) too")
    }
    check(ConsoleBlock.Problem.format(line: 2).message.contains("invisible character"), "the refusal says why in plain words")
    func plan(_ raw: String) -> ConsoleBlock.Plan? { try? ConsoleBlock.plan(raw).get() }
    check(plan("list")?.needsYes == false, "one line is sent without a question")
    check(plan("\n  list \n\n")?.needsYes == false, "so is one line with blank lines around it")
    check(plan("list\nsay a")?.needsYes == true, "two lines ask first, since the second may be out of sight in a one-line field")
    check(plan("stop\nsay after")?.needsYes == true, "a stop with lines after it asks first, though only the stop would go")
    let long = "say " + String(repeating: "abcdefghij", count: 200)
    let shown = (1...ConsoleBlock.maxLines).map { $0 == 30 ? long : "say line \($0) with a few more words than eighty characters would hold, to be sure nothing is cut" }
    if let p = plan(shown.joined(separator: "\n")) {
        let listed = ConsoleBlock.confirmLines(p)
        equal(listed.count, ConsoleBlock.maxLines, "the question lists every line of a block of \(ConsoleBlock.maxLines)")
        equal(listed, shown.enumerated().map { "\($0.offset + 1). \($0.element)" }, "each in full and unchanged, numbered, a line of \(long.count) characters included")
        check(!listed.joined().contains("…") && !ConsoleBlock.confirmNote(p).contains("more"), "with nothing cut short and no count of hidden lines")
    } else { check(false, "a block of \(ConsoleBlock.maxLines) long lines is planned") }
    if let p = plan("say a\nrestart\nsay b") {
        equal(ConsoleBlock.confirmLines(p), ["1. say a", "2. restart"], "the question lists only what will be sent")
        check(ConsoleBlock.confirmNote(p).contains("aren't sent") == false && ConsoleBlock.confirmNote(p).contains("isn't sent: \u{2066}say b\u{2069}"), "and names what won't be: \(ConsoleBlock.confirmNote(p))")
        equal(ConsoleBlock.confirmTitle(p, server: "Made-up Realm"), "Send 2 lines to Made-up Realm?", "its title counts the lines that go")
    }
    let wide = (1...3).map { "say \($0) " + String(repeating: "x", count: 3_000) }.joined(separator: "\n")
    if case .failure(.tooLongToShow) = ConsoleBlock.plan(wide) { check(true, "a block too long to show in full is refused") } else { check(false, "a block too long to show in full is refused") }
    check(plan("say " + String(repeating: "x", count: 20_000)) != nil, "a single long line still goes, with only the line limit")

    section("Owner's console: blank fillers, accent marks, line order and the stop rule (K1004, PR 68 review)")
    // Default-ignorable code points and the braille blank show nothing, so they're refused like format characters.
    for (cf, label) in [("\u{3164}", "the Hangul filler"), ("\u{115F}", "the Hangul choseong filler"), ("\u{1160}", "the Hangul jungseong filler"),
                        ("\u{FFA0}", "the halfwidth Hangul filler"), ("\u{2800}", "the braille blank"), ("\u{034F}", "the combining grapheme joiner"),
                        ("\u{FE0F}", "an emoji style mark"), ("\u{E0100}", "a variation selector supplement")] {
        check(ConsoleBlock.isInvisible(cf.unicodeScalars.first!), "\(label) counts as invisible")
        equal(problem("list\nsay a\(cf)b"), .format(line: 2), "\(label) refuses the whole block, naming line 2")
        equal(problem("op Made\(cf)UpKid"), .format(line: 1), "and one line with \(label) too")
    }
    check(!ConsoleBlock.isInvisible("a") && !ConsoleBlock.isInvisible("\u{00E9}") && !ConsoleBlock.isInvisible("\u{05D0}"), "letters, accented or right-to-left, aren't invisible")
    check(ConsoleBlock.Problem.format(line: 1).message.contains("blank filler"), "the refusal names blank fillers among the invisible characters")
    // Caps count Unicode scalars, so stacked accent marks can't fit far more than the limit into one line.
    let stacked = "say a" + String(repeating: "\u{0301}", count: ConsoleBlock.maxLineLength)
    equal(stacked.count, 5, "a line of stacked accent marks is only 5 characters to Swift")
    equal(problem("list\n" + stacked), .tooLong(line: 2), "and still refused as too long, counting each mark")
    equal(ConsoleBlock.length("e\u{0301}"), 2, "an accented letter written with a combining mark counts as two")
    check(ConsoleBlock.Problem.tooLong(line: 1).message.contains("each accent mark counts as one"), "the refusal says how characters are counted")
    let wideMarks = (1...3).map { "say \($0) " + String(repeating: "\u{0301}", count: 3_000) }.joined(separator: "\n")
    if case .failure(.tooLongToShow) = ConsoleBlock.plan(wideMarks) { check(true, "the block total counts accent marks too") } else { check(false, "the block total counts accent marks too") }
    // Each listed line is isolated left to right, so right-to-left letters can't reorder it or its neighbours.
    equal(ConsoleBlock.isolated("say \u{05D0}\u{05D1} 1"), "\u{2066}say \u{05D0}\u{05D1} 1\u{2069}", "a listed line is wrapped in a left-to-right isolate")
    if let p = plan("say \u{05E9}\u{05DC}\u{05D5}\u{05DD} 2\nlist") {
        let rows = ConsoleBlock.confirmRows(p)
        equal(rows.map(\.number), ["1.", "2."], "each row's number sits in its own column")
        equal(rows.first?.text, "\u{2066}say \u{05E9}\u{05DC}\u{05D5}\u{05DD} 2\u{2069}", "and its text is isolated, unchanged inside")
        equal(rows.last?.spoken, "Line 2: list", "VoiceOver hears the line number, then the line")
    } else { check(false, "a block with right-to-left letters is planned") }
    if let p = plan("say a\nstop\nsay \u{05D0}b") {
        check(ConsoleBlock.afterEndNote(p)?.contains("\u{2066}say \u{05D0}b\u{2069}") == true, "the lines held back after a stop are isolated too")
    }
    // Only a real stop gets a typed stop's handling; stop as any other word just ends the block.
    for (command, stops) in [("stop", true), ("minecraft:stop", true), ("/Minecraft:STOP now", true), ("execute run stop", true),
                             ("execute run execute run minecraft:stop", true), ("Execute Run Stop", true),
                             ("say stop", false), ("restart", false), ("spigot:restart", false), ("execute run say stop", false), ("execute as stop", false),
                             // K1004 review: a condition may fail and a context may match no one, so these get no stop handling.
                             ("execute if entity @a run stop", false), ("execute unless entity @a run stop", false),
                             ("execute run execute if score x y matches 1 run stop", false), ("execute as @a at @s run stop", false),
                             ("execute positioned 0 0 0 run stop", false), ("execute", false), ("execute run", false), ("execute if run stop", false)] {
        equal(ConsoleTiers.stopsServer(command), stops, "\(command) \(stops ? "stops" : "doesn't stop") the server")
    }
    for power in ["execute if entity @a run stop", "execute unless entity @a run stop", "execute as @a at @s run stop"] {
        check(ConsoleBlock.endsBlock(power), "\(power) still ends a block, though it gets no stop handling")
    }
    let sheet = (try? String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("GilaMonster/ConsolePage.swift"), encoding: .utf8)) ?? ""
    check(sheet.contains("ConsoleBlock.confirmRows(plan)") && sheet.contains(".gridColumnAlignment(.trailing)"), "the sheet lists rows from confirmRows, with the numbers in their own column")
    check(sheet.contains(".environment(\\.layoutDirection, .leftToRight)"), "each listed line is laid out left to right")
    check(sheet.contains(".accessibilityElement(children: .contain)\n            .accessibilityLabel(\"The lines to send\")"), "the sheet's list is one container VoiceOver can enter")
    check(sheet.contains(".accessibilityLabel(row.spoken)"), "and each row is read as its line number and line")
    // K1004 review: the label sits on the line's own cell and the number cell is hidden, so nothing is read twice.
    check(sheet.contains(".gridColumnAlignment(.trailing)\n                                .accessibilityHidden(true)"), "the number cell is hidden from VoiceOver")
    check(sheet.contains(".environment(\\.layoutDirection, .leftToRight)\n                                .accessibilityLabel(row.spoken)"), "and the line's own cell carries the Line N label")
    check(!sheet.contains(".accessibilityElement(children: .ignore)"), "no grid row folds its cells into one element")

    section("Owner's console: a listed line copied back, and unusual spaces (K1004 review)")
    // Selecting a listed line copies its isolate marks; pasting it back sends the line without them.
    equal(ConsoleBlock.unwrapped("\u{2066}say b\u{2069}"), "say b", "one whole-line isolate pair is taken off")
    equal(ConsoleBlock.unwrapped("say b"), "say b", "a plain line is left alone")
    equal(plan(ConsoleBlock.isolated("say b"))?.lines, ["say b"], "a listed line pasted back is planned without its marks")
    equal(plan("  \u{2066}say b\u{2069}  ")?.lines, ["say b"], "with spaces round it too")
    if let p = plan("say a\nsay \u{05D0}\u{05D1} 2\nlist") {
        let copied = ConsoleBlock.confirmRows(p).map(\.text).joined(separator: "\n")
        equal(plan(copied)?.lines, p.lines, "every listed line copied together plans back to the same lines")
    } else { check(false, "a three-line block is planned") }
    for (raw, label) in [("\u{2066}say b", "an opening mark with no closing one"), ("say b\u{2069}", "a closing mark with no opening one"),
                         ("say \u{2066}b\u{2069}", "a pair inside the line"), ("\u{2066}\u{2066}say b\u{2069}\u{2069}", "a double pair"),
                         ("\u{2066}say \u{202E}b\u{2069}", "another invisible character inside the pair")] {
        equal(problem(raw), .format(line: 1), "\(label) is still refused")
    }
    if let p = plan("say a\nstop\nsay b\nsay c"), let note = ConsoleBlock.afterEndNote(p) {
        // Its marks sit mid-line, so the whole-line unwrap doesn't apply.
        check(problem(note) == .format(line: 1), "the held-back note copied whole is still refused")
    } else { check(false, "a block with lines after a stop has a note") }
    // Spaces other than the plain one look like a space but aren't one to the server, so they're refused.
    for (space, label) in [("\u{00A0}", "a no-break space"), ("\u{3000}", "an ideographic space"), ("\u{2000}", "an en quad"),
                           ("\u{2009}", "a thin space"), ("\u{200A}", "a hair space"), ("\u{202F}", "a narrow no-break space"),
                           ("\u{205F}", "a medium mathematical space"), ("\u{1680}", "the Ogham space mark"), ("\u{FFFC}", "the object replacement character")] {
        check(ConsoleBlock.isInvisible(space.unicodeScalars.first!), "\(label) counts as invisible")
        equal(problem("list\nop Made\(space)UpKid"), .format(line: 2), "\(label) refuses the whole block, naming line 2")
        equal(problem("op Made\(space)UpKid"), .format(line: 1), "and one line with \(label) too")
    }
    check(!ConsoleBlock.isInvisible(" ") && !ConsoleBlock.isInvisible("\t"), "the plain space and a tab aren't invisible")
    check(ConsoleBlock.Problem.format(line: 1).message.contains("unusual space"), "the refusal names unusual spaces")

    section("Owner's console: a block reaches the process in order (K1132, K1080)")
    let savedGap = ServerController.consoleBlockGap
    ServerController.consoleBlockGap = .milliseconds(20)
    defer { ServerController.consoleBlockGap = savedGap }
    var echoes: [ConsoleEcho] = []
    func running(_ name: String) -> (ServerController, ConsoleEcho)? {
        let root = folder("console-block-\(name)")
        let c = ServerController(root: root, profile: ServerProfile())
        guard let echo = ConsoleEcho(root) else { check(false, "couldn't start the stand-in process for \(name)"); return nil }
        echoes.append(echo)
        c.process = echo.process
        c.setStateForChecks(.running)
        return (c, echo)
    }
    /// Sends as the console page does after the owner's yes: with the plan of exactly this text.
    func sendYes(_ c: ServerController, _ raw: String) -> Bool { c.sendConsole(raw, approved: try? ConsoleBlock.plan(raw).get()) }
    func echoed(_ c: ServerController) -> [String] { c.console.filter { $0.origin == .command }.map(\.text) }
    func warned(_ c: ServerController) -> [String] { c.console.filter { $0.origin == .wrapper }.map(\.text) }

    if let (c, echo) = running("order") {
        check(sendYes(c, "list\n/say one\n\n   say two  \r\nsay three\rsay four\u{2028}say five"), "a block is taken")
        await checkUntil(5, "every line arrives") { echo.received.count >= 6 }
        equal(echo.received, ["list", "say one", "say two", "say three", "say four", "say five"], "the process gets each line once, in order, trimmed, each line's slash taken off")
        equal(echoed(c), ["list", "/say one", "say two", "say three", "say four", "say five"].map { ">\u{00A0}\($0)" }, "the console shows each line as its own > line, as typed")
        check(c.consoleBlockLeft.isEmpty, "and nothing is left to send")
    }

    if let (c, echo) = running("one") {
        check(sendYes(c, "  /list  "), "one line still goes as before")
        await checkUntil(5, "the one line arrives") { echo.received.count >= 1 }
        equal(echo.received, ["list"], "trimmed, with its slash taken off")
        check(c.consoleBlockLeft.isEmpty, "a single line doesn't start a block")
    }

    if let (c, echo) = running("control") {
        check(!sendYes(c, "list\nsay a\u{001B}[31mb\nsay c"), "a block with a control character isn't taken, so the page keeps the text")
        try? await Task.sleep(for: .milliseconds(200))
        check(echo.received.isEmpty && echoed(c).isEmpty, "and nothing of it is sent, the good first line included")
        check(warned(c).last?.contains("line 2 has a control character") == true, "the console says which line: \(warned(c).last ?? "nothing")")
        check(!sendYes(c, "say a\tb"), "a tab inside one line is refused too")
        try? await Task.sleep(for: .milliseconds(100))
        check(echo.received.isEmpty, "and isn't sent")
    }

    if let (c, echo) = running("cap") {
        let over = (1...(ConsoleBlock.maxLines + 1)).map { "say line \($0)" }.joined(separator: "\n")
        check(!sendYes(c, over), "a block over the cap isn't taken")
        try? await Task.sleep(for: .milliseconds(200))
        check(echo.received.isEmpty, "and nothing of it is sent")
        check(warned(c).last?.contains("at most \(ConsoleBlock.maxLines)") == true, "the console says why: \(warned(c).last ?? "nothing")")
        check(sendYes(c, fifty.joined(separator: "\n")), "a block of exactly \(ConsoleBlock.maxLines) is taken")
        await checkUntil(10, "all \(ConsoleBlock.maxLines) arrive") { echo.received.count >= ConsoleBlock.maxLines }
        equal(echo.received, fifty, "in order")
    }

    if let (c, echo) = running("busy") {
        // K1167: the gap only has to outlast the two checks right after the send; the waits below follow the echo, not the clock.
        ServerController.consoleBlockGap = .milliseconds(1500)
        check(sendYes(c, "say a\nsay b\nsay c"), "a block is taken")
        check(!sendYes(c, "say d"), "a command typed while a block is still going isn't taken, so the order stays strict")
        check(warned(c).last?.contains("still being sent, with 2 lines to go") == true, "and the console says so: \(warned(c).last ?? "nothing")")
        await checkUntil(15, "the first block finishes and every line is echoed back") { c.consoleBlockLeft.isEmpty && echo.received.count >= 3 }
        equal(echo.received, ["say a", "say b", "say c"], "the block arrives whole and the late command never went")
        ServerController.consoleBlockGap = .milliseconds(20)
    }

    if let (c, echo) = running("unapproved") {
        check(!c.sendConsole("say a\nsay b"), "a block without the owner's yes isn't taken")
        check(!c.sendConsole("say a\nop MadeUpKid", approved: try? ConsoleBlock.plan("say a\nsay b").get()), "nor one whose yes was for different lines")
        check(!c.sendConsole("stop\nsay after"), "nor a stop with lines after it")
        try? await Task.sleep(for: .milliseconds(150))
        check(echo.received.isEmpty && echoed(c).isEmpty, "and nothing of them is sent")
        equal(c.state, .running, "the stop didn't go either")
        check(warned(c).last?.contains("said yes") == true, "the console says why: \(warned(c).last ?? "nothing")")
        check(!c.sendConsole("say a\u{200B}b"), "one line with an invisible character isn't taken")
        c.send("op Made\u{202E}UpKid", by: .session(caller: "Made-up Session"))
        try? await Task.sleep(for: .milliseconds(100))
        check(echo.received.isEmpty, "and send refuses one too, from any caller")
        c.send("say Made\u{3164}UpKid", by: .session(caller: "Made-up Session"))
        c.send("say \u{2800}", by: .console)
        try? await Task.sleep(for: .milliseconds(100))
        check(echo.received.isEmpty, "send refuses a Hangul filler and the braille blank too")
        check(c.sendConsole("say plain"), "one plain line still goes without a question")
        await checkUntil(5, "it arrives") { echo.received == ["say plain"] }
    }

    section("Owner's console: stop ends a block (K1132)")
    if let (c, echo) = running("stop") {
        let stopFile = StopLog.file(c.paths)
        let asksBefore = StopLog.read(stopFile).filter { $0.event == .asked }.count
        check(sendYes(c, "say a\nMinecraft:Stop\nsay b\nsay c"), "a block with a stop in the middle is taken")
        check(warned(c).contains { $0.contains("Line 2 stops or restarts the server") && $0.contains("\u{2066}say b\u{2069} / \u{2066}say c\u{2069}") }, "the console says up front which lines won't be sent: \(warned(c))")
        await checkUntil(5, "the stop arrives") { echo.received.count >= 2 }
        try? await Task.sleep(for: .milliseconds(150))
        equal(echo.received, ["say a", "Minecraft:Stop"], "the stop goes last and the lines after it never reach the process")
        equal(c.state, .stopping, "the stop is handled as a stop")
        equal(StopLog.read(stopFile).filter { $0.event == .asked }.count, asksBefore + 1, "and written in the stop file exactly once")
        equal(c.lastStop?.source, StopSource.console.key, "as asked from the console")
        check(c.consoleBlockLeft.isEmpty, "nothing is left waiting after the stop")
    }
    if let (c, echo) = running("stop-first") {
        check(sendYes(c, "stop\nsay after"), "a block that starts with stop is taken")
        try? await Task.sleep(for: .milliseconds(150))
        equal(echo.received, ["stop"], "only the stop is sent")
        equal(c.state, .stopping, "and handled as a stop")
    }

    for (name, power) in [("restart", "spigot:restart"), ("execute", "execute run stop")] {
        if let (c, echo) = running("power-\(name)") {
            check(sendYes(c, "say a\n\(power)\nsay b"), "a block with \(power) in the middle is taken")
            try? await Task.sleep(for: .milliseconds(200))
            equal(echo.received, ["say a", power], "\(power) goes last and the line after it never reaches the process")
            check(warned(c).contains { $0.contains("Line 2 stops or restarts the server") && $0.contains("say b") }, "and the console names it")
            check(c.consoleBlockLeft.isEmpty, "nothing is left waiting")
            // K1004: execute run stop is handled as a stop; a restart is passed on as typed.
            if name == "execute" { equal(c.state, .stopping, "execute run stop is handled as a stop") } else { equal(c.state, .running, "a restart is passed on as typed, with no stop handling") }
        }
    }
    if let (c, echo) = running("say-stop") {
        check(sendYes(c, "say stop\nsay b"), "a block with stop as a word is taken")
        try? await Task.sleep(for: .milliseconds(150))
        equal(echo.received, ["say stop"], "it ends the block")
        equal(c.state, .running, "but isn't handled as a stop, so a running server isn't shown as stopping")
    }
    if let (c, echo) = running("if-stop") {
        check(sendYes(c, "execute if entity @a run stop\nsay b"), "a block with a stop under a condition is taken")
        try? await Task.sleep(for: .milliseconds(150))
        equal(echo.received, ["execute if entity @a run stop"], "it ends the block")
        equal(c.state, .running, "but the condition may fail, so it isn't handled as a stop")
    }
    if let (c, echo) = running("copied-back") {
        check(c.sendConsole(ConsoleBlock.isolated("say b")), "a listed line copied from the question and pasted back is taken")
        c.send("op Made\u{00A0}UpKid")
        check(!c.sendConsole("say a\u{3000}b"), "a line with an ideographic space is refused")
        try? await Task.sleep(for: .milliseconds(150))
        equal(echo.received, ["say b"], "only the pasted line reaches the server, without its marks")
        check(warned(c).contains { $0.contains("invisible character") && $0.contains("unusual space") }, "and a one-line send with a no-break space is refused, saying why")
    }

    section("Owner's console: the rest is held back when the server goes (K1132)")
    if let (c, echo) = running("gone") {
        // K1167: the gap is long enough that the process is gone before the second line is due, even on a slow runner.
        ServerController.consoleBlockGap = .milliseconds(3000)
        check(sendYes(c, "say a\nsay b\nsay c"), "a block is taken")
        await checkUntil(5, "the first line arrives") { echo.received.count >= 1 }
        check(c.consoleBlockLeft.count == 2, "two lines are still waiting when the process ends")
        await echo.end()
        await checkUntil(15, "the block gives up") { c.consoleBlockLeft.isEmpty }
        equal(echo.received, ["say a"], "only the line sent before the process went arrived")
        check(warned(c).contains { $0.contains("the server's process ended") && $0.contains("2 lines weren't sent") }, "the console says the process went: \(warned(c).suffix(3))")
        check(warned(c).contains("[GilaMonster] Not sent: say b") && warned(c).contains("[GilaMonster] Not sent: say c"), "and names each line that wasn't sent")
        equal(echoed(c), [">\u{00A0}say a"], "only the sent line is shown as sent")
        ServerController.consoleBlockGap = .milliseconds(20)
    }
    if let (c, echo) = running("state") {
        ServerController.consoleBlockGap = .milliseconds(400)
        check(sendYes(c, "say a\nsay b"), "a block is taken")
        await checkUntil(5, "the first line arrives") { echo.received.count >= 1 }
        c.setStateForChecks(.stopping)
        await checkUntil(5, "the block gives up") { c.consoleBlockLeft.isEmpty }
        try? await Task.sleep(for: .milliseconds(100))
        equal(echo.received, ["say a"], "a server that starts stopping mid-block gets nothing more")
        check(warned(c).contains { $0.contains("the server is stopping") && $0.contains("One line wasn't sent") }, "and the console says why: \(warned(c).suffix(2))")
        ServerController.consoleBlockGap = .milliseconds(20)
    }
    if let (c, echo) = running("replaced") {
        ServerController.consoleBlockGap = .milliseconds(400)
        check(sendYes(c, "say a\nsay b"), "a block is taken")
        await checkUntil(5, "the first line arrives") { echo.received.count >= 1 }
        if let other = ConsoleEcho(folder("console-block-replaced-2")) {
            echoes.append(other)
            c.process = other.process
            await checkUntil(5, "the block gives up") { c.consoleBlockLeft.isEmpty }
            check(other.received.isEmpty && echo.received == ["say a"], "a process swapped in mid-block (a quick restart) gets none of the old block")
        } else { check(false, "couldn't start the second stand-in process") }
        ServerController.consoleBlockGap = .milliseconds(20)
    }
    if let (c, echo) = running("cancel") {
        ServerController.consoleBlockGap = .milliseconds(400)
        check(sendYes(c, "say a\nsay b\nsay c"), "a block is taken")
        await checkUntil(5, "the first line arrives") { echo.received.count >= 1 }
        c.cancelConsoleBlock()
        try? await Task.sleep(for: .milliseconds(600))
        equal(echo.received, ["say a"], "Stop Sending holds back the rest")
        check(warned(c).contains { $0.contains("as asked") && $0.contains("2 lines weren't sent") }, "and the console lists them: \(warned(c).suffix(3))")
        ServerController.consoleBlockGap = .milliseconds(20)
    }
    if let (c, echo) = running("starting") {
        c.setStateForChecks(.starting)
        check(!sendYes(c, "say a\nsay b"), "a block isn't taken while the server is still starting")
        check(sendYes(c, "say one"), "one line still is, as before")
        try? await Task.sleep(for: .milliseconds(150))
        equal(echo.received, ["say one"], "so only that line arrives")
        check(warned(c).contains { $0.contains("goes only to a running server") }, "and the console says why the block wasn't sent")
    }

    section("Owner's console: send itself still takes one line (K1132)")
    if let (c, echo) = running("single") {
        // Sessions and the Lab call send directly. A block passed there is refused whole.
        for block in ["list\nop MadeUpKid", "list\rstop", "list\r\nminecraft:stop", "list\u{2028}op MadeUpKid", "list\u{0085}op MadeUpKid", "list\u{2029}stop"] {
            c.send(block, by: .session(caller: "Made-up Session"))
        }
        c.send("list\u{0007}", by: .console)
        try? await Task.sleep(for: .milliseconds(150))
        check(echo.received.isEmpty && echoed(c).isEmpty, "send refuses every line break and control character, so nothing reaches the process")
        equal(c.state, .running, "and no stop slipped through")
    }
    for echo in echoes { await echo.end() }
    check(echoes.allSatisfy { !$0.process.isRunning }, "every stand-in process is gone")
}
