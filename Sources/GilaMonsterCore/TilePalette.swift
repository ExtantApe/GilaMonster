// Tile colors from docs/tile-design/palette.py.
extension Palette {
    public enum TileHue: CaseIterable, Sendable { case teal, amber, orange, neutral }

    public struct TileColors: Sendable {
        public let fill, text, muted, edge, control: Swatch
        public let chipFill, chipGlyph, display, displayText: Swatch
        public let statusFill, statusUpdateFill, statusBorder: Swatch
        public let buttonFill, buttonText: Swatch
        public var focusRing: Swatch { text }
    }

    private static let tilePage = Swatch(0xF6EFE4, 0x131115)
    private static let tileSurface = Swatch(0xFFFDF8, 0x1E1C22)
    private static let tileInk = Swatch(0x2A282C, 0xF5EBDD)
    private static let tileMuted = Swatch(0x5C5560, 0xBDB3B8)
    private static let tileEdge = Swatch(0xDDD0BD, 0x3A363E)
    private static let tileOutline = Swatch(0x6E655C, 0xA79EA6)
    private static let tileLink = Swatch(0x0B5C63, 0x7FD3D8)
    private static let tileWhite = Swatch(0xFFFFFF, 0xFFFFFF)
    private static let tileOnWhite = Swatch(0x1B191D, 0x1B191D)
    private static let tileBasalt = Swatch(0x2A282C, 0x2A282C)
    private static let tileCream = Swatch(0xF5EBDD, 0xF5EBDD)
    private static let tilePageButton = Swatch(0xFFFDF8, 0xF5EBDD)
    private static let tilePageButtonText = Swatch(0x2A282C, 0x1B191D)

    private static let tileColors: [TileHue: TileColors] = {
        func fixed(_ hex: UInt32) -> Swatch { Swatch(hex, hex) }

        func combine(_ bold: Swatch, _ quiet: Swatch) -> Swatch {
            Swatch(bold: (bold.light, bold.dark, bold.light, bold.dark),
                   quiet: (quiet.light, quiet.dark, quiet.light, quiet.dark))
        }

        func tile(fill: UInt32, text: Swatch = tileWhite, chip: Swatch, glyph: Swatch,
                  status: UInt32, update: UInt32, border: UInt32) -> TileColors {
            let ground = fixed(fill)
            return TileColors(
                fill: combine(ground, tileSurface), text: combine(text, tileInk),
                muted: combine(text, tileMuted), edge: combine(ground, tileEdge),
                control: combine(tileWhite, tileOutline), chipFill: combine(text, tileSurface),
                chipGlyph: combine(ground, chip), display: combine(text, chip),
                displayText: combine(ground, glyph),
                statusFill: combine(fixed(status), Swatch(0xE5E3E0, 0x383538)),
                statusUpdateFill: combine(fixed(update), Swatch(0xD0CECB, 0x4D4A4B)),
                statusBorder: combine(fixed(border), Swatch(0x7F7D7E, 0x9F9892)),
                buttonFill: combine(tileWhite, tileSurface), buttonText: combine(tileOnWhite, tileInk))
        }

        let teal = Swatch(0x0B5C63, 0x52C0C7)
        let tealGlyph = Swatch(0xFFFFFF, 0x10181A)
        return [
            .teal: tile(fill: 0x0E7C86, chip: teal, glyph: tealGlyph,
                        status: 0x0C6D76, update: 0x0B6169, border: 0x9FCBCF),
            .amber: tile(fill: 0xA85F00, chip: Swatch(0x9A5B00, 0xF2A541), glyph: Swatch(0xFFFFFF, 0x1B1304),
                         status: 0x945400, update: 0x834A00, border: 0xDCBF99),
            .orange: tile(fill: 0xC93E19, chip: Swatch(0xA8310F, 0xF0845F), glyph: Swatch(0xFFFFFF, 0x1F0D07),
                          status: 0xB13716, update: 0x9D3014, border: 0xE9B2A3),
            .neutral: tile(fill: tileBasalt.light, text: tileCream, chip: teal, glyph: tealGlyph,
                           status: 0x252327, update: 0x211F22, border: 0xA49D96),
        ]
    }()

    public static func tile(_ hue: TileHue) -> TileColors { tileColors[hue]! }

    public static func tileEdgeWidth(increased: Bool) -> Double { increased ? 2 : 1 }
    public static func tileButtonEdgeWidth(increased: Bool) -> Double { increased ? 3 : 2 }

    public static func tile(_ hue: TileHue, increased: Bool) -> TileColors {
        guard increased else { return tile(hue) }
        return increasedTileColors
    }

    private static let increasedTileColors: TileColors = {
        let ink = Swatch(tileOnWhite.light, tileWhite.dark)
        return TileColors(
            fill: tileSurface, text: ink, muted: ink, edge: ink, control: ink,
            chipFill: ink, chipGlyph: tileSurface, display: ink, displayText: tileSurface,
            statusFill: tileSurface, statusUpdateFill: tileSurface, statusBorder: ink,
            buttonFill: tileSurface, buttonText: ink)
    }()

    public struct TileContrast {
        public let label: String
        public let foreground, background: UInt32
        public let use: Use
        public var ratio: Double { Palette.contrast(foreground, background) }
    }

    private static func tilePair(_ label: String, _ fg: Swatch, _ bg: Swatch, _ use: Use,
                                 _ mode: Mode, _ flavor: Flavor) -> TileContrast {
        TileContrast(label: label, foreground: fg.hex(mode, flavor), background: bg.hex(mode, flavor), use: use)
    }

    /// Mirrors the approved Python report, including its page context.
    public static func tileReport(_ mode: Mode, _ flavor: Flavor) -> [TileContrast] {
        func pair(_ label: String, _ fg: Swatch, _ bg: Swatch, _ use: Use = .text) -> TileContrast {
            tilePair(label, fg, bg, use, mode, flavor)
        }
        var report = [
            pair("Page text", tileInk, tilePage), pair("Muted text", tileMuted, tilePage),
            pair("Link", tileLink, tilePage), pair("Tile text", tileInk, tileSurface),
            pair("Muted text on tile", tileMuted, tileSurface),
            pair("Control outline", tileOutline, tileSurface, .ui),
            pair("Control outline on page", tileOutline, tilePage, .ui),
        ]
        let namedHues: [(String, TileHue)] = [("Teal", .teal), ("Amber", .amber), ("Orange", .orange)]
        if flavor == .bold {
            report += namedHues.map { pair("\($0.0) tile text", tile($0.1).text, tile($0.1).fill) }
            report += [
                pair("Button text on button", tilePageButtonText, tilePageButton),
                pair("Button on teal tile", tileWhite, tile(.teal).fill, .ui),
                pair("Button on amber tile", tileWhite, tile(.amber).fill, .ui),
                pair("Button text on tile button", tileOnWhite, tileWhite),
                pair("Button on orange tile", tileWhite, tile(.orange).fill, .ui),
                pair("Status tile text", tileCream, tileBasalt),
            ]
        } else {
            report += namedHues.map { pair("\($0.0) chip glyph", tile($0.1).displayText, tile($0.1).display) }
            report += namedHues.map { pair("\($0.0) chip on tile", tile($0.1).display, tile($0.1).fill, .ui) }
        }
        return report
    }

    public static func tileChecks(_ hue: TileHue, _ mode: Mode, _ flavor: Flavor) -> [TileContrast] {
        let t = tile(hue, increased: mode.isContrast)
        func pair(_ label: String, _ fg: Swatch, _ bg: Swatch, _ use: Use = .text) -> TileContrast {
            tilePair(label, fg, bg, use, mode, flavor)
        }
        var pairs = [
            pair("Title", t.text, t.fill), pair("Value", t.text, t.fill),
            pair("Muted text", t.muted, t.fill), pair("Button label", t.buttonText, t.buttonFill),
            pair("Button outline", t.control, t.fill, .ui), pair("Focus ring", t.focusRing, t.fill, .ui),
            pair("Icon", t.chipGlyph, t.chipFill, .ui), pair("Display marks", t.display, t.fill, .ui),
            pair("Display lettering", t.displayText, t.display), pair("Status text", t.text, t.statusFill),
            pair("Update text", t.text, t.statusUpdateFill), pair("Empty outline", t.text, t.fill, .ui),
            pair("Update outline", t.text, t.statusUpdateFill, .ui),
        ]
        if mode.isContrast {
            pairs += [
                pair("Tile edge on tile", t.edge, t.fill, .ui),
                pair("Tile edge on page", t.edge, background, .ui),
                pair("Button outline on button", t.control, t.buttonFill, .ui),
                pair("Status border", t.statusBorder, t.statusFill, .ui),
            ]
        }
        return pairs
    }
}
