import Foundation

/// A plugin that was in the plugins folder before waiting changes were applied, and isn't there now (K1006): its jar
/// was archived to make room for an update or a restore and couldn't be put back, or it went missing on the way.
public struct StrandedPlugin: Codable, Equatable, Sendable {
    /// The plugin's name in lower case, as `InstalledPlugin.key`.
    public var key: String
    public var name: String
    /// The file name it had in the plugins folder. One entry per file name.
    public var fileName: String
    /// Whether it was on (`.jar`) or switched off (`.jar.disabled`). A plugin that was on is only back when a jar
    /// that's on answers to it; a switched-off copy beside it doesn't count.
    public var enabled: Bool
    /// The archive copy named in the refusal, the one this apply put there when there's a choice. Nil when no copy
    /// was found.
    public var archivedAs: String?
    /// Every archive file with its bytes (or, when those couldn't be read, its name). The entry ends when none is
    /// left, which is the owner choosing to go without it. Empty when no copy was found: then only the plugin coming
    /// back ends it.
    public var copies: [String]

    public init(key: String, name: String, fileName: String, enabled: Bool, archivedAs: String?, copies: [String]) {
        self.key = key; self.name = name; self.fileName = fileName; self.enabled = enabled
        self.archivedAs = archivedAs; self.copies = copies
    }

    var id: String { fileName.lowercased() }
}

/// Start says no while a plugin that was there before an apply isn't there now (K1006, from the K1003 review).
/// Without this, a failed put-back left the server starting without that plugin, which for a protection or
/// permissions plugin means a world running unguarded. The list is kept in `.gilamonster`, so a second Start, or a
/// Start after a relaunch, still says no.
///
/// Test copies and backups leave `.gilamonster` out, so a copy carries neither this list nor the archive. A copy is
/// made from the plugins folder as it is, so a copy of a server with a plugin left in the archive runs without that
/// plugin too. Restore it on the server before making a copy.
public enum PluginArchiveGuard {
    public static func file(_ paths: ServerPaths) -> URL { paths.meta.appendingPathComponent("stranded-plugins.json") }

    /// The archive's file names, switched-off jars (`.jar.disabled`) included, so a switched-off plugin archived by
    /// an update can be seen and restored like any other. Throws when the folder can't be read, so a caller never
    /// takes an unreadable archive for an empty one.
    public static func archived(_ paths: ServerPaths) throws -> [String] {
        try FileOps.listing(paths.pluginArchive).map(\.lastPathComponent).filter {
            let n = $0.lowercased()
            return n.hasSuffix(".jar") || n.hasSuffix(".jar.disabled")
        }.sorted()
    }

    /// Whether a jar in `plugins` answers to `plugin`: same name, and on when `plugin` was on.
    public static func present(_ key: String, enabled: Bool, in plugins: [InstalledPlugin]) -> Bool {
        plugins.contains { $0.key == key && ($0.enabled || !enabled) }
    }

    /// Plugins in `before` that no jar in `after` answers to, left out when removed or switched on purpose. Each is
    /// matched in the archive by its bytes, or by its archived name when the bytes can't be compared, and recorded
    /// even when nothing matches, so a plugin that went missing still stops Start. `archive` is nil when the archive
    /// couldn't be read; `isNew` marks files this apply added.
    public static func stranded(before: [InstalledPlugin], after: [InstalledPlugin], removedOnPurpose: Set<String>,
                                archive: [(name: String, sha1: String?, isNew: Bool)]?) -> [StrandedPlugin] {
        var out: [StrandedPlugin] = []
        for plugin in before where !present(plugin.key, enabled: plugin.enabled, in: after) && !removedOnPurpose.contains(plugin.fileName) {
            if out.contains(where: { $0.id == plugin.fileName.lowercased() }) { continue }
            var found: [(name: String, sha1: String?, isNew: Bool)] = []
            if let archive {
                if let sha = plugin.digests?.sha1 { found = archive.filter { $0.sha1 == sha } }
                if found.isEmpty { found = archive.filter { sameArchivedName($0.name, plugin.fileName) } }
            }
            let shown = found.first(where: \.isNew) ?? found.first
            out.append(StrandedPlugin(key: plugin.key, name: plugin.name, fileName: plugin.fileName, enabled: plugin.enabled,
                                      archivedAs: shown?.name, copies: found.map(\.name)))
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

    /// The entries that still stand. An entry ends when the plugin is back (a jar that's on, for one that was on), or
    /// when every archive copy of it has been taken out by hand. When the archive can't be read (`archive` nil),
    /// every entry whose plugin isn't back stands.
    public static func outstanding(_ saved: [StrandedPlugin], plugins: [InstalledPlugin], archive: [String]?) -> [StrandedPlugin] {
        saved.compactMap { entry in
            if present(entry.key, enabled: entry.enabled, in: plugins) { return nil }
            guard let archive, !entry.copies.isEmpty else { return entry }
            let kept = Set(archive)
            let left = entry.copies.filter { kept.contains($0) }
            if left.isEmpty { return nil }
            var e = entry
            e.copies = left
            if let shown = e.archivedAs, !left.contains(shown) { e.archivedAs = left.first }
            return e
        }
    }

    /// Adds `new` to `saved`, one entry per file name, the newest winning.
    public static func merged(_ saved: [StrandedPlugin], _ new: [StrandedPlugin]) -> [StrandedPlugin] {
        saved.filter { old in !new.contains { $0.id == old.id } } + new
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

    /// A plugin or file name as these lines show it. The name comes from inside a jar, so control characters, line
    /// breaks and bidi marks are taken out and it's cut short (as K898 does for jar names).
    static func shown(_ text: String) -> String {
        var s = AwayPassWords.clean(text).trimmingCharacters(in: .whitespaces)
        if s.count > 64 { s = String(s.prefix(63)) + "\u{2026}" }
        return s.isEmpty ? "a plugin with no readable name" : s
    }

    /// What Start shows while any entry stands.
    public static func blocker(_ list: [StrandedPlugin], paths: ServerPaths) -> Blocker? {
        guard !list.isEmpty else { return nil }
        let one = list.count == 1
        let place = list.allSatisfy { $0.archivedAs != nil } ? "only in the plugin archive" : "missing from the plugins folder"
        let title = one ? "\(shown(list[0].name)) is \(place)" : "\(list.count) plugins are \(place)"
        let lines = list.map { e -> String in
            let was = "\(shown(e.name)) was \(shown(e.fileName)) in the plugins folder"
            if let kept = e.archivedAs { return "\(was) and is kept in the plugin archive as \(shown(kept))." }
            return "\(was) and no copy of it was found in the plugin archive."
        }
        var detail = lines.joined(separator: " ")
            + " A change moved \(one ? "it" : "them") out and \(one ? "it" : "they") couldn't go back, so the server would start without \(one ? "it" : "them")."
        if list.contains(where: { $0.archivedAs != nil }) {
            detail += " Restore a kept jar with Restore Archived Jar on the Plugins page, then start again. To go without a plugin, restore it and then remove it."
        }
        if list.contains(where: { $0.archivedAs == nil }) {
            detail += " Put a missing jar back in the plugins folder. To run without it, delete \(file(paths).path)."
        }
        return Blocker(kind: .other, title: title, detail: detail)
    }

    /// The log line when an apply leaves plugins out of the plugins folder.
    public static func logLine(_ list: [StrandedPlugin]) -> String {
        let each = list.map { e in
            e.archivedAs.map { "\(shown(e.name)) (kept as \(shown($0)))" } ?? "\(shown(e.name)) (no copy in the archive)"
        }.joined(separator: ", ")
        let allKept = list.allSatisfy { $0.archivedAs != nil }
        let lead = allKept ? "Only in the plugin archive now" : "Missing from the plugins folder now"
        let back = allKept ? "restored from the archive" : "back"
        return "\(lead): \(each). The server won't start until \(list.count == 1 ? "it's" : "they're") \(back)."
    }

    /// The log line when an update replaces a switched-off jar with one that's on (K1006): Paper loads every `.jar`,
    /// so the update turns the plugin on, and that's said rather than left to be found later.
    public static func turnsOnLine(name: String, replaces: String?, finalName: String) -> String? {
        guard let replaces, replaces.lowercased().hasSuffix(".jar.disabled"), finalName.lowercased().hasSuffix(".jar") else { return nil }
        return "\(shown(name)) was switched off (\(shown(replaces))). Its update was installed as \(shown(finalName)), so it's on now. Switch it off on the Plugins page if it should stay off."
    }

    /// The log line when a restore puts a jar that's on in place of a switched-off copy (K1004, from the PR 67 review):
    /// Paper loads every `.jar`, so the restore turns the plugin on, and that's said.
    public static func restoreTurnsOnLine(name: String, replaced: String?, restored: String) -> String? {
        guard let replaced, replaced.lowercased().hasSuffix(".jar.disabled"), restored.lowercased().hasSuffix(".jar") else { return nil }
        return "\(shown(name)) was switched off (\(shown(replaced))). \(shown(restored)) was restored in its place, so it's on now. Switch it off on the Plugins page if it should stay off."
    }

    // MARK: An apply cut off part way (K1004, from the PR 67 review)

    /// Written before an apply moves any plugin and removed when it ends. If GilaMonster quits or crashes part way, the
    /// note is still there, and the next Start check works out from it which plugins were left only in the archive.
    public static func applyNoteFile(_ paths: ServerPaths) -> URL { paths.meta.appendingPathComponent("plugin-apply-in-progress.json") }
}

/// What the plugins folder held when an apply began, written down before anything moved (K1004).
public struct PluginApplyNote: Codable, Equatable, Sendable {
    public struct Plugin: Codable, Equatable, Sendable {
        public var fileName: String
        public var enabled: Bool
        public var name: String
        public var sha1: String?
    }
    public var before: [Plugin]
    /// The archive's names when the apply began, or nil when it couldn't be read.
    public var archiveBefore: [String]?
    /// Plugins removed or switched by the apply so far, on purpose.
    public var removedOnPurpose: [String]

    public init(before: [InstalledPlugin], archiveBefore: Set<String>?, removedOnPurpose: Set<String>) {
        self.before = before.map { Plugin(fileName: $0.fileName, enabled: $0.enabled, name: $0.name, sha1: $0.digests?.sha1) }
        self.archiveBefore = archiveBefore.map { $0.sorted() }
        self.removedOnPurpose = removedOnPurpose.sorted()
    }

    /// The plugins as `PluginArchiveGuard.stranded` reads them. Only the name, file name, state and SHA-1 are used.
    public var plugins: [InstalledPlugin] {
        before.map { p in
            InstalledPlugin(fileName: p.fileName, enabled: p.enabled, descriptor: PluginDescriptor(name: p.name),
                            digests: p.sha1.map { Hashing.Digests(sha1: $0, sha256: "", sha512: "", md5: "") }, size: 0)
        }
    }

    public static func save(_ note: PluginApplyNote, _ paths: ServerPaths) throws {
        try JSONStore.save(note, to: PluginArchiveGuard.applyNoteFile(paths))
    }

    /// Nil when there's no note. Throws when there's one that can't be read, so it's never taken for none.
    public static func load(_ paths: ServerPaths) throws -> PluginApplyNote? {
        let file = PluginArchiveGuard.applyNoteFile(paths)
        guard FileOps.exists(file) else { return nil }
        return try JSONDecoder().decode(PluginApplyNote.self, from: Data(contentsOf: file))
    }

    public static func remove(_ paths: ServerPaths) throws {
        let file = PluginArchiveGuard.applyNoteFile(paths)
        if FileOps.exists(file) { try FileManager.default.removeItem(at: file) }
    }
}

