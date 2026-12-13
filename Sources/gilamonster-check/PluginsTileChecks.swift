import AppKit
@testable import GilaMonsterCore
import GilaMonsterUI
import SwiftUI

private func pluginFixture(_ file: String, name: String = "Alpha", version: String = "1.0") -> InstalledPlugin {
    InstalledPlugin(fileName: file, enabled: true, descriptor: PluginDescriptor(name: name, version: version), digests: nil, size: 2048)
}

@MainActor private func pluginsTileContrastChecks() {
    section("Plugins tile contrast")
    for mode in Palette.Mode.allCases {
        for flavor in Palette.Flavor.allCases {
            let colors = Palette.tile(.teal, increased: mode.isContrast)
            func verify(_ name: String, _ foreground: Palette.Swatch, _ background: Palette.Swatch, _ minimum: Double) {
                let ratio = Palette.contrast(foreground.hex(mode, flavor), background.hex(mode, flavor))
                check(ratio >= minimum, "Plugins \(mode) \(flavor) \(name): \(ratio) >= \(minimum)")
            }
            func checkText(_ name: String, _ role: TileContentRole) {
                let pair = role.pair(in: colors)
                verify(name, pair.text, pair.fill, 4.5)
            }
            checkText("Hint", TileViewContentColors.hint)
            checkText("Fact label", TileViewContentColors.factLabel)
            checkText("Fact value", TileViewContentColors.factValue)
            checkText("Disclosure and action labels", TileViewContentColors.control)
            checkText("Menu labels", .control)
            for tone in Tone.allCases {
                checkText("\(tone) callout title, icon and detail", TileViewContentColors.calloutText(tone))
                verify("\(tone) callout border", TileViewContentColors.calloutBorder(tone).pair(in: colors).text, colors.fill, 3)
            }
            verify("Installed border", PluginInstalledTile<EmptyView>.borderRole.pair(in: colors).text, colors.fill, 3)
            verify("Update text", colors.text, colors.statusUpdateFill, 4.5)
            verify("Update border against update fill", colors.text, colors.statusUpdateFill, 3)
            verify("Update border against tile fill", colors.text, colors.fill, 3)
            verify("Progress tint", PluginTileProgress.tintRole.pair(in: colors).text, colors.fill, 3)
            verify("Control outline", colors.control, colors.fill, 3)
            verify("Focus ring", colors.focusRing, colors.fill, 3)
        }
    }
}

@MainActor func pluginsTileReflowChecks() {
    section("Plugins tile reflow")
    let plugin = pluginFixture("alpha.jar", name: "Alpha Adventure and Permissions")
    var snapshot = PluginsTileSnapshot()
    snapshot.plugins = [plugin]
    var record = PluginRecord()
    record.available = UpdateCandidate(version: "2.0", upstreamID: "2", downloadURL: "https://example.test/alpha.jar",
                                       compatibility: Compatibility(.unknown, "The source does not give compatibility information for this Minecraft version. Test this update before installing it on your server."))
    snapshot.records[plugin.key] = record
    snapshot.checking = true
    snapshot.failures[plugin.id] = "The plugin download failed. Check the source before trying again."
    let tiles = pluginsTiles(snapshot)
    for factor in [1.0, 1.5, 2.0] {
        withTilePreviewSettings(flavor: .bold, textFactor: factor) {
            for width in [CGFloat(320), 940] {
                let board = PluginsTileBoard(tiles: tiles) {
                    EmptyView()
                } controls: {
                    PluginTileProgress(title: "Checking for updates", progress: 0.5)
                } updates: {
                    ForEach(tiles.updates) { row in
                        PluginUpdateTile(row: row, trialBlocked: "Wait for the current test copy.", test: {}, update: {})
                    }
                } installed: {
                    ForEach(tiles.rows) { row in
                        PluginInstalledTile(row: row, expanded: true) {
                            PluginRemovalButton(plugin: row.plugin, actionName: row.actionName, remove: {})
                        }
                    }
                }
                let preview = board.frame(width: width).padding(8).background(Color(nsColor: .windowBackgroundColor))
                guard let image = ImageRenderer(content: preview).cgImage,
                      image.width == Int(width + 16), image.height > 0 else {
                    check(false, "Plugins renders at \(width) points and \(factor)x")
                    continue
                }
                let bitmap = NSBitmapImageRep(cgImage: image)
                for x in [7, Int(width) + 8] {
                    let verticalRange = 1..<(image.height - 1)
                    let pixels = verticalRange.compactMap { y -> (Int, Int, Int)? in
                        // ImageRenderer can add transparent rows above and below the view.
                        guard let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB),
                              color.alphaComponent > 0.99 else { return nil }
                        return (Int(color.redComponent * 255), Int(color.greenComponent * 255), Int(color.blueComponent * 255))
                    }
                    check(!pixels.isEmpty && !Overflow.edgeHasContent(pixels),
                          "Plugins warnings and controls stay inside the edge at \(width) points and \(factor)x")
                }
            }
        }
    }
}

@MainActor func pluginsTileChecks() {
    section("Plugins tile contents")
    let alpha = pluginFixture("alpha.jar")
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    var snapshot = PluginsTileSnapshot()
    equal(pluginsTiles(snapshot).installedCount, 0, "empty inventory")
    equal(pluginsTiles(snapshot).updateCount, nil, "empty inventory has no update results")
    snapshot.supportsPlugins = false
    equal(pluginsTiles(snapshot).installedCount, nil, "unsupported inventory has no count")
    snapshot.supportsPlugins = true
    snapshot.plugins = [alpha]
    equal(pluginsTiles(snapshot).installedCount, 1, "one installed plugin")
    equal(pluginsTiles(snapshot).rows.first?.state, "No source", "unchecked plugin has a truthful state")
    var record = PluginRecord()
    record.source = .modrinth(project: "alpha", allowBeta: false)
    snapshot.records[alpha.key] = record
    equal(pluginsTiles(snapshot).rows.first?.state, "Not checked yet", "a source alone does not prove currency")
    record.lastCheck = now.addingTimeInterval(-3600)
    snapshot.records[alpha.key] = record
    equal(pluginsTiles(snapshot, now: now).updateCount, 0, "checked inventory is up to date")
    let recent = pluginsTiles(snapshot, now: now).rows.first?.checked
    check(recent != pluginsTiles(snapshot, now: now.addingTimeInterval(7200)).rows.first?.checked, "relative checks refresh")
    record.available = UpdateCandidate(version: "2.0", upstreamID: "2", downloadURL: "https://example.test/alpha.jar",
                                       compatibility: Compatibility(.compatible, "Tagged for this Minecraft version"))
    snapshot.records[alpha.key] = record
    equal(pluginsTiles(snapshot).updates.map(\.id), [alpha.id], "real update appears")
    snapshot.queued = [alpha.id]
    equal(pluginsTiles(snapshot).rows.first?.state, "Update queued", "waiting bulk updates are distinct from active installs")
    check(pluginsTiles(snapshot).updateAllBlocked != nil, "a second review cannot start during an install")
    snapshot.queued = []
    snapshot.installing = [alpha.id]
    equal(pluginsTiles(snapshot).rows.first?.state, "Installing update", "in-flight update is visible")
    check(pluginsTiles(snapshot).updates.first?.updateBlocked != nil, "duplicate installation has a reason")
    snapshot.installing = []
    snapshot.failures[alpha.id] = "The download failed at https://example.test/alpha.jar"
    equal(pluginsTiles(snapshot).rows.first?.state, "Update failed", "failed update appears by the plugin")
    check(pluginsTiles(snapshot).messages.contains { $0.title == "Update failed for plugin Alpha" }, "failure also appears above tiles")
    check(pluginsTiles(snapshot).rows.first?.failure?.contains("example.test") == false, "addresses are hidden")
    snapshot.failures = [:]
    record.lastError = "The source did not respond."
    snapshot.records[alpha.key] = record
    check(pluginsTiles(snapshot).messages.contains { $0.title == "Update check failed for plugin Alpha" },
          "a source check failure appears above the tiles even when an older offer exists")
    record.lastError = nil
    snapshot.records[alpha.key] = record
    snapshot.pending = [PendingChange(kind: .pluginRemove(fileName: alpha.fileName), summary: "Remove Alpha")]
    equal(pluginsTiles(snapshot).rows.first?.state, "Removal pending", "queued removal is visible")
    check(pluginsTiles(snapshot).restoreBlocked != nil, "running server has a restore reason")
    snapshot.stopped = true
    equal(pluginsTiles(snapshot).restoreBlocked, nil, "stopped server can restore")
    snapshot.plugins = [alpha, pluginFixture("other.jar"), pluginFixture("unknown.jar", name: "Unknown", version: "")]
    let many = pluginsTiles(snapshot)
    equal(many.installedCount, 3, "many installed plugins")
    equal(Set(many.rows.map(\.actionName)).count, 3, "duplicate names have distinct action names")
    equal(many.rows.last?.version, nil, "unknown version is omitted")
    check(many.updates.allSatisfy { $0.updateRefused && $0.updateBlocked != nil }, "duplicate jars retain the install guard")
    record.available = nil
    snapshot.records[alpha.key] = record
    equal(pluginsTiles(snapshot).updateCount, nil, "an unchecked plugin keeps the zero-update count unknown")

    let confirmation = requiredPluginRemovalConfirmation(for: alpha)
    equal(confirmation.title, "Remove Alpha?", "remove uses the existing confirmation")
    equal(confirmation.button, "Remove", "confirmation retains destructive action")
    equal(confirmation.message, "The jar moves to an archive you can restore from. The plugin's settings folder is left alone.",
          "confirmation retains archive and settings information")
    let app = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("GilaMonster")
    let viewsSource = (try? String(contentsOf: app.appendingPathComponent("PluginsTileViews.swift"), encoding: .utf8)) ?? ""
    let views = viewsSource.filter { !$0.isWhitespace }
    check(views.contains("PluginRemovalButton(plugin:plugin,actionName:row.actionName){Task{awaitserver.removePlugin(plugin)}}"),
          "Plugin details route removal through the shared button")
    equal(views.components(separatedBy: "removePlugin(").count, 2, "Plugin details have one removal path")
    let buttonSource = viewsSource.components(separatedBy: "struct PluginRemovalButton: View {").last ?? ""
    let button = buttonSource.filter { !$0.isWhitespace }
    let trigger = #"PluginTileButton("Removeplugin\(actionName)…",icon:"archivebox"){confirm=true}"#
    let dialog = ".confirmationDialog(confirmation.title,isPresented:$confirm,presenting:confirmation)"
    check(button.contains(trigger + dialog + "{confirmationinButton(confirmation.button,role:.destructive,action:remove)"),
          "The Remove control opens the required confirmation and only its destructive button removes")
    check(button.contains("letconfirmation=requiredPluginRemovalConfirmation(for:plugin)"),
          "Remove uses the shared confirmation decision")
    let callbackReferences = buttonSource.split { !$0.isLetter && !$0.isNumber && $0 != "_" }
        .filter { $0 == "remove" }
    // The property, initializer parameter and assignment account for four references.
    equal(callbackReferences.count, 5, "Only the dialog's destructive button uses the Remove callback")

    let page = ((try? String(contentsOf: app.appendingPathComponent("PluginsTilePage.swift"), encoding: .utf8)) ?? "")
        .filter { !$0.isWhitespace }
    let busyGuard = "guardinstalling.isEmpty,queued.isEmptyelse{"
    let busyMessage = #"letmessage="Aninstallisalreadyrunning.Waitforittofinish.""#
    check(page.contains("UpdateAllSheet(server:server,items:server.updateAllItems,onInstall:install)")
          && page.contains(busyGuard + busyMessage + "installBlockedMessage=messageAnnouncer.say(message,always:true)return}"),
          "A rejected install sets and announces the busy message")
    let board = page.components(separatedBy: "structPluginsTileBoard<").last ?? ""
    let messagesUnderHeading = #"PageHeading\(title:"Plugins",subtitle:software\).*messagesTileSurface"#
    check(page.contains("ifletinstallBlockedMessage{Callout(tone:.warning,title:installBlockedMessage,")
          && page.contains("PluginsTileBoard(tiles:tiles,software:server.profile.software.label){pageMessages(tiles)")
          && board.range(of: messagesUnderHeading, options: .regularExpression) != nil,
          "The Plugins heading area shows the busy message")
    pluginsTileContrastChecks()
}
