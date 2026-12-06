import Foundation

// The console channel's tiers (K1024 slice 1, owner decisions 2026-12-06).
//
// A session may run three kinds of console command, and nothing else:
//
// - Read: a fixed set that only reports (list, tps, mspt, version, plugins). Runs without asking while access is on.
// - Reversible: a fixed set whose effect can't hurt anyone and is undone by itself (save-all, welcomewagon reload).
//   Runs without asking while access is on.
// - Ask first: entries the owner typed, matched exactly, each sent only after the owner presses Allow in GilaMonster's
//   window. Allow for today and standing permission never cover these.
//
// Anything else is refused and recorded, and never turned into an ask. Stopping or restarting a server is never a
// console command here, under any namespace: those go through the stop and restart actions, so the server stops
// cleanly and keeps its records. Patterns with slots aren't offered in this channel.
//
// Matching is on plain printable ASCII only, so look-alike letters and invisible characters can't pass for a listed
// command, and the characters a shell or a chained command would need are refused outright.

public enum ConsoleTier: String, Sendable, Equatable {
    case read, reversible, askFirst = "ask-first"
}

public enum ConsoleTiers {
    /// Commands that only report. Fixed: the owner decided this set, and Settings shows it without a way to change it.
    public static let read = ["list", "tps", "mspt", "version", "plugins"]
    /// Commands whose effect is safe and undoes itself. Fixed the same way.
    public static let reversible = ["save-all", "welcomewagon reload"]
    /// Roots that are never a console command here, with or without a namespace.
    static let powerRoots: Set<String> = ["stop", "restart"]
    /// Characters a chained command, a shell or a redirect would need.
    static let refusedCharacters: Set<Character> = [";", "|", "&", "$", "`", "\\", "<", ">"]
    public static let maxLength = 100

    /// Why this text can't be a command at all, or nil. Every scalar has to be printable ASCII (0x20 to 0x7E).
    public static func characterProblem(_ raw: String) -> String? {
        if raw.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value > 0x7E }) {
            return "A command can only use plain printable ASCII: no line breaks, control characters, accented or look-alike letters."
        }
        if raw.contains(where: refusedCharacters.contains) { return "A command can't contain ; | & $ ` \\ < or >." }
        return nil
    }

    /// The command's root: the first word, lowercased, one leading slash taken off, and any `plugin:` namespace taken
    /// off, so `/minecraft:STOP` and `spigot:restart` read as stop and restart.
    public static func root(_ command: String) -> String {
        var first = command.split(separator: " ").first.map(String.init)?.lowercased() ?? ""
        while first.hasPrefix("/") { first.removeFirst() }
        return first.split(separator: ":", omittingEmptySubsequences: false).last.map(String.init) ?? first
    }

    /// True for stop and restart under any namespace or capitalization.
    /// Any word counts, not only the first, so `execute run stop` and `execute as @p run minecraft:restart` can't carry
    /// a stop past the lists. A word that merely is stop or restart (a player called Stop) is refused too: failing closed.
    public static func isPower(_ command: String) -> Bool {
        command.split(separator: " ").contains { word in
            var w = word.lowercased()
            while w.hasPrefix("/") { w.removeFirst() }
            return powerRoots.contains(w.split(separator: ":", omittingEmptySubsequences: false).last.map(String.init) ?? w)
        }
    }

    /// The fixed tier this exact, normalized command is in, or nil.
    public static func fixedTier(_ command: String) -> ConsoleTier? {
        if read.contains(command) { return .read }
        if reversible.contains(command) { return .reversible }
        return nil
    }

    /// Whether a command changes the world, a player or who may do what. Used to explain the ask, and to keep a
    /// `//` WorldEdit-style command from looking harmless.
    public static func isWrite(_ command: String) -> Bool {
        let n = SessionAccess.normalize(command)
        if n.hasPrefix("/") { return true }
        let r = root(n)
        if CommandPattern.writeRoots.contains(r) { return true }
        let words = n.lowercased().split(separator: " ")
        return words.count > 1 && CommandPattern.writePairs.contains("\(r) \(words[1])")
    }

    /// Why this entry can't go on the ask-first list, or nil when it can. Re-run on every entry when the settings are
    /// loaded, and again on every run, so a hand-edited file can't add what Settings would refuse.
    public static func problem(addingAskFirst raw: String) -> String? {
        if let why = characterProblem(raw) { return why }
        let n = SessionAccess.normalize(raw)
        if n.isEmpty { return "Type a command." }
        if n.count > maxLength { return "That's longer than any console command needs." }
        if isPower(n) { return "Stopping or restarting a server stays with GilaMonster's own Stop and Restart, so the server stops cleanly and keeps its records." }
        if fixedTier(n) != nil { return "\(n) is already allowed without asking." }
        if CommandPattern.isPattern(n) { return "The ask-first list takes commands exactly as written. Slots like {player} aren't offered here." }
        return nil
    }

    /// The tier a session's command falls in, or why it's refused. Exact matching only, after normalizing spaces and a
    /// leading slash.
    public static func decide(_ raw: String, askFirst: [String]) -> Result<(command: String, tier: ConsoleTier), SessionAccess.Refusal> {
        if raw.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7F }) { return .failure(.lineBreak) }
        if characterProblem(raw) != nil { return .failure(.characters) }
        let command = SessionAccess.normalize(raw)
        guard !command.isEmpty, command.count <= maxLength else { return .failure(.notOnList(command)) }
        guard !isPower(command) else { return .failure(.power) }
        if let tier = fixedTier(command) { return .success((command, tier)) }
        let listed = askFirst.filter { problem(addingAskFirst: $0) == nil }.map(SessionAccess.normalize)
        if listed.contains(command) { return .success((command, .askFirst)) }
        return .failure(.notOnList(command))
    }

    // MARK: Aliases

    /// What `commands.yml` says about aliases on one server.
    public enum Aliases: Equatable, Sendable {
        /// The alias names, lowercased, each with the commands it runs.
        case known([String: [String]])
        /// The file is there but couldn't be read, so nothing about aliases can be known.
        case unreadable
    }

    /// Reads the `aliases:` section of a server's `commands.yml`. No file means no aliases. A file that can't be read,
    /// or whose aliases are written in a shape the reader below doesn't know, is unreadable, so nothing runs on that
    /// server. Aliases a plugin registers in its own plugin.yml aren't read here; the README says so.
    public static func aliases(root: URL) -> Aliases {
        let file = root.appendingPathComponent("commands.yml")
        guard FileManager.default.fileExists(atPath: file.path) else { return .known([:]) }
        guard let text = try? String(contentsOf: file, encoding: .utf8), let map = parseAliases(text) else { return .unreadable }
        return .known(map)
    }

    /// A small reader for the shape commands.yml uses: `aliases:` at the top, each alias a key under it, and its
    /// commands as `- item` lines, an inline `[a, b]` list or a single value. Anything else in the aliases section (a
    /// flow mapping like `aliases: {halt: [stop]}`, anchors, tags, block scalars, a list split over lines) gives nil,
    /// so the caller fails closed instead of reading it as no aliases.
    static func parseAliases(_ text: String) -> [String: [String]]? {
        var out: [String: [String]] = [:]
        var inside = false, current: String?
        func unquote(_ s: Substring) -> String {
            var t = s.trimmingCharacters(in: .whitespaces)
            if t.count >= 2, let f = t.first, (f == "\"" || f == "'"), t.last == f { t = String(t.dropFirst().dropLast()) }
            return t
        }
        /// Starts a YAML value this reader doesn't follow.
        func unknownShape(_ value: String) -> Bool {
            guard let f = value.first else { return false }
            return "{[&*!|>?%@`".contains(f)
        }
        /// An inline `[a, b]` list's items, or nil when one of them is itself a list or mapping.
        func inlineList(_ value: String) -> [String]? {
            let items = value.dropFirst().dropLast().split(separator: ",").map(unquote).filter { !$0.isEmpty }
            return items.contains(where: unknownShape) ? nil : items
        }
        for rawLine in text.split(separator: "\n", omittingEmptySubsequences: false) {
            let line = rawLine.replacingOccurrences(of: "\r", with: "")
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty || trimmed.hasPrefix("#") { continue }
            let indent = line.prefix { $0 == " " || $0 == "\t" }.count
            if indent == 0 {
                current = nil
                inside = false
                guard trimmed.hasPrefix("aliases:") else { continue }
                var rest = trimmed.dropFirst("aliases:".count).trimmingCharacters(in: .whitespaces)
                if let hash = rest.range(of: " #") { rest = rest[..<hash.lowerBound].trimmingCharacters(in: .whitespaces) }
                if rest.hasPrefix("#") { rest = "" }
                if rest.isEmpty { inside = true } else if rest != "{}" { return nil }
                continue
            }
            guard inside else { continue }
            if trimmed.hasPrefix("- ") || trimmed == "-" {
                let item = unquote(trimmed.dropFirst())
                if unknownShape(item) { return nil }
                if let current { out[current, default: []].append(item) }
            } else if let colon = trimmed.firstIndex(of: ":") {
                let key = unquote(trimmed[..<colon]).lowercased()
                if unknownShape(key) { return nil }
                current = key
                out[key, default: []] += []
                let rest = trimmed[trimmed.index(after: colon)...].trimmingCharacters(in: .whitespaces)
                if rest.hasPrefix("["), rest.hasSuffix("]") {
                    guard let items = inlineList(rest) else { return nil }
                    out[key, default: []] += items
                } else if unknownShape(rest) {
                    return nil
                } else if !rest.isEmpty {
                    out[key, default: []].append(unquote(Substring(rest)))
                }
            } else {
                // A value carried onto the next line, or something else this reader doesn't follow.
                return nil
            }
        }
        return out
    }

    /// How many aliases deep a command is followed before GilaMonster gives up and refuses it.
    static let maxAliasDepth = 8

    /// Why this command can't run on a server with these aliases, or nil. A fixed command whose root is an alias isn't
    /// the command the owner's set names, so it's refused. An ask-first command is followed through every alias it
    /// leads to (an alias of an alias included), and refused when any of them runs stop or restart, or when the chain
    /// goes deeper than `maxAliasDepth`. When commands.yml can't be read, nothing runs.
    public static func aliasProblem(_ command: String, tier: ConsoleTier, aliases: Aliases) -> String? {
        guard case let .known(map) = aliases else { return "This server's commands.yml couldn't be read, so GilaMonster can't tell what a command really runs. Nothing was sent." }
        let first = root(command)
        guard map[first] != nil else { return nil }
        switch tier {
        case .read, .reversible:
            return "This server's commands.yml makes \(first) an alias, so it may not be the command GilaMonster allows. Nothing was sent."
        case .askFirst:
            var seen: Set<String> = [first]
            var level: [String] = [first]
            for _ in 0..<maxAliasDepth {
                var next: [String] = []
                for name in level {
                    for expansion in map[name] ?? [] {
                        if isPower(expansion) { return "This server's commands.yml makes \(first) stop or restart the server, so it can't run here. Nothing was sent." }
                        let r = root(expansion)
                        if map[r] != nil, seen.insert(r).inserted { next.append(r) }
                    }
                }
                if next.isEmpty { return nil }
                level = next
            }
            return "This server's commands.yml makes \(first) an alias more than \(maxAliasDepth) levels deep, so GilaMonster can't tell what it runs. Nothing was sent."
        }
    }

    // MARK: What comes back

    /// A command's output as a session may see it: only lines that plausibly are that command's own reply, then with
    /// names, addresses and UUIDs taken out. Nothing can prove a filter catches every private message; this keeps
    /// what's known and drops the rest.
    public static func output(_ lines: [ConsoleLine], command: String, tier: ConsoleTier, players: [String]) -> [String] {
        var out: [String] = []
        for line in lines where line.origin == .server && !line.isChat {
            let parsed = ParsedLogLine(line.text)
            guard !parsed.isChat else { continue }
            let m = parsed.message.trimmingCharacters(in: .whitespaces)
            if let kept = reply(m, command: command, tier: tier) { out.append(SessionAccess.redact(kept, players: players)) }
        }
        return out
    }

    static func matches(_ text: String, _ pattern: String) -> Bool { text.range(of: pattern, options: .regularExpression) != nil }

    /// The line as kept for this command, or nil to drop it.
    static func reply(_ m: String, command: String, tier: ConsoleTier) -> String? {
        switch command {
        case "list":
            guard let r = m.range(of: #"^There are (\d+) of a max of (\d+) players online"#, options: .regularExpression) else { return nil }
            let head = String(m[r])
            let n = Int(head.split(separator: " ")[2]) ?? 0
            return n == 0 ? "\(head):" : "\(head): [\(n) player\(n == 1 ? "" : "s")]"
        case "tps":
            return matches(m, #"^TPS from last 1m, 5m, 15m: [0-9*., ]+$"#) ? m : nil
        case "mspt":
            if matches(m, #"^Server tick times"#) { return m.range(of: ":").map { String(m[..<$0.upperBound]) } ?? m }
            return m.rangeOfCharacter(from: .letters) == nil && !m.isEmpty ? m : nil
        case "version":
            return matches(m, #"^(This server is running [A-Za-z]+ version [A-Za-z0-9._()\- ]+|Checking version, please wait\.*|You are running the latest version|You are \d+ versions? behind|Previous version: [A-Za-z0-9._()\- ]+|Unknown version)$"#) ? m : nil
        case "plugins":
            if matches(m, #"^(Server Plugins \(\d+\):|(Paper|Bukkit) Plugins( \(\d+\))?:)$"#) { return m }
            return matches(m, #"^- [A-Za-z0-9_.\-]+(, [A-Za-z0-9_.\-]+)*$"#) ? m : nil
        case "save-all":
            return matches(m, #"^(Saving the game \(this may take a moment!\)|Saved the game)$"#) ? m : nil
        case "welcomewagon reload":
            return matches(m, #"^\[WelcomeWagon\] [A-Za-z .,!]*[Rr]eload[A-Za-z .,!]*$"#) ? m : nil
        default:
            // Ask-first: a plugin's reply could say anything, so only the server's own generic refusals come back.
            return matches(m, #"^(Unknown or incomplete command, see below for error|Unknown command\. Type "/help" for help\.|Incorrect argument for command)$"#) ? m : nil
        }
    }

    /// The server's log as a session may see it (H3): only the server's own lines that match known, safe shapes (start
    /// and stop, saving, plugins loading, lag warnings, exception class names and stack frames). Issued-command lines,
    /// chat in any plugin's format, joins and anything unknown are dropped, and a last line says how many.
    public static func log(_ lines: [ConsoleLine], players: [String]) -> [String] {
        var out: [String] = [], dropped = 0, warnings = 0
        for line in lines {
            guard line.origin == .server, !line.isChat else { dropped += 1; continue }
            let parsed = ParsedLogLine(line.text)
            if let kept = safeLogLine(parsed) {
                out.append(SessionAccess.redact(kept, players: players))
            } else {
                dropped += 1
                if parsed.level >= .warn { warnings += 1 }
            }
        }
        if dropped > 0 {
            out.append("(\(dropped) line\(dropped == 1 ? "" : "s") left out, \(warnings) of them warnings or errors. Only known server lines are shown.)")
        }
        return out
    }

    static let safeLog: [String] = [
        #"^Starting minecraft server version [A-Za-z0-9._\- ]+$"#,
        #"^Loading properties$"#, #"^Default game type: [A-Z]+$"#, #"^Generating keypair$"#,
        #"^Preparing level "[A-Za-z0-9_\-]+"$"#, #"^Preparing (start region|spawn area).*$"#, #"^Time elapsed: \d+ ms$"#,
        #"^Done \([0-9.]+s\)! For help, type "help"$"#,
        #"^(Saving the game \(this may take a moment!\)|Saved the game|Saving chunks for level .*|Saving players|Saving worlds|ThreadedAnvilChunkStorage.*: All chunks are saved|ThreadedAnvilChunkStorage: All dimensions are saved)$"#,
        #"^(Stopping server|Stopping the server|Closing Server|Flushing Chunk IO|Closing Thread Pool|Closing Server Thread Pool)$"#,
        #"^\[[A-Za-z0-9_.\-]+\] (Loading|Enabling|Disabling) [A-Za-z0-9_.\-]+ v?[A-Za-z0-9_.+\-]+$"#,
        #"^Can't keep up! Is the server overloaded\? Running \d+ms or \d+ ticks behind$"#,
        #"^This server is running [A-Za-z]+ version [A-Za-z0-9._()\- ]+$"#,
    ]

    static func safeLogLine(_ parsed: ParsedLogLine) -> String? {
        let m = parsed.message.trimmingCharacters(in: .whitespaces)
        if parsed.isStackFrame {
            // `at com.example.Plugin.method(Plugin.java:12)`: kept only when it's nothing but that shape.
            return matches(m, #"^at [A-Za-z0-9_.$/<>]+\([A-Za-z0-9_.$ :]*\)( ~?\[[^\]]*\])?$"#) ? "    " + m : nil
        }
        // An exception header keeps its class name only: the message after it could quote anything.
        if let r = m.range(of: #"^(Caused by: )?[a-z][A-Za-z0-9_$]*(\.[A-Za-z0-9_$]+)+(Exception|Error|Throwable)\b"#, options: .regularExpression) {
            return String(m[r])
        }
        guard safeLog.contains(where: { matches(m, $0) }) else { return nil }
        if let close = parsed.hasPrefix ? parsedPrefix(parsed) : nil { return close + m }
        return m
    }

    /// The `[12:00:00 INFO]: ` style prefix rebuilt from the level, without any thread name.
    static func parsedPrefix(_ parsed: ParsedLogLine) -> String? { "[\(parsed.level.rawValue.uppercased())] " }
}
