import Foundation

// The away pass's words for the window, the menu bar and Settings (K1024 slice 2, piece 4). Kept here, apart from
// the views, so the checks can read every line the owner sees. Wording only: what a pass allows and when it ends is
// AwayPass's and SessionAccessService's, unchanged.

public enum AwayPassWords {
    /// Takes out control characters, format characters (bidi overrides and isolates, zero-width marks) and line and
    /// paragraph separators, so a server name or a waiting change's summary can't reorder, hide or break the line it's
    /// shown or spoken in (K1024 review F7). Every away pass line built from those words goes through here.
    public static func clean(_ text: String) -> String {
        String(String.UnicodeScalarView(text.unicodeScalars.filter { s in
            switch s.properties.generalCategory {
            case .control, .format, .lineSeparator, .paragraphSeparator: false
            default: true
            }
        }))
    }

    /// A server's name as the away pass shows and says it: cleaned, and "unnamed server" when nothing readable is left.
    public static func shown(_ name: String) -> String {
        let c = clean(name)
        return c.trimmingCharacters(in: .whitespaces).isEmpty ? AskWords.unnamed : c
    }

    /// The quick buttons in the window, in hours.
    public static let quickHours = [1, 4, 8, 12]

    /// "1 Hour", "4 Hours": the quick button's title.
    public static func quickTitle(_ hours: Int) -> String { hours == 1 ? "1 Hour" : "\(hours) Hours" }

    /// A length in hours and minutes: "4 hours", "1 hour 5 minutes", "45 minutes", "less than a minute". Minutes are
    /// rounded down, so time left is never said as more than it is.
    public static func span(_ seconds: TimeInterval) -> String {
        let minutes = max(0, Int((seconds / 60).rounded(.down)))
        if minutes < 1 { return "less than a minute" }
        let h = minutes / 60, m = minutes % 60
        let hours = h == 0 ? nil : (h == 1 ? "1 hour" : "\(h) hours")
        let mins = m == 0 ? nil : (m == 1 ? "1 minute" : "\(m) minutes")
        return [hours, mins].compactMap { $0 }.joined(separator: " ")
    }

    /// The clock time, short, in the owner's own format.
    public static func clock(_ date: Date, calendar: Calendar = .autoupdatingCurrent) -> String {
        let f = DateFormatter()
        f.calendar = calendar
        f.timeZone = calendar.timeZone
        f.locale = calendar.locale ?? .autoupdatingCurrent
        f.dateStyle = .none
        f.timeStyle = .short
        return f.string(from: date)
    }

    /// "today", "tomorrow", or the weekday, for an end up to 12 hours away.
    public static func day(_ date: Date, now: Date, calendar: Calendar = .autoupdatingCurrent) -> String {
        if calendar.isDate(date, inSameDayAs: now) { return "today" }
        if let next = calendar.date(byAdding: .day, value: 1, to: now), calendar.isDate(date, inSameDayAs: next) { return "tomorrow" }
        let f = DateFormatter()
        f.calendar = calendar
        f.timeZone = calendar.timeZone
        f.locale = calendar.locale ?? .autoupdatingCurrent
        f.setLocalizedDateFormatFromTemplate("EEEE")
        return f.string(from: date)
    }

    /// The line under the Ends picker, read as it changes: "Ends at 9:30 PM today, in 4 hours."
    public static func endLine(ends: Date, now: Date, calendar: Calendar = .autoupdatingCurrent) -> String {
        // Rounded to the nearest minute here, so a quick button pressed a second ago still says "4 hours".
        let length = (ends.timeIntervalSince(now) / 60).rounded() * 60
        return "Ends at \(clock(ends, calendar: calendar)) \(day(ends, now: now, calendar: calendar)), in \(span(length))."
    }

    /// Why Make Pass can't go ahead with this end, checked at the moment of the click with the same bounds the
    /// service uses. Nil when it's in range.
    public static func endProblem(ends: Date, now: Date) -> String? {
        let length = ends.timeIntervalSince(now)
        if length < AwayPass.shortest { return "That end is now less than 5 minutes away. Pick a later end, or press a quick button." }
        if length > AwayPass.longest { return "That end is more than 12 hours away. Pick an earlier end." }
        return nil
    }

    /// The end a quick button picks.
    public static func quickEnd(hours: Int, now: Date) -> Date { now.addingTimeInterval(TimeInterval(hours) * 3600) }

    /// Where the Ends picker starts when the window opens: 4 hours from now.
    public static func defaultEnd(now: Date) -> Date { quickEnd(hours: 4, now: now) }

    /// "Most actions: 4", for the stepper.
    public static func capLabel(_ cap: Int) -> String { "Most actions: \(cap)" }

    /// What the window says the pass allows, above the choices.
    public static let intro = "While you're away, sessions may start, stop or restart one server without asking you. Before each one, GilaMonster checks that nobody is online. If someone is, the session has to ask, and if GilaMonster can't tell, nothing is done."

    /// The children line for the chosen server.
    public static func children(server: String, mayPlay: Bool) -> String {
        let server = shown(server)
        return mayPlay
            ? "Children may play on \(server). The pass still acts only when nobody is online."
            : "\(server) isn't marked as a server children may play on."
    }

    /// The waiting changes line for the chosen server, and up to `shown` of them by name.
    public static func waiting(server: String, summaries: [String], shown: Int = 5) -> (line: String, items: [String]) {
        let server = AwayPassWords.shown(server)
        let summaries = summaries.map(clean)
        if summaries.isEmpty { return ("\(server) has no waiting changes.", []) }
        let count = summaries.count
        let line = "\(server) has \(count) waiting change\(count == 1 ? "" : "s"). A start or restart under the pass applies \(count == 1 ? "it" : "them"):"
        var items = Array(summaries.prefix(shown))
        if count > shown { items.append("and \(count - shown) more") }
        return (line, items)
    }

    /// What ends the pass before its time.
    public static let earlyEnd = "It ends early if the server jar, any plugin jar, a jar waiting in the plugins update folder or the waiting changes change, when its last action is used, when you end it, and when session access is turned off. It also ends if the Mac's clock is set back past the moment you made it. However the clock is moved, it never runs longer than you chose, because a timer the clock can't move ends it on time. It lives only while GilaMonster is open, so quitting ends it, and the Mac has to be awake for it to act. Config files such as server.properties aren't checked."

    /// The error line's opening words, so it isn't told apart by its colour alone.
    public static func error(_ message: String) -> String { "Couldn't make the pass. \(message)" }

    /// The menu item and Settings button when there's no pass.
    public static let makeTitle = "Away Pass…"
    public static let makeButton = "Make an Away Pass…"
    public static let endTitle = "End Away Pass"

    /// The menu's status line: "Away pass on Made-up Server until 9:30 PM, 2 hours 10 minutes left, 3 of 4 actions
    /// left". The clock time is there too, since an open menu doesn't redraw as the minutes pass.
    public static func status(_ pass: AwayPass, now: Date, calendar: Calendar = .autoupdatingCurrent) -> String {
        let left = pass.ends.timeIntervalSince(now)
        let time = left > 0 ? "\(span(left)) left" : "ending now"
        return "Away pass on \(shown(pass.serverName)) until \(clock(pass.ends, calendar: calendar)), \(time), \(pass.remaining) of \(pass.cap) action\(pass.cap == 1 ? "" : "s") left"
    }

    /// The past tense of an action the pass covers.
    public static func done(_ action: SessionAction) -> String {
        switch action {
        case .start: "started"
        case .stop: "stopped"
        case .restart: "restarted"
        default: action.doing
        }
    }

    /// One menu line per action the pass let through, newest first, at most `AwayPass.menuLines`.
    public static func actionLines(_ pass: AwayPass, calendar: Calendar = .autoupdatingCurrent) -> [String] {
        pass.actions.reversed().prefix(AwayPass.menuLines).map { "\(clock($0.at, calendar: calendar)): \(done($0.action)) \(shown(pass.serverName))" }
    }

    /// The line for the pass that ended last: "Away pass for Made-up Server ended at 9:40 PM: its time ran out."
    public static func ended(serverName: String, why: AwayPassEnd, at: Date, calendar: Calendar = .autoupdatingCurrent) -> String {
        "Away pass for \(shown(serverName)) ended at \(clock(at, calendar: calendar)): \(why.words)"
    }

    /// Revoke Today's Allows ends the pass too (owner, 2026-12-06), so it says so while there is one.
    public static func revokeTitle(passLive: Bool) -> String { passLive ? "Revoke Today's Allows and End Away Pass" : "Revoke Today's Allows" }

    /// What the menu bar shows for the away pass, worked out without any view, for the checks.
    public struct Menu: Equatable, Sendable {
        /// "Away Pass…" when there's no pass and session access is on; nil otherwise.
        public var make: String?
        public var status: String?
        /// "End Away Pass" while there's a pass.
        public var end: String?
        public var actions: [String] = []
        public var ended: String?
        public init() {}
        /// Nothing to show, so the menu leaves the group and its divider out.
        public var isEmpty: Bool { self == Menu() }
    }

    public static func menu(pass: AwayPass?, last: (serverName: String, why: AwayPassEnd, at: Date)?, accessOn: Bool, now: Date,
                            calendar: Calendar = .autoupdatingCurrent) -> Menu {
        var m = Menu()
        if let pass {
            m.status = status(pass, now: now, calendar: calendar)
            m.end = endTitle
            m.actions = actionLines(pass, calendar: calendar)
        } else {
            if accessOn { m.make = makeTitle }
            // The last pass's end stays in the menu for the rest of that day.
            if let last, calendar.isDate(last.at, inSameDayAs: now) { m.ended = ended(serverName: last.serverName, why: last.why, at: last.at, calendar: calendar) }
        }
        return m
    }
}
