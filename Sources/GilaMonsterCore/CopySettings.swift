import Foundation

/// Reads `server.properties` the way Java's `Properties.load` does, so a copy's checks see the value the server will
/// use: continued lines, `key value` and `key:value` as well as `key=value`, escapes in keys and values, and the last
/// of several lines for one key winning (K1009 re-review). `PropertiesDocument` keeps the file's layout for editing;
/// this is only for reading what Java would read.
enum JavaProperties {
    struct Entry: Equatable {
        /// The physical lines (0-based) the entry spans, continuations included.
        var lines: ClosedRange<Int>
        var key: String
        var value: String
    }

    struct Unreadable: Error {}

    /// Every entry, in file order. A broken `\u` escape throws, as it does in Java, where the server would fail to
    /// read the file at all.
    static func entries(_ text: String) throws -> [Entry] {
        let physical = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
            .split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        var out: [Entry] = []
        var i = 0
        while i < physical.count {
            let first = i
            var logical = String(physical[i].drop { " \t\u{0C}".contains($0) })
            i += 1
            if logical.isEmpty || logical.hasPrefix("#") || logical.hasPrefix("!") { continue }
            // A line ending in an odd number of backslashes carries on, without its leading spaces.
            while endsInOddBackslashes(logical) {
                logical.removeLast()
                guard i < physical.count else { break }
                logical += physical[i].drop { " \t\u{0C}".contains($0) }
                i += 1
            }
            let (key, value) = try split(logical)
            out.append(Entry(lines: first...(i - 1), key: key, value: value))
        }
        return out
    }

    /// What Java would read for `key`, or nil when it isn't set.
    static func value(_ key: String, in text: String) throws -> String? {
        try entries(text).last { $0.key == key }?.value
    }

    /// The text with every entry for `key` removed and one `key=value` line added, so Java can only read that.
    static func pinned(_ text: String, key: String, value: String) throws -> String {
        let drop = Set(try entries(text).filter { $0.key == key }.flatMap { Array($0.lines) })
        var lines = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
            .split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        lines = lines.enumerated().filter { !drop.contains($0.offset) }.map(\.element)
        if lines.last == "" { lines.removeLast() }
        // A last line ending in one backslash would carry on into the new line, so a blank line goes first.
        if let last = lines.last, endsInOddBackslashes(last) { lines.append("") }
        lines.append("\(key)=\(value)")
        return lines.joined(separator: "\n") + "\n"
    }

    private static func endsInOddBackslashes(_ s: String) -> Bool {
        s.reversed().prefix { $0 == "\\" }.count % 2 == 1
    }

    private static func split(_ line: String) throws -> (String, String) {
        let chars = Array(line)
        var k = 0
        var escaped = false
        while k < chars.count {
            let c = chars[k]
            if escaped { escaped = false } else if c == "\\" { escaped = true } else if "=: \t\u{0C}".contains(c) { break }
            k += 1
        }
        var v = k
        while v < chars.count, " \t\u{0C}".contains(chars[v]) { v += 1 }
        if v < chars.count, chars[v] == "=" || chars[v] == ":" { v += 1 }
        while v < chars.count, " \t\u{0C}".contains(chars[v]) { v += 1 }
        return (try unescape(chars[0..<k]), try unescape(chars[v...]))
    }

    private static func unescape(_ chars: ArraySlice<Character>) throws -> String {
        var out = ""
        var it = chars.makeIterator()
        while let c = it.next() {
            guard c == "\\" else { out.append(c); continue }
            guard let n = it.next() else { break }
            switch n {
            case "t": out.append("\t")
            case "n": out.append("\n")
            case "r": out.append("\r")
            case "f": out.append("\u{0C}")
            case "u":
                var hex = ""
                for _ in 0..<4 { if let h = it.next() { hex.append(h) } }
                guard hex.count == 4, let code = UInt32(hex, radix: 16), let scalar = Unicode.Scalar(code) else { throw Unreadable() }
                out.append(Character(scalar))
            default: out.append(n)
            }
        }
        return out
    }
}

/// Reads the `settings:` section of bukkit.yml or spigot.yml strictly, and rewrites it so a copy's plugin updates and
/// worlds stay inside the copy and Paper runs no restart script (K1009 second to fifth reviews). Paper reads these
/// files with SnakeYAML, and YAML has many ways to write one key (Unicode spaces read as part of a key, escapes,
/// values carried onto the next line, flow style, complex keys, anchors, dotted keys read as paths and more). This
/// reader doesn't try to follow them. It reads only the plain layout Paper writes, and throws, naming the line, on
/// anything it can't be sure SnakeYAML reads the same way:
///
/// - anywhere, comments included: only printable ASCII and spaces, so no tab, no other control character, no byte-order
///   mark and no Unicode space or line break;
/// - anywhere: no YAML document marker or directive, no quoted key, no `? ` or `: ` complex-key line, no anchor, alias,
///   tag or merge key, no block value (`|` or `>`), no quoted value left open at the end of its line, and no value or
///   list item that starts with a flow bracket or brace, except a whole `{}` or `[]` (an empty map or list, as
///   Spigot writes `forced-stats: {}`). A bracket or brace later in a value is part of the value, as YAML reads it
///   outside flow style;
/// - at the top level, every line is a plain key without a dot, with `settings:` once and nothing after it but a
///   comment;
/// - under `settings:`, each setting is a `key: value` line at one indent, the key plain without a dot, the value
///   plain (a quote inside it is fine) or quoted and closed on the same line, and no key twice. A setting with
///   nothing after its colon may have deeper lines or a list under it, and those lines may only be keys without a dot
///   or list items.
///
/// Within that subset the top-level keys are the lines at column 0, and each setting with a value is one line. A copy
/// then gets the file back with its pinned settings written in one plain form, in place of whatever was there for
/// those keys, lines under them included. A pinned setting read for its value (`world-container`) must have a value
/// on its line. This reader is not SnakeYAML: the rules above are what keeps the two agreeing, and they were tried
/// against SnakeYAML 2.2 by hand, not in the checks.
enum BukkitSettings {
    /// Why a file was refused. `parse` adds the line number to `why`.
    struct Ambiguous: Error { var why: String }

    struct Parsed {
        var lines: [String]
        /// The line of `settings:`, if there is one.
        var header: Int?
        /// The indent of the lines under `settings:`, if there are any.
        var childIndent: Int?
        /// Each setting: its line, key without quotes, and value without quotes or comment.
        var entries: [(line: Int, key: String, value: String)]
        /// For a setting written as a section or a list, the lines that belong to it, by the setting's line.
        var belongs: [Int: [Int]]
    }

    static let plainKeyCharacters = Set("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_.-")

    static func parse(_ text: String) throws -> Parsed {
        let lines = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
            .split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        // Only printable ASCII and spaces, comments included (K1009 fifth review). SnakeYAML reads a Unicode space
        // (U+00A0, U+3000) as part of a key or indent where Swift trims it, and reads NEL, LS and PS as line breaks.
        for (n, line) in lines.enumerated() {
            for c in line.unicodeScalars where c.value < 0x20 || c.value > 0x7E {
                let code = String(format: "U+%04X", c.value)
                let what = c == "\t" ? "a tab" : c.value < 0x20 || c.value == 0x7F ? "a control character (\(code))"
                    : c == "\u{FEFF}" ? "a byte-order mark" : "a character outside plain ASCII (\(code))"
                throw Ambiguous(why: "line \(n + 1) has \(what)")
            }
        }
        // A file that is only `{}`, an empty map, has no settings: it's read, and rewritten, as an empty file.
        let content = lines.indices.filter {
            let t = lines[$0].trimmingCharacters(in: .whitespaces)
            return !t.isEmpty && !t.hasPrefix("#")
        }
        if content.count == 1, lines[content[0]].trimmingCharacters(in: .whitespaces) == "{}" {
            var empty = lines
            empty[content[0]] = ""
            return Parsed(lines: empty, header: nil, childIndent: nil, entries: [], belongs: [:])
        }
        var parsed = Parsed(lines: lines, header: nil, childIndent: nil, entries: [], belongs: [:])
        var inSettings = false
        // The last setting had nothing after its colon, so deeper lines (or a list at its own indent) belong to it.
        var open: Int?
        for (n, line) in lines.enumerated() {
            do {
                // Only spaces are left to trim: everything else was refused above.
                let lead = line.prefix { $0 == " " }
                let trimmed = line.trimmingCharacters(in: CharacterSet(charactersIn: " "))
                if trimmed.isEmpty || trimmed.hasPrefix("#") { continue }
                if trimmed.hasPrefix("---") || trimmed.hasPrefix("...") || trimmed.hasPrefix("%") {
                    throw Ambiguous(why: "it has more than one YAML document or a directive")
                }
                let indent = lead.count
                if indent == 0 {
                    guard let (key, value) = try keyLine(trimmed) else { throw Ambiguous(why: "a line at the top isn't a plain setting") }
                    // Paper splits a key at its dots, so `settings.update-folder:` at the top would set a setting
                    // (K1009 fourth review).
                    if key.unicodeScalars.contains(".") { throw Ambiguous(why: "a key at the top has a dot in it, which Paper reads as a path") }
                    inSettings = key == "settings"
                    open = nil
                    if inSettings {
                        if parsed.header != nil { throw Ambiguous(why: "it has more than one settings section") }
                        if !value.isEmpty, !value.hasPrefix("#") { throw Ambiguous(why: "its settings section is written on one line") }
                        parsed.header = n
                    } else {
                        try checkValue(value, strict: false)
                    }
                    continue
                }
                if !inSettings {
                    // Another section: only what could carry a line on, or hide a key, is refused.
                    try checkLoose(trimmed, dotted: false)
                    continue
                }
                if parsed.childIndent == nil { parsed.childIndent = indent }
                let child = parsed.childIndent!
                if indent < child { throw Ambiguous(why: "a settings line is indented less than the ones before it") }
                if indent > child || trimmed == "-" || trimmed.hasPrefix("- ") {
                    // Inside a setting written as a section or a list. Only a key or a list item may be here; anything
                    // else would carry a value on from the line before.
                    guard let owner = open else { throw Ambiguous(why: "a settings value is carried onto another line") }
                    try checkLoose(trimmed, dotted: true)
                    parsed.belongs[owner, default: []].append(n)
                    continue
                }
                guard let (key, raw) = try keyLine(trimmed) else { throw Ambiguous(why: "a settings line isn't a plain key and value") }
                if key.unicodeScalars.contains(".") { throw Ambiguous(why: "a setting's key has a dot in it, which Paper reads as a path") }
                if parsed.entries.contains(where: { $0.key == key }) { throw Ambiguous(why: "it sets \(key) more than once") }
                if raw.isEmpty || raw.hasPrefix("#") {
                    open = n
                    parsed.entries.append((n, key, ""))
                } else {
                    open = nil
                    parsed.entries.append((n, key, try checkValue(raw, strict: true)))
                }
            } catch let e as Ambiguous {
                throw Ambiguous(why: "\(e.why) (line \(n + 1))")
            }
        }
        return parsed
    }

    /// A line inside another section, or inside a setting written as a section: a key and value, or list items (any
    /// number of `- ` before it). `dotted` refuses a key with a dot, as Paper would read it as a path. Throws on
    /// anything that could carry a line on or hide a key. Inside settings, a line that is neither throws too.
    private static func checkLoose(_ trimmed: String, dotted: Bool) throws {
        var item = Substring(trimmed)
        var listed = false
        while item == "-" || item.hasPrefix("- ") { item = item.dropFirst().drop { $0 == " " }; listed = true }
        // `? ` and `: ` start a complex key and its value, which YAML can run across lines and through another
        // section, `settings:` included (K1009 fifth review).
        if let first = item.first, first == "?" || first == ":", item.count == 1 || item.dropFirst().first == " " {
            throw Ambiguous(why: "a line uses YAML's \(first) mark for a complex key")
        }
        let body = String(item)
        if let (key, value) = try keyLine(body) {
            if dotted, key.unicodeScalars.contains(".") { throw Ambiguous(why: "a setting's key has a dot in it, which Paper reads as a path") }
            try checkValue(value, strict: false)
        } else {
            if dotted, !listed { throw Ambiguous(why: "a settings value is carried onto another line") }
            try checkValue(body, strict: false)
        }
    }

    /// What `key` is set to under `settings:`, or nil when it isn't set. Throws on anything `parse` refuses.
    static func value(of key: String, in text: String) throws -> String? {
        try setting(key, in: parse(text))
    }

    /// What `key` is set to in what `parse` read, or nil when it isn't set. A setting written as a section, a list or
    /// nothing throws: Paper would read it as something other than a folder name, and an empty world folder is the
    /// top of the disk (K1009 fourth review).
    static func setting(_ key: String, in parsed: Parsed) throws -> String? {
        guard let entry = parsed.entries.first(where: { $0.key == key }) else { return nil }
        if entry.value.isEmpty { throw Ambiguous(why: "its \(key) setting has no value on its line (line \(entry.line + 1))") }
        return entry.value
    }

    /// The file with each of `pins` written as one setting line (a nil value leaves the key out), in place of any
    /// line for those keys and whatever belonged to them. Everything else is kept as it was.
    static func pinned(_ parsed: Parsed, pins: [(key: String, line: String?)]) -> String {
        let keys = Set(pins.map(\.key))
        var drop = Set<Int>()
        for entry in parsed.entries where keys.contains(entry.key) {
            drop.insert(entry.line)
            drop.formUnion(parsed.belongs[entry.line] ?? [])
        }
        let pad = String(repeating: " ", count: parsed.childIndent ?? 2)
        let ours = pins.compactMap { pin in pin.line.map { "\(pad)\(pin.key): \($0)" } }
        var out: [String] = []
        for (n, line) in parsed.lines.enumerated() where !drop.contains(n) {
            out.append(line)
            if n == parsed.header { out += ours }
        }
        if out.last == "" { out.removeLast() }
        if parsed.header == nil { out += ["settings:"] + ours }
        return out.joined(separator: "\n") + "\n"
    }

    /// The bukkit settings with `update-folder: update`, and `world-container` written single-quoted when it's set
    /// (nil leaves it out).
    static func pinned(_ parsed: Parsed, worldContainer: String?) -> String {
        pinned(parsed, pins: [("update-folder", "update"), ("world-container", worldContainer.map(quoted))])
    }

    /// A value in single quotes, as YAML reads it back.
    static func quoted(_ value: String) -> String { "'\(value.replacingOccurrences(of: "'", with: "''"))'" }

    /// A `key: value` line's key and the rest after the colon. Nil when it isn't one. A quoted key throws: YAML reads
    /// escapes and folding in one that this doesn't (K1009 fifth review).
    static func keyLine(_ trimmed: String) throws -> (String, String)? {
        var body = Substring(trimmed)
        if let q = body.first, q == "\"" || q == "'" {
            let chars = Array(body.dropFirst())
            guard let close = quoteClose(chars, q) else { return nil }
            let after = chars[(close + 1)...].drop { $0 == " " }
            if after.first == ":", after.count == 1 || after.dropFirst().first == " " {
                throw Ambiguous(why: "a key is written in quotes")
            }
            return nil
        }
        guard let colon = body.firstIndex(of: ":") else { return nil }
        let key = String(body[..<colon]).trimmingCharacters(in: CharacterSet(charactersIn: " "))
        body = body[colon...]
        guard !key.isEmpty, !key.hasPrefix("-"), key.allSatisfy({ plainKeyCharacters.contains($0) }) else { return nil }
        body = body.dropFirst()
        guard body.isEmpty || body.first == " " else { return nil }
        return (key, String(body).trimmingCharacters(in: CharacterSet(charactersIn: " ")))
    }

    /// Where a quoted scalar closes in `chars` (the text after its opening quote `q`), or nil when it stays open on this
    /// line. Doubled single quotes and backslash escapes in double quotes don't close it.
    static func quoteClose(_ chars: [Character], _ q: Character) -> Int? {
        var i = 0
        while i < chars.count {
            if q == "\"", chars[i] == "\\" { i += 2; continue }
            if chars[i] == q {
                if q == "'", i + 1 < chars.count, chars[i + 1] == "'" { i += 2; continue }
                return i
            }
            i += 1
        }
        return nil
    }

    /// The value without its comment or quotes. Throws when it could reach another line, hide something, or read
    /// differently in SnakeYAML: a flow value (a whole `{}` or `[]` outside settings is fine), a quote left open, an
    /// anchor, alias, tag or merge, a block value, a character YAML reserves at the start, or a plain value with `: `
    /// in it. `strict` (the settings section) also refuses an empty value, `{}`, `[]` and any backslash.
    @discardableResult
    static func checkValue(_ raw: String, strict: Bool) throws -> String {
        guard let first = raw.first else {
            if strict { throw Ambiguous(why: "a setting has no value on its line") }
            return ""
        }
        if first == "#" { if strict { throw Ambiguous(why: "a setting has no value on its line") }; return "" }
        if "[]{}".contains(first) {
            // An empty map or list on its own has one reading (K1009 fifth review).
            let whole = raw.replacingOccurrences(of: #"[ ]+#.*$"#, with: "", options: .regularExpression)
            if !strict, whole == "{}" || whole == "[]" { return "" }
            throw Ambiguous(why: "it has a value in flow style")
        }
        if "&*!".contains(first) || raw.hasPrefix("<<") { throw Ambiguous(why: "it uses YAML anchors, aliases, tags or merge keys") }
        if first == "|" || first == ">" { throw Ambiguous(why: "a value is written as a block") }
        if first == "\"" || first == "'" {
            let chars = Array(raw.dropFirst())
            if strict, first == "\"", chars.contains("\\") { throw Ambiguous(why: "a setting's quoted value has a backslash") }
            guard let closed = quoteClose(chars, first) else { throw Ambiguous(why: "a quoted value carries on past its line") }
            let after = String(chars[(closed + 1)...]).trimmingCharacters(in: .whitespaces)
            guard after.isEmpty || after.hasPrefix("#") else { throw Ambiguous(why: "a quoted value has more after it") }
            let inner = String(chars[..<closed])
            return first == "'" ? inner.replacingOccurrences(of: "''", with: "'") : inner
        }
        // Plain: a comment starts at a # after a space or a tab, as YAML reads it.
        var value = raw
        if let hash = value.range(of: #"[ \t]#"#, options: .regularExpression) { value = String(value[..<hash.lowerBound]) }
        value = value.trimmingCharacters(in: CharacterSet(charactersIn: " "))
        // What SnakeYAML refuses or reads as structure in a plain value: a reserved first character, `-`, `?` or `:`
        // followed by a space, and `: ` or a final `:`, which start another key (K1009 fifth review).
        if ",%@`".contains(first) || ("-?:".contains(first) && (value.count == 1 || value.dropFirst().first == " ")) {
            throw Ambiguous(why: "a value starts with a character YAML reads specially")
        }
        if value.contains(": ") || value.hasSuffix(":") {
            throw Ambiguous(why: "a value has a colon YAML would read as another key")
        }
        if strict {
            if "-?:,%@`".contains(first), !(first == "-" && value.dropFirst().first?.isNumber == true) {
                throw Ambiguous(why: "a setting's value starts with a character YAML reads specially")
            }
            // A quote after the first character is part of a plain value in YAML (`Server's closed`).
            if value.contains(": ") || value.hasSuffix(":") || value.contains("\\") {
                throw Ambiguous(why: "a setting's value has characters GilaMonster doesn't read")
            }
        }
        return value
    }
}

/// Follows a path the way the system does, one part at a time (K1009 third review). A part that's a link is followed
/// wherever it leads; a part that isn't there yet ends the following, as nothing below it can be a link. A link that
/// leads nowhere, a loop, or a part that can't be looked at gives nil.
enum PathWalk {
    static func real(_ path: String) -> String? {
        var hops = 0
        let absolute = path.hasPrefix("/") ? path : FileManager.default.currentDirectoryPath + "/" + path
        return walk(absolute, hops: &hops)
    }

    private static func walk(_ path: String, hops: inout Int) -> String? {
        var pending = path.split(separator: "/").map(String.init)
        var current: [String] = []
        var missing = false
        while !pending.isEmpty {
            let part = pending.removeFirst()
            if part.isEmpty || part == "." { continue }
            if part == ".." { if !current.isEmpty { current.removeLast() }; continue }
            if missing { current.append(part); continue }
            let candidate = "/" + (current + [part]).joined(separator: "/")
            var st = stat()
            if lstat(candidate, &st) != 0 {
                guard errno == ENOENT else { return nil }
                missing = true
                current.append(part)
                continue
            }
            guard (st.st_mode & S_IFMT) == S_IFLNK else { current.append(part); continue }
            hops += 1
            guard hops <= 40, let target = try? FileManager.default.destinationOfSymbolicLink(atPath: candidate) else { return nil }
            let joined = target.hasPrefix("/") ? target : "/" + (current + [target]).joined(separator: "/")
            guard let resolved = walk(joined, hops: &hops), FileManager.default.fileExists(atPath: resolved) else { return nil }
            current = resolved.split(separator: "/").map(String.init)
        }
        return "/" + current.joined(separator: "/")
    }
}

extension ServerController {
    /// True when `path`, relative to `base`, stays inside `root` once links are followed. Absolute paths, `~`, `..`
    /// and backslashes never count as inside.
    nonisolated static func staysInside(_ path: String, base: URL, root: URL) -> Bool {
        if path.isEmpty || path.hasPrefix("/") || path.hasPrefix("~") || path.contains("\\") { return false }
        if path.split(separator: "/").contains("..") { return false }
        return resolvesInside(base.appendingPathComponent(path), root: root)
    }

    /// True when `url` is `root` or inside it, following each link on the way one part at a time. A link that leads
    /// nowhere never counts as inside (K1009 third review).
    nonisolated static func resolvesInside(_ url: URL, root: URL) -> Bool {
        guard let base = PathWalk.real(root.path), let target = PathWalk.real(url.path) else { return false }
        return target == base || target.hasPrefix(base == "/" ? "/" : base + "/")
    }

    /// Makes a copy listen on 127.0.0.1 only. The real server's `server-ip` could be an address players reach, and a
    /// copy is only ever for this Mac (K1009 re-review). Throws when server.properties can't be read or written.
    static func pinCopyAddress(_ copyPaths: ServerPaths) throws {
        let file = copyPaths.properties
        let text: String
        if FileOps.exists(file) {
            guard let read = try? String(contentsOf: file, encoding: .utf8) else {
                throw AppError("server.properties in the test copy couldn't be read, so GilaMonster can't keep the copy on this Mac, and the test copy was stopped before it started.")
            }
            text = read
        } else {
            text = ""
        }
        do {
            // A chat filter service is a connection outward, so a copy has none (K1009 fourth review).
            var out = try JavaProperties.pinned(text, key: "server-ip", value: "127.0.0.1")
            out = try JavaProperties.pinned(out, key: "text-filtering-config", value: "")
            if out != text { try FileOps.writeAtomic(out, to: file) }
        } catch is JavaProperties.Unreadable {
            throw AppError("server.properties in the test copy has a broken escape, so GilaMonster can't tell what the server would read, and the test copy was stopped before it started.")
        } catch {
            throw AppError("The test copy's address couldn't be set to 127.0.0.1, so the test copy was stopped before it started. \(Self.sentence(error.localizedDescription))")
        }
    }

    /// Rewrites the copy's bukkit settings so Paper takes plugin updates only from `plugins/update` and keeps worlds
    /// where GilaMonster checked (K1009 third review). Throws, refusing the start, when the file has anything
    /// `BukkitSettings.parse` won't read, leads outside the copy, or sets a world folder outside the copy. A missing
    /// file is left missing: Paper then writes its own defaults, which are `update` and the server folder.
    static func pinCopySettings(_ copyPaths: ServerPaths, launch: LaunchConfig?) throws {
        let root = copyPaths.root
        let file = CopyLaunchGuard.bukkitSettings(launch, root: root)
        let why = "where Paper would take plugin updates from or keep worlds"
        try pinSettingsFile(file, root: root, why: why, createIfMissing: false) { parsed in
            let container = try BukkitSettings.setting("world-container", in: parsed)
            if let container, !staysInside(container, base: root, root: root) {
                throw AppError("The test copy's world folder is set to \"\(container)\", outside the copy, where it could change the real server's worlds, so the test copy was stopped before it started.")
            }
            return [("update-folder", "update"), ("world-container", container.map(BukkitSettings.quoted))]
        }
    }

    /// The restart script a copy is given: a path under server.properties, a plain file, so nothing can ever be there
    /// and Paper finds no script to run.
    static let noRestartScript = "server.properties/no-restart-script-in-a-test-copy"

    /// Rewrites the copy's spigot settings so Paper never runs a restart script (K1009 fourth review). A plugin that
    /// hangs the server is what the culprit search boots, and on a crash or a restart Paper runs `restart-script`
    /// (by default the real server's `./start.sh`) when it's a file. So `restart-on-crash` is false and the script
    /// names a path that can't be a file. A missing file is written with just those two settings, since Paper's
    /// defaults would turn the restart on. Throws, refusing the start, on anything the reader won't handle.
    static func pinCopySpigot(_ copyPaths: ServerPaths, launch: LaunchConfig?) throws {
        let root = copyPaths.root
        let file = CopyLaunchGuard.spigotSettings(launch, root: root)
        try pinSettingsFile(file, root: root, why: "whether Paper would run a restart script", createIfMissing: true) { _ in
            [("restart-on-crash", "false"), ("restart-script", noRestartScript)]
        }
    }

    /// Reads a settings file with `BukkitSettings.parse`, writes it back with `pins` (made from what was read), then
    /// reads the file again and throws unless each pinned key is set once, to what was written (K1009 fourth review).
    static func pinSettingsFile(_ file: URL, root: URL, why: String, createIfMissing: Bool,
                                        pins makePins: (BukkitSettings.Parsed) throws -> [(key: String, line: String?)]) throws {
        let name = file.lastPathComponent
        let stopped = "so the test copy was stopped before it started."
        guard resolvesInside(file, root: root) else {
            throw AppError("\(name) in the test copy leads outside the copy, \(stopped)")
        }
        let text: String
        if FileOps.exists(file) {
            guard let read = try? String(contentsOf: file, encoding: .utf8) else {
                throw AppError("\(name) in the test copy couldn't be read, so GilaMonster can't tell \(why), \(stopped)")
            }
            text = read
        } else if createIfMissing {
            text = ""
        } else {
            return
        }
        func parse(_ text: String) throws -> BukkitSettings.Parsed {
            do { return try BukkitSettings.parse(text) } catch let e as BukkitSettings.Ambiguous {
                throw AppError("\(name) in the test copy can't be checked, because \(e.why), so GilaMonster can't be sure \(why), \(stopped)")
            }
        }
        let parsed = try parse(text)
        let pins: [(key: String, line: String?)]
        do { pins = try makePins(parsed) } catch let e as BukkitSettings.Ambiguous {
            throw AppError("\(name) in the test copy can't be checked, because \(e.why), so GilaMonster can't be sure \(why), \(stopped)")
        }
        let out = BukkitSettings.pinned(parsed, pins: pins)
        if out != text || !FileOps.exists(file) {
            do { try FileOps.writeAtomic(out, to: file) } catch {
                throw AppError("\(name) in the test copy couldn't be rewritten, so GilaMonster can't be sure \(why), \(stopped) \(Self.sentence(error.localizedDescription))")
            }
        }
        // Read back what's on disk: each pinned key once, as written, and nothing else for a key left out.
        guard let back = try? String(contentsOf: file, encoding: .utf8), let reread = try? BukkitSettings.parse(back),
              pins.allSatisfy({ pin in
                  let found = reread.entries.filter { $0.key == pin.key }
                  guard let line = pin.line else { return found.isEmpty }
                  return found.count == 1 && (try? BukkitSettings.checkValue(line, strict: true)) == found[0].value
              }) else {
            throw AppError("\(name) in the test copy didn't read back as written, so GilaMonster can't be sure \(why), \(stopped)")
        }
    }

    /// Why a copy's worlds would be outside its folder, or nil when they stay inside (K1009 re-review). The world
    /// folder is the start command's `--world-dir`, then `settings.world-container` in the bukkit settings, then the
    /// copy itself; the main world is the start command's `--world`, then `level-name` in server.properties, then
    /// `world`. Settings that can't be read count as outside.
    static func copyWorldsProblem(_ copyPaths: ServerPaths, launch: LaunchConfig?) -> String? {
        let root = copyPaths.root
        let stopped = "so the test copy was stopped before it started."
        var container = root
        let fromArgs = CopyLaunchGuard.optionValue(["W", "world-dir", "universe", "world-container"], in: launch, root: root)
        var containerSetting = fromArgs
        if containerSetting == nil {
            let settings = CopyLaunchGuard.bukkitSettings(launch, root: root)
            if FileOps.exists(settings) {
                guard let text = try? String(contentsOf: settings, encoding: .utf8) else {
                    return "\(settings.lastPathComponent) in the test copy couldn't be read, so GilaMonster can't tell where the copy keeps its worlds, \(stopped)"
                }
                do {
                    containerSetting = try BukkitSettings.value(of: "world-container", in: text)
                } catch let e as BukkitSettings.Ambiguous {
                    return "\(settings.lastPathComponent) in the test copy can't be read for its world folder, because \(e.why), \(stopped)"
                } catch {
                    return "\(settings.lastPathComponent) in the test copy can't be read for its world folder, \(stopped)"
                }
            }
        }
        if let containerSetting {
            guard staysInside(containerSetting, base: root, root: root) else {
                return "The test copy's world folder is set to \"\(containerSetting)\", outside the copy, where it could change the real server's worlds, \(stopped)"
            }
            container = root.appendingPathComponent(containerSetting)
        }
        var level = CopyLaunchGuard.optionValue(["w", "world", "level-name"], in: launch, root: root)
        if level == nil, FileOps.exists(copyPaths.properties) {
            guard let text = try? String(contentsOf: copyPaths.properties, encoding: .utf8) else {
                return "server.properties in the test copy couldn't be read, so GilaMonster can't tell where the copy keeps its world, \(stopped)"
            }
            do {
                level = try JavaProperties.value("level-name", in: text)
            } catch {
                return "server.properties in the test copy has a broken escape, so GilaMonster can't tell where the copy keeps its world, \(stopped)"
            }
        }
        let name = level ?? "world"
        // An empty level-name puts the world in the world folder itself, which was checked above.
        guard name.isEmpty || staysInside(name, base: container, root: root) else {
            return "The test copy's level-name is \"\(name)\", outside the copy, where it could change the real server's world, \(stopped)"
        }
        return nil
    }

    /// Why a copy's Java can't be used, or nil. A copy runs only a program named `java`, as a plain file or through
    /// links to one, never a script or tool under another name (K1009 re-review). This checks the name and that it's
    /// a runnable file; it can't prove the file really is Java.
    static func copyJavaProblem(_ javaPath: String?) -> String? {
        guard let javaPath else { return nil }
        let url = URL(fileURLWithPath: javaPath)
        let real = url.resolvingSymlinksInPath()
        var isDir: ObjCBool = false
        guard javaPath.hasPrefix("/"), url.lastPathComponent == "java", real.lastPathComponent == "java",
              FileManager.default.fileExists(atPath: real.path, isDirectory: &isDir), !isDir.boolValue,
              FileManager.default.isExecutableFile(atPath: real.path) else {
            return "The test copy is set to start with \(javaPath), which isn't a program named java, so the test copy was stopped before it started."
        }
        return nil
    }
}
