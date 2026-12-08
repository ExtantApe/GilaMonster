import Foundation

/// A plugin that was in the plugins folder before waiting changes were applied, and is now only in the plugin archive
/// (K1006): its jar was archived to make room for an update or a restore, and couldn't be put back.
public struct StrandedPlugin: Codable, Equatable, Sendable {
    /// The plugin's name in lower case, as `InstalledPlugin.key`.
    public var key: String
    public var name: String
    /// The file name it had in the plugins folder.
    public var fileName: String
    /// Its file name in the plugin archive.
    public var archivedAs: String

    public init(key: String, name: String, fileName: String, archivedAs: String) {
        self.key = key; self.name = name; self.fileName = fileName; self.archivedAs = archivedAs
    }
}

/// Start says no while a plugin that was there before an apply sits only in the archive (K1006, from the K1003
/// review). Without this, a failed put-back left the server starting without that plugin, which for a protection or
/// permissions plugin means a world running unguarded. The list is kept in `.gilamonster`, so a second Start, or
/// a Start after a relaunch, still says no.
public enum PluginArchiveGuard {
    public static func file(_ paths: ServerPaths) -> URL { paths.meta.appendingPathComponent("stranded-plugins.json") }

    /// The archive's file names, switched-off jars (`.jar.disabled`) included, so a switched-off plugin archived by
    /// an update can be seen and restored like any other.
    public static func archived(_ paths: ServerPaths) -> [String] {
        FileOps.children(paths.pluginArchive).map(\.lastPathComponent).filter {
            let n = $0.lowercased()
            return n.hasSuffix(".jar") || n.hasSuffix(".jar.disabled")
        }.sorted()
    }

    /// Plugins in `before` that no jar in `after` answers to, left out when removed on purpose, and found in the
    /// archive by their bytes. A plugin whose bytes weren't read before is matched by its archived name instead
    /// (the name it had, or that name with a number), so a jar that can't be told apart still counts.
    public static func stranded(before: [InstalledPlugin], after: [InstalledPlugin], removedOnPurpose: Set<String>,
                                archive: [(name: String, sha1: String?)]) -> [StrandedPlugin] {
        let present = Set(after.map(\.key))
        var out: [StrandedPlugin] = []
        for plugin in before where !present.contains(plugin.key) && !removedOnPurpose.contains(plugin.fileName) {
            if out.contains(where: { $0.key == plugin.key }) { continue }
            let found: String?
            if let sha = plugin.digests?.sha1 {
                found = archive.first { $0.sha1 == sha }?.name
            } else {
                found = archive.first { sameArchivedName($0.name, plugin.fileName) }?.name
            }
            guard let found else { continue }
            out.append(StrandedPlugin(key: plugin.key, name: plugin.name, fileName: plugin.fileName, archivedAs: found))
        }
        return out
    }

    /// Whether `archived` is `original` as `FileOps.freeName` would have stored it: the same name, or the same with
    /// " (n)" before its extension.
    static func sameArchivedName(_ archived: String, _ original: String) -> Bool {
        let a = archived.lowercased(), o = original.lowercased()
        if a == o { return true }
        let compound = ".jar.disabled"
        let ext = o.hasSuffix(compound) ? compound : ((o as NSString).pathExtension.isEmpty ? "" : "." + (o as NSString).pathExtension)
        let base = String(o.dropLast(ext.count))
        guard a.hasPrefix(base + " ("), a.hasSuffix(")" + ext) else { return false }
        let number = a.dropFirst(base.count + 2).dropLast(ext.count + 1)
        return !number.isEmpty && number.allSatisfy(\.isNumber)
    }

    /// The entries that still stand: no jar in the plugins folder answers to the plugin, and its archived jar is still
    /// in the archive. An entry ends when the plugin is back (restored or reinstalled), or when its archived jar has
    /// been taken out of the archive by hand, which is the owner choosing to go without it.
    public static func outstanding(_ saved: [StrandedPlugin], plugins: [InstalledPlugin], archive: [String]) -> [StrandedPlugin] {
        let present = Set(plugins.map(\.key)), kept = Set(archive)
        return saved.filter { !present.contains($0.key) && kept.contains($0.archivedAs) }
    }

    /// Adds `new` to `saved`, one entry per plugin, the newest winning.
    public static func merged(_ saved: [StrandedPlugin], _ new: [StrandedPlugin]) -> [StrandedPlugin] {
        saved.filter { old in !new.contains { $0.key == old.key } } + new
    }

    public static func load(_ paths: ServerPaths) -> [StrandedPlugin] {
        guard let data = try? Data(contentsOf: file(paths)) else { return [] }
        return (try? JSONDecoder().decode([StrandedPlugin].self, from: data)) ?? []
    }

    /// Saves the list, or removes the file when nothing stands.
    public static func save(_ list: [StrandedPlugin], _ paths: ServerPaths) throws {
        if list.isEmpty {
            if FileOps.exists(file(paths)) { try FileManager.default.removeItem(at: file(paths)) }
        } else {
            try JSONStore.save(list, to: file(paths))
        }
    }

    /// A file that's there but can't be read could be hiding a stranded plugin, so it says no too.
    public static func unreadable(_ paths: ServerPaths) -> Bool {
        guard let data = try? Data(contentsOf: file(paths)) else { return FileOps.exists(file(paths)) }
        return (try? JSONDecoder().decode([StrandedPlugin].self, from: data)) == nil
    }

    /// What Start shows while any entry stands.
    public static func blocker(_ list: [StrandedPlugin]) -> Blocker? {
        guard !list.isEmpty else { return nil }
        let names = list.map(\.name)
        let title = list.count == 1 ? "\(names[0]) is only in the plugin archive" : "\(list.count) plugins are only in the plugin archive"
        let lines = list.map { "\($0.name) was \($0.fileName) in the plugins folder and is kept in the plugin archive as \($0.archivedAs)." }
        let detail = lines.joined(separator: " ")
            + " A change moved \(list.count == 1 ? "it" : "them") there and \(list.count == 1 ? "it" : "they") couldn't go back, so the server would start without \(list.count == 1 ? "it" : "them")."
            + " Restore \(list.count == 1 ? "it" : "each one") with Restore Archived Jar on the Plugins page, then start again. To go without a plugin, restore it and then remove it."
        return Blocker(kind: .other, title: title, detail: detail)
    }

    /// The log line when an apply leaves plugins only in the archive.
    public static func logLine(_ list: [StrandedPlugin]) -> String {
        let each = list.map { "\($0.name) (kept as \($0.archivedAs))" }.joined(separator: ", ")
        return "Only in the plugin archive now: \(each). The server won't start until \(list.count == 1 ? "it's" : "they're") restored from the archive."
    }

    /// The log line when an update replaces a switched-off jar with one that's on (K1006): Paper loads every `.jar`,
    /// so the update turns the plugin on, and that's said rather than left to be found later.
    public static func turnsOnLine(name: String, replaces: String?, finalName: String) -> String? {
        guard let replaces, replaces.lowercased().hasSuffix(".jar.disabled"), finalName.lowercased().hasSuffix(".jar") else { return nil }
        return "\(name) was switched off (\(replaces)). Its update was installed as \(finalName), so it's on now. Switch it off on the Plugins page if it should stay off."
    }
}
