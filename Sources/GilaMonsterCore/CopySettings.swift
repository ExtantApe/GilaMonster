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

/// Reads one setting under `settings:` in bukkit.yml, failing closed (K1009 re-review). Only the plain block layout
/// Paper writes is read: a top-level `settings:` line, then indented `key: value` lines, with the key optionally in
/// quotes. Anything that could hide the setting from a simple reader (the key inside braces, an anchor, alias, tag or
/// merge key, a value spread over lines, the key twice, or `settings:` twice) throws, so the copy doesn't start on a
/// guess.
enum BukkitSettings {
    struct Ambiguous: Error { var why: String }

    static func value(of key: String, in text: String) throws -> String? {
        let lines = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n").split(separator: "\n", omittingEmptySubsequences: false)
        var section: String?
        var settingsSeen = 0
        var found: [String] = []
        for raw in lines {
            let line = String(raw)
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty || trimmed.hasPrefix("#") { continue }
            if trimmed == "---" || trimmed == "..." || trimmed.hasPrefix("%") { throw Ambiguous(why: "it has more than one YAML document or a directive") }
            if trimmed.contains("<<") || trimmed.range(of: #"(^|[\s:\[{,-])[&*!][^\s]"#, options: .regularExpression) != nil {
                throw Ambiguous(why: "it uses YAML anchors, aliases, tags or merge keys")
            }
            let indented = line.first == " " || line.first == "\t"
            let (lineKey, rest) = splitKey(trimmed)
            if !indented {
                section = lineKey
                if lineKey == "settings" {
                    settingsSeen += 1
                    if !rest.isEmpty { throw Ambiguous(why: "its settings section is written on one line") }
                }
            }
            guard line.contains(key) else { continue }
            guard indented, let lineKey, lineKey == key else {
                throw Ambiguous(why: "\(key) appears in a form GilaMonster doesn't read")
            }
            guard section == "settings" else { continue }
            found.append(rest)
        }
        if settingsSeen > 1 { throw Ambiguous(why: "it has more than one settings section") }
        guard found.count <= 1 else { throw Ambiguous(why: "it sets \(key) more than once") }
        guard var value = found.first else { return nil }
        if let hash = value.range(of: " #") { value = String(value[..<hash.lowerBound]) }
        value = value.trimmingCharacters(in: .whitespaces)
        if value.isEmpty || "{[|>".contains(value.first!) { throw Ambiguous(why: "its \(key) value is written in a form GilaMonster doesn't read") }
        if let q = value.first, q == "\"" || q == "'" {
            guard value.count >= 2, value.last == q, !value.dropFirst().dropLast().contains(q), !value.contains("\\") else {
                throw Ambiguous(why: "its \(key) value has quotes GilaMonster doesn't read")
            }
            value = String(value.dropFirst().dropLast())
        } else if value.contains("\"") || value.contains("'") {
            throw Ambiguous(why: "its \(key) value has quotes GilaMonster doesn't read")
        }
        return value
    }

    /// A line's key, without quotes, and what follows its colon. Nil key when the line isn't `key: value`.
    private static func splitKey(_ trimmed: String) -> (String?, String) {
        var body = Substring(trimmed)
        var key: String
        if let q = body.first, q == "\"" || q == "'" {
            body = body.dropFirst()
            guard let end = body.firstIndex(of: q) else { return (nil, "") }
            key = String(body[..<end])
            body = body[body.index(after: end)...]
            guard body.first == ":" else { return (nil, "") }
        } else {
            guard let colon = body.firstIndex(of: ":") else { return (nil, "") }
            key = String(body[..<colon]).trimmingCharacters(in: .whitespaces)
            body = body[colon...]
            if key.contains(" ") || key.contains("{") || key.contains("[") || key.hasPrefix("-") || key.hasPrefix("?") { return (nil, "") }
        }
        body = body.dropFirst()
        guard body.isEmpty || body.first == " " || body.first == "\t" else { return (nil, "") }
        return (key, String(body).trimmingCharacters(in: .whitespaces))
    }
}

extension ServerController {
    /// True when `path`, relative to `base`, stays inside `root` once links are followed. Absolute paths, `~`, `..`
    /// and backslashes never count as inside.
    static func staysInside(_ path: String, base: URL, root: URL) -> Bool {
        if path.isEmpty || path.hasPrefix("/") || path.hasPrefix("~") || path.contains("\\") { return false }
        if path.split(separator: "/").contains("..") { return false }
        return resolvesInside(base.appendingPathComponent(path), root: root)
    }

    /// True when `url` is `root` or inside it once links are followed.
    static func resolvesInside(_ url: URL, root: URL) -> Bool {
        let base = root.standardizedFileURL.resolvingSymlinksInPath().path
        let target = url.standardizedFileURL.resolvingSymlinksInPath().path
        return target == base || target.hasPrefix(base + "/")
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

    /// Why a copy's worlds would be outside its folder, or nil when they stay inside (K1009 re-review). The world
    /// folder is the start command's `--world-dir`, then `settings.world-container` in the bukkit settings, then the
    /// copy itself; the main world is the start command's `--world`, then `level-name` in server.properties, then
    /// `world`. Settings that can't be read count as outside.
    static func copyWorldsProblem(_ copyPaths: ServerPaths, launch: LaunchConfig?) -> String? {
        let root = copyPaths.root
        let stopped = "so the test copy was stopped before it started."
        var container = root
        let fromArgs = CopyLaunchGuard.optionValue(["W", "world-dir", "universe", "world-container"], in: launch)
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
        var level = CopyLaunchGuard.optionValue(["w", "world", "level-name"], in: launch)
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
        guard staysInside(name, base: container, root: root) else {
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
