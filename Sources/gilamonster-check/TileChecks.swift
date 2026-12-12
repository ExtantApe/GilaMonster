import AppKit
import GilaMonsterCore
import GilaMonsterUI
import SwiftUI

// Rounded ratios and minimums from docs/tile-design/palette.py.
private let tileReport: [String: [(String, UInt32, UInt32, Double, Double)]] = [
    "bold-dark": [
        ("Page text", 0xF5EBDD, 0x131115, 15.92, 4.5),
        ("Muted text", 0xBDB3B8, 0x131115, 9.21, 4.5),
        ("Link", 0x7FD3D8, 0x131115, 10.92, 4.5),
        ("Tile text", 0xF5EBDD, 0x1E1C22, 14.31, 4.5),
        ("Muted text on tile", 0xBDB3B8, 0x1E1C22, 8.28, 4.5),
        ("Control outline", 0xA79EA6, 0x1E1C22, 6.50, 3.0),
        ("Control outline on page", 0xA79EA6, 0x131115, 7.23, 3.0),
        ("Teal tile text", 0xFFFFFF, 0x0E7C86, 4.95, 4.5),
        ("Amber tile text", 0xFFFFFF, 0xA85F00, 4.88, 4.5),
        ("Orange tile text", 0xFFFFFF, 0xC93E19, 5.02, 4.5),
        ("Button text on button", 0x1B191D, 0xF5EBDD, 14.80, 4.5),
        ("Button on teal tile", 0xFFFFFF, 0x0E7C86, 4.95, 3.0),
        ("Button on amber tile", 0xFFFFFF, 0xA85F00, 4.88, 3.0),
        ("Button text on tile button", 0x1B191D, 0xFFFFFF, 17.45, 4.5),
        ("Button on orange tile", 0xFFFFFF, 0xC93E19, 5.02, 3.0),
        ("Status tile text", 0xF5EBDD, 0x2A282C, 12.38, 4.5),
    ],
    "bold-light": [
        ("Page text", 0x2A282C, 0xF6EFE4, 12.78, 4.5),
        ("Muted text", 0x5C5560, 0xF6EFE4, 6.29, 4.5),
        ("Link", 0x0B5C63, 0xF6EFE4, 6.75, 4.5),
        ("Tile text", 0x2A282C, 0xFFFDF8, 14.36, 4.5),
        ("Muted text on tile", 0x5C5560, 0xFFFDF8, 7.07, 4.5),
        ("Control outline", 0x6E655C, 0xFFFDF8, 5.61, 3.0),
        ("Control outline on page", 0x6E655C, 0xF6EFE4, 5.00, 3.0),
        ("Teal tile text", 0xFFFFFF, 0x0E7C86, 4.95, 4.5),
        ("Amber tile text", 0xFFFFFF, 0xA85F00, 4.88, 4.5),
        ("Orange tile text", 0xFFFFFF, 0xC93E19, 5.02, 4.5),
        ("Button text on button", 0x2A282C, 0xFFFDF8, 14.36, 4.5),
        ("Button on teal tile", 0xFFFFFF, 0x0E7C86, 4.95, 3.0),
        ("Button on amber tile", 0xFFFFFF, 0xA85F00, 4.88, 3.0),
        ("Button text on tile button", 0x1B191D, 0xFFFFFF, 17.45, 4.5),
        ("Button on orange tile", 0xFFFFFF, 0xC93E19, 5.02, 3.0),
        ("Status tile text", 0xF5EBDD, 0x2A282C, 12.38, 4.5),
    ],
    "quiet-dark": [
        ("Page text", 0xF5EBDD, 0x131115, 15.92, 4.5),
        ("Muted text", 0xBDB3B8, 0x131115, 9.21, 4.5),
        ("Link", 0x7FD3D8, 0x131115, 10.92, 4.5),
        ("Tile text", 0xF5EBDD, 0x1E1C22, 14.31, 4.5),
        ("Muted text on tile", 0xBDB3B8, 0x1E1C22, 8.28, 4.5),
        ("Control outline", 0xA79EA6, 0x1E1C22, 6.50, 3.0),
        ("Control outline on page", 0xA79EA6, 0x131115, 7.23, 3.0),
        ("Teal chip glyph", 0x10181A, 0x52C0C7, 8.33, 4.5),
        ("Amber chip glyph", 0x1B1304, 0xF2A541, 8.97, 4.5),
        ("Orange chip glyph", 0x1F0D07, 0xF0845F, 7.30, 4.5),
        ("Teal chip on tile", 0x52C0C7, 0x1E1C22, 7.81, 3.0),
        ("Amber chip on tile", 0xF2A541, 0x1E1C22, 8.22, 3.0),
        ("Orange chip on tile", 0xF0845F, 0x1E1C22, 6.57, 3.0),
    ],
    "quiet-light": [
        ("Page text", 0x2A282C, 0xF6EFE4, 12.78, 4.5),
        ("Muted text", 0x5C5560, 0xF6EFE4, 6.29, 4.5),
        ("Link", 0x0B5C63, 0xF6EFE4, 6.75, 4.5),
        ("Tile text", 0x2A282C, 0xFFFDF8, 14.36, 4.5),
        ("Muted text on tile", 0x5C5560, 0xFFFDF8, 7.07, 4.5),
        ("Control outline", 0x6E655C, 0xFFFDF8, 5.61, 3.0),
        ("Control outline on page", 0x6E655C, 0xF6EFE4, 5.00, 3.0),
        ("Teal chip glyph", 0xFFFFFF, 0x0B5C63, 7.71, 4.5),
        ("Amber chip glyph", 0xFFFFFF, 0x9A5B00, 5.43, 4.5),
        ("Orange chip glyph", 0xFFFFFF, 0xA8310F, 6.75, 4.5),
        ("Teal chip on tile", 0x0B5C63, 0xFFFDF8, 7.58, 3.0),
        ("Amber chip on tile", 0x9A5B00, 0xFFFDF8, 5.34, 3.0),
        ("Orange chip on tile", 0xA8310F, 0xFFFDF8, 6.64, 3.0),
    ],
]

@MainActor func tileChecks() {
    section("Tile colors, displays and Home grid")
    for flavor in Palette.Flavor.allCases {
        for mode in Palette.Mode.allCases {
            let dark = mode == .dark || mode == .contrastDark
            let name = "\(flavor.rawValue)-\(dark ? "dark" : "light")"
            let report = Palette.tileReport(mode, flavor)
            let expected = tileReport[name] ?? []
            equal(report.map(\.label), expected.map { $0.0 }, "\(name) report includes every Python pair")
            for (row, reference) in zip(report, expected) {
                equal(row.foreground, reference.1, "\(name) \(row.label) foreground hex")
                equal(row.background, reference.2, "\(name) \(row.label) background hex")
                equal(row.use.minimum, reference.4, "\(name) \(row.label) minimum")
                equal((row.ratio * 100).rounded() / 100, reference.3, "\(name) \(row.label) Python ratio")
                check(row.ratio >= row.use.minimum, "\(name) \(row.label) passes")
            }
            for hue in Palette.TileHue.allCases {
                for row in Palette.tileChecks(hue, mode, flavor) {
                    check(row.ratio >= row.use.minimum, "\(name) \(hue) \(row.label) passes")
                }
            }
        }
    }

    equal(SegmentBar(filled: 4, total: 8).summary, "Four of eight segments filled", "segments speak their counts")
    equal(DayBars(values: [0, 1, 2, 0, 1, 0, 3]).summary, "Backups over seven days: zero, one, two, zero, one, zero, three", "bars speak each day")
    equal(AvatarRow(names: ["Alex", "Mossy"], slots: 4).summary, "Two of four player slots occupied: Alex, Mossy", "avatars speak names and counts")
    equal(PipRow(filled: 3, total: 5, updates: 1).summary, "Three of five slots filled, one update ready", "pips speak counts and updates")
    let empty = SubTile(label: "End", value: "0", style: .empty)
    let update = SubTile(label: "BlueMapMini", value: "0.5.1", style: .update)
    equal(empty.summary, "End, zero, Empty", "empty status speaks zero and state")
    equal(update.summary, "BlueMapMini, 0.5.1, Update ready", "update status speaks version and state")
    equal(SubTile(label: "Size", value: "1.2 GB").summary, "Size, one point two GB", "sub-tiles spell out a measurement")
    check(!empty.style.stroke.dash.isEmpty && update.style.stroke.dash.isEmpty && update.style.stroke.lineWidth > empty.style.stroke.lineWidth,
          "empty status is dashed and update has a heavier solid outline")

    let sample = TileView(hue: .amber, icon: "gearshape", title: "Settings", value: "4", unit: "GB memory",
                          button: "See settings", display: SegmentBar(filled: 4, total: 8), action: {})
    equal(sample.accessibilityReadingOrder, ["Settings", "4 GB memory", "Four of eight segments filled", "See settings"],
          "tile group orders title, value, display and button")
    let actionOnly = TileView(hue: .neutral, icon: "power", title: "Server", button: "Stop", action: {})
    equal(actionOnly.accessibilityReadingOrder, ["Server", "Stop"], "the group skips absent content")
    check(TileButtonStyle.focusStroke(focused: true) > 0 && TileButtonStyle.focusStroke(focused: false) == 0,
          "keyboard focus has a visible outline")
    let sourceURL = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("GilaMonster/TileView.swift")
    let source = (try? String(contentsOf: sourceURL, encoding: .utf8)) ?? ""
    equal(source.components(separatedBy: ".accessibilityElement(children: .contain)").count, 2,
          "each tile contains one accessibility group")
    check(source.contains("Button(action: action)") && source.contains(#"@Environment(\.isFocused)"#)
          && source.contains("focusStroke(focused: focused)"), "the native button draws the ring from keyboard focus")

    for flavor in Palette.Flavor.allCases {
        for dark in [false, true] {
            for factor in [1.0, 1.5, 2.0] {
                withTilePreviewSettings(flavor: flavor, textFactor: factor) {
                    for width in [CGFloat(360), 1200] {
                        let margin: CGFloat = 8
                        let preview = TilePreview().frame(width: width)
                            .padding(margin)
                            .background(Color(nsColor: .windowBackgroundColor))
                            .environment(\.colorScheme, dark ? .dark : .light)
                        let renderer = ImageRenderer(content: preview)
                        let name = "\(flavor) dark=\(dark) \(factor)x, \(width) points"
                        guard let image = renderer.cgImage, image.width == Int(width + 2 * margin), image.height > 0 else {
                            check(false, "\(name): Home grid renders at the proposed width")
                            continue
                        }
                        let bitmap = NSBitmapImageRep(cgImage: image)
                        let m = Int(margin)
                        if width == 360 {
                            let mode: Palette.Mode = dark ? .dark : .light
                            let fills = Palette.TileHue.allCases.map { Palette.tile($0).fill.hex(mode, flavor) }
                            let column = (0..<image.height).map { y -> Bool in
                                // The renderer's bitmap already has an sRGB profile.
                                guard let pixel = bitmap.colorAt(x: m + 12, y: y) else { return false }
                                let red = Int((pixel.redComponent * 255).rounded())
                                let green = Int((pixel.greenComponent * 255).rounded())
                                let blue = Int((pixel.blueComponent * 255).rounded())
                                return fills.contains { fill in
                                    abs(red - Int(fill >> 16)) <= 2 && abs(green - Int(fill >> 8 & 255)) <= 2
                                        && abs(blue - Int(fill & 255)) <= 2
                                }
                            }
                            // Ignore short matches along antialiased corners.
                            var run = 0
                            var rows = 0
                            for matches in column {
                                run = matches ? run + 1 : 0
                                if run == 24 { rows += 1 }
                            }
                            equal(rows, 7, "\(name): all seven tiles reflow into one column")
                        }
                        for column in [m - 1, m + Int(width)] {
                            let pixels = (0..<image.height).compactMap { y in
                                bitmap.colorAt(x: column, y: y)?.usingColorSpace(.deviceRGB).map {
                                    (Int($0.redComponent * 255), Int($0.greenComponent * 255), Int($0.blueComponent * 255))
                                }
                            }
                            check(pixels.count == image.height && !Overflow.edgeHasContent(pixels),
                                  "\(name): tile content stays inside the grid edge")
                        }
                    }
                }
            }
        }
    }
}

private struct TilePreview: View {
    var body: some View {
        TileGrid {
            TileView(hue: .neutral, icon: "power", title: "Server", value: "20", unit: "ticks per second",
                     button: "Stop", buttonIcon: "stop", navigates: false,
                     display: SegmentBar(filled: 10, total: 10), action: {})
            TileView(hue: .teal, icon: "checkmark.shield", title: "Players", value: "3", unit: "online",
                     button: "See players", display: AvatarRow(names: ["Alex", "Mossy", "Riley"], slots: 5), action: {})
            TileView(hue: .amber, icon: "shippingbox", title: "Backups", value: "14:40", unit: "last backup",
                     button: "See backups", display: DayBars(values: [0, 1, 2, 0, 1, 0, 3]), action: {})
            TileView(hue: .orange, icon: "puzzlepiece.extension", title: "Plugins", value: "1", unit: "update ready",
                     button: "See plugins", display: PluginPreview(), action: {})
            TileView(hue: .teal, icon: "globe", title: "Worlds", value: "3", unit: "loaded",
                     button: "See worlds", display: SubTile(label: "End", value: "0", style: .empty), action: {})
            TileView(hue: .amber, icon: "gearshape", title: "Settings", value: "4", unit: "GB memory",
                     button: "See settings", display: SegmentBar(filled: 4, total: 8), action: {})
            TileView(hue: .orange, icon: "terminal", title: "Console",
                     button: "Open console", display: SubTile(label: "Last line", value: "> ready"), action: {})
        }
    }
}

private struct PluginPreview: TileDisplay {
    let pips = PipRow(filled: 4, total: 6, updates: 1)
    let status = SubTile(label: "BlueMapMini", value: "0.5.1", style: .update)

    var summary: String { pips.summary + ". " + status.summary }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            pips
            status
        }
    }
}
