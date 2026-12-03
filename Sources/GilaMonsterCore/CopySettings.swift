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

/// Reads bukkit.yml's `settings:` section strictly, and rewrites it so a copy's plugin updates and worlds stay inside
/// the copy (K1009 second and third reviews). Paper reads the file with a full YAML reader, and YAML has many ways to
/// write one key (escapes in quoted keys, values carried onto the next line, flow style, anchors and more). So this
/// doesn't try to read them all. It reads only the plain layout Paper writes, and throws on anything else it finds:
///
/// - at the top level, every line is a plain or plainly quoted key, with `settings:` once and nothing after it but a
///   comment;
/// - under `settings:`, every line is one `key: value` at one indent, the key plain or quoted without a backslash,
///   the value plain, or quoted and closed on the same line, and no key twice;
/// - anywhere, no tab in an indent, no YAML document marker or directive, no flow value (`[` or `{`), no quoted value
///   left open at the end of its line, no backslash in a quoted key, and no line break YAML 1.1 knows that Swift's
///   line split doesn't (NEL, LS, PS).
///
/// What passes has one reading: the top-level keys are the lines at column 0, and each setting is one line. A copy
/// then gets the file back with `update-folder` set to `update` and `world-container` written in one plain form.
enum BukkitSettings {
    struct Ambiguous: Error { var why: String }

    struct Parsed {
        var lines: [String]
        /// The line of `settings:`, if there is one.
        var header: Int?
        /// The indent of the lines under `settings:`, if there are any.
        var childIndent: Int?
        /// Each setting: its line, key without quotes, and value without quotes or comment.
        var entries: [(line: Int, key: String, value: String)]
    }

    static let plainKeyCharacters = Set("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_.-")

    static func parse(_ text: String) throws -> Parsed {
        var body = text
        if body.hasPrefix("\u{FEFF}") { body.removeFirst() }
        if body.unicodeScalars.contains(where: { ["\u{85}", "\u{2028}", "\u{2029}"].contains($0) }) {
            throw Ambiguous(why: "it has a line break GilaMonster doesn't read")
        }
        let lines = body.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
            .split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        // A file that is only `{}`, an empty map, has no settings: it's read, and rewritten, as an empty file.
        let content = lines.indices.filter {
            let t = lines[$0].trimmingCharacters(in: .whitespaces)
            return !t.isEmpty && !t.hasPrefix("#")
        }
        if content.count == 1, lines[content[0]].trimmingCharacters(in: .whitespaces) == "{}" {
            var empty = lines
            empty[content[0]] = ""
            return Parsed(lines: empty, header: nil, childIndent: nil, entries: [])
        }
        var parsed = Parsed(lines: lines, header: nil, childIndent: nil, entries: [])
        var inSettings = false
        for (n, line) in lines.enumerated() {
            let lead = line.prefix { $0 == " " || $0 == "\t" }
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty || trimmed.hasPrefix("#") { continue }
            if lead.contains("\t") { throw Ambiguous(why: "a line is indented with a tab") }
            if trimmed.hasPrefix("---") || trimmed.hasPrefix("...") || trimmed.hasPrefix("%") {
                throw Ambiguous(why: "it has more than one YAML document or a directive")
            }
            let indent = lead.count
            if indent == 0 {
                guard let (key, value) = try keyLine(trimmed) else { throw Ambiguous(why: "a line at the top isn't a plain setting") }
                inSettings = key == "settings"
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
                if let (_, value) = try keyLine(trimmed) { try checkValue(value, strict: false) } else {
                    var item = Substring(trimmed)
                    if item.hasPrefix("- ") { item = item.dropFirst(2) }
                    try checkValue(String(item).trimmingCharacters(in: .whitespaces), strict: false)
                }
                continue
            }
            if parsed.childIndent == nil { parsed.childIndent = indent }
            guard indent == parsed.childIndent else { throw Ambiguous(why: "a settings value is carried onto another line, or nested") }
            guard let (key, raw) = try keyLine(trimmed) else { throw Ambiguous(why: "a settings line isn't a plain key and value") }
            let value = try checkValue(raw, strict: true)
            if parsed.entries.contains(where: { $0.key == key }) { throw Ambiguous(why: "it sets \(key) more than once") }
            parsed.entries.append((n, key, value))
        }
        return parsed
    }

    /// What `key` is set to under `settings:`, or nil when it isn't set. Throws on anything `parse` refuses.
    static func value(of key: String, in text: String) throws -> String? {
        try parse(text).entries.first { $0.key == key }?.value
    }

    /// The file with `update-folder: update`, and `world-container` written single-quoted when it's set (nil leaves
    /// it out), in the settings section. Everything else is kept as it was.
    static func pinned(_ parsed: Parsed, worldContainer: String?) -> String {
        let drop = Set(parsed.entries.filter { ["update-folder", "world-container"].contains($0.key) }.map(\.line))
        let pad = String(repeating: " ", count: parsed.childIndent ?? 2)
        var ours = ["\(pad)update-folder: update"]
        if let worldContainer { ours.append("\(pad)world-container: '\(worldContainer.replacingOccurrences(of: "'", with: "''"))'") }
        var out: [String] = []
        for (n, line) in parsed.lines.enumerated() where !drop.contains(n) {
            out.append(line)
            if n == parsed.header { out += ours }
        }
        if out.last == "" { out.removeLast() }
        if parsed.header == nil { out += ["settings:"] + ours }
        return out.joined(separator: "\n") + "\n"
    }

    /// A `key: value` line's key, without quotes, and the rest after the colon. Nil when it isn't one. A quoted key with
    /// a backslash throws: YAML would read an escape there that this doesn't.
    static func keyLine(_ trimmed: String) throws -> (String, String)? {
        var body = Substring(trimmed)
        let key: String
        if let q = body.first, q == "\"" || q == "'" {
            body = body.dropFirst()
            guard let end = body.firstIndex(of: q) else { return nil }
            key = String(body[..<end])
            if key.contains("\\") { throw Ambiguous(why: "a quoted key has a backslash") }
            body = body[body.index(after: end)...]
            if q == "'", body.first == "'" { throw Ambiguous(why: "a quoted key has a quote in it") }
            body = body.drop { $0 == " " }
            guard body.first == ":" else { return nil }
        } else {
            guard let colon = body.firstIndex(of: ":") else { return nil }
            key = String(body[..<colon]).trimmingCharacters(in: .whitespaces)
            body = body[colon...]
            guard !key.isEmpty, !key.hasPrefix("-"), key.allSatisfy({ plainKeyCharacters.contains($0) }) else { return nil }
        }
        body = body.dropFirst()
        guard body.isEmpty || body.first == " " || body.first == "\t" else { return nil }
        return (key, String(body).trimmingCharacters(in: .whitespaces))
    }

    /// The value without its comment or quotes. Throws when it could reach another line or hide something: a flow
    /// value, a quote left open, an anchor, alias, tag or merge. `strict` (the settings section) also refuses an empty
    /// value, a block value and any backslash.
    @discardableResult
    static func checkValue(_ raw: String, strict: Bool) throws -> String {
        guard let first = raw.first else {
            if strict { throw Ambiguous(why: "a setting has no value on its line") }
            return ""
        }
        if first == "#" { if strict { throw Ambiguous(why: "a setting has no value on its line") }; return "" }
        if first == "[" || first == "{" { throw Ambiguous(why: "it has a value in flow style") }
        if "&*!".contains(first) || raw.hasPrefix("<<") { throw Ambiguous(why: "it uses YAML anchors, aliases, tags or merge keys") }
        if first == "|" || first == ">" {
            if strict { throw Ambiguous(why: "a setting is written as a block") }
            return ""
        }
        if first == "\"" || first == "'" {
            let chars = Array(raw.dropFirst())
            var i = 0, closed: Int?
            while i < chars.count {
                if first == "\"", chars[i] == "\\" {
                    if strict { throw Ambiguous(why: "a setting's quoted value has a backslash") }
                    i += 2; continue
                }
                if chars[i] == first {
                    if first == "'", i + 1 < chars.count, chars[i + 1] == "'" { i += 2; continue }
                    closed = i; break
                }
                i += 1
            }
            guard let closed else { throw Ambiguous(why: "a quoted value carries on past its line") }
            let after = String(chars[(closed + 1)...]).trimmingCharacters(in: .whitespaces)
            guard after.isEmpty || after.hasPrefix("#") else { throw Ambiguous(why: "a quoted value has more after it") }
            let inner = String(chars[..<closed])
            return first == "'" ? inner.replacingOccurrences(of: "''", with: "'") : inner
        }
        // Plain: a comment starts at a # after a space or a tab, as YAML reads it.
        var value = raw
        if let hash = value.range(of: #"[ \t]#"#, options: .regularExpression) { value = String(value[..<hash.lowerBound]) }
        value = value.trimmingCharacters(in: .whitespaces)
        if strict {
            if "-?:,%@`".contains(first), !(first == "-" && value.dropFirst().first?.isNumber == true) {
                throw Ambiguous(why: "a setting's value starts with a character YAML reads specially")
            }
            if value.contains(": ") || value.hasSuffix(":") || value.contains("\\") || value.contains("\"") || value.contains("'") {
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
            if try JavaProperties.value("server-ip", in: text) == "127.0.0.1",
               try JavaProperties.entries(text).filter({ $0.key == "server-ip" }).count == 1 { return }
            try FileOps.writeAtomic(try JavaProperties.pinned(text, key: "server-ip", value: "127.0.0.1"), to: file)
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
        let stopped = "so the test copy was stopped before it started."
        guard resolvesInside(file, root: root) else {
            throw AppError("\(file.lastPathComponent) in the test copy leads outside the copy, \(stopped)")
        }
        guard FileOps.exists(file) else { return }
        guard let text = try? String(contentsOf: file, encoding: .utf8) else {
            throw AppError("\(file.lastPathComponent) in the test copy couldn't be read, so GilaMonster can't tell where Paper would take plugin updates from or keep worlds, \(stopped)")
        }
        let parsed: BukkitSettings.Parsed
        do {
            parsed = try BukkitSettings.parse(text)
        } catch let e as BukkitSettings.Ambiguous {
            throw AppError("\(file.lastPathComponent) in the test copy can't be checked, because \(e.why), so GilaMonster can't be sure where Paper would take plugin updates from or keep worlds, \(stopped)")
        }
        let container = parsed.entries.first { $0.key == "world-container" }?.value
        if let container, !staysInside(container, base: root, root: root) {
            throw AppError("The test copy's world folder is set to \"\(container)\", outside the copy, where it could change the real server's worlds, \(stopped)")
        }
        let out = BukkitSettings.pinned(parsed, worldContainer: container)
        if out != text {
            do { try FileOps.writeAtomic(out, to: file) } catch {
                throw AppError("\(file.lastPathComponent) in the test copy couldn't be rewritten to keep plugin updates and worlds inside it, \(stopped) \(Self.sentence(error.localizedDescription))")
            }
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
