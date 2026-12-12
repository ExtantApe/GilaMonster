import Foundation
import GilaMonsterCore

@MainActor func brandChecks() {
    let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    func read(_ path: String) -> String {
        (try? String(contentsOf: repo.appendingPathComponent(path), encoding: .utf8)) ?? ""
    }
    let build = read("scripts/build-app.sh")
    let fonts = read("Sources/GilaMonster/DesertViews.swift")
    section("Pairing D fonts")
    for (folder, stem, name) in [
        ("lexend", "Lexend", "Lexend-Regular"),
        ("atkinson", "AtkinsonHyperlegibleNext", "AtkinsonHyperlegibleNext-Regular"),
    ] {
        let path = "brand/fonts/\(folder)/\(stem)"
        let file = "\(path)-Variable.ttf", license = "\(path)-OFL.txt"
        check(FileManager.default.fileExists(atPath: repo.appendingPathComponent(file).path), "\(file) exists")
        check(!read(license).isEmpty, "\(license) is beside it")
        check(build.contains("cp \(file) ") && build.contains("cp \(license) "), "the app packages both \(stem) files")
        check(fonts.contains("\"\(name)\"") && fonts.contains("load(\"\(stem)-Variable.ttf\", folder: \"\(folder)\""), "the app registers \(stem)")
        check(FontFiles.register([repo.appendingPathComponent(file)], postScriptName: name) && FontFiles.isAvailable(name), "\(name) resolves")
    }
    let roles: [(PixelType.Role, PixelType.Face)] = [
        (.screenTitle(26), .lilita), (.heading, .lexend), (.body, .lexend),
        (.label(.regular), .lexend), (.label(.semibold), .lexend), (.number, .atkinson),
    ]
    for (role, face) in roles {
        for on in [PixelType.Conditions(), .init(boldText: true), .init(bodySize: 17, scale: 1)] {
            equal(PixelType.resolveBrand(role, on, loaded: true), PixelType.resolve(role, on), "\(role) keeps its Pixel behavior")
        }
        let off = PixelType.Conditions(on: false)
        let normal = PixelType.resolveBrand(role, off, loaded: true)
        equal(normal.face, face, "\(role) uses the pairing D face")
        equal(PixelType.resolveBrand(role, off, loaded: false), PixelType.resolve(role, off), "\(role) falls back to system")
        equal(PixelType.resolveBrand(role, .init(on: false, bodySize: 26), loaded: true).size, normal.size * 2, "\(role) grows with system body size")
        let bold = PixelType.resolveBrand(role, .init(on: false, boldText: true), loaded: true)
        equal(bold.weight, normal.weight == .bold ? .heavy : .bold, "\(role) thickens with Bold Text")
        equal(normal.tabularDigits, role == .number, "only numbers use tabular digits")
    }

    section("Welcome wordmark")
    for flavor in [Palette.Flavor.bold, .quiet] {
        for mode in [Palette.Mode.light, .dark, .contrastLight, .contrastDark] {
            let dark = mode == .dark || mode == .contrastDark
            for suppliedColor in [false, true] {
                let variant = suppliedColor ? "currentcolor" : (dark ? "cream" : "ink")
                let file = BrandWordmark.file(suppliedColor: suppliedColor, dark: dark)
                equal(file, "gilamonster-pixel-a-\(variant).svg", "\(flavor), \(mode): selected SVG")
                check(build.contains("brand/wordmark/\(file)"), "the app ships \(file)")
                let art = BrandWordmark.load([repo.appendingPathComponent("brand/wordmark/\(file)")])
                check(art != nil, "\(file) has renderable geometry")
                equal(art?.ink, suppliedColor ? nil : (dark ? 0xF5EEE2 : 0x2A282E), "the SVG supplies the expected fill")
                if let art {
                    let ink = art.ink ?? Palette.ink.hex(mode, flavor)
                    check(Palette.contrast(ink, Palette.background.hex(mode, flavor)) >= 3, "\(flavor), \(mode): the mark meets 3:1 graphic contrast")
                }
            }
        }
    }
    check(BrandWordmark.load([repo.appendingPathComponent("missing.svg")]) == nil, "missing SVG selects the text fallback")
    check(BrandWordmark(svg: #"<svg viewBox="0 0 55.000 7"><path fill="currentColor" d="M0 0h1v1h-1zINVALID"/></svg>"#) == nil,
          "an SVG with an invalid path selects the text fallback")
    equal(BrandWordmark.name, "GilaMonster", "the graphic and fallback share the exact name")
    equal(BrandWordmark.height(for: 1), 16, "the mark is at least 16 pt high")
    equal(BrandWordmark.height(for: 26), 26, "the mark can grow")
    let root = read("Sources/GilaMonster/RootView.swift")
    let banner = root.components(separatedBy: "private struct WelcomeWordmark: View").dropFirst().first?
        .components(separatedBy: "// MARK: - Waiting on the Keychain").first ?? ""
    check(root.contains("WelcomeWordmark(color: Theme.ink)") && banner.contains("suppliedColor: color != nil"), "the welcome banner supplies its existing theme color")
    check(banner.contains("if let art = artwork") && banner.contains("} else {\n                Text(verbatim: BrandWordmark.name).type(.wordmarkTitle)"), "missing artwork takes the real title text branch")
    check(banner.contains("BrandWordmark.height(for:") && banner.contains(".frame(minHeight: height)"), "the welcome banner enforces the minimum height")
    check(banner.contains("let name = Text(verbatim: BrandWordmark.name)") &&
          banner.components(separatedBy: ".accessibilityLabel(").count == 2 &&
          banner.contains(".accessibilityElement(children: .ignore)\n        .accessibilityLabel(name)"), "the wordmark exposes one label and suppresses children")
}
