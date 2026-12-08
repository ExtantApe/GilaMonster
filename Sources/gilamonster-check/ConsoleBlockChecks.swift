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

    var received: [String] { box.all }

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
        equal(plan.afterStop, ["say b", "say c"], "and the lines after it are held back")
        equal(plan.stopAt, 2, "the stop's line number is known")
        check(ConsoleBlock.afterStopNote(plan)?.contains("2 lines after it aren't sent: say b / say c") == true, "the note names them: \(ConsoleBlock.afterStopNote(plan) ?? "none")")
    } else { check(false, "a block with a stop in the middle is planned") }
    for stop in ["stop", "/stop", "STOP", "/Minecraft:Stop", "bukkit:stop now"] {
        equal(lines("say a\n\(stop)\nsay b"), ["say a", stop], "a stop under any namespace or case ends the block: \(stop)")
    }
    equal(lines("say stop\nsay b"), ["say stop", "say b"], "stop as a later word isn't the root, so it doesn't end the owner's block")
    if case let .success(plan) = ConsoleBlock.plan("say a\nsay b") { check(plan.stopAt == nil && ConsoleBlock.afterStopNote(plan) == nil, "no stop, no note") }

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
    func echoed(_ c: ServerController) -> [String] { c.console.filter { $0.origin == .command }.map(\.text) }
    func warned(_ c: ServerController) -> [String] { c.console.filter { $0.origin == .wrapper }.map(\.text) }

    if let (c, echo) = running("order") {
        check(c.sendConsole("list\n/say one\n\n   say two  \r\nsay three\rsay four\u{2028}say five"), "a block is taken")
        await checkUntil(5, "every line arrives") { echo.received.count >= 6 }
        equal(echo.received, ["list", "say one", "say two", "say three", "say four", "say five"], "the process gets each line once, in order, trimmed, each line's slash taken off")
        equal(echoed(c), ["list", "/say one", "say two", "say three", "say four", "say five"].map { ">\u{00A0}\($0)" }, "the console shows each line as its own > line, as typed")
        check(c.consoleBlockLeft.isEmpty, "and nothing is left to send")
    }

    if let (c, echo) = running("one") {
        check(c.sendConsole("  /list  "), "one line still goes as before")
        await checkUntil(5, "the one line arrives") { echo.received.count >= 1 }
        equal(echo.received, ["list"], "trimmed, with its slash taken off")
        check(c.consoleBlockLeft.isEmpty, "a single line doesn't start a block")
    }

    if let (c, echo) = running("control") {
        check(!c.sendConsole("list\nsay a\u{001B}[31mb\nsay c"), "a block with a control character isn't taken, so the page keeps the text")
        try? await Task.sleep(for: .milliseconds(200))
        check(echo.received.isEmpty && echoed(c).isEmpty, "and nothing of it is sent, the good first line included")
        check(warned(c).last?.contains("line 2 has a control character") == true, "the console says which line: \(warned(c).last ?? "nothing")")
        check(!c.sendConsole("say a\tb"), "a tab inside one line is refused too")
        try? await Task.sleep(for: .milliseconds(100))
        check(echo.received.isEmpty, "and isn't sent")
    }

    if let (c, echo) = running("cap") {
        let over = (1...(ConsoleBlock.maxLines + 1)).map { "say line \($0)" }.joined(separator: "\n")
        check(!c.sendConsole(over), "a block over the cap isn't taken")
        try? await Task.sleep(for: .milliseconds(200))
        check(echo.received.isEmpty, "and nothing of it is sent")
        check(warned(c).last?.contains("at most \(ConsoleBlock.maxLines)") == true, "the console says why: \(warned(c).last ?? "nothing")")
        check(c.sendConsole(fifty.joined(separator: "\n")), "a block of exactly \(ConsoleBlock.maxLines) is taken")
        await checkUntil(10, "all \(ConsoleBlock.maxLines) arrive") { echo.received.count >= ConsoleBlock.maxLines }
        equal(echo.received, fifty, "in order")
    }

    if let (c, echo) = running("busy") {
        ServerController.consoleBlockGap = .milliseconds(300)
        check(c.sendConsole("say a\nsay b\nsay c"), "a block is taken")
        check(!c.sendConsole("say d"), "a command typed while a block is still going isn't taken, so the order stays strict")
        check(warned(c).last?.contains("still being sent, with 2 lines to go") == true, "and the console says so: \(warned(c).last ?? "nothing")")
        await checkUntil(5, "the first block finishes") { c.consoleBlockLeft.isEmpty }
        equal(echo.received, ["say a", "say b", "say c"], "the block arrives whole and the late command never went")
        ServerController.consoleBlockGap = .milliseconds(20)
    }

    section("Owner's console: stop ends a block (K1132)")
    if let (c, echo) = running("stop") {
        let stopFile = StopLog.file(c.paths)
        let asksBefore = StopLog.read(stopFile).filter { $0.event == .asked }.count
        check(c.sendConsole("say a\nMinecraft:Stop\nsay b\nsay c"), "a block with a stop in the middle is taken")
        check(warned(c).contains { $0.contains("Line 2 stops the server") && $0.contains("say b / say c") }, "the console says up front which lines won't be sent: \(warned(c))")
        await checkUntil(5, "the stop arrives") { echo.received.count >= 2 }
        try? await Task.sleep(for: .milliseconds(150))
        equal(echo.received, ["say a", "Minecraft:Stop"], "the stop goes last and the lines after it never reach the process")
        equal(c.state, .stopping, "the stop is handled as a stop")
        equal(StopLog.read(stopFile).filter { $0.event == .asked }.count, asksBefore + 1, "and written in the stop file exactly once")
        equal(c.lastStop?.source, StopSource.console.key, "as asked from the console")
        check(c.consoleBlockLeft.isEmpty, "nothing is left waiting after the stop")
    }
    if let (c, echo) = running("stop-first") {
        check(c.sendConsole("stop\nsay after"), "a block that starts with stop is taken")
        try? await Task.sleep(for: .milliseconds(150))
        equal(echo.received, ["stop"], "only the stop is sent")
        equal(c.state, .stopping, "and handled as a stop")
    }

    section("Owner's console: the rest is held back when the server goes (K1132)")
    if let (c, echo) = running("gone") {
        ServerController.consoleBlockGap = .milliseconds(400)
        check(c.sendConsole("say a\nsay b\nsay c"), "a block is taken")
        await checkUntil(5, "the first line arrives") { echo.received.count >= 1 }
        await echo.end()
        await checkUntil(5, "the block gives up") { c.consoleBlockLeft.isEmpty }
        equal(echo.received, ["say a"], "only the line sent before the process went arrived")
        check(warned(c).contains { $0.contains("the server's process ended") && $0.contains("2 lines weren't sent") }, "the console says the process went: \(warned(c).suffix(3))")
        check(warned(c).contains("[GilaMonster] Not sent: say b") && warned(c).contains("[GilaMonster] Not sent: say c"), "and names each line that wasn't sent")
        equal(echoed(c), [">\u{00A0}say a"], "only the sent line is shown as sent")
        ServerController.consoleBlockGap = .milliseconds(20)
    }
    if let (c, echo) = running("state") {
        ServerController.consoleBlockGap = .milliseconds(400)
        check(c.sendConsole("say a\nsay b"), "a block is taken")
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
        check(c.sendConsole("say a\nsay b"), "a block is taken")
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
        check(c.sendConsole("say a\nsay b\nsay c"), "a block is taken")
        await checkUntil(5, "the first line arrives") { echo.received.count >= 1 }
        c.cancelConsoleBlock()
        try? await Task.sleep(for: .milliseconds(600))
        equal(echo.received, ["say a"], "Stop Sending holds back the rest")
        check(warned(c).contains { $0.contains("as asked") && $0.contains("2 lines weren't sent") }, "and the console lists them: \(warned(c).suffix(3))")
        ServerController.consoleBlockGap = .milliseconds(20)
    }
    if let (c, echo) = running("starting") {
        c.setStateForChecks(.starting)
        check(!c.sendConsole("say a\nsay b"), "a block isn't taken while the server is still starting")
        check(c.sendConsole("say one"), "one line still is, as before")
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
