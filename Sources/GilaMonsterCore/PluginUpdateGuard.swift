import Foundation

/// How an offered plugin version stands against the jar on disk (K917). Only `.newer` is ever an update.
public enum PluginVersionOrder: Equatable, Sendable {
    case newer, same, older
    /// The two can't be put in order safely, with the reason in words.
    case unordered(String)
}

/// Strict ordering for plugin versions. Anything it can't order is refused, never guessed: an update offer that
/// turns out to be a downgrade on a live server is worse than an update that waits for a person.
public enum PluginVersions {
    private struct Parsed {
        var core: [Int]
        /// nil for a plain release.
        var suffix: Suffix?
    }

    private enum Suffix {
        case prerelease(rank: Int, number: [Int])
        case label(String)
    }

    private static let buildNote = regex(#"\s*\(#\d+\)\s*$"#)
    private static let namePrefix = regex(#"^[A-Za-z][A-Za-z0-9]*(?:[-_ ][A-Za-z][A-Za-z0-9]*)*[-_ ][vV]?(?=\d)"#)
    private static let corePattern = regex(#"^[vV]?(\d+(?:\.\d+)*)(.*)$"#)
    private static let prePattern = regex(#"^(snapshot|alpha|beta|pre|preview|rc)[-_.]?(\d+(?:\.\d+)*)?$"#, .caseInsensitive)

    /// Why a version couldn't be read.
    private enum Unreadable: Error {
        case notAVersion
        /// A digit run too long to hold as a number (K919). Never treated as newer, and never a crash.
        case tooLong
    }

    /// Each dot-separated part as a number. A part too long for an Int makes the whole version unreadable: dropping
    /// it (as `compactMap` did) turned `2.99999999999999999999` into `2`, which could order as newer (K919).
    private static func numbers(_ text: Substring) throws(Unreadable) -> [Int] {
        var out: [Int] = []
        for part in text.split(separator: ".") {
            guard let n = Int(part) else { throw part.allSatisfy({ $0.isASCII && $0.isNumber }) ? .tooLong : .notAVersion }
            out.append(n)
        }
        return out
    }

    private static func read(_ text: String) throws(Unreadable) -> Parsed {
        var s = text.trimmingCharacters(in: .whitespacesAndNewlines)
        // Build metadata and Jenkins build numbers don't order releases.
        if let plus = s.firstIndex(of: "+") { s = String(s[..<plus]) }
        s = buildNote.stringByReplacingMatches(in: s, range: NSRange(s.startIndex..., in: s), withTemplate: "")
        // A file name's plugin name (`MadeUpThing-1.2.0`) is not part of the version.
        if let m = namePrefix.firstMatch(in: s), let r = Range(m.range, in: s) { s = String(s[r.upperBound...]) }
        guard let m = corePattern.firstMatch(in: s), let coreRange = Range(m.range(at: 1), in: s) else { throw .notAVersion }
        let core = try numbers(s[coreRange])
        guard !core.isEmpty else { throw .notAVersion }
        var rest = Range(m.range(at: 2), in: s).map { String(s[$0]) } ?? ""
        while let first = rest.first, "-_. ".contains(first) { rest.removeFirst() }
        if rest.isEmpty { return Parsed(core: core, suffix: nil) }
        if let p = prePattern.firstMatch(in: rest), let tagRange = Range(p.range(at: 1), in: rest) {
            let tag = rest[tagRange].lowercased()
            let rank = ["snapshot": 0, "alpha": 1, "beta": 2, "pre": 2, "preview": 2, "rc": 3][tag] ?? 0
            let number = try Range(p.range(at: 2), in: rest).map { r throws(Unreadable) in try numbers(rest[r]) } ?? []
            return Parsed(core: core, suffix: .prerelease(rank: rank, number: number))
        }
        return Parsed(core: core, suffix: .label(rest.lowercased()))
    }

    private static func compare(_ a: [Int], _ b: [Int]) -> ComparisonResult {
        for i in 0..<max(a.count, b.count) {
            let x = i < a.count ? a[i] : 0, y = i < b.count ? b[i] : 0
            if x != y { return x < y ? .orderedAscending : .orderedDescending }
        }
        return .orderedSame
    }

    private static func result(_ c: ComparisonResult) -> PluginVersionOrder {
        switch c {
        case .orderedDescending: .newer
        case .orderedAscending: .older
        case .orderedSame: .same
        }
    }

    /// Where `candidate` stands against `installed`, the version in the jar on disk.
    public static func order(_ candidate: String, against installed: String) -> PluginVersionOrder {
        let shownNew = candidate.trimmingCharacters(in: .whitespaces), shownOld = installed.trimmingCharacters(in: .whitespaces)
        if shownOld.isEmpty { return .unordered("The installed jar doesn't state its version, so \(shownNew) can't be compared with it.") }
        let new: Parsed, old: Parsed
        do { new = try read(candidate) } catch {
            return .unordered(error == .tooLong
                ? "\(shownNew) has a number too long to compare, so GilaMonster can't tell whether it's newer than \(shownOld)."
                : "\(shownNew) isn't a version number GilaMonster can compare with \(shownOld).")
        }
        do { old = try read(installed) } catch {
            return .unordered(error == .tooLong
                ? "The installed version, \(shownOld), has a number too long to compare with \(shownNew)."
                : "The installed version, \(shownOld), isn't one GilaMonster can compare with \(shownNew).")
        }
        let core = compare(new.core, old.core)
        if core != .orderedSame { return result(core) }
        switch (new.suffix, old.suffix) {
        case (nil, nil): return .same
        case (nil, .prerelease?): return .newer
        case (.prerelease?, nil): return .older
        case let (.prerelease(r1, n1)?, .prerelease(r2, n2)?):
            if r1 != r2 { return r1 > r2 ? .newer : .older }
            return result(compare(n1, n2))
        case let (.label(a)?, .label(b)?) where a == b: return .same
        default:
            return .unordered("\(shownNew) and \(shownOld) share a number but differ in a way GilaMonster can't put in order.")
        }
    }

    /// nil when `candidate` is really newer than the jar on disk; otherwise why it isn't offered or installed.
    public static func refusal(_ candidate: String, installed: String, name: String) -> String? {
        switch order(candidate, against: installed) {
        case .newer: nil
        case .same: "\(name) \(installed) is already installed, so \(candidate) isn't an update."
        case .older: "\(name) \(installed) is installed, which is newer than \(candidate), so \(candidate) isn't offered. GilaMonster never downgrades."
        case let .unordered(why): "Not offered as an update: \(why)"
        }
    }
}

/// Keeps a plugin's stored update record honest about the jar on disk (K917): jars changed outside GilaMonster make
/// earlier results stale.
public enum PluginRecordRefresh {
    /// Which jar a record was worked out against.
    public static func fingerprint(_ plugin: InstalledPlugin) -> String {
        plugin.digests?.sha1 ?? "\(plugin.fileName)|\(plugin.version)"
    }

    /// The record as it should be for this jar: results from another jar dropped, and no offer that isn't newer.
    public static func reconciled(_ record: PluginRecord, with plugin: InstalledPlugin) -> PluginRecord {
        var r = record
        let jar = fingerprint(plugin)
        if r.checkedJar != jar {
            // Worked out against another jar (or by a version that didn't note which): what it knew is no longer about this one.
            r.installedUpstreamID = nil
            r.lastCheck = nil
            r.checkedJar = jar
        }
        if r.policy == .pinned { r.available = nil }
        if let offer = r.available, let why = PluginVersions.refusal(offer.version, installed: plugin.version, name: plugin.name) {
            r.available = nil
            r.note = why
        }
        return r
    }
}

/// What the plugins folder must look like before GilaMonster writes a jar into it (K919). Each check says no when
/// it can't tell, and nothing is written or deleted when it says no.
public enum PluginFolderGuard {
    /// Every jar (on or switched off) that says it is the plugin `key`, when there's more than one.
    public static func duplicates(of key: String, in plugins: [InstalledPlugin]) -> [InstalledPlugin] {
        let same = plugins.filter { $0.key == key }
        return same.count > 1 ? same : []
    }

    /// Why nothing can be installed for `name` while two jars share its plugin name.
    public static func duplicateRefusal(name: String, in plugins: [InstalledPlugin]) -> String? {
        let same = duplicates(of: name.lowercased(), in: plugins)
        guard !same.isEmpty else { return nil }
        let files = same.map(\.fileName).sorted().joined(separator: " and ")
        return "\(name) wasn't updated: \(files) in the plugins folder both say they are \(name), so GilaMonster can't tell which one to replace. Remove the one you don't want, then try again."
    }

    /// Why `target` can't be written into `folder`, asked of the disk itself so its own rules for case apply (K919
    /// review): something answers to `target` or its switched-off name and isn't the very file being replaced. A name
    /// the disk can't answer for is refused too. This is what every step that writes into the folder uses.
    public static func diskClash(installing name: String, version: String, as target: String, replacing: String?,
                                 folder: URL, plugins: [InstalledPlugin]) -> String? {
        let shown = version.isEmpty ? name : "\(name) \(version)"
        enum Look: Equatable { case free, file(dev: Int32, ino: UInt64), unknown }
        func look(_ file: String) -> Look {
            var s = stat()
            if lstat(folder.appendingPathComponent(file).path, &s) == 0 { return .file(dev: s.st_dev, ino: s.st_ino) }
            return errno == ENOENT ? .free : .unknown
        }
        let replaced = replacing.map(look)
        for wanted in [target, target + ".disabled"] {
            let found = look(wanted)
            switch found {
            case .free: continue
            case .unknown:
                return "\(shown) wasn't installed: GilaMonster couldn't check whether \(wanted) is free in the plugins folder, so nothing was changed."
            case .file:
                if found == replaced { continue }
                // The name as it's actually written in the folder, and whose jar it is.
                let taken = FileOps.children(folder).map(\.lastPathComponent).first { look($0) == found } ?? wanted
                return message(shown: shown, name: name, target: target, taken: taken, plugins: plugins)
            }
        }
        return nil
    }

    private static func message(shown: String, name: String, target: String, taken: String, plugins: [InstalledPlugin]) -> String {
        let owner = plugins.first { $0.fileName == taken } ?? plugins.first { $0.fileName.lowercased() == taken.lowercased() }
        let whose = owner.map { $0.key == name.lowercased() ? "another copy of \(name)" : $0.name } ?? "another file"
        return "\(shown) wasn't installed: its file name, \(target), is already used by \(whose) in the plugins folder (\(taken)). Installing it would overwrite that file, so nothing was changed."
    }

    /// The same question asked of a list of names, before anything is downloaded, to decide what to offer. Names are
    /// compared ignoring case, as the Mac's disks usually do; the install asks the disk itself with `diskClash`.
    public static func clashRefusal(installing name: String, version: String, as target: String, replacing: String?,
                                    files: [String], plugins: [InstalledPlugin]) -> String? {
        let wanted = target.lowercased(), replaced = replacing?.lowercased()
        guard let taken = files.first(where: {
            let f = $0.lowercased()
            return (f == wanted || f == wanted + ".disabled") && f != replaced
        }) else { return nil }
        return message(shown: version.isEmpty ? name : "\(name) \(version)", name: name, target: target, taken: taken, plugins: plugins)
    }
}

/// One line of the Update All list: what's on disk now and what it would become.
public struct UpdateAllItem: Identifiable, Equatable, Sendable {
    public var id: String { plugin.key }
    public let plugin: InstalledPlugin
    public let candidate: UpdateCandidate
    public var from: String { plugin.version }
    public var to: String { candidate.version }
    public init(plugin: InstalledPlugin, candidate: UpdateCandidate) { self.plugin = plugin; self.candidate = candidate }
}

public enum UpdateAll {
    /// What Update All would install: downloadable, not kept at its version, newer than the jar on disk, and not
    /// something the install would refuse (K919), so no line is shown that can only fail.
    public static func items(plugins: [InstalledPlugin], records: [String: PluginRecord]) -> [UpdateAllItem] {
        plugins.compactMap { plugin in
            guard let record = records[plugin.key], record.policy != .pinned, let offer = record.available, offer.downloadURL != nil,
                  blocker(plugin: plugin, offer: offer, plugins: plugins) == nil else { return nil }
            return UpdateAllItem(plugin: plugin, candidate: offer)
        }
    }

    /// Why installing `offer` over `plugin` would be refused, as far as can be told before downloading; nil if it
    /// wouldn't be. The install itself checks all of this again against the folder on disk.
    public static func blocker(plugin: InstalledPlugin, offer: UpdateCandidate, plugins: [InstalledPlugin]) -> String? {
        if let why = PluginVersions.refusal(offer.version, installed: plugin.version, name: plugin.name) { return why }
        if let why = PluginFolderGuard.duplicateRefusal(name: plugin.name, in: plugins) { return why }
        if let target = offer.fileName.map({ ($0 as NSString).lastPathComponent }), !target.isEmpty,
           let why = PluginFolderGuard.clashRefusal(installing: plugin.name, version: offer.version, as: target, replacing: plugin.fileName,
                                                    files: plugins.map(\.fileName), plugins: plugins) {
            return why
        }
        return nil
    }

    /// The jar on disk is still the one a line was shown for. Only the bytes can say so: when either side couldn't
    /// be read, it's not the same jar, since a file name and version can stay put while the jar changes (K919 review).
    public static func sameJar(_ a: InstalledPlugin, _ b: InstalledPlugin) -> Bool {
        guard let x = a.digests?.sha1, let y = b.digests?.sha1 else { return false }
        return x == y
    }

    /// Why a line shown earlier no longer stands, or nil if it still does: the offer or the jar changed since (K919).
    public static func staleReason(shown: UpdateAllItem, offer: UpdateCandidate?, current: InstalledPlugin) -> String? {
        let name = shown.plugin.name
        guard let offer else {
            return "\(name) was skipped: \(shown.to) was shown, but it's no longer offered. Check for updates to see what's offered now."
        }
        if offer.version != shown.candidate.version {
            return "\(name) was skipped: \(shown.to) was shown, but the offer has changed to \(offer.version) since. Open the list again to review it."
        }
        if offer != shown.candidate {
            return "\(name) was skipped: the download offered as \(shown.to) changed after it was shown. Open the list again to review it."
        }
        if shown.plugin.digests == nil || current.digests == nil {
            return "\(name) was skipped: its jar in the plugins folder couldn't be read to confirm it's the one the list was shown for. Open the list again to review it."
        }
        if !sameJar(shown.plugin, current) {
            return "\(name) was skipped: the jar in the plugins folder changed after the list was shown (now \(current.fileName)\(current.version.isEmpty ? "" : ", \(current.version)")). Open the list again to review it."
        }
        return nil
    }

    /// Made-up lines for the snapshot's picture of the Update All list.
    public static var madeUpItems: [UpdateAllItem] {
        [("MadeUpQuarry", "1.4.2", "1.5.0"), ("MadeUpLanternsWithAVeryLongPluginName", "0.9.0-beta.3", "0.9.0-rc1"), ("MadeUpTrail", "v2.0.1", "v2.1.0")].map { name, from, to in
            UpdateAllItem(plugin: InstalledPlugin(fileName: "\(name)-\(from).jar", enabled: true, descriptor: PluginDescriptor(name: name, version: from), digests: nil, size: 1),
                          candidate: UpdateCandidate(version: to, upstreamID: to, downloadURL: "https://example.invalid/\(name).jar", compatibility: Compatibility(.compatible, "")))
        }
    }
}
