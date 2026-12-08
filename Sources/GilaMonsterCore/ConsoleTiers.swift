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
        command.split(separator: " ").first.map(lookupName) ?? ""
    }

    /// True for stop and restart under any namespace or capitalization.
    /// Any word counts, not only the first, so `execute run stop` and `execute as @p run minecraft:restart` can't carry
    /// a stop past the lists. A word that merely is stop or restart (a player called Stop) is refused too: failing closed.
    public static func isPower(_ command: String) -> Bool {
        command.split(separator: " ").contains { powerRoots.contains(lookupName($0)) }
    }

    /// True when the command surely stops the server: `stop` under any namespace or capitalization, or `execute run`
    /// straight before one, nested included (`execute run execute run minecraft:stop`). GilaMonster does a typed stop's
    /// bookkeeping only for these (K1004). Any other `execute` part before the `run` counts as not a stop: `if` and
    /// `unless` may fail, `as`, `at`, `on` and `facing entity` may match no one, and their arguments can't be told from
    /// the parts without parsing every selector (K1004 review). Narrower than `isPower`, which still ends a block at
    /// any of these and at a stop in any word (`say stop`): marking one that doesn't stop as stopping would leave a
    /// running server shown as stopping, and the server's exit is then seen as an exit. A restart isn't counted: what
    /// it does depends on the server's restart script, so its exit is seen as it always was.
    public static func stopsServer(_ command: String) -> Bool {
        var words = command.split(separator: " ")[...]
        while let first = words.first {
            switch lookupName(first) {
            case "stop": return true
            case "execute":
                // Only `execute run ...`: anything between the two is a condition or a context that may not hold.
                let rest = words.dropFirst()
                guard let next = rest.first, lookupName(next) == "run" else { return false }
                words = rest.dropFirst()
            default: return false
            }
        }
        return false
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

    /// A small reader for the shape commands.yml uses: plain `name:` keys at the top, `aliases:` among them, each alias
    /// a plain key under it, and its commands as `- item` lines, an inline `[a, b]` list or a single value. Anything
    /// else gives nil, so the caller fails closed instead of reading it as no aliases: a top-level line that isn't a
    /// plain key (a flow mapping or JSON document, a quoted, spaced or dotted key, a merge key `<<:`, a document marker
    /// or directive), an indented document, a byte order mark or other non-ASCII text outside a comment line, the
    /// YAML 1.1 line breaks anywhere, a tab, a second `aliases:`, a quoted alias key, a key nested
    /// deeper than the others, an escape (any backslash) in a double-quoted value, an unbalanced quote, and anchors,
    /// tags, block scalars, flow mappings or a list split over lines in the aliases section.
    static func parseAliases(_ text: String) -> [String: [String]]? {
        // A byte order mark, and the line breaks YAML 1.1 knows beyond \n (U+0085, U+2028, U+2029), anywhere at all,
        // even in a comment, since a break there would end the comment.
        if text.unicodeScalars.contains(where: { [0xFEFF, 0x85, 0x2028, 0x2029].contains($0.value) }) { return nil }
        var out: [String: [String]] = [:]
        var inside = false, sawAliases = false, sawTopKey = false, current: String?, keyIndent: Int?
        /// A plain YAML key: letters, digits, `_` and `-`, nothing quoted, no space before the colon. A dot is refused,
        /// because Bukkit reads `aliases.list` as `list` under `aliases`.
        func plainKey(_ s: Substring) -> Bool {
            !s.isEmpty && s.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || "_-".contains($0)) }
        }
        /// Splits `key: rest` or `key:` into its key and the rest, or nil when the line isn't a plain key.
        func keyLine(_ trimmed: String) -> (key: String, rest: String)? {
            guard let colon = trimmed.firstIndex(of: ":"), plainKey(trimmed[..<colon]) else { return nil }
            let after = trimmed[trimmed.index(after: colon)...]
            guard after.isEmpty || after.first == " " else { return nil }
            var rest = after.trimmingCharacters(in: .whitespaces)
            if rest.hasPrefix("#") { rest = "" }
            return (String(trimmed[..<colon]), rest)
        }
        /// A value with its quotes taken off, or nil when the quotes don't match or a double-quoted value holds an
        /// escape, which this reader doesn't decode.
        func unquote(_ s: Substring) -> String? {
            let t = s.trimmingCharacters(in: .whitespaces)
            guard let f = t.first, f == "\"" || f == "'" else {
                return t.contains("\"") ? nil : t
            }
            guard t.count >= 2, t.last == f else { return nil }
            let inner = String(t.dropFirst().dropLast())
            if f == "\"", inner.contains("\\") || inner.contains("\"") { return nil }
            if f == "'", inner.contains("'") { return nil }
            return inner
        }
        /// Starts a YAML value this reader doesn't follow.
        func unknownShape(_ value: String) -> Bool {
            guard let f = value.first else { return false }
            return "{[&*!|>?%@`".contains(f)
        }
        /// An inline `[a, b]` list's items, or nil when one of them is itself a list or mapping, or badly quoted.
        func inlineList(_ value: String) -> [String]? {
            var items: [String] = []
            for raw in value.dropFirst().dropLast().split(separator: ",") {
                guard let item = unquote(raw), !unknownShape(item) else { return nil }
                if !item.isEmpty { items.append(item) }
            }
            return items
        }
        let lines = text.replacingOccurrences(of: "\r\n", with: "\n").split(separator: "\n", omittingEmptySubsequences: false)
        for rawLine in lines {
            let line = String(rawLine)
            if line.contains("\r") { return nil }
            let trimmed = line.trimmingCharacters(in: CharacterSet(charactersIn: " \t"))
            if trimmed.isEmpty || trimmed.hasPrefix("#") { continue }
            // Plain ASCII with no tabs on every line that isn't a comment: anything else is a shape this reader
            // doesn't follow.
            if line.unicodeScalars.contains(where: { !$0.isASCII || $0 == "\t" }) { return nil }
            let indent = line.prefix { $0 == " " }.count
            // A line indented before the first top-level key means the whole document is indented.
            if indent > 0, !sawTopKey { return nil }
            if indent == 0 {
                sawTopKey = true
                current = nil
                inside = false
                guard let (key, rest) = keyLine(trimmed) else { return nil }
                guard key == "aliases" else { continue }
                if sawAliases { return nil }
                sawAliases = true
                var value = rest
                if let hash = value.range(of: " #") { value = value[..<hash.lowerBound].trimmingCharacters(in: .whitespaces) }
                if value.isEmpty { inside = true } else if value != "{}" { return nil }
                continue
            }
            guard inside else { continue }
            if trimmed.hasPrefix("- ") || trimmed == "-" {
                guard let current, indent >= (keyIndent ?? 0), let item = unquote(trimmed.dropFirst()), !unknownShape(item) else { return nil }
                out[current, default: []].append(item)
            } else {
                guard let (rawKey, rest) = keyLine(trimmed) else { return nil }
                if let keyIndent, keyIndent != indent { return nil }
                keyIndent = indent
                let key = rawKey.lowercased()
                current = key
                out[key, default: []] += []
                if rest.hasPrefix("["), rest.hasSuffix("]") {
                    guard let items = inlineList(rest) else { return nil }
                    out[key, default: []] += items
                } else if unknownShape(rest) {
                    return nil
                } else if !rest.isEmpty {
                    guard let value = unquote(Substring(rest)) else { return nil }
                    out[key, default: []].append(value)
                }
            }
        }
        return out
    }

    /// How many aliases deep a command is followed before GilaMonster gives up and refuses it.
    static let maxAliasDepth = 8

    /// One word as the server would look it up: lowercased, leading slashes and any `plugin:` namespace taken off.
    static func lookupName(_ word: Substring) -> String {
        var w = word.lowercased()
        while w.hasPrefix("/") { w.removeFirst() }
        return w.split(separator: ":", omittingEmptySubsequences: false).last.map(String.init) ?? w
    }

    /// Why this command can't run on a server with these aliases, or nil.
    ///
    /// A fixed command with any word that's an alias isn't the command the owner's set names, so it's refused. An
    /// ask-first command is refused when any word after its first is an alias (a command like `execute run halt` can
    /// reach one), and its first word is followed through every alias it leads to. Along that chain it's refused when
    /// an expansion runs stop or restart, has any word after its first that's an alias, or holds a `$` placeholder
    /// (which passes on words GilaMonster can't see from here), when the chain loops back on itself, or when it goes
    /// deeper than `maxAliasDepth`. When commands.yml can't be read, nothing runs.
    public static func aliasProblem(_ command: String, tier: ConsoleTier, aliases: Aliases) -> String? {
        guard case let .known(map) = aliases else { return "This server's commands.yml couldn't be read, so GilaMonster can't tell what a command really runs. Nothing was sent." }
        let words = command.split(separator: " ").map(lookupName)
        guard let first = words.first else { return nil }
        switch tier {
        case .read, .reversible:
            guard let hit = words.first(where: { map[$0] != nil }) else { return nil }
            return "This server's commands.yml makes \(hit) an alias, so it may not be the command GilaMonster allows. Nothing was sent."
        case .askFirst:
            if let hit = words.dropFirst().first(where: { map[$0] != nil }) {
                return "This server's commands.yml makes \(hit) an alias, and GilaMonster only follows an alias at the start of a command, so this can't run here. Nothing was sent."
            }
            guard map[first] != nil else { return nil }
            enum Trouble: Error { case power, inner(String), placeholder, loop, deep }
            var height: [String: Int] = [:]
            var onPath: Set<String> = []
            func visit(_ name: String) throws -> Int {
                if let h = height[name] { return h }
                guard onPath.insert(name).inserted else { throw Trouble.loop }
                defer { onPath.remove(name) }
                if onPath.count > maxAliasDepth { throw Trouble.deep }
                var h = 1
                for expansion in map[name] ?? [] {
                    if isPower(expansion) { throw Trouble.power }
                    if expansion.contains("$") { throw Trouble.placeholder }
                    let ws = expansion.split(separator: " ").map(lookupName)
                    if let hit = ws.dropFirst().first(where: { map[$0] != nil }) { throw Trouble.inner(hit) }
                    if let r = ws.first, map[r] != nil { h = max(h, 1 + (try visit(r))) }
                }
                height[name] = h
                return h
            }
            do {
                if try visit(first) > maxAliasDepth { throw Trouble.deep }
                return nil
            } catch Trouble.power {
                return "This server's commands.yml makes \(first) stop or restart the server, so it can't run here. Nothing was sent."
            } catch let Trouble.inner(hit) {
                return "This server's commands.yml makes \(first) run a command with \(hit), another alias, in the middle, so GilaMonster can't tell what it runs. Nothing was sent."
            } catch Trouble.placeholder {
                return "This server's commands.yml makes \(first) pass words on with a $ placeholder, so GilaMonster can't tell what it runs. Nothing was sent."
            } catch Trouble.loop {
                return "This server's commands.yml makes \(first) an alias that loops back on itself, so GilaMonster can't tell what it runs. Nothing was sent."
            } catch {
                return "This server's commands.yml makes \(first) an alias more than \(maxAliasDepth) levels deep, so GilaMonster can't tell what it runs. Nothing was sent."
            }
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
