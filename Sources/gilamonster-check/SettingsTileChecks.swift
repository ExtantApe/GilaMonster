import AppKit
import GilaMonsterCore
import GilaMonsterUI
import SwiftUI

@MainActor func settingsTileChecks() {
    section("Settings tiles")
    var state = SettingsTileSnapshot()
    let defaults = settingsTiles(state)
    check(defaults.pixelFont && defaults.updates && defaults.notifications && !defaults.sessionAccess, "Settings toggle defaults")
    equal(defaults.modules, Set(AppModule.allCases.filter { !$0.startsOff }), "Feature defaults")
    equal(defaults.appearance, .system, "Match System default")
    equal(defaults.flavor, .bold, "Bold default")
    equal(defaults.awayBlocked, "Turn on session access first.", "Away pass blocked with access off")
    state.pixelFont = false
    state.updates = false
    state.notifications = false
    state.sessionAccess = true
    state.modules = Set(AppModule.allCases.filter(\.startsOff))
    state.flavor = .quiet
    state.appearance = .dark
    state.serversFolder = "~/A/B"
    state.failures[.folder] = "Could not change the servers folder."
    let changed = settingsTiles(state)
    check(!changed.pixelFont && !changed.updates && !changed.notifications && changed.sessionAccess, "Every toggle reports its changed value")
    equal(changed.modules, state.modules, "Every feature reports its changed value")
    equal(changed.flavor, .quiet, "Quiet is selected")
    equal(changed.appearance, .dark, "Dark is selected")
    equal(changed.serversFolder, "~/A/B", "The full folder path is spoken")
    equal(changed.wrappingServersFolder, "~/\u{200B}A/\u{200B}B", "The folder path can wrap at each slash")
    equal(changed.awayBlocked, nil, "Away pass available with access on")
    equal(changed.failures[.folder], "Could not change the servers folder.", "Error beside folder")
    equal(changed.messages, ["Could not change the servers folder."], "Error at heading")
    state.sessionAccess = false
    state.awayActive = true
    equal(settingsTiles(state).awayBlocked, nil, "An active pass can still be ended")
    check(settingsStandingBlocked(childrenMayPlay: true) != nil, "The children mark blocks standing permission")
    equal(settingsStandingBlocked(childrenMayPlay: false), nil, "Standing permission can be changed after clearing the mark")

    let confirmations: [(SessionAccessChange, String, String, String)] = [
        (.enableAccess, "Turn on session access?", "Turn On Session Access", "Programs running as your macOS account"),
        (.clearChildrenMark("Example"), "Clear \"Children may play here\" for Example?", "Clear the Children Mark", "without asking"),
        (.renewToken, "Make a new token?", "Make New Token", "Anything holding the old token is refused")
    ]
    for (change, title, button, consequence) in confirmations {
        var commits = 0
        var presentations = 0
        for response in [NSApplication.ModalResponse.abort, .alertSecondButtonReturn, .alertFirstButtonReturn] {
            confirmSessionAccessChange(change, present: { alert in
                presentations += 1
                equal(alert.buttons.map(\.title), [button, "Cancel"], "Confirm and cancel are available")
                equal(alert.messageText, title, "Confirmation names the change")
                check(alert.informativeText.contains(consequence), "Confirmation shows the consequence of proceeding")
                return response
            }) { commits += 1 }
            equal(commits, response == .alertFirstButtonReturn ? 1 : 0, "Only consent commits the change")
        }
        equal(presentations, 3, "Every attempt presents the required confirmation")
    }

    let source = (try? String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .deletingLastPathComponent().appendingPathComponent("GilaMonster/SessionAccessSection.swift"), encoding: .utf8)) ?? ""
    let view = source.filter { !$0.isWhitespace }
    for (action, effect) in [
        ("enableAccess", "settings.enabled=true;save()"),
        ("clearChildrenMark(server.displayName)", "setMark(server,false)"),
        ("renewToken", "makingToken=truetokenError=nilTask{defer{makingToken=false}do{tryawaitservice.newToken()}")
    ] {
        check(view.contains("confirmSessionAccessChange(.\(action)){\(effect)"),
              "The view gates \(action) with its confirmation")
    }
    for effect in ["settings.enabled=true", "setMark(server,false)", "service.newToken()"] {
        equal(view.components(separatedBy: effect).count, 2, "The view has a single path to \(effect)")
    }
    for title in ["Text(name)", #"Text("Askfirst")"#, #"Text("Fromtheoldlist")"#] {
        let modifiers = ".type(.label(.semibold)).foregroundStyle(Theme.muted).padding(.top,4)"
        check(view.contains(title + modifiers + ".accessibilityAddTraits(.isHeader)"),
              "\(title) has the heading trait in Session access")
    }
    for tier in ["Read", "Saves and reloads"] {
        check(source.contains("tier(\"\(tier)\","), "The \(tier) heading uses the tier view")
    }

    for mode in Palette.Mode.allCases {
        for flavor in Palette.Flavor.allCases {
            for hue in settingsTileHues {
                let colors = Palette.tile(hue, increased: mode.isContrast)
                func verify(_ label: String, _ foreground: Palette.Swatch, _ background: Palette.Swatch, _ minimum: Double) {
                    let ratio = Palette.contrast(foreground.hex(mode, flavor), background.hex(mode, flavor))
                    check(ratio >= minimum, "Settings \(hue) \(mode) \(flavor) \(label) needs \(minimum), got \(ratio)")
                }
                for role in [TileViewContentColors.hint, TileViewContentColors.factValue, TileViewContentColors.control] {
                    let pair = role.pair(in: colors)
                    verify("content text", pair.text, pair.fill, 4.5)
                }
                for tone in Tone.allCases {
                    let pair = TileViewContentColors.calloutText(tone).pair(in: colors)
                    verify("\(tone) callout text", pair.text, pair.fill, 4.5)
                    verify("\(tone) callout border", TileViewContentColors.calloutBorder(tone).pair(in: colors).text, colors.fill, 3)
                }
                verify("outline", colors.control, colors.fill, 3)
                verify("control icon tint", colors.buttonText, colors.buttonFill, 3)
                verify("tile icon outline", colors.display, colors.fill, 3)
                verify("tile icon glyph", colors.chipGlyph, colors.chipFill, 4.5)
                if mode.isContrast { verify("increased tile edge", colors.edge, colors.fill, 3) }
                verify("focus", colors.focusRing, colors.fill, 3)
            }
        }
    }
}

@MainActor func settingsTileReflowChecks() {
    section("Settings tile reflow")
    var state = SettingsTileSnapshot()
    state.failures[.folder] = "Could not change the servers folder. Choose a folder you can write to."
    state.serversFolder = "~/Servers/Survival/Long folder name for a server collection"
    for (factor, wideColumns) in [(1.0, 4), (1.5, 2), (2.0, 1)] {
        withTilePreviewSettings(flavor: .bold, textFactor: factor) {
            for width in [CGFloat(320), 1240] {
                let board = SettingsTileBoard(tiles: settingsTiles(state), actions: .preview)
                let preview = board.frame(width: width).padding(8).background(Color(nsColor: .windowBackgroundColor))
                guard let image = ImageRenderer(content: preview).cgImage,
                      image.width == Int(width + 16), image.height > 2 else {
                    check(false, "Settings renders at \(width) and \(factor)x")
                    continue
                }
                let bitmap = NSBitmapImageRep(cgImage: image)
                for x in [7, Int(width) + 8] {
                    let pixels = (1..<(image.height - 1)).compactMap { y -> (Int, Int, Int)? in
                        guard let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB),
                              color.alphaComponent > 0.99 else { return nil }
                        return (Int(color.redComponent * 255), Int(color.greenComponent * 255), Int(color.blueComponent * 255))
                    }
                    check(!pixels.isEmpty && !Overflow.edgeHasContent(pixels), "Settings fits at \(width) and \(factor)x")
                }
                let columns = TileGridColumns(width: width - 32, textScale: factor,
                                              maximum: settingsColumnLimit(textScale: factor, maximum: 4))
                let expected = width == 320 ? 1 : wideColumns
                equal(columns.count, expected, "Settings column count at \(width) and \(factor)x")
            }
        }
    }
}
