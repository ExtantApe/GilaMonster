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

    private static func parse(_ text: String) -> Parsed? {
        var s = text.trimmingCharacters(in: .whitespacesAndNewlines)
        // Build metadata and Jenkins build numbers don't order releases.
        if let plus = s.firstIndex(of: "+") { s = String(s[..<plus]) }
        s = buildNote.stringByReplacingMatches(in: s, range: NSRange(s.startIndex..., in: s), withTemplate: "")
        // A file name's plugin name (`MadeUpThing-1.2.0`) is not part of the version.
        if let m = namePrefix.firstMatch(in: s), let r = Range(m.range, in: s) { s = String(s[r.upperBound...]) }
        guard let m = corePattern.firstMatch(in: s), let coreRange = Range(m.range(at: 1), in: s) else { return nil }
        let core = s[coreRange].split(separator: ".").compactMap { Int($0) }
        guard !core.isEmpty else { return nil }
        var rest = Range(m.range(at: 2), in: s).map { String(s[$0]) } ?? ""
        while let first = rest.first, "-_. ".contains(first) { rest.removeFirst() }
        if rest.isEmpty { return Parsed(core: core, suffix: nil) }
        if let p = prePattern.firstMatch(in: rest), let tagRange = Range(p.range(at: 1), in: rest) {
            let tag = rest[tagRange].lowercased()
            let rank = ["snapshot": 0, "alpha": 1, "beta": 2, "pre": 2, "preview": 2, "rc": 3][tag] ?? 0
            let number = Range(p.range(at: 2), in: rest).map { rest[$0].split(separator: ".").compactMap { Int($0) } } ?? []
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
        guard let new = parse(candidate) else { return .unordered("\(shownNew) isn't a version number GilaMonster can compare with \(shownOld).") }
        guard let old = parse(installed) else { return .unordered("The installed version, \(shownOld), isn't one GilaMonster can compare with \(shownNew).") }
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

/// One line of the Update All list: what's on disk now and what it would become.
public struct UpdateAllItem: Identifiable, Equatable, Sendable {
    public var id: String { plugin.key }
    public let plugin: InstalledPlugin
    public let candidate: UpdateCandidate
    public var from: String { plugin.version }
    public var to: String { candidate.version }
}

public enum UpdateAll {
    /// What Update All would install: downloadable, not kept at its version, and newer than the jar on disk.
    public static func items(plugins: [InstalledPlugin], records: [String: PluginRecord]) -> [UpdateAllItem] {
        plugins.compactMap { plugin in
            guard let record = records[plugin.key], record.policy != .pinned, let offer = record.available, offer.downloadURL != nil,
                  PluginVersions.order(offer.version, against: plugin.version) == .newer else { return nil }
            return UpdateAllItem(plugin: plugin, candidate: offer)
        }
    }

    /// Made-up lines for the snapshot's picture of the Update All list.
    public static var madeUpItems: [UpdateAllItem] {
        [("MadeUpQuarry", "1.4.2", "1.5.0"), ("MadeUpLanternsWithAVeryLongPluginName", "0.9.0-beta.3", "0.9.0-rc1"), ("MadeUpTrail", "v2.0.1", "v2.1.0")].map { name, from, to in
            UpdateAllItem(plugin: InstalledPlugin(fileName: "\(name)-\(from).jar", enabled: true, descriptor: PluginDescriptor(name: name, version: from), digests: nil, size: 1),
                          candidate: UpdateCandidate(version: to, upstreamID: to, downloadURL: "https://example.invalid/\(name).jar", compatibility: Compatibility(.compatible, "")))
        }
    }
}
