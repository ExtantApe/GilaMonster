import Foundation
@testable import GilaMonsterCore

/// Away pass window, menu bar and Settings wording (K1024 slice 2, piece 4). Pure logic only: the words and the menu's
/// data from AwayPassWords, the end check the window runs at the click (which must agree with AwayPass.make), and a
/// read of the app's source for who may open the window and the wake observer. No window is drawn, no server, no port.
@MainActor func awayPassUIChecks() {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "UTC")!
    calendar.locale = Locale(identifier: "en_US_POSIX")
    // 2026-12-06 10:00 UTC.
    let now = calendar.date(from: DateComponents(year: 2026, month: 12, day: 6, hour: 10))!
    let name = "Made-up Away Server"
    func pass(cap: Int = 4, ends: TimeInterval = 4 * 3600) -> AwayPass? {
        try? AwayPass.make(serverID: UUID(), serverName: name, isLab: false, isTrialCopy: false, ends: now.addingTimeInterval(ends), cap: cap,
                           print: JarPrint(server: "aa", plugins: [:], pending: []), epoch: 0, now: now, tick: 1_000_000_000)
    }

    section("Away pass window: lengths and the end line")
    equal(AwayPassWords.span(0), "less than a minute", "no time is less than a minute")
    equal(AwayPassWords.span(59), "less than a minute", "59 seconds is less than a minute")
    equal(AwayPassWords.span(60), "1 minute", "one minute, singular")
    equal(AwayPassWords.span(3599), "59 minutes", "minutes are rounded down, never up")
    equal(AwayPassWords.span(3600), "1 hour", "one hour, singular")
    equal(AwayPassWords.span(3660), "1 hour 1 minute", "hours and minutes together")
    equal(AwayPassWords.span(4 * 3600), "4 hours", "whole hours drop the minutes")
    equal(AwayPassWords.span(-30), "less than a minute", "a length below zero is said as less than a minute")
    let four = AwayPassWords.quickEnd(hours: 4, now: now)
    let line = AwayPassWords.endLine(ends: four, now: now, calendar: calendar)
    equal(line, "Ends at \(AwayPassWords.clock(four, calendar: calendar)) today, in 4 hours.", "the end line gives the clock time, the day and the length")
    check(AwayPassWords.endLine(ends: four, now: now.addingTimeInterval(1), calendar: calendar).hasSuffix("in 4 hours."),
          "a second after a quick button it still says 4 hours")
    let late = AwayPassWords.quickEnd(hours: 12, now: now.addingTimeInterval(6 * 3600))
    check(AwayPassWords.endLine(ends: late, now: now.addingTimeInterval(6 * 3600), calendar: calendar).contains("tomorrow, in 12 hours"),
          "an end past midnight says tomorrow")
    equal(AwayPassWords.quickHours, [1, 4, 8, 12], "the quick buttons are 1, 4, 8 and 12 hours")
    equal(AwayPassWords.quickHours.map(AwayPassWords.quickTitle), ["1 Hour", "4 Hours", "8 Hours", "12 Hours"], "and are titled in words")
    check(AwayPassWords.quickHours.allSatisfy { AwayPassWords.endProblem(ends: AwayPassWords.quickEnd(hours: $0, now: now), now: now) == nil },
          "every quick button picks an end the pass allows")
    check(AwayPassWords.endProblem(ends: AwayPassWords.defaultEnd(now: now), now: now) == nil, "the window opens on an end the pass allows")
    equal(AwayPassWords.capLabel(4), "Most actions: 4", "the stepper says what it counts")

    section("Away pass window: the end is checked at the click, as the service checks it")
    for length in [-60.0, 0, 299, 299.999, 300, 3600, 43_200, 43_200.001, 43_201] {
        let ends = now.addingTimeInterval(length)
        let model = (try? AwayPass.make(serverID: UUID(), serverName: name, isLab: false, isTrialCopy: false, ends: ends, cap: 4,
                                        print: JarPrint(server: "aa", plugins: [:], pending: []), epoch: 0, now: now, tick: 1)) != nil
        equal(AwayPassWords.endProblem(ends: ends, now: now) == nil, model, "a \(length)-second end: the window and the pass agree")
    }
    check(AwayPassWords.endProblem(ends: now.addingTimeInterval(299), now: now)?.contains("less than 5 minutes") == true,
          "an end that slipped under 5 minutes while the window was open says so and what to do")
    check(AwayPassWords.endProblem(ends: now.addingTimeInterval(43_201), now: now)?.contains("12 hours") == true, "over 12 hours says so")
    check(AwayPassWords.error("Pick a server first.").hasPrefix("Couldn't make the pass."), "an error opens with words, not only red")

    section("Away pass window: context lines")
    check(AwayPassWords.children(server: name, mayPlay: true).contains("Children may play on \(name)")
          && AwayPassWords.children(server: name, mayPlay: true).contains("nobody is online"), "a children-may-play server says the pass still needs nobody online")
    check(!AwayPassWords.children(server: name, mayPlay: false).contains("Children may play on"), "an unmarked server doesn't say children may play")
    let none = AwayPassWords.waiting(server: name, summaries: [])
    equal(none.line, "\(name) has no waiting changes.", "no waiting changes is said plainly")
    check(none.items.isEmpty, "with nothing listed")
    let one = AwayPassWords.waiting(server: name, summaries: ["Update MadeUpPlugin"])
    check(one.line.contains("1 waiting change.") && one.line.contains("applies it"), "one waiting change, singular")
    let seven = AwayPassWords.waiting(server: name, summaries: (1...7).map { "Made-up change \($0)" })
    equal(seven.items.count, 6, "seven waiting changes list five by name and a count of the rest")
    equal(seven.items.last, "and 2 more", "the rest are counted")
    for reason in ["server jar", "plugin jar", "waiting changes", "last action", "quitting"] {
        check(AwayPassWords.earlyEnd.contains(reason), "the early-end line names \(reason)")
    }

    section("Away pass menu bar data")
    check(AwayPassWords.menu(pass: nil, last: nil, accessOn: false, now: now, calendar: calendar).isEmpty, "with access off and no pass, the menu shows nothing for it")
    let offer = AwayPassWords.menu(pass: nil, last: nil, accessOn: true, now: now, calendar: calendar)
    equal(offer.make, "Away Pass…", "with access on and no pass, the menu offers Away Pass…")
    check(offer.status == nil && offer.end == nil && offer.actions.isEmpty && offer.ended == nil, "and nothing else")
    if var p = pass() {
        let fresh = AwayPassWords.menu(pass: p, last: nil, accessOn: true, now: now.addingTimeInterval(50 * 60), calendar: calendar)
        check(fresh.make == nil, "with a pass, there's no second Away Pass…")
        equal(fresh.end, "End Away Pass", "and End Away Pass is there")
        equal(fresh.status, "Away pass on \(name) until \(AwayPassWords.clock(p.ends, calendar: calendar)), 3 hours 10 minutes left, 4 of 4 actions left",
              "the status line names the server, the end, the time left and the actions left")
        _ = p.spend(.start, at: now.addingTimeInterval(60))
        _ = p.spend(.restart, at: now.addingTimeInterval(120))
        let used = AwayPassWords.menu(pass: p, last: nil, accessOn: true, now: now, calendar: calendar)
        equal(used.actions, ["\(AwayPassWords.clock(now.addingTimeInterval(120), calendar: calendar)): restarted \(name)",
                             "\(AwayPassWords.clock(now.addingTimeInterval(60), calendar: calendar)): started \(name)"],
              "each action has a line, newest first")
        check(used.status?.hasSuffix("2 of 4 actions left") == true, "the status counts what's left")
        check(AwayPassWords.status(p, now: p.ends.addingTimeInterval(5), calendar: calendar).contains("ending now"),
              "a pass past its end that hasn't lapsed yet says it's ending, never time left")
        check(AwayPassWords.menu(pass: p, last: (name, .timeUp, now), accessOn: true, now: now, calendar: calendar).ended == nil,
              "a running pass hides the last one's end")
    } else { check(false, "a made-up pass could be made") }
    if var big = pass(cap: 10) {
        for i in 0..<7 { _ = big.spend(i % 2 == 0 ? .stop : .start, at: now.addingTimeInterval(Double(i) * 60)) }
        equal(AwayPassWords.actionLines(big, calendar: calendar).count, 5, "the menu shows at most 5 action lines")
        check(AwayPassWords.actionLines(big, calendar: calendar).first?.hasSuffix("stopped \(name)") == true, "the newest is first")
    } else { check(false, "a made-up pass with 10 actions could be made") }
    if let one = pass(cap: 1) {
        check(AwayPassWords.status(one, now: now, calendar: calendar).hasSuffix("1 of 1 action left"), "one action, singular")
    }
    let endedToday = AwayPassWords.menu(pass: nil, last: (name, .jarChanged, now.addingTimeInterval(-600)), accessOn: true, now: now, calendar: calendar)
    equal(endedToday.ended, "Away pass for \(name) ended at \(AwayPassWords.clock(now.addingTimeInterval(-600), calendar: calendar)): \(AwayPassEnd.jarChanged.words)",
          "the last pass's end is shown with why")
    equal(endedToday.make, "Away Pass…", "with a new one still on offer")
    check(AwayPassWords.menu(pass: nil, last: (name, .timeUp, now.addingTimeInterval(-86_400)), accessOn: true, now: now, calendar: calendar).ended == nil,
          "an end from yesterday has left the menu")
    equal(AwayPassWords.revokeTitle(passLive: false), "Revoke Today's Allows", "Revoke keeps its name with no pass")
    equal(AwayPassWords.revokeTitle(passLive: true), "Revoke Today's Allows and End Away Pass", "and says it ends the pass while there is one")

    section("Away pass words take out control and bidi characters (K1024 review F7)")
    let bad: (Unicode.Scalar) -> Bool = { [.control, .format, .lineSeparator, .paragraphSeparator].contains($0.properties.generalCategory) }
    let tricky = "Made-up\u{202E}Server\u{2067}\u{200B}\r\n\u{0000}\u{2029}\u{FEFF}"
    equal(AwayPassWords.clean(tricky), "Made-upServer", "clean takes out bidi overrides and isolates, zero-width marks, line breaks and controls")
    equal(AwayPassWords.clean("Made-up Server ünïcode 🌵"), "Made-up Server ünïcode 🌵", "and leaves ordinary letters, spaces and emoji alone")
    equal(AwayPassWords.shown("\u{202E}\u{2066}\n"), AskWords.unnamed, "a name with nothing readable left is called an unnamed server")
    let trickyLines = [AwayPassWords.children(server: tricky, mayPlay: true), AwayPassWords.children(server: tricky, mayPlay: false),
                       AwayPassWords.waiting(server: tricky, summaries: ["Install\u{202E}MadeUp\n"]).line,
                       AwayPassWords.ended(serverName: tricky, why: .revoked, at: now, calendar: calendar)]
        + AwayPassWords.waiting(server: tricky, summaries: ["Install\u{202E}MadeUp\n"]).items
    check(!trickyLines.contains { $0.unicodeScalars.contains(where: bad) }, "the window's context lines and the ended line carry none")
    if let p = try? AwayPass.make(serverID: UUID(), serverName: tricky, isLab: false, isTrialCopy: false, ends: now.addingTimeInterval(3600), cap: 2,
                                  print: JarPrint(server: "aa", plugins: [:], pending: []), epoch: 0, now: now, tick: 1) {
        var q = p
        _ = q.spend(.start, at: now)
        let menuLines = [AwayPassWords.status(q, now: now, calendar: calendar)] + AwayPassWords.actionLines(q, calendar: calendar)
        check(!menuLines.contains { $0.unicodeScalars.contains(where: bad) } && menuLines.allSatisfy { $0.contains("Made-upServer") }, "and so do the menu's status and action lines")
    } else { check(false, "a made-up pass with an odd name could be made") }
    let windowFile = (try? String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("GilaMonster/AwayPassWindow.swift"), encoding: .utf8)) ?? ""
    check(windowFile.contains("Text(AwayPassWords.shown(server.displayName))"), "the window's server picker shows names cleaned")

    section("Away pass clock wording says what's true (K1024 review F8)")
    check(AwayPassWords.earlyEnd.contains("set back past the moment you made it") && AwayPassWords.earlyEnd.contains("never runs longer than you chose"),
          "the early-end line says a clock set back past the making ends it, and that it never runs longer than chosen")
    check(AwayPassEnd.clockBack.words.contains("back past the moment you made it"), "and so does the clock-back end")
    check(AwayPassWords.earlyEnd.contains("plugins update folder") && AwayPassWords.earlyEnd.contains("server.properties aren't checked"),
          "it names the update folder and says config files aren't checked")

    section("Away pass wording is plain")
    var lines = [AwayPassWords.intro, AwayPassWords.earlyEnd, line, offer.make ?? "", AwayPassWords.revokeTitle(passLive: true),
                 AwayPassWords.children(server: name, mayPlay: true), AwayPassWords.children(server: name, mayPlay: false), seven.line,
                 AwayPassWords.endProblem(ends: now, now: now) ?? "", AwayPassWords.endProblem(ends: now.addingTimeInterval(90_000), now: now) ?? ""]
    lines += AwayPassEnd.allCases.map { AwayPassWords.ended(serverName: name, why: $0, at: now, calendar: calendar) }
    check(lines.allSatisfy { !$0.contains("\u{2014}") && !$0.contains("\u{2013}") }, "no em or en dashes")
    check(lines.allSatisfy { !$0.lowercased().contains("not just") && !$0.lowercased().contains("seamless") }, "no stock phrases")

    section("Away pass window opens only from the owner's click; wake lapses the pass")
    let app = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("GilaMonster")
    let files = (try? FileManager.default.contentsOfDirectory(at: app, includingPropertiesForKeys: nil)) ?? []
    var opens: [String: Int] = [:]
    for file in files where file.pathExtension == "swift" {
        guard let text = try? String(contentsOf: file, encoding: .utf8) else { continue }
        let n = text.components(separatedBy: "AwayPassWindow.shared.show(").count - 1
        if n > 0 { opens[file.lastPathComponent] = n }
    }
    equal(opens, ["AppModel.swift": 1, "AwayPassWindow.swift": 1],
          "the window is opened in two places only: the menu bar's Away Pass… and Settings' Make an Away Pass… button")
    let appModel = (try? String(contentsOf: app.appendingPathComponent("AppModel.swift"), encoding: .utf8)) ?? ""
    if let wake = appModel.range(of: "didWakeNotification") {
        let after = appModel[wake.upperBound...].prefix(600)
        check(after.contains("lapseAwayPass()"), "the wake observer lapses the away pass")
    } else { check(false, "the app has a wake observer") }
    let prompts = (try? String(contentsOf: app.appendingPathComponent("SessionPrompts.swift"), encoding: .utf8)) ?? ""
    check(prompts.contains("service.onAwayPass") && prompts.contains("Announcer.say(text, urgent: urgent"),
          "the app announces each pass notice, urgently when the service says so")
    check(prompts.contains("let text = AwayPassWords.clean(raw)"), "and cleans the text before it's logged, said or shown")
    if let quit = appModel.range(of: "func applicationWillTerminate") {
        check(appModel[quit.upperBound...].prefix(400).contains("SessionAccessService.shared.appWillQuit()"), "the quit hook ends the away pass through the service")
    } else { check(false, "the app has a quit hook") }
}
