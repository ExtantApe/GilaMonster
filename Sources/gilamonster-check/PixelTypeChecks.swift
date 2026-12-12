import CoreText
import CryptoKit
import Foundation
@testable import GilaMonsterCore

/// Pixel type (K820): the size snap, Bold Text, the setting's first-launch default, the off state, the glyphs each
/// face has, font files that don't load, what the app bundles, and that controls grow with the text.
@MainActor func pixelTypeChecks() {
    brandChecks()
    let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    let app = repo.appendingPathComponent("Sources/GilaMonster")
    func source(_ name: String) -> String { (try? String(contentsOf: app.appendingPathComponent(name), encoding: .utf8)) ?? "" }
    typealias C = PixelType.Conditions
    let roles: [(String, PixelType.Role)] = [
        ("screen title", .screenTitle(26)), ("status sentence", .display(28)), ("prompt sentence", .promptSentence), ("sheet title", .title(17)),
        ("heading", .heading), ("label", .label(.regular)), ("button", .label(.semibold)), ("number", .number), ("body", .body), ("log", .mono),
    ]
    // The body sizes macOS offers in Text Size, and one in between.
    let bodies: [Double] = [9, 10, 11, 12, 13, 14, 15, 16, 17, 20, 23, 24, 29, 35, 42]

    section("Pixel type: sizes snap up to the next sharp size")
    equal(PixelType.snap(11, body: 13, scale: 2), 11, "labels are 11 pt at the default text size on Retina")
    equal(PixelType.snap(11, body: 13, scale: 1), 11, "and on a 1x screen")
    equal(PixelType.snap(11, body: 14, scale: 2), 16.5, "one step larger (target 11.8) goes up to 16.5, never back to 11")
    equal(PixelType.snap(11, body: 16, scale: 2), 16.5, "body 16 (target 13.5) is 16.5")
    equal(PixelType.snap(11, body: 20, scale: 2), 22, "body 20 (target 16.9) is 22")
    equal(PixelType.snap(11, body: 23, scale: 2), 22, "body 23 (target 19.5) is 22")
    equal(PixelType.snap(11, body: 29, scale: 2), 27.5, "body 29 (target 24.5) is 27.5")
    equal(PixelType.snap(11, body: 26, scale: 2), 22, "a target that is exactly sharp (22) stays")
    equal(PixelType.snap(11, body: 16, scale: 1), 22, "on 1x the next sharp size after 11 is 22")
    equal(PixelType.snap(11, body: 29, scale: 1), 33, "then 33")
    equal(PixelType.snap(11, body: 9, scale: 2), 11, "smaller system text never takes labels under 11")
    var down: [String] = [], blurry: [String] = [], tooBig: [String] = []
    for scale in [1.0, 2.0] { for body in bodies {
        let size = PixelType.snap(11, body: body, scale: scale), target = 11 * max(1, body / 13)
        if size < target - 0.001 { down.append("\(body)@\(scale)x") }
        let pixels = size * scale / 11
        if abs(pixels - pixels.rounded()) > 0.0001 || pixels < scale { blurry.append("\(body)@\(scale)x") }
        if size - 11 / scale >= target - 0.001 && size > 11 { tooBig.append("\(body)@\(scale)x") }
    } }
    check(down.isEmpty, "no text size rounds a label down: \(down.joined(separator: ", "))")
    check(blurry.isEmpty, "every size is a whole number of screen pixels per font pixel: \(blurry.joined(separator: ", "))")
    check(tooBig.isEmpty, "and is the next sharp size, not one beyond it: \(tooBig.joined(separator: ", "))")
    check(C(bodySize: 16, scale: 2).labelSize != C(bodySize: 16, scale: 1).labelSize, "a different screen scale snaps again")
    equal(PixelType.resolve(.screenTitle(26), C()).size, 27.5, "the screen title is 27.5 pt on Retina")
    equal(PixelType.resolve(.screenTitle(26), C(scale: 1)).size, 22, "and 22 pt on 1x")
    equal(PixelType.resolve(.screenTitle(26), C(bodySize: 16)).size, 33, "at body 16 (target 32) it is 33")
    equal(C().grow, 1, "controls are their usual size at the default text size")
    equal(C(bodySize: 16).grow, 1.5, "and grow by as much as the labels: 1.5 at 16.5 pt")
    equal(C(bodySize: 23).grow, 2, "2 at 22 pt")
    equal(C(on: false, bodySize: 16).grow, 16.0 / 13, "with the system font they grow with the body size")
    equal(C(on: false, bodySize: 11).grow, 1, "and never shrink under their usual size")

    section("Pixel type: which face each kind of text gets")
    let normal = C()
    equal(PixelType.resolve(.screenTitle(26), normal).face, .pixelify, "the screen title is Pixelify Sans")
    equal(PixelType.resolve(.screenTitle(26), normal).weight, .bold, "at weight 700")
    equal(PixelType.resolve(.display(28), normal).face, .pixelify, "Overview's status sentence is its screen title")
    for (name, role) in roles where ["sheet title", "heading", "label", "button", "number"].contains(name) {
        equal(PixelType.resolve(role, normal).face, .departure, "\(name): Departure Mono")
    }
    equal(PixelType.resolve(.body, normal).face, .system, "anything that wraps is the system font")
    equal(PixelType.resolve(.promptSentence, normal).face, .system, "the Allow prompt's sentence wraps, so it is the system font")
    equal(PixelType.resolve(.mono, normal).face, .systemMono, "logs and ids keep the system's fixed-width face")
    let heading = PixelType.resolve(.heading, normal)
    check(heading.caps && heading.tracking == 1, "card headings are capitals with one font pixel (1 pt at 11 pt) of extra spacing")
    equal(PixelType.resolve(.heading, C(bodySize: 16)).tracking, 1.5, "the spacing stays one font pixel at 16.5 pt")
    for (name, role) in roles where name != "heading" {
        for conditions in [normal, C(bodySize: 23), C(boldText: true), C(scale: 1), C(on: false)] {
            let drawn = PixelType.resolve(role, conditions)
            check(drawn.tracking == 0 && !drawn.caps, "\(name): no extra spacing and no capitals")
        }
    }

    section("Pixel type: Bold Text")
    let bold = C(boldText: true)
    // macOS makes every system font bolder itself under Bold Text. So the app asks for the weight each label had,
    // and nothing is thickened twice.
    let asked: [(String, PixelType.Role, PixelType.Weight)] = [("sheet title", .title(17), .semibold), ("heading", .heading, .bold), ("label", .label(.regular), .regular),
                                                               ("tab", .label(.medium), .medium), ("button", .label(.semibold), .semibold), ("number", .number, .regular)]
    for (name, role, weight) in asked {
        let drawn = PixelType.resolve(role, bold)
        equal(drawn.face, .system, "\(name): the system font, which macOS bolds")
        equal(drawn.weight, weight, "\(name): at the weight it had, so it isn't bolded twice")
        equal(drawn.weight, PixelType.resolve(role, C(on: false)).weight, "\(name): the same weight as with pixel type off")
    }
    equal(PixelType.resolve(.promptSentence, bold).weight, .semibold, "the Allow prompt's sentence keeps its weight too")
    check(PixelType.resolve(.number, bold).tabularDigits, "numbers keep digits of equal width")
    check(!PixelType.resolve(.heading, bold).caps, "a system-font heading isn't set in capitals")
    let boldTitle = PixelType.resolve(.screenTitle(26), bold)
    check(boldTitle.face == .pixelify && boldTitle.weight == .bold, "the title uses Pixelify Sans 700")
    equal(PixelType.resolve(.body, bold).weight, .regular, "wrapping text is left to the system, which bolds it itself")
    equal(bold.grow, 1, "controls keep their size")

    section("Pixel type: a 1x screen")
    equal(PixelType.resolve(.label(.regular), C(scale: 1)).face, .departure, "at the default text size labels are Departure Mono, one font pixel to a screen pixel")
    let oneLarge = C(bodySize: 16, scale: 1)
    for (name, role) in roles where ["sheet title", "heading", "label", "number"].contains(name) {
        equal(PixelType.resolve(role, oneLarge).face, .system, "\(name): the system font above the default size")
    }
    equal(PixelType.resolve(.label(.medium), oneLarge).weight, .medium, "at the weight it had")
    equal(PixelType.resolve(.label(.regular), oneLarge).size, 16, "at the system's size")
    equal(PixelType.resolve(.screenTitle(26), oneLarge).face, .pixelify, "the title keeps Pixelify Sans")
    equal(oneLarge.grow, 16.0 / 13, "controls grow with the system's text")

    section("Pixel type: the setting's default on a first launch")
    check(PixelType.firstLaunchDefault(bodySize: 13, boldText: false, screenScales: [2]), "on for a Retina Mac at the default text size")
    check(PixelType.firstLaunchDefault(bodySize: 13, boldText: false, screenScales: [1, 2]), "on when one of two screens is Retina")
    check(PixelType.firstLaunchDefault(bodySize: 11, boldText: false, screenScales: [2]), "on when text is smaller than the default")
    check(!PixelType.firstLaunchDefault(bodySize: 14, boldText: false, screenScales: [2]), "off when text is above the default")
    check(!PixelType.firstLaunchDefault(bodySize: 13, boldText: true, screenScales: [2]), "off with Bold Text")
    check(!PixelType.firstLaunchDefault(bodySize: 13, boldText: false, screenScales: [1, 1]), "off when every screen is 1x")
    check(!PixelType.firstLaunchDefault(bodySize: 13, boldText: false, screenScales: []), "off when no screen is known")
    if let (defaults, suite) = scratchDefaults("pixel") {
        defer { removeScratchSuite(suite) }
        check(PixelType.saved(defaults) == nil, "nothing is saved before the first launch")
        check(PixelType.load(defaults, bodySize: 13, boldText: false, screenScales: [2], remember: false), "a look without remembering says on")
        check(PixelType.saved(defaults) == nil, "and saves nothing")
        check(!PixelType.load(defaults, bodySize: 13, boldText: true, screenScales: [2]), "a first launch with Bold Text starts off")
        equal(defaults.object(forKey: PixelType.key) as? Bool, false, "and that is saved under the documented key")
        check(!PixelType.load(defaults, bodySize: 13, boldText: false, screenScales: [2]), "Bold Text turned off later doesn't flip the setting")
        PixelType.save(true, defaults)
        check(PixelType.load(defaults, bodySize: 20, boldText: true, screenScales: [1]), "the owner's own choice wins over every default rule")
    } else { check(false, "a scratch settings domain") }
    if let (defaults, suite) = scratchDefaults("pixel-on") {
        defer { removeScratchSuite(suite) }
        check(PixelType.load(defaults, bodySize: 13, boldText: false, screenScales: [2]), "a first launch on a Retina Mac starts on")
        check(PixelType.load(defaults, bodySize: 13, boldText: false, screenScales: [1]), "and a 1x monitor plugged in later doesn't turn it off")
    } else { check(false, "a scratch settings domain") }

    section("Pixel type: off uses no pixel face anywhere")
    var pixelWhenOff: [String] = [], changed: [String] = []
    for (name, role) in roles { for body in bodies { for scale in [1.0, 2.0] { for boldText in [false, true] {
        let drawn = PixelType.resolve(role, C(on: false, bodySize: body, boldText: boldText, scale: scale))
        if drawn.isPixel || drawn.caps || drawn.tracking != 0 { pixelWhenOff.append("\(name) at \(body)") }
    } } } }
    check(pixelWhenOff.isEmpty, "every kind of text, at every text size, on both screens, with and without Bold Text: \(pixelWhenOff.joined(separator: ", "))")
    let off = C(on: false)
    // Off is the look from before the pixel type: the system's text styles, and the display face where it was.
    let before: [(String, PixelType.Role, PixelType.Face, Double, PixelType.Weight)] = [
        ("screen title", .screenTitle(26), .system, 26, .semibold), ("status sentence", .display(28), .lilita, 28, .regular),
        ("prompt sentence", .promptSentence, .lilita, 19, .regular), ("sheet title", .title(17), .system, 17, .semibold),
        ("heading", .heading, .system, 13, .bold), ("label", .label(.regular), .system, 13, .regular), ("button", .label(.semibold), .system, 13, .semibold),
        ("number", .number, .system, 13, .regular), ("body", .body, .system, 13, .regular), ("log", .mono, .systemMono, 13, .regular),
    ]
    for (name, role, face, size, weight) in before {
        let drawn = PixelType.resolve(role, off)
        if drawn.face != face || drawn.size != size || drawn.weight != weight { changed.append(name) }
    }
    check(changed.isEmpty, "off is the look from before: the system's styles, and Lilita One on the two sentences. Changed: \(changed.joined(separator: ", "))")
    equal(PixelType.resolve(.label(.regular), C(on: false, boldText: true)).weight, .regular, "off leaves Bold Text to the system, as before")
    let type = source("Type.swift"), settings = source("AppModel.swift")
    check(settings.contains("Toggle(\"Pixel font\", isOn: Binding(get: { TypeState.shared.on }") && settings.contains("PixelType.save(on)"), "Settings has the Pixel font switch, and it is saved")
    // The hint is held to what off does: the system font for the four things it names, and no promise about the rest.
    equal(PixelType.settingHint, "Headings, labels, buttons and numbers use a pixel typeface. Turn this off to use the system font for them. It starts off when text is larger than the default, Bold Text is on, or the Mac has no Retina screen.", "the hint's words, with its last sentence about the first-launch default")
    check(settings.contains("Hint(PixelType.settingHint)") && !settings.contains("system font everywhere"), "Settings shows that hint, and nowhere says the system font is used everywhere")
    for (name, role) in roles where ["heading", "label", "button", "number"].contains(name) {
        check(PixelType.resolve(role, normal).isPixel && PixelType.resolve(role, off).face == .system, "\(name): a pixel typeface when on and the system font when off, as the hint says")
    }
    check(PixelType.resolve(.display(28), off).face == .lilita && PixelType.resolve(.promptSentence, off).face == .lilita, "off keeps Lilita One on the status sentence, a player's name and the Allow sentence, which is why the hint doesn't say everywhere")
    check(type.contains("PixelType.load(bodySize: bodySize, boldText: boldText, screenScales: Self.screenScales, remember: true)"), "the first window settles the first-launch default, once it knows about Bold Text")
    check(type.contains(".onChange(of: displayScale) { report() }") && type.contains(".onChange(of: legibilityWeight) { report() }"), "a change of screen scale or Bold Text is reported, so sizes snap again")
    check(settings.contains("if !AppModel.isSnapshot { PixelType.save(on) }") && type.contains("guard !fixed else { return }"), "a snapshot saves nothing")

    section("Pixel type: font files that don't load")
    let departureFile = repo.appendingPathComponent("brand/fonts/departuremono/DepartureMono-Regular.otf")
    let pixelifyFile = repo.appendingPathComponent("brand/fonts/pixelifysans/PixelifySans[wght].ttf")
    let scratchFonts = folder("pixel-fonts")
    let broken = scratchFonts.appendingPathComponent("Broken.otf")
    write("this is not a font\n", broken)
    check(!FontFiles.isAvailable("MadeUpFace-Regular"), "a face that isn't there is reported as not there")
    check(!FontFiles.register([scratchFonts.appendingPathComponent("Missing.otf")], postScriptName: "MadeUpFace-Regular"), "a missing file is a plain no")
    check(!FontFiles.register([broken], postScriptName: "MadeUpFace-Regular"), "so is a file that isn't a font")
    check(FontFiles.coverage(of: broken) == nil, "and it has no characters")
    check(FontFiles.register([broken, departureFile], postScriptName: PixelType.departureName), "a broken first candidate is skipped and the next one loads")
    check(FontFiles.register([pixelifyFile], postScriptName: PixelType.pixelifyName), "Pixelify Sans loads from brand/fonts")
    check(FontFiles.isAvailable(PixelType.departureName) && FontFiles.isAvailable(PixelType.pixelifyName), "both faces answer to the names the app asks for")
    var lost: [String] = []
    for (name, role) in roles { for body in [13.0, 16, 23] {
        let drawn = PixelType.resolve(role, C(departureLoaded: false, pixelifyLoaded: false, bodySize: body))
        if drawn.isPixel || drawn.caps || drawn.size < 11 { lost.append(name) }
    } }
    check(lost.isEmpty, "with neither face loaded every kind of text is the system font at a readable size: \(lost.joined(separator: ", "))")
    equal(PixelType.resolve(.label(.regular), C(departureLoaded: false)).face, .system, "without Departure Mono, labels are the system font")
    equal(PixelType.resolve(.screenTitle(26), C(departureLoaded: false)).face, .pixelify, "and the title still has its face")
    equal(PixelType.resolve(.screenTitle(26), C(pixelifyLoaded: false)).face, .system, "without Pixelify Sans, the title is the system font")
    check(type.contains("BrandFonts.pixel(PixelType.departureName, size: size, weight: nil) ?? system()") && type.contains("BrandFonts.pixel(PixelType.pixelifyName, size: size, weight: 700) ?? system()"),
          "a face that can't be made at draw time falls back to the system font")
    check(type.contains(".cascadeList: [NSFont.systemFont(ofSize: size).fontDescriptor]"), "and each pixel font names the system font for any character it lacks")
    let desert = source("DesertViews.swift")
    check(desert.contains("FontFiles.register(candidates, postScriptName: name)") && settings.contains("BrandFonts.register()\n        TypeState.shared.start()"), "the fonts are registered once at launch, before anything is drawn")

    section("Pixel type: every label's characters are in its face")
    guard let departure = FontFiles.coverage(of: departureFile), let pixelify = FontFiles.coverage(of: pixelifyFile) else { check(false, "the two font files can be read"); return }
    func has(_ set: CharacterSet) -> (Unicode.Scalar) -> Bool { { set.contains($0) } }
    equal(PixelType.missing(in: "Open Software 0123456789 (1) … · × ?", covered: has(departure)), [], "Departure Mono has letters, digits and the punctuation labels use")
    equal(PixelType.missing(in: "⇧ ⌃ ✓ ▾", covered: has(departure)), ["⇧", "⌃", "✓", "▾"], "it lacks ⇧ ⌃ ✓ and ▾, read from its character map")
    for sign in ["⇧", "⌃", "✓", "▾", "→", "←", "↑", "↓", "⌘", "⌥"] { check(PixelType.symbols.contains(Character(sign)), "\(sign) is always set in the system font") }
    let runs = PixelType.runs("Made-up Server ▾")
    check(runs.count == 2 && runs[0].text == "Made-up Server " && !runs[0].symbol && runs[1].text == "▾" && runs[1].symbol, "the helper cuts a label into its words and its signs")
    equal(PixelType.runs("⇧⌘R restarts").map(\.symbol), [true, false], "signs side by side are one run")
    check(type.contains("PixelType.runs(text).reduce(Text(\"\"))") && type.contains("run.symbol ? .system(size: token.size) : token.font"), "SymbolText draws the signs in the system font")
    // The names the app shows as labels straight from its models.
    var titles: [String] = Sections.all.map(\.title) + LabStation.allCases.map(\.title) + AppModule.allCases.map(\.title)
    titles += [ServerState.running, .starting, .stopping, .stopped, .crashed(code: 1), .external(pid: 1)].map(\.title)
    let badTitles = titles.filter { !PixelType.missing(in: $0, covered: has(departure)).isEmpty || $0.contains(where: PixelType.symbols.contains) }
    check(titles.count > 15 && badTitles.isEmpty, "section, check, feature and state names: \(badTitles.joined(separator: ", "))")
    // Every string written on a line that sets a pixel face, in the app's own source.
    let scan = PixelLabelScan(departure: departure, pixelify: pixelify)
    var problems: [String] = [], lines = 0, files = 0
    for file in (try? FileManager.default.contentsOfDirectory(at: app, includingPropertiesForKeys: nil)) ?? [] where file.pathExtension == "swift" {
        files += 1
        guard let text = try? String(contentsOf: file, encoding: .utf8) else { continue }
        for (n, line) in text.split(separator: "\n", omittingEmptySubsequences: false).enumerated() {
            let result = scan.read(String(line))
            if result.isLabel { lines += 1 }
            if !result.missing.isEmpty { problems.append("\(file.lastPathComponent):\(n + 1) \(String(result.missing))") }
        }
    }
    check(files > 20 && lines > 150, "read the app's label strings (\(lines) lines in \(files) files)")
    check(problems.isEmpty, "no label in a pixel face has a character the face lacks, or a sign outside SymbolText: \(problems.joined(separator: "; "))")
    equal(String(scan.read(#"Text("Restart ⇧⌘R").type(.label())"#).missing), "⇧⌘", "the rule catches signs in a plain label")
    equal(String(scan.read(#"Button("Done ✓") { close() }.buttonStyle(.themed)"#).missing), "✓", "and a tick on a button")
    equal(String(scan.read(#"Page(title: "Résumé ☃") {"#).missing), "☃", "and a character Pixelify Sans lacks in a screen title")
    check(scan.read(#"SymbolText("\(name) ▾", .label())"#).missing.isEmpty, "the same sign through SymbolText passes")
    check(scan.read(#".helped("Restart the server (⇧⌘R)")"#).missing.isEmpty && !scan.read(#"Hint("Players → Add")"#).isLabel, "tooltips and wrapping text are the system font, so they aren't labels")
    check(desert.contains("SymbolText(ServerName.sidebarLines(server.displayName).joined(separator: \"\\n\") + \" ▾\", .label())"), "the server switcher's triangle goes through SymbolText")
    // The names K824 added follow the same rules: a label under the icon, the headline as the screen's title, the
    // one-line folder name as a label, and the switcher's rows in the system font, as the system's menu is.
    check(desert.contains(".lineLimit(2).truncationMode(.tail).frame(maxWidth: 70 * Theme.grow)"), "the name under the icon keeps its two lines, in a column that grows with the text")
    check(ServerName.sidebarLine * 7 <= 70, "a line of that name fits its column in Departure Mono (7 pt a letter at 11 pt)")
    check(source("OverviewPage.swift").contains("Text(server.headline)\n                    .type(.display(28))"), "the headline with the server's name is the screen's title")
    check(source("OverviewPage.swift").contains("Text(folder).type(.label()).foregroundStyle(Theme.muted).lineLimit(1)"), "the Folder line is a one-line label")
    check(desert.contains("Text(SwitcherRow.title(server)).type(.body)") && desert.contains("Text(server.folderName).type(.body)"), "the switcher's rows are the system font, as its menu is")

    section("Pixel type: headings read as written, and the server's name stays whole")
    let theme = source("Theme.swift"), prompts = source("SessionPrompts.swift")
    check(type.contains("Text(text).type(fact ? TypeToken.factHeading : TypeToken.headline).accessibilityLabel(text)") && theme.contains("HeadingText(title)") && theme.contains("HeadingText(text).foregroundStyle(Theme.ink).accessibilityAddTraits(.isHeader)")
          && desert.contains("HeadingText(title, fact: true)"), "card, group and fact headings give VoiceOver the title as written, not its capitals")
    // Every heading in capitals goes through HeadingText: no other view asks for the headline or fact-heading style.
    var strays: [String] = []
    let appSources = repo.appendingPathComponent("Sources/GilaMonster")
    for file in (try? FileManager.default.contentsOfDirectory(at: appSources, includingPropertiesForKeys: nil)) ?? [] where file.pathExtension == "swift" && file.lastPathComponent != "Type.swift" {
        let text = (try? String(contentsOf: file, encoding: .utf8)) ?? ""
        if text.contains(".type(.headline)") || text.contains(".type(.factHeading)") { strays.append(file.lastPathComponent) }
    }
    check(strays.isEmpty, "no heading is set in capitals outside HeadingText: \(strays.joined(separator: ", "))")
    // The owner's own data is never put in capitals: case matters in a world, a pack, a config section or a service.
    check(theme.contains("var titleIsData = false") && source("ResourcePacksPage.swift").contains("Card(title: pack.title, systemImage: \"eye\", titleIsData: true)"), "a pack's name as a card title is shown as written")
    check(source("WorldsPage.swift").contains("Text(world.title).type(.dataHeading)") && source("ConfigsPage.swift").contains("Text(section.name).type(.dataHeading)") && source("ConnectionsCard.swift").contains(".type(.dataHeading)"), "world, config section and service names are shown as written")
    check(type.contains("static var dataHeading: TypeToken { label(.bold) }") && !PixelType.resolve(.label(.bold), C(on: true)).caps, "the data heading style is never in capitals, pixel type on or off")
    let quit = source("QuitDuringBackup.swift")
    // K860 review: once Wait is clicked, its place is kept, the buttons stay at the bottom, and a pointer click on Cancel
    // Backup and Quit straight after Wait is ignored. --snapshot drives the real panel and measures it.
    check(quit.contains("Button(QuitButtons.wait.label) {}.buttonStyle(.themedPrimary).fixedSize().hidden().disabled(true).accessibilityHidden(true)") && quit.contains(".frame(maxHeight: .infinity, alignment: .bottom)")
          && quit.contains("frame.origin = panel.frame.origin"), "after Wait, its place stays empty and the buttons don't move")
    check(quit.contains("guard SessionAskPlacement.acceptsAnyPress(sinceChange: ProcessInfo.processInfo.systemUptime - waitChosen) else {") && quit.contains("if !state.waiting {\n                waitChosen = ProcessInfo.processInfo.systemUptime\n")
          && !quit.contains("pointerEvent()") && !quit.contains("accepts(pointer:"), "every press of Cancel Backup and Quit straight after Wait waits out the guard, on the uptime clock, whatever it came from")
    check(!SessionAskPlacement.acceptsAnyPress(sinceChange: 0) && !SessionAskPlacement.acceptsAnyPress(sinceChange: 0.5) && !SessionAskPlacement.acceptsAnyPress(sinceChange: .nan)
          && SessionAskPlacement.acceptsAnyPress(sinceChange: 1.0) && SessionAskPlacement.acceptsAnyPress(sinceChange: .infinity), "a press of Cancel within 0.8 seconds of Wait, or at an unknown time, is refused; later, or with no Wait, it counts")
    check(quit.contains("if waiting { focus = .keepUsing; voiceOver = .keepUsing }") && quit.contains(".focused($focus, equals: .keepUsing).accessibilityFocused($voiceOver, equals: .keepUsing)"), "after Wait, the keyboard focus and VoiceOver move to Keep Using")
    quitButtonsGrow(quit)
    check(quit.contains("if Self.current === self { Self.current = nil }") && !quit.contains("        Self.current = nil\n"), "a made-up question's answer leaves the real current question alone")
    let stale = folder("stale-reports")
    for name in snapshotReports { write("checked the quit question\n", stale.appendingPathComponent(name)) }
    clearReports(stale)
    check(snapshotReports.allSatisfy { !FileManager.default.fileExists(atPath: stale.appendingPathComponent($0).path) } && snapshotReports.contains("quit-report.txt") && snapshotReports.contains("ask-window-report.txt"),
          "a snapshot report left by an earlier run is removed before the next run draws")
    let placementText = (try? String(contentsOf: repo.appendingPathComponent("Sources/GilaMonsterCore/SessionAskPlacement.swift"), encoding: .utf8)) ?? ""
    check(!placementText.isEmpty && !placementText.contains("always fully in view") && placementText.contains("scroll")
          && !source("SessionPrompts.swift").contains("always fully in view"), "the comments say the list scrolls, not that every button is always in view")
    check(quit.contains("Text(heading).type(.title(15, .title3))") && !quit.contains(".type(.headline)") && quit.contains("state.reason.backupHeading"), "the quit-during-backup sentence is a sentence, set as written and not in capitals")
    check(theme.contains(".accessibilityValue(configuration.isExpanded ? \"Expanded\" : \"Collapsed\")") && source("LabViews.swift").contains("open ? \"Expanded\" : \"Collapsed\""), "disclosure rows say Expanded or Collapsed")
    check(!theme.contains(".frame(minHeight: 20 * Theme.grow)") && theme.contains(".frame(minHeight: 24 * Theme.grow)") && source("LabViews.swift").contains(".frame(width: 24 * Theme.grow, height: 24 * Theme.grow).contentShape(Rectangle())"), "disclosure rows and the Lab's arrow are at least 24 pt to press")
    check(source("LabViews.swift").contains("@FocusState private var focused: Bool") && source("LabViews.swift").contains(".focused($focused)\n            .overlay { if focused { RoundedRectangle(cornerRadius: Theme.controlRadius + 2).strokeBorder(Theme.accent, lineWidth: 2)"), "the Upgrade field shows a focus ring")
    check(source("LabViews.swift").contains("Text(\"Restart log, \\(lines.count) \\(lines.count == 1 ? \"line\" : \"lines\")\").type(.label())"), "the Restart log's short label is in the label face")
    check(type.contains("configuration.textFieldStyle(.roundedBorder)") && !type.contains("configuration.textFieldStyle(.growing)"), "the growing field is the system's rounded field at the default size and never itself (it recursed to a crash)")
    check(source("LabViews.swift").contains(".frame(minHeight: 24 * grow)") && !source("LabViews.swift").contains("minHeight: 22 * grow") && !source("LabViews.swift").contains("if grow == 1 {\n            options.labelsHidden()"), "the Upgrade field is GilaMonster's own at every size, at least 24 pt tall, with its focus ring")
    check(source("AppModel.swift").contains("replacingOccurrences(of: \"/\", with: \"/\\u{200B}\")") && !source("AppModel.swift").contains("Text((serversFolder as NSString).abbreviatingWithTildeInPath).foregroundStyle(Theme.ink).lineLimit(1)"), "Settings shows the whole Servers folder path, wrapped after each slash")
    var fixedWidths: [String] = []
    for file in (try? FileManager.default.contentsOfDirectory(at: appSources, includingPropertiesForKeys: nil)) ?? [] where file.pathExtension == "swift" {
        for (n, line) in ((try? String(contentsOf: file, encoding: .utf8)) ?? "").split(separator: "\n", omittingEmptySubsequences: false).enumerated() where line.contains(".frame(width: 4") || line.contains(".frame(width: 5") || line.contains(".frame(width: 3") {
            if !line.contains("Theme.sheet(") && !line.contains("grow") && !line.contains("Theme.grow") && (line.contains("width: 480)") || line.contains("width: 520)") || line.contains("width: 440)") || line.contains("width: 420)") || line.contains("width: 460)") || line.contains("width: 500)") || line.contains("width: 380)") || line.contains("width: 360)") || line.contains("width: 400)")) { fixedWidths.append("\(file.lastPathComponent):\(n + 1)") }
        }
    }
    check(fixedWidths.isEmpty, "no sheet has a fixed width that larger text can't grow: \(fixedWidths.joined(separator: ", "))")
    check(type.contains("font(token.font).tracking(CGFloat(token.resolved.tracking)).textCase(.uppercase)") && type.components(separatedBy: ".tracking(").count == 2, "extra spacing is applied in one place, for headings only")
    // K903: an ask is built in pieces, GilaMonster's (the action and the server's name) and the session's (its name
    // and any recipe), and the prompt sets the name apart by those pieces. Nothing searches the finished sentence.
    // Review round 2: everything that says an ask says GilaMonster's part first and the session's words last, in
    // quotes, so a session name can't put words before the real server's name.
    func askWords(_ caller: String, _ action: SessionAction, _ server: String, recipe: String? = nil) -> AskWords {
        AskWords(caller: caller, action: action, recipe: recipe, server: server)
    }
    let q = AskWords.quoted
    let plain = askWords("Made-up Session", .stop, "Made-up Server")
    check(plain == AskWords(doing: "stop", server: "Made-up Server", caller: "Made-up Session") && plain.heading == "Stop" && plain.trusted == "Stop Made-up Server", "the ask starts with the action and the server's name")
    equal(plain.spoken, "Stop Made-up Server. Asked by a session calling itself \u{201C}Made-up Session\u{201D}", "then a stop, and the session's name last, in quotes")
    let long = askWords("helper", .stop, "A Very Long Made-up Realm Name Here")
    check(long.server == "A Very Long Made-up Realm Name Here" && long.trusted == "Stop A Very Long Made-up Realm Name Here", "a long name is kept whole, for lines of its own")
    // A session's name is its own claim, so it can hold the server's name, the old sentence, or the prompt's labels.
    let named = askWords("Hilltop helper", .stop, "Hilltop")
    check(named.spoken.hasPrefix("Stop Hilltop. ") && named.spoken.hasSuffix(q("Hilltop helper")), "a session name that holds the server's name comes after the real name")
    let echo = askWords("Bot wants to stop Hilltop", .stop, "Hilltop")
    equal(echo.spoken, "Stop Hilltop. Asked by a session calling itself \u{201C}Bot wants to stop Hilltop\u{201D}", "a session name that copies the old sentence is heard after the real name, in quotes")
    // The forgery from the review: a session name with its own ". Server: " and another server's name.
    let forged = askWords("Bot wants to stop. Server: Kids", .stop, "Hilltop")
    equal(forged.spoken, "Stop Hilltop. Asked by a session calling itself \u{201C}Bot wants to stop. Server: Kids\u{201D}", "a session name holding Server: and another name is heard after the real name")
    if let real = forged.spoken.range(of: "Hilltop"), let fake = forged.spoken.range(of: "Kids"), let server = forged.spoken.range(of: "Server"), let asked = forged.spoken.range(of: AskWords.askedByLead) {
        check(real.upperBound <= asked.lowerBound && asked.upperBound <= server.lowerBound && server.upperBound <= fake.lowerBound && forged.spoken.hasPrefix(forged.trusted + ". ")
              && forged.spoken.hasSuffix(AskWords.askedByLead + q(forged.caller)), "the real name is said first; the first Server and the made-up name come only inside the session's quoted words, at the end")
    } else { check(false, "the forged ask says every piece") }
    check(forged.trusted == "Stop Hilltop" && !forged.trusted.contains("Kids") && !forged.trusted.contains("Bot"), "the notification's title is only the action and the real name")
    for (label, said) in [("Deny", "Deny: "), ("Allow", "Allow: "), ("Allow for today", "Allow for today: "), ("Need more time", "Need more time for: ")] {
        check((said + forged.spoken).hasPrefix(said + "Stop Hilltop. Asked by"), "\(label)'s label names the action and the real server before the session's words")
    }
    let inVerb = askWords("helper", .restart, "art"), inWord = askWords("backstop", .stop, "stop")
    check(inVerb.trusted == "Restart art" && inWord.trusted == "Stop stop" && inWord.spoken.hasSuffix(q("backstop")), "a name that is also part of the verb or inside a word is said where it was put")
    // A recipe is the session's word too: it comes after the server's name, in quotes, and never inside the action.
    let inRecipe = askWords("helper", .publish, "Hilltop", recipe: "Hilltop")
    equal(inRecipe.spoken, "Publish the newest build for Hilltop. Recipe: \u{201C}Hilltop\u{201D}. Asked by a session calling itself \u{201C}helper\u{201D}", "a recipe is said after the server's name, in quotes")
    let recipeActions = SessionAction.allCases.filter { !askWords("helper", $0, "Made-up Server", recipe: "ZZ-RECIPE").trusted.hasSuffix(" Made-up Server") || askWords("helper", $0, "Made-up Server", recipe: "ZZ-RECIPE").trusted.contains("ZZ-RECIPE") }
    check(recipeActions.isEmpty, "no action's words hold the recipe, and every one ends with the server's name: \(recipeActions.map(\.rawValue).joined(separator: ", "))")
    check(SessionAction.hostingRemove.doing == "remove a recipe's pack address from" && SessionAction.handoff.doing == "mark Packmule updated on" && askWords("helper", .publish, "S", recipe: " ").shownRecipe == nil, "the action's own words read whole without the recipe, and an empty recipe is left out")
    // Names the old search of the finished sentence got wrong: put together piece by piece, since a separator search
    // treats a leading accent mark as part of the space before it.
    let accent = askWords("helper", .stop, "\u{301}Hilltop"), spaces = askWords("helper", .stop, "  ")
    check(accent.server == "\u{301}Hilltop" && accent.trusted == "Stop " + "\u{301}Hilltop" && accent.spoken == "Stop " + "\u{301}Hilltop" + ". " + accent.untrusted, "a name that starts with an accent mark is said whole, first")
    check(spaces.shownServer == "unnamed server" && spaces.trusted == "Stop unnamed server" && askWords("helper", .stop, "").shownServer == "unnamed server" && askWords("helper", .stop, "\t\n").shownServer == "unnamed server",
          "a name that is empty or only spaces is shown and heard as unnamed server")
    check(plain.shownServer == "Made-up Server" && askWords("helper", .stop, " Made-up Server ").shownServer == " Made-up Server ", "any other name is shown exactly as written")
    equal(askWords("  ", .stop, "Hilltop").spoken, "Stop Hilltop. Asked by a session that gave no name", "a session with no name is said to have given none")
    // Allow for Today's notice and the menu's list say it in the same order (review round 2, item F).
    equal(AskWords.wentAhead(forged, family: "starts and stops"), "Went ahead without asking: Stop Hilltop. Asked by a session calling itself \u{201C}Bot wants to stop. Server: Kids\u{201D}. You allowed starts and stops for today.", "the Allow for Today notice names the action and the real server before the session's words")
    let core = (try? String(contentsOf: repo.appendingPathComponent("Sources/GilaMonsterCore/PixelType.swift"), encoding: .utf8)) ?? ""
    check(!core.isEmpty && !core.contains("func split(_ sentence") && !prompts.contains("PixelType.split(") && !prompts.contains(".range(of: server"), "the prompt never searches the finished sentence for the server's name")
    // On screen: the action, then a muted Server: and the name in bold, then the session's words in quotes and the
    // regular weight after a muted lead-in. Order, quotes and weight set them apart as well as colour.
    let headingLine = "Text(words.heading).type(.prompt).fixedSize(horizontal: false, vertical: true)"
    let serverLine = "(Text(\"Server: \").foregroundStyle(Theme.muted) + Text(words.shownServer).bold() + folderText).type(.prompt).fixedSize(horizontal: false, vertical: true)"
    let callerLine = "Text(AskWords.askedByLead).foregroundStyle(Theme.muted) + Text(AskWords.quoted(caller))"
    if let h = prompts.range(of: headingLine), let s = prompts.range(of: serverLine), let c = prompts.range(of: callerLine) {
        check(h.upperBound <= s.lowerBound && s.upperBound <= c.lowerBound, "the prompt shows the action, then the server's name, then the session's words")
    } else { check(false, "the prompt shows the action, the server's name in bold after Server:, and the session's words in quotes") }
    check(prompts.contains("(Text(\"Recipe: \").foregroundStyle(Theme.muted) + Text(AskWords.quoted(recipe)))") && prompts.contains("Text(AskWords.noName).foregroundStyle(Theme.muted)")
          && !prompts.contains("words.lead") && !prompts.contains(".truncationMode(.middle)") && !prompts.contains(".lineLimit(1).truncationMode") && prompts.contains("AskSentence(words: ask.words)"), "the prompt wraps every line, never cuts the name, and quotes the recipe")
    check(prompts.contains("VStack(alignment: .leading, spacing: 6 * Theme.grow) {\n            if let command = words.command {"), "the lines are set apart with space that grows with the text")
    check(prompts.contains(".accessibilityElement(children: .ignore)\n        .accessibilityLabel(words.spoken)"), "VoiceOver reads the prompt as one element, in the same order")
    // Every place the ask is said: each button's label, the announcement when it arrives, the outcome, and the
    // notification, whose title holds only the action and the server.
    for said in ["Announcer.say(\"Request waiting: \\(approval.words.spoken). Press Option-Command-R", "Announcer.say(\"\\(word): \\(ask.words.spoken)\"", ".accessibilityLabel(\"Deny: \\(ask.words.spoken)\")",
                 ".accessibilityLabel(\"Allow: \\(ask.words.spoken)\")", ".accessibilityLabel(\"Allow for today: \\(ask.words.spoken).", ".accessibilityLabel(\"Need more time for: \\(ask.words.spoken).",
                 "content.title = approval.words.trusted\n", "content.body = \"\\(approval.words.untrusted), through gilamonster-session."] {
        check(prompts.contains(said), "said with the server first in: \(said.prefix(48))")
    }
    check(!prompts.contains("content.title = approval.words.spoken") && !prompts.contains("content.title = approval.sentence"), "the notification's title carries none of the session's words")
    let actions = (try? String(contentsOf: repo.appendingPathComponent("Sources/GilaMonsterCore/SessionActions.swift"), encoding: .utf8)) ?? ""
    check(actions.contains("onAutoAllowed?(AskWords.wentAhead(words, family: family.words))") && actions.contains("wentAhead.insert((now(), words.spoken), at: 0)")
          && actions.contains("server.appendWrapper(\"Allowed for today, and nobody was online: \\(words.spoken).\""), "Allow for Today's notice, menu line and log line use the same order")
    // No file in the app or GilaMonsterCore says an ask any other way: no run-on sentence, no session name at the
    // start of a sentence, and the recipe-holding verb only where `doing` is made from it.
    var runOn: [String] = []
    for dir in ["Sources/GilaMonster", "Sources/GilaMonsterCore"] {
        let url = repo.appendingPathComponent(dir)
        for file in (try? FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: nil)) ?? [] where file.pathExtension == "swift" {
            for (n, line) in ((try? String(contentsOf: file, encoding: .utf8)) ?? "").split(separator: "\n", omittingEmptySubsequences: false).enumerated() {
                let l = String(line)
                if l.contains("ask.sentence") || l.contains("approval.sentence") || l.contains("\"\\(caller) ") || l.contains("\"\\(caller):") || l.contains("wants to \\(")
                    || (l.contains("verb(recipe:") && !l.contains("public func verb(recipe:") && !l.contains("default: return verb(recipe: nil)")) {
                    runOn.append("\(file.lastPathComponent):\(n + 1)")
                }
            }
        }
    }
    check(runOn.isEmpty, "no file says an ask with the session's words first: \(runOn.joined(separator: ", "))")
    // K1004, from the K903 review: the text patterns above miss a caller-first line written another way, such as
    // "(\(caller))". So every place a session's caller or recipe name is put into text goes through AskWords.quoted,
    // which takes out the session's own quote marks and puts the name in GilaMonster's quotes.
    for (sample, flagged) in [("x(\"(\\(caller))\")", true), ("say(\"\\(ask.caller) wants it\")", true), ("Text(caller)", true), ("Text(verbatim: e.caller)", true),
                              ("let s = \"A \" + caller", true), ("refuse(\"\\(recipe) has no build\")", true),
                              ("say(\"Asked by \\(AskWords.quoted(caller))\")", false), ("Text(AskWords.quoted(caller))", false), ("\"Share \\(recipe.name)\"", false),
                              ("let x = request?.caller", false), ("\"other caller names\"", false)] {
        equal(SessionNameScan.unquoted(sample), flagged, "the session-name scan \(flagged ? "flags" : "passes") \(sample)")
    }
    var bare: [String] = []
    for dir in ["Sources/GilaMonster", "Sources/GilaMonsterCore"] {
        let url = repo.appendingPathComponent(dir)
        for file in (try? FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: nil)) ?? [] where file.pathExtension == "swift" {
            for (n, line) in ((try? String(contentsOf: file, encoding: .utf8)) ?? "").split(separator: "\n", omittingEmptySubsequences: false).enumerated()
            where SessionNameScan.unquoted(String(line)) && !SessionNameScan.allowed.contains("\(file.lastPathComponent):\(String(line).trimmingCharacters(in: .whitespaces))") {
                bare.append("\(file.lastPathComponent):\(n + 1)")
            }
        }
    }
    check(bare.isEmpty, "every caller or recipe name a session gave is put into text through AskWords.quoted: \(bare.joined(separator: ", "))")
    check(prompts.contains("AskRow {") && prompts.contains("maxWidth: widest ?? AskPanelSize.shared.widest") && prompts.contains("SessionAskPlacement.contentWidth(ideal: fresh.view.fittingSize.width + Self.gutter, visible: visible)"), "the window is never wider than the screen, and the buttons move under the words when it is narrow")
    equal(SessionAskPlacement.contentWidth(ideal: 900, visible: 700), 700, "the window's content is capped to the usable screen")
    equal(SessionAskPlacement.contentWidth(ideal: 580, visible: 1400), 580, "and keeps its own width when the screen has room")
    check(SessionAskPlacement.sideBySide(width: 600, wordsAtLeast: 200, buttons: 150, gap: 12) && !SessionAskPlacement.sideBySide(width: 300, wordsAtLeast: 200, buttons: 150, gap: 12), "buttons sit beside the words only when both fit")
    check(!PixelType.settingHint.isEmpty && PixelType.settingHint.hasSuffix("or the Mac has no Retina screen."), "the hint keeps its last sentence, about when it starts off")

    section("Allow prompt: the headline's name, with the folder beside it (K826)")
    // The prompt names the server as the main window's headline does, and adds the folder when the two differ, as
    // the headline's folder line and the server switcher do. Made-up names only.
    let realm = AskWords(caller: "Made-up Session", action: .stop, recipe: nil, server: "Made-up Realms", folder: "made-up-survival")
    check(realm.shownServer == "Made-up Realms" && realm.shownFolder == "made-up-survival" && realm.place == "Made-up Realms, folder made-up-survival", "the headline's name comes first, then the folder")
    equal(realm.trusted, "Stop Made-up Realms, folder made-up-survival", "the notification's title names the server and its folder")
    equal(realm.spoken, "Stop Made-up Realms, folder made-up-survival. Asked by a session calling itself \u{201C}Made-up Session\u{201D}", "VoiceOver hears the name, the folder, a stop, then the session's words")
    let sameFolder = AskWords(caller: "helper", action: .stop, recipe: nil, server: "made-up-survival", folder: "made-up-survival")
    check(sameFolder.shownFolder == nil && sameFolder.trusted == "Stop made-up-survival", "a name that is the folder isn't said twice")
    check(AskWords(caller: "helper", action: .stop, recipe: nil, server: "Made-up Realms", folder: " ").shownFolder == nil
          && AskWords(caller: "helper", action: .stop, recipe: nil, server: "Made-up Realms").trusted == "Stop Made-up Realms", "no folder, or an empty one, leaves the name alone")
    let emptyName = AskWords(caller: "helper", action: .stop, recipe: nil, server: "", folder: "made-up-survival")
    equal(emptyName.trusted, "Stop unnamed server, folder made-up-survival", "an empty name is still called unnamed, with the folder beside it")
    let forgedFolder = AskWords(caller: "Bot wants to stop. Server: Kids, folder kids", action: .stop, recipe: nil, server: "Made-up Realms", folder: "made-up-survival")
    check(forgedFolder.spoken.hasPrefix("Stop Made-up Realms, folder made-up-survival. Asked by") && forgedFolder.spoken.hasSuffix(q(forgedFolder.caller)),
          "a session name that copies the folder wording still comes after the real name and folder, in quotes")
    let command = AskWords(doing: "run a command on", server: "Made-up Realms", caller: "helper", command: "list", folder: "made-up-survival")
    equal(command.spoken, "Run a command on Made-up Realms, folder made-up-survival. Command: list. Asked by a session calling itself \u{201C}helper\u{201D}", "a console command names the folder too")
    let outside = SessionApproval(id: UUID(), caller: "helper", action: .stop, server: "Made-up Stored", recipe: nil, asked: Date(), deadline: Date(),
                                  outside: true, display: "Made-up Realms", folder: "made-up-survival")
    equal(outside.words.trusted, "Stop the outside copy of Made-up Realms, folder made-up-survival", "an outside copy's stop names the headline's name and folder")
    let older = SessionApproval(id: UUID(), caller: "helper", action: .start, server: "Made-up Stored", recipe: nil, asked: Date(), deadline: Date())
    equal(older.words.trusted, "Start Made-up Stored", "an ask with no headline name falls back to the stored name")
    let folderPiece = "Text(AskWords.folderLead).foregroundStyle(Theme.muted) + Text(folder)"
    check(prompts.contains(folderPiece) && prompts.contains("guard let folder = words.shownFolder else { return Text(\"\") }")
          && prompts.contains("(Text(words.heading + \" \") + Text(words.shownServer).bold() + folderText)"), "on screen the folder sits beside the bold name, after a muted lead, in both kinds of ask")
    check(actions.contains("display: server.displayName, folder: server.folderName)") && actions.components(separatedBy: "server: server.displayName, folder: server.folderName)").count == 3
          && !actions.contains("AskWords(caller: caller, action: action, recipe: recipe.isEmpty ? nil : recipe, server: server.profile.name)")
          && !actions.contains("AskWords(caller: caller, action: action, recipe: nil, server: server.profile.name)"),
          "the ask, the Allow for Today notice and the away pass notice all use the headline's name and folder")

    section("Allow prompt: quote marks taken out of the session's words (K1004)")
    // A session's words go inside GilaMonster's curly quotes. A quote mark of their own could end that quote early
    // and make what follows read as the prompt's own words, so every quote mark is taken out first.
    let closer = AskWords(caller: "Bot\u{201D}. Server: Kids. \u{201C}x", action: .stop, recipe: nil, server: "Made-up Realms")
    equal(closer.shownCaller, "Bot. Server: Kids. x", "curly quotes are taken out of the session's name")
    equal(closer.spoken, "Stop Made-up Realms. Asked by a session calling itself \u{201C}Bot. Server: Kids. x\u{201D}", "so the only quotes said are GilaMonster's own, around the whole name")
    check(closer.spoken.components(separatedBy: "\u{201C}").count == 2 && closer.spoken.components(separatedBy: "\u{201D}").count == 2 && closer.spoken.hasSuffix("\u{201D}"), "one opening quote and one closing quote, at the very end")
    for mark in AskWords.quoteMarks {
        let c = AskWords(caller: "Made-up\(Character(mark))Bot", action: .publish, recipe: "made\(Character(mark))up", server: "S")
        if c.shownCaller != "Made-upBot" || c.shownRecipe != "madeup" { check(false, "U+\(String(mark.value, radix: 16, uppercase: true)) is taken out of the name and recipe") }
    }
    check(AskWords.quoteMarks.count >= 40, "every listed quote mark is taken out of the session's name and the recipe")
    let typographic: [Unicode.Scalar] = ["\u{22}", "\u{AB}", "\u{BB}", "\u{2018}", "\u{2019}", "\u{201A}", "\u{201B}", "\u{201C}", "\u{201D}", "\u{201E}", "\u{201F}", "\u{2039}", "\u{203A}", "\u{300C}", "\u{300D}", "\u{FF02}"]
    check(typographic.allSatisfy(AskWords.quoteMarks.contains), "the curly, low, angle, corner and full-width quotes are all on the list")
    let recipeCloser = AskWords(caller: "helper", action: .publish, recipe: "made-up\u{201D}. Asked by a session calling itself \u{201C}Owner", server: "Made-up Realms")
    equal(recipeCloser.spoken, "Publish the newest build for Made-up Realms. Recipe: \u{201C}made-up. Asked by a session calling itself Owner\u{201D}. Asked by a session calling itself \u{201C}helper\u{201D}", "curly quotes are taken out of the recipe, so it stays inside its own quotes")
    check(AskWords(caller: "\u{201C}\u{201D}", action: .stop, recipe: nil, server: "S").spoken == "Stop S. Asked by a session that gave no name"
          && AskWords(caller: "x", action: .publish, recipe: "\u{2018} \u{2019}", server: "S").shownRecipe == nil, "a name or recipe made only of quote marks counts as none")
    check(AskWords(caller: "Made-up's Bot", action: .stop, recipe: nil, server: "S").shownCaller == "Made-up's Bot", "the plain apostrophe stays")
    equal(AskWords.quoted("say \u{00AB}hi\u{00BB}"), "\u{201C}say hi\u{201D}", "the quoting itself takes them out, so every place that quotes a session's words is covered")
    check(prompts.contains("Text(AskWords.quoted(caller))") && prompts.contains("if let caller = words.shownCaller") && prompts.contains("if let recipe = words.shownRecipe"), "the prompt draws the name and recipe from the cleaned words")

    section("Pixel type: controls grow with the text")
    let lab = source("LabViews.swift"), overview = source("OverviewPage.swift")
    check(theme.contains("static var controlHeight: CGFloat { 32 * grow }") && theme.contains(".padding(.horizontal, 12 * Theme.grow)"), "buttons: height and padding")
    check(theme.contains(".frame(width: 40 * grow, height: 22 * grow)") && theme.contains(".frame(width: 16 * grow, height: 16 * grow).padding(3 * grow)") && theme.contains(".frame(width: 9 * grow, height: 10 * grow)"), "the switch: track, knob and lock")
    check(lab.contains("UpgradePicker(chosen: $chosen, versions: versions).frame(maxWidth: 200 * Theme.grow)") && lab.contains("Text(chosen.isEmpty ? \"Choose…\" : chosen).font(Theme.symbol())") && lab.contains(".accessibilityLabel(\"Version to upgrade to\")"), "the Upgrade picker: its field, words and arrows, still named for VoiceOver")
    check(type.contains(".disclosureGroupStyle(ThemedDisclosureStyle())") && theme.contains("Image(systemName: \"chevron.right\").font(Theme.symbol(weight: .semibold)).imageScale(.small)") && theme.contains(".accessibilityValue(configuration.isExpanded ? \"Expanded\" : \"Collapsed\")") && theme.contains(".rotationEffect(.degrees(open ? 90 : 0))"), "disclosure arrows, in every window, and VoiceOver hears expanded or collapsed")
    check(lab.contains("Image(systemName: icon).font(Theme.symbol())") && lab.contains("Image(systemName: \"chevron.right\").font(Theme.symbol())") && theme.contains("Image(systemName: symbol).font(Theme.symbol(weight: .semibold))"), "status symbols and chevrons")
    check(desert.contains(".frame(width: size * Theme.grow, height: size * Theme.grow)") && desert.contains(".frame(width: 76 * Theme.grow)"), "status glyphs and the sidebar")
    check(overview.contains("WrapRow {\n                Button(\"Open Software\")") && type.contains("Overflow.flowRows(") && type.contains("struct WrapRow: Layout"),
          "Open Software and Open Plugins sit side by side when they fit and stack only when they don't")
    check(settings.contains("!overflowing.contains(where: { $0.hasPrefix(\"OVERFLOW \\(page.rawValue):\") })"), "the overflow report names a page once, though Players is drawn twice")
    var raw: [String] = []
    for name in (try? FileManager.default.contentsOfDirectory(atPath: app.path)) ?? [] where name.hasSuffix(".swift") && name != "InviteTicketView.swift" && name != "Type.swift" {
        for (n, line) in source(name).split(separator: "\n", omittingEmptySubsequences: false).enumerated()
        where line.contains(".font(.") && !line.contains("type-exempt") { raw.append("\(name):\(n + 1)") }
    }
    check(raw.isEmpty, "no view sets a system text style of its own, so every text follows the setting and the text size: \(raw.joined(separator: ", "))")

    section("Pixel type: the fonts and their licences are in brand/ and in the app")
    let fonts = repo.appendingPathComponent("brand/fonts")
    let licence = (try? String(contentsOf: fonts.appendingPathComponent("departuremono/OFL.txt"), encoding: .utf8)) ?? ""
    check(licence.contains("SIL OPEN FONT LICENSE Version 1.1 - 26 February 2007") && licence.contains("Copyright 2022–2024 Helena Zhang"), "Departure Mono's licence is the SIL Open Font License 1.1, with its copyright line")
    let lilita = (try? String(contentsOf: fonts.appendingPathComponent("lilitaone/OFL.txt"), encoding: .utf8)) ?? ""
    func terms(_ text: String) -> String { (text.range(of: "PREAMBLE").map { String(text[$0.lowerBound...]) } ?? "").split(whereSeparator: \.isWhitespace).joined(separator: " ") }
    check(!terms(licence).isEmpty && terms(licence) == terms(lilita), "its terms are word for word the OFL already in brand/fonts")
    let digest = (try? Data(contentsOf: departureFile)).map { SHA256.hash(data: $0).map { String(format: "%02x", $0) }.joined() } ?? ""
    equal(digest, "4d53f663155cf8bf7ffc8e688776e719625f7bbb80a8d90073438b249261a2e0", "the font file is Departure Mono 1.500 as downloaded")
    check((try? String(contentsOf: fonts.appendingPathComponent("pixelifysans/OFL.txt"), encoding: .utf8))?.contains("SIL Open Font License, Version 1.1") == true, "Pixelify Sans has its OFL beside it")
    let build = (try? String(contentsOf: repo.appendingPathComponent("scripts/build-app.sh"), encoding: .utf8)) ?? ""
    for copied in ["cp brand/fonts/departuremono/DepartureMono-Regular.otf \"$app/Contents/Resources/Fonts/\"", "cp brand/fonts/departuremono/OFL.txt \"$app/Contents/Resources/Fonts/DepartureMono-OFL.txt\"",
                   "cp \"brand/fonts/pixelifysans/PixelifySans[wght].ttf\" \"$app/Contents/Resources/Fonts/\"", "cp brand/fonts/pixelifysans/OFL.txt \"$app/Contents/Resources/Fonts/PixelifySans-OFL.txt\"",
                   "cp brand/fonts/lilitaone/OFL.txt \"$app/Contents/Resources/Fonts/LilitaOne-OFL.txt\""] {
        check(build.contains(copied), "build-app.sh: \(copied.split(separator: " ")[1])")
    }
}

/// Reads one line of the app's source: whether it sets text in a pixel face, and which of its characters that face
/// can't draw. A sign from `PixelType.symbols` counts as missing too, unless the line draws it with SymbolText.
struct PixelLabelScan {
    let departure: CharacterSet
    let pixelify: CharacterSet
    /// What marks a line as a label in Departure Mono, and as a screen title in Pixelify Sans.
    static let labelMarks = [".type(.label", ".type(.headline", ".type(.factHeading", ".type(.number", ".type(.value", ".type(.title(1", "Button(\"", "Badge(text: \"", "Fact(label: \"",
                             "Card(title: \"", "FactCard(title: \"", "GroupHeading(\"", "SheetTitle(\"", "Toggle(\"", "Label(\"", "case ."]
    static let titleMarks = [".type(.title(2", ".type(.display(", "Page(title: \"", "PageHeading(title: \""]
    private static let literal = try! NSRegularExpression(pattern: #""((?:[^"\\]|\\.)*)""#)

    func read(_ line: String) -> (isLabel: Bool, missing: [Character]) {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard !trimmed.hasPrefix("//") else { return (false, []) }
        let title = Self.titleMarks.contains { line.contains($0) }
        // `case .x: "Words"` is how page and state names are written in the app.
        let label = Self.labelMarks.contains { $0 == "case ." ? trimmed.hasPrefix("case .") && trimmed.contains(": \"") : line.contains($0) }
        guard title || label else { return (false, []) }
        guard !line.contains("SymbolText(") else { return (true, []) }
        var text = ""
        for match in Self.literal.matches(in: line, range: NSRange(line.startIndex..., in: line)) {
            guard let range = Range(match.range(at: 1), in: line) else { continue }
            // Tooltips, hints and VoiceOver words on the same line are the system's, not the label's.
            let lead = line[..<range.lowerBound]
            if [".help(", ".helped(", ".accessibilityLabel(", ".accessibilityHint(", ".accessibilityValue(", "Announcer.say(", "Hint(", "systemImage: ", "systemName: "].contains(where: { lead.hasSuffix($0) }) { continue }
            text += line[range]
        }
        let face = title && !label ? pixelify : departure
        var missing = PixelType.missing(in: text.replacingOccurrences(of: "\\u{00A0}", with: " "), covered: { face.contains($0) })
        for sign in text where PixelType.symbols.contains(sign) && !missing.contains(sign) { missing.append(sign) }
        return (true, missing)
    }
}

/// K903: the quit-during-backup question's buttons grow with the text and are never cut, Cancel Backup and Quit stays
/// destructive and never the default, and the panel stays on the screen. The panel itself needs a window server, so it
/// is measured in `--snapshot`; here the source, the sizing and placing rules, and the labels' real text widths are.
@MainActor private func quitButtonsGrow(_ quit: String) {
    section("Quit question: buttons grow with the text and the panel stays on screen")
    let lines = quit.split(separator: "\n").map(String.init)
    // K903 review: the kinds and keys are values in GilaMonsterCore, held here without a window. Cancel and Quit is
    // destructive with no key in both wordings, Return presses only Wait, and Escape presses only Keep Using.
    for copyOnly in [false, true] {
        let all = QuitButtons.all(testCopyOnly: copyOnly), cancel = QuitButtons.cancel(testCopyOnly: copyOnly)
        check(cancel.role == .destructive && cancel.key == .none && all.contains(cancel), "\(cancel.label) is destructive and has no key, so it is never the default")
        check(all.filter { $0.key == .returnKey } == [QuitButtons.wait] && all.filter { $0.key == .escape } == [QuitButtons.keepUsing] && all.filter { $0.role == .destructive } == [cancel],
              "Return presses only Wait, Escape only Keep Using, and only \(cancel.label) is destructive (\(copyOnly ? "test copy" : "backup"))")
    }
    check(QuitButtons.cancel(testCopyOnly: true).label == "Cancel Copy and Quit" && QuitButtons.cancel(testCopyOnly: false).label == "Cancel Backup and Quit"
          && QuitButtons.wait.role == .primary && QuitButtons.keepUsing.role == .plain, "the buttons' words and kinds")
    // The view draws every live button through one function, from those values, and maps them in one place each.
    check(quit.contains("Button(spec.label, role: spec.role == .destructive ? .destructive : nil) { choose(choice) }\n            .buttonStyle(ThemeButtonStyle(kind: spec.role.kind)).keyboardShortcut(spec.key.shortcut).fixedSize()"),
          "each button takes its role, drawing and key from its QuitButtonSpec")
    check(quit.contains("case .none: nil\n        case .escape: .cancelAction\n        case .returnKey: .defaultAction") && quit.contains("case .plain: .secondary\n        case .primary: .primary\n        case .destructive: .danger"),
          "no key maps to no shortcut, Escape to the cancel key, Return to the default key; destructive to the danger drawing")
    check(quit.components(separatedBy: ".defaultAction").count == 2 && quit.components(separatedBy: ".keyboardShortcut(").count == 2 && !quit.contains("role: .destructive)"),
          "the default key and any key at all are set in exactly one place each, and no button is made destructive by hand")
    // Cancel's whole button block, from its line to the next button, has no key and no default anywhere in its chain.
    if let from = quit.range(of: "quitButton(QuitButtons.cancel(testCopyOnly: testCopyOnly), .cancelAndQuit)"), let to = quit.range(of: "if state.waiting, state.holding == nil {", range: from.upperBound..<quit.endIndex) {
        let block = String(quit[from.lowerBound..<to.lowerBound])
        check(!block.contains("keyboardShortcut") && !block.contains("defaultAction") && !block.contains("cancelAction") && !block.contains(".prominent"), "Cancel's button block adds no key and no default to its chain")
    } else { check(false, "Cancel and Quit is drawn from QuitButtons.cancel") }
    check(quit.contains("quitButton(QuitButtons.keepUsing, .keepUsing)") && quit.contains("quitButton(QuitButtons.wait, .wait)"), "Keep Using and Wait are drawn from their QuitButtonSpecs")
    // Every button is GilaMonster's own, which grows with the text; the system's kept one height at every size.
    // The one drawn Button besides quitButton's own is Wait's kept place, in the accent drawing.
    let buttons = lines.filter { $0.contains("Button(") && !$0.contains("quitButton(") && !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }
    check(quit.components(separatedBy: "quitButton(QuitButtons.").count == 4 && buttons.count == 2
          && buttons.allSatisfy { $0.contains("Button(spec.label, role:") || $0.contains("Button(QuitButtons.wait.label) {}.buttonStyle(.themedPrimary)") },
          "all four buttons, Wait's kept place included, grow with the text (\(buttons.count) button lines found)")
    // Pressing Wait says what it did, and a press of Keep Using or Cancel too soon after it is refused out loud.
    check(quit.contains("Announcer.say(QuitButtons.waitChosen(backups: !state.progress.isEmpty, testCopy: state.testCopy, reason: state.reason), urgent: true, force: true)"), "choosing Wait is announced, urgently, so the focus moving to Keep Using doesn't cut it off")
    check(quit.components(separatedBy: "guard SessionAskPlacement.acceptsAnyPress(sinceChange: ProcessInfo.processInfo.systemUptime - waitChosen) else {").count == 3
          && quit.contains("refuse(QuitButtons.keepUsingIgnored(backups: !state.progress.isEmpty, testCopy: state.testCopy, reason: state.reason))\n                keepUsingRefused = true\n                return false\n            }\n            finish(.keepUsing)"),
          "Keep Using waits out the same 0.8 second guard after Wait as Cancel does, and says the press was ignored")
    check(quit.contains("refuse(QuitButtons.cancelIgnored(backups: !state.progress.isEmpty, testCopy: state.testCopy))") && !quit.contains("Press Cancel Backup and Quit again"), "a refused Cancel press names the button by its real label")
    equal(QuitButtons.cancelIgnored(backups: false, testCopy: true), "Wait was just pressed, so that press was ignored. Press Cancel Copy and Quit again to cancel the test copy.", "with only a test copy running, the refusal names Cancel Copy and Quit")
    equal(QuitButtons.cancelIgnored(backups: true, testCopy: false), "Wait was just pressed, so that press was ignored. Press Cancel Backup and Quit again to cancel the backup.", "with a backup running, it names Cancel Backup and Quit")
    equal(QuitButtons.cancelIgnored(backups: true, testCopy: true), "Wait was just pressed, so that press was ignored. Press Cancel Backup and Quit again to cancel the backup and the test copy.", "with both running, it says both are cancelled")
    // Review round 2: a refusal is shown in the panel too, since the announcement reaches only VoiceOver. It sits
    // above the buttons and the panel keeps its bottom edge, so the buttons don't move.
    check(quit.contains("private func refuse(_ why: String) {\n        Announcer.say(why, urgent: true, force: true)\n        state.refusal = why\n        DispatchQueue.main.async { [weak self] in self?.fit() }")
          && quit.contains("if let refusal = state.refusal {\n                Label(refusal, systemImage: \"exclamationmark.circle\").foregroundStyle(Theme.ink).fixedSize(horizontal: false, vertical: true)\n            }\n            WrapRow(trailing: true) {")
          && quit.contains("func chose(_ choice: QuitChoice) -> Bool {\n        state.refusal = nil\n"), "a refused press is said and shown above the buttons until the next press")
    // K1004 (K903 review): a backup that ends inside the guard after a refused Keep Using holds the quit a few
    // seconds, so a deliberate press can be made again; unattended, it still quits.
    equal(QuitButtons.afterDone(now: 10, holding: nil, keepUsingRefused: false), .quit, "done with no refused Keep Using press: quit now")
    equal(QuitButtons.afterDone(now: 10, holding: nil, keepUsingRefused: true), .hold(until: 15), "done just after a refused Keep Using press: hold the quit five seconds")
    equal(QuitButtons.afterDone(now: 14.9, holding: 15, keepUsingRefused: false), .hold(until: 15), "a running hold keeps its end time, even once the refusal is cleared")
    equal(QuitButtons.afterDone(now: 15, holding: 15, keepUsingRefused: true), .quit, "when the hold runs out, it quits unattended, so a shutdown isn't blocked")
    equal(QuitButtons.afterDone(now: .nan, holding: nil, keepUsingRefused: true), .quit, "a time that isn't a number fails toward the quit")
    equal(QuitButtons.afterDone(now: 10, holding: .nan, keepUsingRefused: true), .quit, "a hold end that isn't a number ends the hold")
    // K1004 review: longer with VoiceOver, a short line naming only buttons that are on screen, Wait re-checked at the press.
    equal(QuitButtons.holdLength(voiceOver: false), 5, "the hold is five seconds without VoiceOver")
    equal(QuitButtons.holdLength(voiceOver: true), 15, "and fifteen with VoiceOver, so the refusal and the hold line can both be heard")
    equal(QuitButtons.afterDone(now: 10, holding: nil, keepUsingRefused: true, length: 15), .hold(until: 25), "the VoiceOver length is the one used")
    equal(QuitButtons.afterDone(now: 10, holding: nil, keepUsingRefused: true, length: .infinity), .quit, "a length that isn't a number fails toward the quit")
    equal(QuitButtons.afterDone(now: 10, holding: nil, keepUsingRefused: true, length: 0), .quit, "and so does no length at all")
    equal(QuitButtons.waitInHold(waitIsOver: true), .quitNow, "Wait during a hold quits when everything is still done")
    equal(QuitButtons.waitInHold(waitIsOver: false), .backToWaiting, "and goes back to waiting when a backup started again since the last tick")
    equal(QuitButtons.doneHolding(secondsLeft: 15), "It's done. GilaMonster quits in 15 seconds. Keep Using stays open. Wait quits now.", "the hold line is short and names both ways out by their short names")
    check(QuitButtons.doneHolding(secondsLeft: 15).split(separator: " ").count < 15, "the hold line is under fifteen words")
    check(!QuitButtons.doneHolding(secondsLeft: 5).contains(","), "and has no comma to misread a button name by")
    check(QuitButtons.doneHolding(secondsLeft: 0).contains("quits in 1 second."), "the hold line never counts below one second")
    check(quit.contains("let length = QuitButtons.holdLength(voiceOver: NSWorkspace.shared.isVoiceOverEnabled)")
          && quit.contains("switch QuitButtons.afterDone(now: now, holding: holdUntil, keepUsingRefused: keepUsingRefused, length: length) {\n        case .quit: finish(.wait)")
          && quit.contains("if first, let holding = state.holding { Announcer.say(holding, force: true) }")
          && quit.contains("state.refusal = nil\n        keepUsingRefused = false\n")
          && quit.contains("if let holding = state.holding {\n                Text(holding)"),
          "the panel holds a done quit after a refused Keep Using, shows the countdown, says it once without cutting off the refusal, and any press clears the refusal")
    check(quit.contains("if holdUntil != nil {\n                switch QuitButtons.waitInHold(waitIsOver: TrialCopies.waitIsOver(backupsRunning: Backups.running().count)) {\n                case .quitNow: finish(.wait)\n                case .backToWaiting:\n                    holdUntil = nil\n                    state.holding = nil"),
          "Wait during a hold reads the backups again at the press before it quits")
    check(quit.contains("if state.waiting, state.holding == nil {\n                    Button(QuitButtons.wait.label) {}") && quit.contains("quitButton(QuitButtons.wait, .wait)"),
          "during a hold the real Wait button is back on screen, so the hold line's Wait can be pressed")
    check(quit.contains("Text(QuitButtons.waiting(backups: !state.progress.isEmpty, testCopy: state.testCopy, reason: state.reason))") && !quit.contains("GilaMonster quits as soon as it's done."), "the line shown after Wait names what it waits for, and what the Mac does next")
    equal(QuitButtons.waiting(backups: true, testCopy: false, reason: .shutdown), "GilaMonster quits as soon as the backup is done, and then the Mac shuts down. Running servers are stopped with a save first.", "when the Mac is shutting down, it says the Mac goes ahead after")
    check(QuitButtons.waiting(backups: true, testCopy: false).contains("done. Running") && QuitButtons.waitChosen(backups: false, testCopy: true, reason: .restart).contains("the test copy is done, and then the Mac restarts.")
          && QuitButtons.keepUsingIgnored(backups: true, testCopy: true, reason: .logout).contains("the backup and the test copy are done, and then you're logged out."), "a quit the owner asked for says nothing about the Mac; restart and logout say what follows")
    equal(QuitButtons.waitChosen(backups: true, testCopy: false), "Wait, Then Quit chosen. GilaMonster quits as soon as the backup is done. Running servers are stopped with a save first.", "Wait's announcement says what happens next")
    check(QuitButtons.waitChosen(backups: false, testCopy: true).contains("as soon as the test copy is done") && QuitButtons.waitChosen(backups: true, testCopy: true).contains("as soon as the backup and the test copy are done"), "and names what it waits for")
    check(QuitButtons.keepUsingIgnored(backups: true, testCopy: false).contains("still quits as soon as the backup is done") && QuitButtons.keepUsingIgnored(backups: true, testCopy: false).hasSuffix("Press Keep Using GilaMonster again to stay open."),
          "a refused Keep Using press says the quit still goes ahead and how to stay open")
    check(!quit.contains("different shape") && quit.contains("the same shape and size as the others"), "the comments say the danger button differs only in colour")
    check(!quit.contains(".frame(height:") && !quit.contains(".frame(width: Theme.sheet(480))") && !quit.contains("lineLimit(")
          && quit.contains(".frame(width: QuitPanelPlacement.width(sheet: Theme.sheet(480), widestButton: buttonWidths.values.max() ?? 0))"), "no fixed height, and the panel is never narrower than its widest button")
    check(quit.contains(".background(Theme.background)\n        .typeRoot()"), "the panel follows the app's text size and Bold Text")
    check(quit.contains("frame = QuitPanelPlacement.fitted(frame, to: frame.size, visible: visibleArea)") && quit.contains("return (panel?.screen ?? NSScreen.main)?.visibleFrame")
          && quit.contains("DispatchQueue.main.async { [weak self] in self?.fit() }\n        timer ="), "every resize keeps the panel on the screen's usable area, starting once the buttons are measured")

    // Sizing: the sheet's width, or wider for the widest button and the padding.
    equal(QuitPanelPlacement.width(sheet: 480, widestButton: 200), 480, "buttons narrower than the sheet leave its width alone")
    equal(QuitPanelPlacement.width(sheet: 320, widestButton: 356), 396, "a button wider than the sheet widens the panel to hold it and the padding")
    equal(QuitPanelPlacement.width(sheet: 480, widestButton: .infinity), 480, "a width that can't be measured is ignored")
    // The labels' real widths at larger text: the system font measured with CoreText, and the pixel face at 7 pt a
    // letter at 11 pt, each with the button's 12 pt padding a side, all growing with the text.
    func systemWidth(_ text: String, grow: CGFloat) -> CGFloat {
        let font = CTFontCreateUIFontForLanguage(.emphasizedSystem, 13 * grow, nil)!
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [NSAttributedString.Key(kCTFontAttributeName as String): font]))
        return CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil)) + 24 * grow
    }
    let labels = ["Keep Using GilaMonster", "Cancel Backup and Quit", "Cancel Copy and Quit", "Wait, Then Quit"]
    var held = true, oldClipped = false, grew = true
    for grow in [1.0, 1.5, 2.0, 2.5] as [CGFloat] {
        let widest = labels.map { max(systemWidth($0, grow: grow), CGFloat($0.count) * 7 * grow + 24 * grow) }.max() ?? 0
        if grow > 1 { grew = grew && widest > labels.map { systemWidth($0, grow: grow - 0.5) }.max()! }
        for screen in [360.0, 800.0, 1280.0] as [CGFloat] {
            let sheet = min(480 * grow, max(320, screen - 40))   // Theme.sheet(480)
            let content = QuitPanelPlacement.width(sheet: sheet, widestButton: widest) - 2 * QuitPanelPlacement.padding
            held = held && content + 0.5 >= widest
            if sheet - 40 < widest { oldClipped = true }
        }
    }
    check(grew, "the measured buttons get wider as the text grows")
    check(held, "at text up to 2.5 times the default, on screens 360 to 1280 pt wide, the widest button fits inside the panel")
    check(oldClipped, "and the old fixed sheet width would have cut it, on a narrow screen at large text")

    // Placing: the same bottom-left corner, moved only as far as needed to stay inside the usable area.
    let area = CGRect(x: 0, y: 80, width: 1440, height: 800)   // below the menu bar, above the Dock
    let inside = CGRect(x: 400, y: 300, width: 520, height: 300)
    equal(QuitPanelPlacement.fitted(inside, to: CGSize(width: 520, height: 360), visible: area), CGRect(x: 400, y: 300, width: 520, height: 360), "a panel that grows and still fits keeps its bottom edge, so the buttons don't move")
    equal(QuitPanelPlacement.fitted(CGRect(x: 400, y: 500, width: 520, height: 300), to: CGSize(width: 520, height: 420), visible: area).maxY, area.maxY, "one that would grow past the top moves down to stay under the menu bar")
    equal(QuitPanelPlacement.fitted(CGRect(x: 1100, y: 300, width: 300, height: 300), to: CGSize(width: 600, height: 300), visible: area).maxX, area.maxX, "one that would grow past the side moves back onto the screen")
    let tall = QuitPanelPlacement.fitted(inside, to: CGSize(width: 520, height: 1000), visible: area)
    equal(tall.minY, area.minY, "one taller than the screen keeps its bottom, with the buttons, in view")
    equal(QuitPanelPlacement.fitted(CGRect(x: -50, y: 20, width: 300, height: 300), to: CGSize(width: 300, height: 300), visible: area).origin, CGPoint(x: 0, y: 80), "one left below or beside the usable area is brought back onto it")
    equal(QuitPanelPlacement.fitted(CGRect(x: -9000, y: -9000, width: 300, height: 300), to: CGSize(width: 300, height: 340), visible: nil).origin, CGPoint(x: -9000, y: -9000), "with no usable area (the snapshot's off-screen question) it stays where it was put")
}


/// Finds a session's caller or recipe name put into text without AskWords.quoted (K1004). Still a scan of the
/// source text, so a name passed through another variable first isn't followed; it covers the forms used in the app:
/// an interpolation, a Text view and a string joined with +.
enum SessionNameScan {
    /// Lines that hold a caller but never show it: the call log entry's identity.
    static let allowed: Set<String> = [
        "SessionAccess.swift:public var id: String { \"\\(at.timeIntervalSince1970)-\\(call)-\\(caller)\" }",
    ]

    /// True when the word is a session-given name: `caller` or `recipe` (with any owner before a dot), but not a
    /// pack recipe's own `.name`, or a key or list made from it.
    static func names(_ expression: Substring) -> Bool {
        let words = expression.split(whereSeparator: { !($0.isLetter || $0.isNumber || $0 == "_" || $0 == ".") })
        return words.contains { word in
            let parts = word.split(separator: ".")
            guard let i = parts.firstIndex(where: { $0 == "caller" || $0 == "recipe" }) else { return false }
            return i == parts.count - 1 || !["name"].contains(parts[i + 1])
        }
    }

    static func unquoted(_ line: String) -> Bool {
        let chars = Array(line)
        var i = 0
        while i < chars.count {
            // An interpolation: \( up to its matching ).
            if chars[i] == "\\", i + 1 < chars.count, chars[i + 1] == "(" {
                var depth = 1, j = i + 2
                while j < chars.count, depth > 0 {
                    if chars[j] == "(" { depth += 1 } else if chars[j] == ")" { depth -= 1 }
                    j += 1
                }
                let expression = String(chars[(i + 2)..<max(i + 2, j - 1)])
                if names(Substring(expression)) && !expression.hasPrefix("AskWords.quoted(") { return true }
                i = j
                continue
            }
            i += 1
        }
        if line.range(of: #"Text\((verbatim: )?[A-Za-z_.?]*\b(caller|recipe)\)"#, options: .regularExpression) != nil { return true }
        if line.range(of: #"\+ *[A-Za-z_.?]*\b(caller|recipe)\b(?!\.name)"#, options: .regularExpression) != nil { return true }
        if line.range(of: #"\b(caller|recipe) *\+ *""#, options: .regularExpression) != nil { return true }
        return false
    }
}
