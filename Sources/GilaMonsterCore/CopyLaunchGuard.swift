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
        let r = parseServer(args, root: root)
        return (r.kept, r.removed)
    }

    /// As `server(_:root:)`, with each kept option's name (without dashes) and value as it was read, so later checks
    /// use the same reading (K1009 third review).
    static func parseServer(_ args: [String], root: URL) -> (kept: [String], removed: [Removed], options: [(name: String, value: String?)]) {
        var kept: [String] = [], removed: [Removed] = [], options: [(name: String, value: String?)] = []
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
                // One dash and more than one letter (`-world-dir=/x`, `-p25565`, `-W=../x`): Paper's option reader can
                // take `-key=value` as a long option when the key is a known name or the start of one, so this could
                // be any option at all. Only a known short option with its value as the next argument is read (K1009
                // re-review).
                let body = arg.dropFirst()
                guard body.count == 1 else {
                    // Without `=`, whatever follows that isn't an option may be its value, so that goes too.
                    var text = [arg]
                    if !arg.contains("="), i < args.count, !args[i].hasPrefix("-"), args[i] != "nogui" { text.append(args[i]); i += 1 }
                    removed.append(Removed(text: join(text), reason: "with one dash and more than one letter, Paper may read it as any of its long options, so it could point the copy anywhere"))
                    continue
                }
                name = String(body)
                inline = nil
            }
            guard let kind = serverOptions[name] else {
                // Unknown: whatever follows it that isn't an option may be its value, so that goes too.
                var text = [arg]
                if inline == nil, i < args.count, !args[i].hasPrefix("-"), args[i] != "nogui" { text.append(args[i]); i += 1 }
                removed.append(Removed(text: join(text), reason: "it isn't an option GilaMonster knows, so it could point the copy anywhere"))
                continue
            }
            if kind == .none {
                if inline == nil { kept.append(arg); options.append((name, nil)) } else {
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
            case _ where value?.hasPrefix("@") == true:
                // Kept off for the same reason as in Java's options, though Paper itself doesn't read option files
                // (K1009 fourth review).
                removed.append(Removed(text: join(text), reason: argfileReason))
            case .insidePath where name == "log-pattern" && value.map({ $0.lowercased().contains("%h") || $0.lowercased().contains("%t") }) == true:
                // Java's log file pattern reads %h as the home folder and %t as the temporary folder.
                removed.append(Removed(text: join(text), reason: "it names the home or temporary folder, outside the copy"))
            case _ where inline == nil && value?.hasPrefix("-") == true:
                // `--server-name -W`: Paper may read the -W as the value or as an option of its own, so it goes (K1009
                // third review).
                removed.append(Removed(text: join(text), reason: "its value looks like another option, so GilaMonster can't be sure how Paper reads it"))
            case .number where value.map({ Int($0) == nil }) ?? false:
                removed.append(Removed(text: join(text), reason: "its value isn't a number"))
            case .insidePath where value.map({ !staysInside($0, root: root) }) ?? false:
                removed.append(Removed(text: join(text), reason: "it points outside the copy's own folder"))
            default:
                kept += text
                options.append((name, value))
            }
        }
        return (kept, removed, options)
    }

    // MARK: Java's own options

    /// Java options that take the next argument as their value and are safe in a copy.
    static let jvmKeptWithValue: Set<String> = ["--add-opens", "--add-exports", "--add-reads", "--add-modules", "--enable-native-access"]
    /// Java options that take the next argument as their value and are never allowed in a copy. Their value goes too.
    static let jvmRefusedWithValue: [String: String] = [
        "-cp": "it adds code from elsewhere", "-classpath": "it adds code from elsewhere", "--class-path": "it adds code from elsewhere",
        "-p": "it adds code from elsewhere", "--module-path": "it adds code from elsewhere", "--upgrade-module-path": "it adds code from elsewhere",
        "--patch-module": "it adds code from elsewhere", "--limit-modules": "it changes which code Java loads",
        "-jar": "it would start a different jar from the copy's server", "-m": "it would start something other than the copy's server",
        "--module": "it would start something other than the copy's server",
    ]
    /// Java options that take no value and are safe in a copy.
    static let jvmKeptPlain: Set<String> = ["-server", "--enable-preview", "-Xshare:auto", "-Xshare:off"]
    /// `-XX:+Name` and `-XX:-Name` switches known to be safe in a copy: garbage collection, memory and compiler
    /// tuning, as in Aikar's flags and the common ZGC and Shenandoah setups. None of them names a file or a command.
    static let jvmSwitches: Set<String> = [
        "UseG1GC", "UseZGC", "ZGenerational", "UseShenandoahGC", "UseParallelGC", "UseSerialGC", "ParallelRefProcEnabled",
        "UnlockExperimentalVMOptions", "UnlockDiagnosticVMOptions", "DisableExplicitGC", "AlwaysPreTouch", "PerfDisableSharedMem",
        "UsePerfData", "UseStringDeduplication", "UseCompactObjectHeaders", "UseLargePages", "UseTransparentHugePages", "UseNUMA",
        "OptimizeStringConcat", "UseFastUnorderedTimeStamps", "UseCriticalJavaThreadPriority", "UseCompressedOops",
        "UseCompressedClassPointers", "AlwaysActAsServerClassMachine", "ExitOnOutOfMemoryError", "UseVectorCmov", "UseFMA",
        "UseAES", "UseAESIntrinsics", "EliminateLocks", "UseLoopPredicate", "RangeCheckElimination", "SegmentedCodeCache",
        "UseCountedLoopSafepoints", "UseThreadPriorities", "UseAdaptiveSizePolicy", "G1UseAdaptiveIHOP", "ZUncommit",
        "ShenandoahUncommit", "UseDynamicNumberOfGCThreads", "UseCodeCacheFlushing", "TieredCompilation",
    ]
    /// `-XX:Name=value` settings known to be safe in a copy, when the value is a number, a size such as `8M`, or a
    /// percentage. None of them names a file or a command.
    static let jvmNumbers: Set<String> = [
        "MaxGCPauseMillis", "G1NewSizePercent", "G1MaxNewSizePercent", "G1HeapRegionSize", "G1ReservePercent",
        "G1HeapWastePercent", "G1MixedGCCountTarget", "InitiatingHeapOccupancyPercent", "G1MixedGCLiveThresholdPercent",
        "G1RSetUpdatingPauseTimePercent", "G1ConcRefinementThreads", "G1PeriodicGCInterval", "SurvivorRatio",
        "TargetSurvivorRatio", "MaxTenuringThreshold", "MaxMetaspaceSize", "MetaspaceSize", "ReservedCodeCacheSize",
        "ParallelGCThreads", "ConcGCThreads", "ActiveProcessorCount", "SoftMaxHeapSize", "LargePageSizeInBytes",
        "MaxRAMPercentage", "InitialRAMPercentage", "MinRAMPercentage", "MaxDirectMemorySize", "NewSize", "MaxNewSize",
        "NewRatio", "ThreadStackSize", "MaxInlineLevel", "FreqInlineSize", "InlineSmallCode", "CICompilerCount",
        "AutoBoxCacheMax", "GCTimeRatio", "MaxHeapFreeRatio", "MinHeapFreeRatio", "ZUncommitDelay", "ZCollectionInterval",
        "ZAllocationSpikeTolerance", "UseAVX", "NonNMethodCodeHeapSize", "ProfiledCodeHeapSize", "NonProfiledCodeHeapSize",
    ]
    /// System properties a copy may set, in lower case: text encodings, the terminal, the language, the EULA and
    /// Aikar's markers. None of them names a file, a folder, a port or a connection.
    static let safeProperties: Set<String> = [
        "file.encoding", "sun.jnu.encoding", "stdout.encoding", "stderr.encoding", "using.aikars.flags", "aikars.new.flags",
        "log4j2.formatmsgnolookups", "log4j.formatmsgnolookups", "com.mojang.eula.agree", "ireallyknowwhatiamdoingiswear",
        "paper.disablechannellimit", "java.awt.headless", "terminal.jline", "terminal.ansi", "jline.terminal",
        "user.language", "user.country", "user.timezone",
    ]
    /// Aikar's flags mark themselves with a web address that nothing reads.
    static let markerProperties: Set<String> = ["using.aikars.flags", "aikars.new.flags"]
    static let argfileReason = "it reads more options from a file GilaMonster doesn't check"
    static let javaUnknown = "it isn't a Java option GilaMonster knows is safe in a copy, so it could run code or reach outside"

    private static func isSize(_ value: Substring) -> Bool {
        guard let first = value.first, first.isASCII, first.isNumber else { return false }
        var body = value
        if let last = body.last, "kKmMgGtT%".contains(last) { body = body.dropLast() }
        let parts = body.split(separator: ".", omittingEmptySubsequences: false)
        return parts.count <= 2 && parts.allSatisfy { !$0.isEmpty && $0.allSatisfy { $0.isASCII && $0.isNumber } }
    }

    /// The Java arguments a copy keeps, and the ones left out. It's an allow-list: heap sizes, the `-XX` switches and
    /// numbers named above, the system properties named above with a value that stays inside the copy, the module
    /// options named above, and `-Xlog` writing inside the copy. Everything else is left out (K1009 re-review).
    public static func jvm(_ args: [String], root: URL) -> (kept: [String], removed: [Removed]) {
        var kept: [String] = [], removed: [Removed] = []
        var i = 0
        while i < args.count {
            let arg = args[i]
            i += 1
            if arg.hasPrefix("@") {
                removed.append(Removed(text: arg, reason: argfileReason))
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
            // Java reads an argument starting with @ as a file of more options, wherever it is, so a value like that
            // goes with its option (K1009 fourth review).
            if jvmKeptWithValue.contains(arg), i < args.count, !args[i].hasPrefix("-") {
                if args[i].hasPrefix("@") {
                    removed.append(Removed(text: join([arg, args[i]]), reason: argfileReason))
                } else {
                    kept += [arg, args[i]]
                }
                i += 1
                continue
            }
            if let eq = arg.firstIndex(of: "="), jvmKeptWithValue.contains(String(arg[..<eq])) {
                if arg[arg.index(after: eq)...].hasPrefix("@") { removed.append(Removed(text: arg, reason: argfileReason)) } else { kept.append(arg) }
                continue
            }
            if jvmKeptPlain.contains(arg) { kept.append(arg); continue }
            if ["-Xms", "-Xmx", "-Xss", "-Xmn"].contains(where: { arg.hasPrefix($0) && isSize(arg.dropFirst($0.count)) }) {
                kept.append(arg)
                continue
            }
            if arg.hasPrefix("-XX:") {
                let body = arg.dropFirst(4)
                if let sign = body.first, sign == "+" || sign == "-", jvmSwitches.contains(String(body.dropFirst())) { kept.append(arg); continue }
                if let eq = body.firstIndex(of: "="), jvmNumbers.contains(String(body[..<eq])), isSize(body[body.index(after: eq)...]) {
                    kept.append(arg)
                    continue
                }
                removed.append(Removed(text: arg, reason: javaUnknown))
                continue
            }
            if arg.hasPrefix("-D") {
                let body = String(arg.dropFirst(2))
                let name = String(body.prefix { $0 != "=" }).lowercased()
                let value = body.contains("=") ? String(body[body.index(after: body.firstIndex(of: "=")!)...]) : ""
                if !safeProperties.contains(name) {
                    removed.append(Removed(text: arg, reason: "it sets a system property GilaMonster doesn't know is safe in a copy, and one could move a file, a folder, a port or a connection"))
                } else if !markerProperties.contains(name), let why = outsideReason(value) {
                    removed.append(Removed(text: arg, reason: why))
                } else if !markerProperties.contains(name), value.contains("/"), !staysInside(value, root: root) {
                    removed.append(Removed(text: arg, reason: "it points outside the copy's own folder"))
                } else {
                    kept.append(arg)
                }
                continue
            }
            if arg.hasPrefix("-Xlog:") || arg == "-Xlog" {
                // A log file must stay inside the copy. Java reads a file name in double quotes with anything in it,
                // including colons, so a quote refuses it outright (K1009 third review).
                if arg.contains("\"") {
                    removed.append(Removed(text: arg, reason: "it names a log file in quotes, which GilaMonster can't check stays inside the copy"))
                } else if let why = outsideReason(arg, embedded: true) {
                    removed.append(Removed(text: arg, reason: why))
                } else if let file = xlogFile(arg), !staysInside(file, root: root) {
                    removed.append(Removed(text: arg, reason: "it points outside the copy's own folder"))
                } else {
                    kept.append(arg)
                }
                continue
            }
            if arg.hasPrefix("--"), !arg.contains("="), i < args.count, !args[i].hasPrefix("-") {
                // An option GilaMonster doesn't know, followed by what may be its value: both go.
                removed.append(Removed(text: join([arg, args[i]]), reason: javaUnknown))
                i += 1
                continue
            }
            removed.append(Removed(text: arg, reason: javaUnknown))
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

    /// True when a relative path stays inside `root`, following each link on the way, one part at a time.
    static func staysInside(_ path: String, root: URL) -> Bool {
        ServerController.staysInside(path, base: root, root: root)
    }

    /// The file an `-Xlog` option writes to, or nil for the console. The output is its second colon-separated part:
    /// `file=name`, or a name that isn't `stdout` or `stderr`. Only for options without quotes.
    static func xlogFile(_ arg: String) -> String? {
        let parts = arg.split(separator: ":", omittingEmptySubsequences: false).map(String.init)
        guard parts.count > 2 else { return nil }
        let output = parts[2]
        if output.isEmpty || output == "stdout" || output == "stderr" { return nil }
        return output.hasPrefix("file=") ? String(output.dropFirst(5)) : output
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

    /// The value a copy's arguments give one of `names` (long or one-letter, without dashes), the last one winning,
    /// or nil. It uses the start command's own reading, so an option's value is never also read as an option (K1009
    /// third review).
    static func optionValue(_ names: Set<String>, in launch: LaunchConfig?, root: URL) -> String? {
        parseServer(ArgumentString.split(launch?.serverArgs ?? ""), root: root).options.last { names.contains($0.name) }?.value
    }

    /// The spigot settings file a copy reads: `spigot.yml`, or the one its arguments name inside the copy (K1009
    /// fourth review).
    static func spigotSettings(_ launch: LaunchConfig?, root: URL) -> URL {
        if let found = optionValue(["S", "spigot-settings"], in: launch, root: root), staysInside(found, root: root) { return root.appendingPathComponent(found) }
        return root.appendingPathComponent("spigot.yml")
    }

    /// The bukkit settings file a copy reads: `bukkit.yml`, or the one its arguments name inside the copy.
    static func bukkitSettings(_ launch: LaunchConfig?, root: URL) -> URL {
        if let found = optionValue(["b", "bukkit-settings"], in: launch, root: root), staysInside(found, root: root) { return root.appendingPathComponent(found) }
        return root.appendingPathComponent("bukkit.yml")
    }
}
