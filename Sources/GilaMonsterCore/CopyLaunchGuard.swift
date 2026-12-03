import Foundation

/// What a copy of a server may be started with (K1009). A server's own start command can name another plugins folder,
/// an extra plugin jar, a world or settings folder somewhere else on the Mac, or the real server's port, and a copy
/// that kept them would load plugins the copy checks never looked at, write the real server's worlds, or listen where
/// players can reach it. So a copy keeps only the options GilaMonster knows are safe there, with values that stay
/// inside the copy's own folder. Anything else is left out of the copy, and named.
///
/// It reads an allow-list on purpose. Paper also accepts shortened long options (`--plug` for `--plugins`), and an
/// option GilaMonster doesn't know could point anywhere, so an unknown one is left out rather than guessed at.
public enum CopyLaunchGuard {
    /// One argument left out of a copy's start command, as it was written, with the reason.
    public struct Removed: Equatable, Sendable {
        public var text: String
        public var reason: String
    }

    enum Value: Equatable {
        /// Takes no value.
        case none
        case number
        /// Free text that names nothing on disk or on the network, such as a date format.
        case text
        /// A file or folder that must stay inside the copy.
        case insidePath
        /// Never allowed in a copy, for this reason.
        case refused(String)
    }

    static let plugins = "it loads plugins from outside the copy's plugins folder, which the copy checks never look at"
    static let config = "it makes the server read a different settings file from the one GilaMonster gave the copy its own port in"
    static let port = "the copy gets its own port, and this could put it on the real server's"
    static let host = "it sets the address the copy listens on, which could be one players can reach"

    /// Paper's own options (CraftBukkit's list, with Paper's and the vanilla server's additions). Short ones are one
    /// letter and case matters, as Paper reads them.
    static let serverOptions: [String: Value] = [
        "c": .refused(config), "config": .refused(config),
        "P": .refused(plugins), "plugins": .refused(plugins),
        "add-plugin": .refused(plugins), "add-extra-plugin-jar": .refused(plugins),
        "h": .refused(host), "host": .refused(host), "server-ip": .refused(host),
        "p": .refused(port), "port": .refused(port), "server-port": .refused(port),
        "W": .insidePath, "world-dir": .insidePath, "universe": .insidePath, "world-container": .insidePath,
        "w": .insidePath, "world": .insidePath, "level-name": .insidePath,
        "b": .insidePath, "bukkit-settings": .insidePath,
        "C": .insidePath, "commands-settings": .insidePath,
        "S": .insidePath, "spigot-settings": .insidePath,
        "paper": .insidePath, "paper-settings": .insidePath, "paper-dir": .insidePath, "paper-settings-directory": .insidePath,
        "purpur": .insidePath, "purpur-settings": .insidePath, "pufferfish": .insidePath, "pufferfish-settings": .insidePath,
        "log-pattern": .insidePath,
        "o": .text, "online-mode": .text, "d": .text, "date-format": .text, "server-name": .text, "log-append": .text,
        "s": .number, "size": .number, "max-players": .number, "log-limit": .number, "log-count": .number,
        "?": .none, "help": .none, "v": .none, "version": .none, "nojline": .none, "noconsole": .none,
        "log-strip-color": .none, "demo": .none, "initSettings": .none, "nogui": .none, "forceUpgrade": .none,
        "eraseCache": .none, "recreateRegionFiles": .none, "safeMode": .none, "bonusChest": .none,
    ]

    /// The server arguments a copy keeps, and the ones left out.
    public static func server(_ args: [String], root: URL) -> (kept: [String], removed: [Removed]) {
        var kept: [String] = [], removed: [Removed] = []
        var i = 0
        while i < args.count {
            let arg = args[i]
            i += 1
            if arg == "nogui" { kept.append(arg); continue }
            if arg == "--" {
                let rest = [arg] + args[i...]
                removed.append(Removed(text: join(rest), reason: "what follows -- is passed on without GilaMonster reading it"))
                break
            }
            guard arg.hasPrefix("-"), arg.count > 1 else {
                removed.append(Removed(text: arg, reason: "it isn't an option GilaMonster knows, so it could point the copy anywhere"))
                continue
            }
            let name: String, inline: String?
            if arg.hasPrefix("--") {
                let body = String(arg.dropFirst(2))
                if let eq = body.firstIndex(of: "=") {
                    name = String(body[..<eq]); inline = String(body[body.index(after: eq)...])
                } else {
                    name = body; inline = nil
                }
            } else {
                let body = arg.dropFirst()
                name = String(body.prefix(1))
                let rest = body.dropFirst()
                inline = rest.isEmpty ? nil : String(rest.hasPrefix("=") ? rest.dropFirst() : rest)
            }
            guard let kind = serverOptions[name] else {
                // Unknown: whatever follows it that isn't an option may be its value, so that goes too.
                var text = [arg]
                if inline == nil, i < args.count, !args[i].hasPrefix("-"), args[i] != "nogui" { text.append(args[i]); i += 1 }
                removed.append(Removed(text: join(text), reason: "it isn't an option GilaMonster knows, so it could point the copy anywhere"))
                continue
            }
            if kind == .none {
                if inline == nil { kept.append(arg) } else {
                    removed.append(Removed(text: arg, reason: "it isn't an option GilaMonster knows, so it could point the copy anywhere"))
                }
                continue
            }
            // The value is joined to the option or is the next argument, as Paper reads it.
            var text = [arg]
            var value = inline
            if value == nil, i < args.count { value = args[i]; text.append(args[i]); i += 1 }
            switch kind {
            case .refused(let reason):
                removed.append(Removed(text: join(text), reason: reason))
            case .number where value.map({ Int($0) == nil }) ?? false:
                removed.append(Removed(text: join(text), reason: "its value isn't a number"))
            case .insidePath where value.map({ !staysInside($0, root: root) }) ?? false:
                removed.append(Removed(text: join(text), reason: "it points outside the copy's own folder"))
            default:
                kept += text
            }
        }
        return (kept, removed)
    }

    // MARK: Java's own options

    /// Java options that take the next argument as their value and are safe in a copy.
    static let jvmKeptWithValue: Set<String> = ["--add-opens", "--add-exports", "--add-reads", "--add-modules", "--enable-native-access", "--limit-modules"]
    /// Java options that take the next argument as their value and are never allowed in a copy.
    static let jvmRefusedWithValue: [String: String] = [
        "-cp": "it adds code from elsewhere", "-classpath": "it adds code from elsewhere", "--class-path": "it adds code from elsewhere",
        "-p": "it adds code from elsewhere", "--module-path": "it adds code from elsewhere", "--upgrade-module-path": "it adds code from elsewhere",
        "--patch-module": "it adds code from elsewhere",
        "-jar": "it would start a different jar from the copy's server", "-m": "it would start something other than the copy's server",
        "--module": "it would start something other than the copy's server",
    ]
    /// Java options never allowed in a copy, by how they start.
    static let jvmRefusedPrefixes: [(String, String)] = [
        ("-javaagent", "a Java agent runs code the copy checks never look at"),
        ("-agentlib", "a native agent can run code or open a debugging port"),
        ("-agentpath", "a native agent can run code or open a debugging port"),
        ("-Xrunjdwp", "it opens a debugging port"),
        ("-Xbootclasspath", "it adds code from elsewhere"),
        ("-XX:Flags=", "it reads more options from a file GilaMonster doesn't check"),
        ("-XX:VMOptionsFile=", "it reads more options from a file GilaMonster doesn't check"),
        ("--class-path=", "it adds code from elsewhere"), ("--module-path=", "it adds code from elsewhere"),
        ("--upgrade-module-path=", "it adds code from elsewhere"), ("--patch-module=", "it adds code from elsewhere"),
        ("--module=", "it would start something other than the copy's server"),
        ("-splash:", "it reads a file from elsewhere"),
    ]
    /// System properties known to be safe whatever their name suggests. Lower case.
    static let safeProperties: Set<String> = [
        "file.encoding", "sun.jnu.encoding", "stdout.encoding", "stderr.encoding", "using.aikars.flags", "aikars.new.flags",
        "log4j2.formatmsgnolookups", "log4j.formatmsgnolookups", "com.mojang.eula.agree", "ireallyknowwhatiamdoingiswear",
        "paper.disablechannellimit", "java.awt.headless", "terminal.jline", "terminal.ansi", "jline.terminal",
        "user.language", "user.country", "user.timezone",
    ]
    /// Aikar's flags mark themselves with a web address that nothing reads.
    static let markerProperties: Set<String> = ["using.aikars.flags", "aikars.new.flags"]
    /// A property whose name has one of these could move a file, a folder, a port or a connection. Lower case.
    static let riskyPropertyWords = [
        "port", "host", "addr", "jmx", "rmi", "proxy", "url", "uri", "dsn", "endpoint", "remote", "socket", "bind", "debug",
        "dir", "path", "file", "folder", "home", "config", "log4j", "logging", "logback", "plugin", "world", "universe",
        "database", "jdbc", "agent", "classpath", "library", "loader", "server",
    ]

    /// The Java arguments a copy keeps, and the ones left out.
    public static func jvm(_ args: [String], root: URL) -> (kept: [String], removed: [Removed]) {
        var kept: [String] = [], removed: [Removed] = []
        var i = 0
        while i < args.count {
            let arg = args[i]
            i += 1
            if arg.hasPrefix("@") {
                removed.append(Removed(text: arg, reason: "it reads more options from a file GilaMonster doesn't check"))
                continue
            }
            guard arg.hasPrefix("-"), arg.count > 1 else {
                removed.append(Removed(text: arg, reason: "Java would read it as the program to run"))
                continue
            }
            if let reason = jvmRefusedWithValue[arg] {
                var text = [arg]
                if i < args.count { text.append(args[i]); i += 1 }
                removed.append(Removed(text: join(text), reason: reason))
                continue
            }
            if jvmKeptWithValue.contains(arg) {
                kept.append(arg)
                if i < args.count { kept.append(args[i]); i += 1 }
                continue
            }
            if let (_, reason) = jvmRefusedPrefixes.first(where: { arg.hasPrefix($0.0) }) {
                removed.append(Removed(text: arg, reason: reason))
                continue
            }
            if arg.hasPrefix("-D") {
                let body = String(arg.dropFirst(2))
                let name = String(body.prefix { $0 != "=" }).lowercased()
                let value = body.contains("=") ? String(body[body.index(after: body.firstIndex(of: "=")!)...]) : ""
                if !safeProperties.contains(name), riskyPropertyWords.contains(where: { name.contains($0) }) {
                    removed.append(Removed(text: arg, reason: "a setting by that name could move a file, a folder, a port or a connection"))
                } else if !markerProperties.contains(name), let why = outsideReason(value) {
                    removed.append(Removed(text: arg, reason: why))
                } else {
                    kept.append(arg)
                }
                continue
            }
            if arg.hasPrefix("--"), !arg.contains("="), i < args.count, !args[i].hasPrefix("-") {
                // An option GilaMonster doesn't know, followed by what may be its value: both go.
                removed.append(Removed(text: join([arg, args[i]]), reason: "it isn't an option GilaMonster knows, so it could point the copy anywhere"))
                i += 1
                continue
            }
            // -X, -XX and the rest: a file they write must stay inside the copy.
            if let why = outsideReason(arg, embedded: true) {
                removed.append(Removed(text: arg, reason: why))
            } else {
                kept.append(arg)
            }
        }
        return (kept, removed)
    }

    /// Why a value reaches outside the copy, or nil. `embedded` reads a path anywhere in an option such as
    /// `-Xlog:gc:file=/somewhere/gc.log`.
    static func outsideReason(_ value: String, embedded: Bool = false) -> String? {
        let lower = value.lowercased()
        if lower.contains("://") || lower.hasPrefix("file:") || lower.contains("=file:") {
            return "it names a web address or a file by address, which the copy shouldn't reach"
        }
        let parts = lower.split(whereSeparator: { "/\\".contains($0) }).map(String.init)
        if parts.contains(where: { $0 == ".." || $0.hasSuffix("=..") || $0.hasSuffix(":..") }) { return "it points outside the copy's own folder" }
        if lower.hasPrefix("/") || lower.hasPrefix("~") { return "it points outside the copy's own folder" }
        if embedded, ["=/", ":/", "=~", ":~", ",/", ",~"].contains(where: { lower.contains($0) }) { return "it points outside the copy's own folder" }
        return nil
    }

    /// True when a relative path stays inside `root`, following any links that already exist on the way.
    static func staysInside(_ path: String, root: URL) -> Bool {
        if path.isEmpty || path.hasPrefix("/") || path.hasPrefix("~") || path.contains("\\") { return false }
        if path.split(separator: "/").contains("..") { return false }
        let base = root.standardizedFileURL.resolvingSymlinksInPath().path
        let target = root.appendingPathComponent(path).standardizedFileURL.resolvingSymlinksInPath().path
        return target == base || target.hasPrefix(base + "/")
    }

    static func join(_ args: [String]) -> String { args.map(ArgumentString.quote).joined(separator: " ") }

    /// A copy's launch settings with anything unsafe left out, and what was left out (server arguments first).
    public static func clean(_ launch: LaunchConfig, root: URL) -> (launch: LaunchConfig, removed: [Removed]) {
        var out = launch
        let s = server(ArgumentString.split(launch.serverArgs), root: root)
        let j = jvm(ArgumentString.split(launch.extraJVMArgs), root: root)
        if !s.removed.isEmpty { out.serverArgs = s.kept.map(ArgumentString.quote).joined(separator: " ") }
        if !j.removed.isEmpty { out.extraJVMArgs = j.kept.map(ArgumentString.quote).joined(separator: " ") }
        return (out, s.removed + j.removed)
    }

    /// The bukkit settings file a copy reads: `bukkit.yml`, or the one its arguments name inside the copy.
    static func bukkitSettings(_ launch: LaunchConfig?, root: URL) -> URL {
        let args = ArgumentString.split(launch?.serverArgs ?? "")
        var found: String?
        for (index, arg) in args.enumerated() {
            if arg == "-b" || arg == "--bukkit-settings", index + 1 < args.count { found = args[index + 1] }
            else if arg.hasPrefix("--bukkit-settings=") { found = String(arg.dropFirst("--bukkit-settings=".count)) }
            else if arg.hasPrefix("-b"), arg.count > 2 { found = String(arg.dropFirst(2).drop { $0 == "=" }) }
        }
        if let found, staysInside(found, root: root) { return root.appendingPathComponent(found) }
        return root.appendingPathComponent("bukkit.yml")
    }
}
