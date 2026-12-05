import Foundation
@testable import GilaMonsterCore

/// Offline, made-up servers only: the per-server switch that leaves BlueMap's drawn maps out of whole-folder backups
/// (K1023 part F, 2026-12-04). Off by default; on, it leaves out only `bluemap/web/maps`; a restore from such a
/// backup keeps the server's own maps; the setting and the record survive a save and load.
@MainActor func mapTileChecks() async {
    let fm = FileManager.default
    func list(_ archive: URL) async -> Set<String> {
        let out = (try? await Tool.run("/usr/bin/tar", ["-tzf", archive.path]))?.out ?? ""
        return Set(out.split(whereSeparator: \.isNewline).map { String($0).hasSuffix("/") ? String($0.dropLast()) : String($0) })
    }
    func archive(_ r: BackupRecord, _ profile: ServerProfile) -> URL { Backups.folder(of: r, profile: profile).appendingPathComponent(r.fileName) }
    func text(_ url: URL) -> String? { try? String(contentsOf: url, encoding: .utf8) }
    func noWork(_ root: URL) -> Bool { FileOps.children(ServerPaths(root: root).meta).allSatisfy { !$0.lastPathComponent.hasPrefix("restore-") } }
    /// Every file and folder under `root`, with each file's text, so a check can tell nothing in it changed.
    func snapshot(_ root: URL) -> [String: String] {
        var out: [String: String] = [:]
        guard let walk = fm.enumerator(at: root, includingPropertiesForKeys: nil, options: []) else { return out }
        let base = root.resolvingSymlinksInPath().path.count + 1
        while let url = walk.nextObject() as? URL {
            let rel = String(url.resolvingSymlinksInPath().path.dropFirst(base))
            // GilaMonster's own settings folder, which saving the profile writes to.
            if rel == ".gilamonster" || rel.hasPrefix(".gilamonster/") { continue }
            out[rel] = FileOps.isDirectory(url) ? "/" : (text(url) ?? "?")
        }
        return out
    }
    func madeUpServer(_ name: String) -> URL {
        let root = folder("maptiles/\(name)")
        write("level-name=world\nmotd=made up\n", root.appendingPathComponent("server.properties"))
        write("old world", root.appendingPathComponent("world/level.dat"))
        write("old region", root.appendingPathComponent("world/region/r.0.0.mca"))
        write("renderThreadCount: 1\n", root.appendingPathComponent("plugins/BlueMap/core.conf"))
        write("old page", root.appendingPathComponent("bluemap/web/index.html"))
        write("{}", root.appendingPathComponent("bluemap/web/settings.json"))
        write("old tile", root.appendingPathComponent("bluemap/web/maps/world/tiles/0/x0/z0.prbm"))
        write("{\"map\":\"world\"}", root.appendingPathComponent("bluemap/web/maps/world/settings.json"))
        return root
    }
    func profile(_ dest: URL, on: Bool) -> ServerProfile {
        var p = ServerProfile()
        p.name = "Made-up Map"
        p.backup.destination = dest.path
        p.backup.scope = .everything
        p.backup.leavesOutMapTiles = on
        return p
    }

    section("BlueMap maps switch (K1023 part F): off by default, so a backup still holds the maps")
    let root = madeUpServer("server")
    let dest = folder("maptiles/backups")
    defer { try? fm.removeItem(at: scratch.appendingPathComponent("maptiles")) }
    let fresh = ServerProfile()
    check(!fresh.backup.leavesOutMapTiles && fresh.backup.mapTilesSetting == nil, "a new server keeps the maps in its backups")
    let off = profile(dest, on: false)
    if let r = try? await Backups.create(off, root: root, trigger: "manual") {
        let got = await list(archive(r, off))
        check(got.contains("bluemap/web/maps/world/tiles/0/x0/z0.prbm"), "the backup holds the drawn tiles: \(got.sorted())")
        check(r.mapTilesLeftOut == nil, "and the record says nothing was left out")
        let sidecar = text(Backups.sidecar(for: archive(r, off))) ?? ""
        check(!sidecar.isEmpty && !sidecar.contains("mapTilesLeftOut"), "its sidecar file is as before, with no new key")
    } else { failures.append("the default backup couldn't be made") }

    section("BlueMap maps switch (K1023 part F): on, only bluemap/web/maps is left out, and the live files are only read")
    let on = profile(dest, on: true)
    let before = snapshot(root)
    var withoutMaps: BackupRecord?
    do { withoutMaps = try await Backups.create(on, root: root, trigger: "manual") } catch { failures.append("the backup with the switch on failed: \(error.localizedDescription)") }
    if let r = withoutMaps {
        let got = await list(archive(r, on))
        check(!got.contains { $0 == "bluemap/web/maps" || $0.hasPrefix("bluemap/web/maps/") }, "nothing under bluemap/web/maps is in it: \(got.sorted())")
        for kept in ["bluemap/web/index.html", "bluemap/web/settings.json", "plugins/BlueMap/core.conf", "world/level.dat", "world/region/r.0.0.mca", "server.properties"] {
            check(got.contains(kept), "\(kept) is still backed up")
        }
        equal(r.mapTilesLeftOut ?? [], ["bluemap/web/maps"], "the record names the folder left out")
        let reread = Backups.list(on).first { $0.fileName == r.fileName }
        equal(reread?.mapTilesLeftOut ?? [], ["bluemap/web/maps"], "and the sidecar keeps it when the list is read again")
    }
    equal(snapshot(root), before, "every file in the server folder, maps included, is as it was")

    section("BlueMap maps switch (K1023 part F): anything unsure is backed up as usual")
    // A linked maps folder: the link goes in the backup as before.
    let linked = madeUpServer("linked")
    let elsewhere = folder("maptiles/elsewhere-maps")
    write("tile elsewhere", elsewhere.appendingPathComponent("world/tiles/0/x0/z0.prbm"))
    try? fm.removeItem(at: linked.appendingPathComponent("bluemap/web/maps"))
    try? fm.createSymbolicLink(at: linked.appendingPathComponent("bluemap/web/maps"), withDestinationURL: elsewhere)
    if let r = try? await Backups.create(on, root: linked, trigger: "manual") {
        check(r.mapTilesLeftOut == nil, "a maps folder that's a link isn't left out")
        let got = await list(archive(r, on))
        check(got.contains("bluemap/web/maps"), "the link is in the backup, as before the switch")
    } else { failures.append("the backup of the linked maps folder couldn't be made") }
    // A maps folder with something only a world has.
    let worldy = madeUpServer("worldy")
    write("a world", worldy.appendingPathComponent("bluemap/web/maps/odd/level.dat"))
    if let r = try? await Backups.create(on, root: worldy, trigger: "manual") {
        check(r.mapTilesLeftOut == nil, "a maps folder holding level.dat isn't left out")
        let got = await list(archive(r, on))
        check(got.contains("bluemap/web/maps/odd/level.dat"), "and that file is in the backup")
    } else { failures.append("the backup of the maps folder with a world in it couldn't be made") }
    // A linked bluemap folder above the maps.
    let linkedParent = madeUpServer("linked-parent")
    let parentElsewhere = folder("maptiles/elsewhere-bluemap")
    try? fm.moveItem(at: linkedParent.appendingPathComponent("bluemap/web"), to: parentElsewhere.appendingPathComponent("web"))
    try? fm.createSymbolicLink(at: linkedParent.appendingPathComponent("bluemap/web"), withDestinationURL: parentElsewhere.appendingPathComponent("web"))
    if let r = try? await Backups.create(on, root: linkedParent, trigger: "manual") {
        check(r.mapTilesLeftOut == nil, "maps under a linked folder aren't left out")
    } else { failures.append("the backup with a linked bluemap/web couldn't be made") }
    // No BlueMap at all.
    let plain = folder("maptiles/plain")
    write("level-name=world\n", plain.appendingPathComponent("server.properties"))
    write("a world", plain.appendingPathComponent("world/level.dat"))
    if let r = try? await Backups.create(on, root: plain, trigger: "manual") {
        check(r.mapTilesLeftOut == nil, "a server without BlueMap backs up as usual with the switch on")
    } else { failures.append("the backup of a server without BlueMap couldn't be made") }
    // The other scopes never held the maps, so the switch changes nothing there.
    for scope in [BackupScope.standard, .worlds] {
        if let r = try? await Backups.create(on, root: root, trigger: "manual", scope: scope) {
            check(r.mapTilesLeftOut == nil, "a \(scope.title) backup isn't marked")
        } else { failures.append("the \(scope.title) backup couldn't be made") }
    }
    // The Shelf keeps them whatever the switch says.
    if let r = try? await Backups.create(on, root: root, trigger: "shelved", mapTiles: .keep) {
        let got = await list(archive(r, on))
        check(r.mapTilesLeftOut == nil && got.contains("bluemap/web/maps/world/tiles/0/x0/z0.prbm"), "a backup that must keep the maps holds them with the switch on")
    } else { failures.append("the backup that keeps the maps couldn't be made") }
    // A clone that already left them out: the record says so, and a name the switch can't leave out is dropped.
    let clonedChoice = Backups.archived(["bluemap", "world"], profile: on, root: root)
    equal(clonedChoice.leftOut, ["bluemap/web/maps"], "the clone's plan leaves out the maps")
    check(clonedChoice.items.contains("bluemap/web/index.html") && clonedChoice.items.contains("world") && !clonedChoice.items.contains { $0.hasPrefix("bluemap/web/maps") }, "and keeps everything beside them: \(clonedChoice.items)")
    let unlistable = Backups.expanded(["bluemap"], leavingOut: ["bluemap/web/maps"], root: folder("maptiles/empty-root"))
    check(unlistable.items == ["bluemap"] && unlistable.leftOut.isEmpty, "a folder that can't be listed is kept whole, and not called left out: \(unlistable)")

    section("BlueMap maps switch (K1023 part F): a whole-folder restore keeps the server's own maps")
    let full = try? await Backups.create(off, root: root, trigger: "manual")
    write("new world", root.appendingPathComponent("world/level.dat"))
    write("new page", root.appendingPathComponent("bluemap/web/index.html"))
    write("new tile", root.appendingPathComponent("bluemap/web/maps/world/tiles/0/x1/z1.prbm"))
    write("added", root.appendingPathComponent("added-since.txt"))
    if let r = withoutMaps {
        var said: String?
        do { try await Backups.restore(r, profile: on, root: root) } catch { said = error.localizedDescription }
        check(said == nil, "the restore works: \(said ?? "")")
        equal(text(root.appendingPathComponent("world/level.dat")), "old world", "the world is back as it was")
        equal(text(root.appendingPathComponent("bluemap/web/index.html")), "old page", "BlueMap's web files are back as they were")
        check(!FileOps.exists(root.appendingPathComponent("added-since.txt")), "what was added since is gone")
        equal(text(root.appendingPathComponent("bluemap/web/maps/world/tiles/0/x0/z0.prbm")), "old tile", "the server's maps are kept")
        equal(text(root.appendingPathComponent("bluemap/web/maps/world/tiles/0/x1/z1.prbm")), "new tile", "including a tile drawn after the backup")
        check(noWork(root), "the restore's work folder is gone")
    }
    // A backup made with the switch off still puts its own maps back, as before.
    if let full {
        do { try await Backups.restore(full, profile: off, root: root) } catch { failures.append("the restore of the backup with maps failed: \(error.localizedDescription)") }
        check(!FileOps.exists(root.appendingPathComponent("bluemap/web/maps/world/tiles/0/x1/z1.prbm")), "a backup with maps replaces them with its own, as before the switch")
        equal(text(root.appendingPathComponent("bluemap/web/maps/world/tiles/0/x0/z0.prbm")), "old tile", "and its tiles are back")
        // An edited sidecar can't make a restore keep anything else: the world comes back from the archive.
        write("newer world", root.appendingPathComponent("world/level.dat"))
        var edited = full
        edited.mapTilesLeftOut = ["world", "../outside", "bluemap"]
        equal(Backups.keptMapFolders(edited), [], "only a folder the switch can leave out is ever kept")
        do { try await Backups.restore(edited, profile: off, root: root) } catch { failures.append("the restore with an edited record failed: \(error.localizedDescription)") }
        equal(text(root.appendingPathComponent("world/level.dat")), "old world", "a name the switch can't leave out is restored as usual")
        check(noWork(root), "no work folder is left")
    }

    section("BlueMap maps switch (K1023 part F): the maps are kept when the backup has no bluemap folder at all")
    let bare = folder("maptiles/bare")
    write("level-name=world\n", bare.appendingPathComponent("server.properties"))
    write("old world", bare.appendingPathComponent("world/level.dat"))
    write("old tile", bare.appendingPathComponent("bluemap/web/maps/world/tiles/0/x0/z0.prbm"))
    if let r = try? await Backups.create(on, root: bare, trigger: "manual") {
        let got = await list(archive(r, on))
        check(!got.contains { $0.hasPrefix("bluemap") }, "a bluemap folder holding only maps leaves nothing of it in the backup: \(got.sorted())")
        equal(r.mapTilesLeftOut ?? [], ["bluemap/web/maps"], "and the record says the maps were left out")
        write("new tile", bare.appendingPathComponent("bluemap/web/maps/world/tiles/0/x1/z1.prbm"))
        write("new world", bare.appendingPathComponent("world/level.dat"))
        do { try await Backups.restore(r, profile: on, root: bare) } catch { failures.append("the restore without a bluemap folder failed: \(error.localizedDescription)") }
        equal(text(bare.appendingPathComponent("world/level.dat")), "old world", "the world is back")
        equal(text(bare.appendingPathComponent("bluemap/web/maps/world/tiles/0/x1/z1.prbm")), "new tile", "the server's maps are still there")
        check(noWork(bare), "the restore's work folder is gone")
    } else { failures.append("the backup of a bluemap folder holding only maps couldn't be made") }

    section("BlueMap maps switch (K1023 part F): the setting and the record survive a save and load")
    let encoder = JSONEncoder()
    let decoder = JSONDecoder()
    encoder.dateEncodingStrategy = .iso8601
    decoder.dateDecodingStrategy = .iso8601
    var config = BackupConfig()
    let offJSON = String(decoding: (try? encoder.encode(config)) ?? Data(), as: UTF8.self)
    check(!offJSON.isEmpty && !offJSON.contains("mapTilesSetting"), "off writes no new key, so an existing profile file is unchanged")
    config.leavesOutMapTiles = true
    let onData = (try? encoder.encode(config)) ?? Data()
    check((try? decoder.decode(BackupConfig.self, from: onData))?.leavesOutMapTiles == true, "on survives a save and load")
    config.leavesOutMapTiles = false
    check(config.mapTilesSetting == nil, "turning it off stores nothing")
    if var object = (try? JSONSerialization.jsonObject(with: onData)) as? [String: Any] {
        object["mapTilesSetting"] = nil
        let old = try? JSONSerialization.data(withJSONObject: object)
        check(old.flatMap { try? decoder.decode(BackupConfig.self, from: $0) }?.leavesOutMapTiles == false, "a profile saved before the switch loads with it off")
    } else { failures.append("the backup settings couldn't be read back as JSON") }
    if let r = withoutMaps, let data = try? encoder.encode(r), var object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] {
        object["mapTilesLeftOut"] = nil
        let old = try? JSONSerialization.data(withJSONObject: object)
        let decoded = old.flatMap { try? decoder.decode(BackupRecord.self, from: $0) }
        check(decoded != nil && decoded?.mapTilesLeftOut == nil, "a sidecar from before the switch still loads, with nothing left out")
    }

    section("BlueMap maps switch (K1023 part F): the server's own backup and clone plan follow the switch")
    let served = madeUpServer("served")
    let servedBackups = folder("maptiles/served-backups")
    guard let c = try? await ServerController.adopt(root: served, name: "Made-up Map Server") else { failures.append("the made-up server for the map switch couldn't be adopted"); return }
    defer { c.stopTicker() }
    c.profile.lastPluginCheck = Date(); c.profile.software.lastCheck = Date()
    c.profile.backup.enabled = false
    try? Backups.claim(servedBackups, for: c.profile.id)
    c.profile.backup.destination = servedBackups.path
    c.profile.backup.leavesOutMapTiles = true
    let servedBefore = snapshot(served)
    if let r = try? await c.backupNow(trigger: "manual", scope: .everything) {
        let got = await list(archive(r, c.profile))
        check(!got.contains { $0.hasPrefix("bluemap/web/maps") } && got.contains("bluemap/web/index.html"), "a backup the server makes leaves out only the maps: \(got.sorted())")
        equal(r.mapTilesLeftOut ?? [], ["bluemap/web/maps"], "and its record says so")
    } else { failures.append("the server's own backup with the switch on couldn't be made") }
    equal(snapshot(served), servedBefore, "the server's files are as they were")
    let prepared = await c.prepareClone(scope: .everything, destination: servedBackups)
    if let plan = prepared.clone {
        let copied = plan.plan.held + plan.plan.after
        check(!copied.contains { $0.hasPrefix("bluemap/web/maps") } && copied.contains("bluemap/web/index.html"), "the clone copies everything beside the maps: \(copied)")
        equal(plan.mapTilesLeftOut, ["bluemap/web/maps"], "and says it left them out")
        ServerController.removeClone(plan.folder)
    } else { failures.append("the clone plan wasn't made: \(prepared.whyNot ?? "unknown")") }
    c.profile.backup.leavesOutMapTiles = false
    let unswitched = await c.prepareClone(scope: .everything, destination: servedBackups)
    if let plan = unswitched.clone {
        check((plan.plan.held + plan.plan.after).contains("bluemap") && plan.mapTilesLeftOut.isEmpty, "with the switch off the clone copies bluemap whole")
        ServerController.removeClone(plan.folder)
    }
    let clones = BackupClones.folder(besideServer: served)
    check(FileOps.children(clones).allSatisfy { !BackupClones.isCloneName($0.lastPathComponent) }, "no clone is left")
    try? fm.removeItem(at: clones)
}
