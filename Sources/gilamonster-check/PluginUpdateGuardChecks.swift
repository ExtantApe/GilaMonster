import Foundation
@testable import GilaMonsterCore

/// Plugin updates never go backwards or sideways (K917): the jar on disk decides, at the check, at install and at the
/// restart that applies a queued change. Made-up plugin names and jars only, in the suite's own temp folder.
@MainActor func pluginUpdateGuardChecks() async {
    section("Plugin versions: only newer is an update (K917)")
    func order(_ a: String, _ b: String) -> PluginVersionOrder { PluginVersions.order(a, against: b) }
    equal(order("v0.13.0", "0.13.1"), .older, "a v prefix doesn't make an older version newer")
    equal(order("0.13.1", "v0.13.1"), .same, "v0.13.1 and 0.13.1 are the same")
    equal(order("0.14.0", "0.13.1"), .newer, "a higher number is newer")
    equal(order("1.2", "1.2.0"), .same, "missing parts count as zero")
    equal(order("1.10.0", "1.9.3"), .newer, "numbers, not letters")
    equal(order("1.2.0+build.7", "1.2.0"), .same, "build metadata doesn't order")
    equal(order("MadeUpThing-1.3.0 (#45)", "1.2.9"), .newer, "a Jenkins artifact name and build number read as their version")
    equal(order("MadeUpThing-1.2.9 (#46)", "1.2.9"), .same, "a new build of the same version isn't newer")
    equal(order("2.0.0-rc1", "2.0.0"), .older, "a release candidate comes before its release")
    equal(order("2.0.0", "2.0.0-SNAPSHOT"), .newer, "a release comes after its snapshot")
    equal(order("2.0.0-beta.3", "2.0.0-beta.2"), .newer, "prereleases order by their number")
    equal(order("2.0.0-rc1", "2.0.0-beta9"), .newer, "rc after beta")
    equal(order("5.5.72-bukkit", "5.5.71-bukkit"), .newer, "a label on both still orders by number")
    if case .unordered = order("1.2.0-bukkit", "1.2.0-paper") {} else { failures.append("different labels on one number must not order") }
    passed += 1
    if case .unordered = order("latest", "1.0") {} else { failures.append("a word isn't a version") }
    if case .unordered = order("1.0", "") {} else { failures.append("a jar with no version can't be compared") }
    passed += 2
    check(PluginVersions.refusal("v0.13.0", installed: "0.13.1", name: "MadeUpSquad")?.contains("never downgrades") == true, "a downgrade says so")
    check(PluginVersions.refusal("latest", installed: "1.0", name: "MadeUpSquad")?.hasPrefix("Not offered as an update") == true, "an unordered pair says why")

    section("Update decisions: the same version under a new build isn't offered (K917)")
    do {
        let installed = InstalledPlugin(fileName: "made-up.jar", enabled: true, descriptor: PluginDescriptor(name: "MadeUpThing", version: "1.2.9"), digests: nil, size: 1)
        var rec = PluginRecord(); rec.source = .jenkins(jobURL: "j", artifactPattern: ""); rec.installedUpstreamID = "build-1"
        func cand(_ v: String) -> UpdateCandidate {
            UpdateCandidate(version: v, upstreamID: "build-2", downloadURL: "u", compatibility: Compatibility(.compatible, ""))
        }
        check(!UpdateDecision.isUpdate(cand("MadeUpThing-1.2.9 (#2)"), installed: installed, record: rec), "same version, new build: not an update")
        check(!UpdateDecision.isUpdate(cand("whatever-build"), installed: installed, record: rec), "an unreadable version isn't an update (fails closed)")
        check(UpdateDecision.isUpdate(cand("MadeUpThing-1.3.0 (#2)"), installed: installed, record: rec), "a newer version from a build is")
        rec.source = .github(repo: "made-up/made-up", assetPattern: "", prereleases: false); rec.installedUpstreamID = "v0.7.0"
        let squad = InstalledPlugin(fileName: "MadeUpSquad-0.13.1.jar", enabled: true, descriptor: PluginDescriptor(name: "MadeUpSquad", version: "0.13.1"), digests: nil, size: 1)
        check(!UpdateDecision.isUpdate(UpdateCandidate(version: "v0.13.0", upstreamID: "v0.13.0", downloadURL: "u", compatibility: Compatibility(.compatible, "")),
                                       installed: squad, record: rec), "a stale upstream id doesn't let an older tag through")
    }

    await staleRecordChecks()
}

/// A made-up server whose jars changed outside GilaMonster, with records saved the way 0.6.4 saved them.
@MainActor private func staleRecordChecks() async {
    section("Plugin records: a jar changed outside the app (K917)")
    let root = folder("k917-server")
    let paths = ServerPaths(root: root)
    let lookup = Modules.shared.isOn(.sourceLookup)
    Modules.shared.set(.sourceLookup, on: false)
    defer {
        Modules.shared.set(.sourceLookup, on: lookup)
        try? FileManager.default.removeItem(at: root)
    }
    do {
        try FileOps.ensureDir(paths.plugins)
        try FileOps.ensureDir(paths.staged.appendingPathComponent("plugins", isDirectory: true))
        func yaml(_ name: String, _ version: String) -> String { "name: \(name)\nversion: \(version)\nmain: com.acme.\(name.lowercased()).Main\napi-version: 1.21\n" }
        // Installed outside the app: newer than the record's offer.
        makeJar(paths.plugins.appendingPathComponent("MadeUpSquad-0.13.1.jar"), yaml: yaml("MadeUpSquad", "0.13.1"))
        // A real update that the owner may not want on this server.
        makeJar(paths.plugins.appendingPathComponent("MadeUpCave-0.8.0.jar"), yaml: yaml("MadeUpCave", "0.8.0"))
        // Kept at its version, with an offer found before it was kept.
        makeJar(paths.plugins.appendingPathComponent("MadeUpKept-1.0.jar"), yaml: yaml("MadeUpKept", "1.0"))

        func offer(_ v: String) -> UpdateCandidate {
            UpdateCandidate(version: v, upstreamID: v, downloadURL: "https://example.invalid/\(v).jar", compatibility: Compatibility(.compatible, ""))
        }
        func record(_ offerVersion: String, upstream: String?, policy: PluginRecord.Policy = .notify) -> PluginRecord {
            var r = PluginRecord()
            r.source = .github(repo: "made-up/made-up", assetPattern: "", prereleases: false)
            r.policy = policy
            r.installedUpstreamID = upstream
            r.available = offer(offerVersion)
            r.lastCheck = Date(timeIntervalSinceNow: -86_400)
            return r
        }
        try JSONStore.save([
            "madeupsquad": record("v0.13.0", upstream: "v0.7.0"),
            "madeupcave": record("v0.9.1", upstream: "v0.8.0"),
            "madeupkept": record("2.0", upstream: nil, policy: .pinned),
        ], to: paths.pluginRecords)
        check(FileManager.default.fileExists(atPath: paths.pluginRecords.path), "the old-style records are on disk")

        let c = ServerController(root: root, profile: ServerProfile())
        defer { c.stopTicker() }
        await c.refreshPlugins()
        let squad = c.plugins.first { $0.name == "MadeUpSquad" }
        equal(squad?.version, "0.13.1", "the installed version is read from the jar")
        check(c.records["madeupsquad"]?.available == nil, "an offer older than the jar on disk is dropped, not shown")
        check(c.records["madeupsquad"]?.note?.contains("never downgrades") == true, "and the plugin's details say why")
        check(c.records["madeupsquad"]?.installedUpstreamID == nil, "an upstream id from another jar is dropped")
        check(c.records["madeupsquad"]?.lastCheck == nil, "and it no longer claims a check against this jar")
        check(c.records["madeupkept"]?.available == nil, "a plugin kept at its version has no offer")
        equal(c.updateAllItems.map(\.plugin.name), ["MadeUpCave"], "Update All lists only the real, unkept update")
        equal(c.updateAllItems.first.map { "\($0.from) -> \($0.to)" }, "0.8.0 -> v0.9.1", "with the version on disk and the one it would become")

        // A record that survived somehow still can't install: the jar is read again at install time.
        if let squad {
            var stale = c.records["madeupsquad"] ?? PluginRecord()
            stale.available = offer("v0.13.0")
            c.setRecord(stale, for: squad)
            var refused: String?
            do { try await c.installUpdate(for: squad) } catch { refused = error.localizedDescription }
            check(refused?.contains("never downgrades") == true, "installing an older version is refused at install time")
            check(c.pending.isEmpty, "and nothing is queued")
        }
        if let kept = c.plugins.first(where: { $0.name == "MadeUpKept" }) {
            var r = c.records["madeupkept"] ?? PluginRecord()
            r.policy = .notify; r.available = offer("2.0"); c.setRecord(r, for: kept)
            r.policy = .pinned; c.setRecord(r, for: kept)
            check(c.records["madeupkept"]?.available == nil, "choosing Keep this version clears an offer already found")
        }

        // A queued update older than a jar installed outside the app after it was queued.
        let staged = paths.staged.appendingPathComponent("plugins/MadeUpSquad-0.13.0.jar")
        makeJar(staged, yaml: yaml("MadeUpSquad", "0.13.0"))
        c.enqueue(PendingChange(kind: .pluginInstall(name: "MadeUpSquad", stagedFile: "plugins/MadeUpSquad-0.13.0.jar", finalName: "MadeUpSquad-0.13.0.jar",
                                                     replaces: "MadeUpSquad-0.12.0.jar", upstreamID: "v0.13.0"), summary: "Update MadeUpSquad to 0.13.0"))
        // And a queued real update whose jar was renamed outside the app since.
        let cave = paths.staged.appendingPathComponent("plugins/MadeUpCave-0.9.1.jar")
        makeJar(cave, yaml: yaml("MadeUpCave", "0.9.1"))
        c.enqueue(PendingChange(kind: .pluginInstall(name: "MadeUpCave", stagedFile: "plugins/MadeUpCave-0.9.1.jar", finalName: "MadeUpCave-0.9.1.jar",
                                                     replaces: "MadeUpCave-old-name.jar", upstreamID: "v0.9.1"), summary: "Update MadeUpCave to 0.9.1"))
        await c.applyPending()
        let names = (try? FileManager.default.contentsOfDirectory(atPath: paths.plugins.path).filter { $0.hasSuffix(".jar") }.sorted()) ?? []
        equal(names, ["MadeUpCave-0.9.1.jar", "MadeUpKept-1.0.jar", "MadeUpSquad-0.13.1.jar"],
              "the queued downgrade is skipped, and the queued update replaces the jar actually on disk, leaving one jar each")
        check(!FileManager.default.fileExists(atPath: staged.path), "the skipped download is deleted")
        check(c.pending.isEmpty, "nothing is left queued")
        check(c.records["madeupcave"]?.checkedJar != nil, "the record notes which jar it now describes")
        await c.refreshPlugins()
        equal(c.records["madeupcave"]?.installedUpstreamID, "v0.9.1", "so the app's own update keeps its upstream id")
    } catch {
        failures.append("stale record checks threw: \(error)")
    }
}
