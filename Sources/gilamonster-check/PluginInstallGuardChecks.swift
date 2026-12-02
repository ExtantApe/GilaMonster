import Foundation
@testable import GilaMonsterCore

/// Plugin installs fail closed (K919): Update All installs only what it showed, a jar never overwrites another
/// plugin's file, two jars with one plugin name stop the install, oversized version numbers never order, and an offer
/// the install would refuse is never listed. Made-up plugin names and jars only, in the suite's own temp folder.
/// Downloads come from a local stand-in, so no network and no ports.
@MainActor func pluginInstallGuardChecks() async {
    section("Plugin versions: numbers too long to compare never order (K919)")
    func unordered(_ a: String, _ b: String) -> Bool {
        if case .unordered = PluginVersions.order(a, against: b) { return true } else { return false }
    }
    check(unordered("99999999999999999999", "1.0"), "a version that is one huge number isn't newer")
    check(unordered("1.0", "99999999999999999999"), "an installed version that is one huge number can't be compared")
    check(unordered("2.99999999999999999999", "1.0"), "a huge part isn't dropped, so 2.<huge> isn't read as 2 and offered as newer")
    check(unordered("1.0.0-rc99999999999999999999", "1.0.0-rc1"), "a huge prerelease number doesn't order")
    check(unordered("MadeUpThing-99999999999999999999 (#3)", "1.0"), "a huge number in an artifact name doesn't order")
    equal(PluginVersions.order("1.0000000000000000000001", against: "1.2"), .older, "a long run of leading zeros is still a small number")
    equal(PluginVersions.order("9223372036854775807", against: "1"), .newer, "the largest number that fits still orders")
    check(PluginVersions.refusal("99999999999999999999", installed: "1.0", name: "MadeUpHuge")?.contains("too long to compare") == true,
          "the refusal says the number is too long")
    do {
        let installed = InstalledPlugin(fileName: "MadeUpHuge-1.0.jar", enabled: true, descriptor: PluginDescriptor(name: "MadeUpHuge", version: "1.0"), digests: nil, size: 1)
        var rec = PluginRecord(); rec.source = .github(repo: "made-up/made-up", assetPattern: "", prereleases: false)
        check(!UpdateDecision.isUpdate(UpdateCandidate(version: "99999999999999999999", upstreamID: "x", downloadURL: "u", compatibility: Compatibility(.compatible, "")),
                                       installed: installed, record: rec), "so it's never an update")
    }

    section("Update offers: what the install would refuse isn't listed (K919)")
    func jar(_ file: String, _ name: String, _ version: String) -> InstalledPlugin {
        InstalledPlugin(fileName: file, enabled: !file.hasSuffix(".disabled"), descriptor: PluginDescriptor(name: name, version: version), digests: nil, size: 1)
    }
    func offer(_ v: String, file: String? = nil) -> UpdateCandidate {
        UpdateCandidate(version: v, upstreamID: v, downloadURL: "https://example.invalid/\(v).jar", fileName: file, compatibility: Compatibility(.compatible, ""))
    }
    do {
        let cave = jar("MadeUpCave-0.8.0.jar", "MadeUpCave", "0.8.0"), other = jar("MadeUpOther.jar", "MadeUpOther", "1.0")
        let twinA = jar("MadeUpTwin-1.0.jar", "MadeUpTwin", "1.0"), twinB = jar("MadeUpTwin-old.jar.disabled", "MadeUpTwin", "0.9")
        let all = [cave, other, twinA, twinB]
        check(UpdateAll.blocker(plugin: cave, offer: offer("0.9.1"), plugins: all) == nil, "a clean newer offer isn't blocked")
        check(UpdateAll.blocker(plugin: cave, offer: offer("0.9.1", file: "MadeUpCave-0.9.1.jar"), plugins: all) == nil, "nor one with its own new file name")
        check(UpdateAll.blocker(plugin: cave, offer: offer("0.9.1", file: "MadeUpCave-0.8.0.jar"), plugins: all) == nil, "nor one reusing the name of the jar it replaces")
        let clash = UpdateAll.blocker(plugin: cave, offer: offer("0.9.1", file: "madeupother.JAR"), plugins: all)
        check(clash?.contains("already used by MadeUpOther") == true, "a file name another plugin uses is blocked, ignoring case: \(clash ?? "nil")")
        check(clash?.contains("nothing was changed") == true, "and says nothing was changed")
        check(UpdateAll.blocker(plugin: cave, offer: offer("0.9.1", file: "MadeUpTwin-old.jar"), plugins: all)?.contains("MadeUpTwin") == true,
              "a name whose switched-off copy belongs to another plugin is blocked too")
        let twin = UpdateAll.blocker(plugin: twinA, offer: offer("2.0"), plugins: all)
        check(twin?.contains("both say they are MadeUpTwin") == true, "two jars with one plugin name block it, switched-off copies included")
        check(twin?.contains("MadeUpTwin-1.0.jar and MadeUpTwin-old.jar.disabled") == true, "naming both files")
        check(UpdateAll.blocker(plugin: cave, offer: offer("99999999999999999999"), plugins: all) != nil, "an oversized version is blocked")

        var records: [String: PluginRecord] = [:]
        func rec(_ o: UpdateCandidate) -> PluginRecord { var r = PluginRecord(); r.source = .github(repo: "made-up/made-up", assetPattern: "", prereleases: false); r.available = o; return r }
        records["madeupcave"] = rec(offer("0.9.1"))
        records["madeupother"] = rec(offer("1.1", file: "MadeUpCave-0.8.0.jar"))
        records["madeuptwin"] = rec(offer("2.0"))
        equal(UpdateAll.items(plugins: all, records: records).map(\.plugin.name), ["MadeUpCave"], "Update All lists only the offer that can install")
    }

    section("Update All: a line installs only as it was shown (K919)")
    do {
        let cave = jar("MadeUpCave-0.8.0.jar", "MadeUpCave", "0.8.0")
        let shown = UpdateAllItem(plugin: cave, candidate: offer("0.9.1"))
        check(UpdateAll.staleReason(shown: shown, offer: offer("0.9.1"), current: cave) == nil, "an unchanged offer and jar go ahead")
        let newer = UpdateAll.staleReason(shown: shown, offer: offer("0.9.2"), current: cave)
        check(newer?.contains("skipped") == true && newer?.contains("0.9.2") == true, "a changed version is skipped and named: \(newer ?? "nil")")
        var moved = offer("0.9.1"); moved.downloadURL = "https://example.invalid/elsewhere.jar"
        check(UpdateAll.staleReason(shown: shown, offer: moved, current: cave)?.contains("download offered as 0.9.1 changed") == true, "a changed download for the same version is skipped")
        check(UpdateAll.staleReason(shown: shown, offer: nil, current: cave)?.contains("no longer offered") == true, "a withdrawn offer is skipped")
        check(UpdateAll.staleReason(shown: shown, offer: offer("0.9.1"), current: jar("MadeUpCave-0.8.5.jar", "MadeUpCave", "0.8.5"))?.contains("jar in the plugins folder changed") == true,
              "a jar changed on disk since the list was shown is skipped")
    }

    await installGuardServerChecks()
}

/// A made-up stopped server: the guards hold against the real folder, and refusals write and delete nothing.
@MainActor private func installGuardServerChecks() async {
    section("Plugin installs on disk: refusals change nothing (K919)")
    let root = folder("k919-server")
    let source = folder("k919-downloads")
    let paths = ServerPaths(root: root)
    let lookup = Modules.shared.isOn(.sourceLookup)
    Modules.shared.set(.sourceLookup, on: false)
    var served: [String] = []
    var serve: [String: (file: URL, suggestedName: String?)] = [:]
    HTTP.downloadOverride = { url in
        let key = url.lastPathComponent
        served.append(key)
        guard let found = serve[key] else { throw AppError("No stand-in download for \(key).") }
        return found
    }
    defer {
        HTTP.downloadOverride = nil
        Modules.shared.set(.sourceLookup, on: lookup)
        try? FileManager.default.removeItem(at: root)
        try? FileManager.default.removeItem(at: source)
    }
    func yaml(_ name: String, _ version: String) -> String { "name: \(name)\nversion: \(version)\nmain: com.acme.\(name.lowercased()).Main\napi-version: 1.21\n" }
    func jarNames() -> [String] { ((try? FileManager.default.contentsOfDirectory(atPath: paths.plugins.path)) ?? []).filter { $0.contains(".jar") }.sorted() }
    func stagedNames() -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: paths.staged.appendingPathComponent("plugins").path)) ?? []).sorted()
    }
    func sha(_ file: String) -> String? { try? Hashing.digests(of: paths.plugins.appendingPathComponent(file)).sha1 }
    func offer(_ name: String, _ v: String, file: String? = nil) -> UpdateCandidate {
        UpdateCandidate(version: v, upstreamID: v, downloadURL: "https://example.invalid/\(name)-\(v).jar", fileName: file, compatibility: Compatibility(.compatible, ""))
    }
    /// A download the stand-in serves, under the name a server would give it.
    func publish(_ name: String, _ v: String, as suggested: String) {
        let file = source.appendingPathComponent("\(name)-\(v)-\(UUID().uuidString).jar")
        makeJar(file, yaml: yaml(name, v))
        serve["\(name)-\(v).jar"] = (file, suggested)
    }
    do {
        try FileOps.ensureDir(paths.plugins)
        try FileOps.ensureDir(paths.staged.appendingPathComponent("plugins", isDirectory: true))
        makeJar(paths.plugins.appendingPathComponent("MadeUpCave-0.8.0.jar"), yaml: yaml("MadeUpCave", "0.8.0"))
        makeJar(paths.plugins.appendingPathComponent("MadeUpOther.jar"), yaml: yaml("MadeUpOther", "1.0"))
        makeJar(paths.plugins.appendingPathComponent("MadeUpTwin-1.0.jar"), yaml: yaml("MadeUpTwin", "1.0"))
        makeJar(paths.plugins.appendingPathComponent("MadeUpTwin-copy.jar"), yaml: yaml("MadeUpTwin", "1.0"))
        makeJar(paths.plugins.appendingPathComponent("MadeUpQuarry-1.0.jar"), yaml: yaml("MadeUpQuarry", "1.0"))
        makeJar(paths.plugins.appendingPathComponent("MadeUpTrail-1.0.jar"), yaml: yaml("MadeUpTrail", "1.0"))
        let before = jarNames()
        let otherSHA = sha("MadeUpOther.jar")

        let c = ServerController(root: root, profile: ServerProfile())
        defer { c.stopTicker() }
        c.profile.backup.beforeUpdates = false
        await c.refreshPlugins()
        func plugin(_ name: String) -> InstalledPlugin? { c.plugins.first { $0.name == name } }
        func setOffer(_ name: String, _ o: UpdateCandidate?) {
            guard let p = plugin(name) else { return failures.append("no made-up plugin \(name)") }
            var r = c.record(for: p)
            let made: PluginSource = .github(repo: "made-up/made-up", assetPattern: "", prereleases: false)
            // A new source clears earlier offers, so set the source on its own first.
            if r.source != made { r.source = made; c.setRecord(r, for: p); r = c.record(for: p) }
            r.available = o
            c.setRecord(r, for: p)
        }
        func refusal(_ name: String, shown: UpdateAllItem? = nil) async -> String? {
            guard let p = plugin(name) else { return nil }
            do { try await c.installUpdate(for: p, shown: shown); return nil } catch { return error.localizedDescription }
        }

        // 5. Offers the install would refuse aren't listed, so there's no button that can only fail.
        setOffer("MadeUpCave", offer("MadeUpCave", "0.9.1"))
        setOffer("MadeUpTwin", offer("MadeUpTwin", "2.0"))
        setOffer("MadeUpQuarry", offer("MadeUpQuarry", "1.1", file: "MadeUpOther.jar"))
        setOffer("MadeUpTrail", offer("MadeUpTrail", "1.1"))
        equal(c.updateAllItems.map(\.plugin.name), ["MadeUpCave", "MadeUpTrail"], "Update All leaves out the duplicate and the name clash")
        check(plugin("MadeUpTwin").map { c.updateOffer(for: $0) == nil && c.updateBlocker(for: $0) != nil } == true,
              "the duplicate's offer isn't shown as an update, and its details say why")
        check(plugin("MadeUpQuarry").map { c.updateOffer(for: $0) == nil } == true, "nor is the clashing one")
        check(plugin("MadeUpCave").map { c.updateOffer(for: $0) != nil && c.updateBlocker(for: $0) == nil } == true, "a clean offer still is")

        // 3. Two jars with one plugin name: refused before any download, nothing touched.
        let twin = await refusal("MadeUpTwin")
        check(twin?.contains("both say they are MadeUpTwin") == true, "an install with two same-named jars is refused: \(twin ?? "nil")")
        // 2. A file name the source states that another plugin owns: refused before downloading.
        let quarry = await refusal("MadeUpQuarry")
        check(quarry?.contains("already used by MadeUpOther") == true, "a stated file name owned by another plugin is refused: \(quarry ?? "nil")")
        check(served.isEmpty, "neither one downloaded anything")

        // 2. A name known only after the download (the server's suggested name) that another plugin owns.
        publish("MadeUpCave", "0.9.1", as: "MadeUpOther.jar")
        let cave = await refusal("MadeUpCave")
        check(cave?.contains("MadeUpOther.jar, is already used by MadeUpOther") == true, "a downloaded jar named like another plugin's is refused: \(cave ?? "nil")")
        equal(served, ["MadeUpCave-0.9.1.jar"], "that one was downloaded, to read its name")
        equal(stagedNames(), [], "and the download was deleted")
        equal(jarNames(), before, "no jar in the plugins folder was written, moved or deleted")
        equal(sha("MadeUpOther.jar"), otherSHA, "the other plugin's jar is byte for byte the same")
        check(c.pending.isEmpty, "nothing is queued")

        // 1. Update All installs only the version it showed. The Cave offer changes after the list was shown.
        let list = c.updateAllItems
        equal(list.map(\.to), ["0.9.1", "1.1"], "the list shows Cave 0.9.1 and Trail 1.1")
        setOffer("MadeUpCave", offer("MadeUpCave", "0.9.2"))
        publish("MadeUpTrail", "1.1", as: "MadeUpTrail-1.1.jar")
        served.removeAll()
        let result = await c.installUpdates(list)
        equal(result.done, ["MadeUpTrail"], "the unchanged line installs")
        equal(result.problems.count, 1, "the changed one doesn't")
        check(result.problems.first?.contains("MadeUpCave was skipped: 0.9.1 was shown, but the offer has changed to 0.9.2") == true,
              "and says it was skipped and why: \(result.problems.first ?? "nil")")
        equal(served, ["MadeUpTrail-1.1.jar"], "the changed offer wasn't downloaded")
        check(jarNames().contains("MadeUpTrail-1.1.jar") && !jarNames().contains("MadeUpTrail-1.0.jar"), "Trail went from 1.0 to 1.1")
        check(jarNames().contains("MadeUpCave-0.8.0.jar"), "Cave stays at 0.8.0")
        check(c.record(for: plugin("MadeUpCave")!).available?.version == "0.9.2", "the new offer is kept for the person to review")

        // A withdrawn offer, from the Install button's shown version.
        let shownCave = UpdateAllItem(plugin: plugin("MadeUpCave")!, candidate: offer("MadeUpCave", "0.9.2"))
        setOffer("MadeUpCave", nil)
        let withdrawn = await refusal("MadeUpCave", shown: shownCave)
        check(withdrawn?.contains("no longer offered") == true, "a withdrawn offer says so instead of doing nothing")

        // 2 and 3 at restart: queued installs are checked against the folder just before anything moves.
        let clashing = paths.staged.appendingPathComponent("plugins/MadeUpOther.jar")
        makeJar(clashing, yaml: yaml("MadeUpQuarry", "1.1"))
        c.enqueue(PendingChange(kind: .pluginInstall(name: "MadeUpQuarry", stagedFile: "plugins/MadeUpOther.jar", finalName: "MadeUpOther.jar",
                                                     replaces: "MadeUpQuarry-1.0.jar", upstreamID: "1.1"), summary: "Update MadeUpQuarry to 1.1"))
        let twinStaged = paths.staged.appendingPathComponent("plugins/MadeUpTwin-2.0.jar")
        makeJar(twinStaged, yaml: yaml("MadeUpTwin", "2.0"))
        c.enqueue(PendingChange(kind: .pluginInstall(name: "MadeUpTwin", stagedFile: "plugins/MadeUpTwin-2.0.jar", finalName: "MadeUpTwin-2.0.jar",
                                                     replaces: "MadeUpTwin-1.0.jar", upstreamID: "2.0"), summary: "Update MadeUpTwin to 2.0"))
        let swapped = paths.staged.appendingPathComponent("plugins/MadeUpCave-0.9.5.jar")
        makeJar(swapped, yaml: yaml("MadeUpOther", "9.0"))
        c.enqueue(PendingChange(kind: .pluginInstall(name: "MadeUpCave", stagedFile: "plugins/MadeUpCave-0.9.5.jar", finalName: "MadeUpCave-0.9.5.jar",
                                                     replaces: "MadeUpCave-0.8.0.jar", upstreamID: "0.9.5"), summary: "Update MadeUpCave to 0.9.5"))
        let queuedBefore = jarNames()
        await c.applyPending()
        equal(jarNames(), queuedBefore, "a queued clash, a queued duplicate and a swapped download all leave the folder alone")
        equal(sha("MadeUpOther.jar"), otherSHA, "the other plugin's jar still isn't overwritten")
        check(c.pending.isEmpty, "the refused changes are dropped, not retried")
        equal(stagedNames(), [], "and their downloads deleted")
        check(c.record(for: plugin("MadeUpTwin")!).note?.contains("both say they are") == true, "the plugin's details say why")
        check(c.console.contains { $0.text.contains("Skipped: Update MadeUpQuarry to 1.1") && $0.text.contains("already used by MadeUpOther") },
              "the log says which change was skipped and why")
    } catch {
        failures.append("install guard checks threw: \(error)")
    }
}
