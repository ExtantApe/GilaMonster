import AppKit
import Foundation
import GilaMonsterCore
import GilaMonsterUI
import SwiftUI

/// Shorter labels (2027-01-01): each long toggle or button label became a short one, and the detail it dropped moved
/// into a tooltip that VoiceOver also reads (`.helped`), or an accessibility label. These checks hold each label to
/// its hint, so a shortened label never drops what the switch really does, and check that the ask window's countdown
/// lines fit the 262 pt column.
@MainActor func shortLabelChecks() {
    section("Short labels keep their meaning in a hint")
    let app = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("GilaMonster")
    func source(_ name: String) -> String { (try? String(contentsOf: app.appendingPathComponent(name), encoding: .utf8)) ?? "" }
    /// The text from `label` to the next control, so a hint is checked on its own control.
    func control(_ file: String, _ label: String) -> String {
        let text = source(file)
        guard let from = text.range(of: label) else { return "" }
        let rest = text[from.upperBound...]
        let next = ["Toggle(", "Button(", "Menu(", "if let", "if !"].compactMap { rest.range(of: $0)?.lowerBound }.min() ?? rest.endIndex
        return label + String(rest[..<next])
    }

    let access = "SessionAccessSection.swift"
    let master = control(access, "Toggle(\"Allow session commands\"")
    check(master.contains(".helped(\"Sessions on this Mac only can check server status and run console commands from the lists below.\")"),
          "Allow session commands says this Mac only, status and console commands, from the lists below")

    // A security switch: the words must name every kind of ask it lets through and the ones it never covers.
    let standing = control(access, "Toggle(\"Run these without asking\"")
    check(!standing.isEmpty, "the standing permission switch is labelled Run these without asking")
    check(standing.contains(".accessibilityLabel(\"Standing session permission for \\(server.displayName)\")"), "VoiceOver still hears it as standing session permission for the named server")
    for words in ["Starts, stops, restarts, pack changes and named-player checks on this server go ahead without a prompt.",
                  "Ask-first console commands still ask every time", "stopping a copy GilaMonster didn't start"] {
        check(standing.contains(words), "the standing permission hint says: \(words)")
    }
    // The hint is held to what SessionActions does: console commands and outside stops are never covered.
    let actions = (try? String(contentsOf: app.deletingLastPathComponent().appendingPathComponent("GilaMonsterCore/SessionActions.swift"), encoding: .utf8)) ?? ""
    check(actions.contains("} else if action != .runCommand, server.sessionPermission.skipsPrompt {") && actions.contains("if outsidePID != nil {\n                // Asked below, every time."),
          "standing permission still skips console commands and stops of an outside copy, as the hint says")
    check(Set(SessionAction.allCases.filter { $0.kind == .ask && $0 != .runCommand }) == [.start, .stop, .restart, .publish, .handoff, .hostingStart, .hostingStop, .hostingAdd, .hostingRemove],
          "the asks standing permission covers are still starts, stops, restarts and pack changes")

    check(source(access).contains("Button(\"Dismiss Notice\") { service.dismissRefusedSummary() }\n                        .accessibilityLabel(\"Dismiss Refused Commands Notice\")"),
          "Dismiss Notice keeps the longer name for VoiceOver")

    let prompts = "SessionPrompts.swift"
    let deny = control(prompts, "Button(\"Deny, End Access\")")
    check(deny.contains("service.denyAndTurnOff(ask.id)") && deny.contains("turns session access off") && deny.contains("Turn it back on in Settings."),
          "Deny, End Access denies and turns session access off, and its tooltip says so")
    check(source(prompts).contains("Session named itself. No answer in \\(minutes) minutes means no."), "the notification uses the same shorter words")

    for (file, label, hint) in [
        ("BackupsPage.swift", "Toggle(\"Thin out old backups\"", ".helped(\"Keeps everything recent, then one a day, then one a week.\")"),
        ("BackupsPage.swift", "Toggle(\"Test weekly when empty\"", ".helped(\"Tests the latest backup automatically once a week, at a time when nobody is on the server.\")"),
        ("LaunchPage.swift", "Toggle(\"Hide server window\"", ".helped(\"Starts the server with nogui, so Minecraft's own server window stays closed.\")"),
        ("SoftwarePage.swift", "Toggle(\"Auto-install at restart\"", ".helped(\"Installs new builds automatically at the next restart.\")"),
        ("ConnectionsCard.swift", "Button(\"Other web service\")", ".helped(\"A map, sign-in page, proxy or API.\")"),
        ("LinksPage.swift", "Toggle(\"Require sign-in for /map/\"", ".helped(\"Puts BlueMap's web map behind this sign-in page, at /map/.\")"),
    ] {
        check(control(file, label).contains(hint), "\(label) carries its hint")
    }
    let old = ["Deny and Turn Off\"", "Let sessions on this Mac check status", "Keep a spread:", "Let sessions do these without asking",
               "Other: web service", "Hide Minecraft's own server window", "Test automatically each week", "Install new builds automatically at the next restart\"",
               "Put BlueMap's web map behind this sign-in", "The name is the session's own", "Button(\"Dismiss Refused Commands Notice\")"]
    let all = ["SessionAccessSection.swift", "SessionPrompts.swift", "BackupsPage.swift", "LaunchPage.swift", "SoftwarePage.swift",
               "ConnectionsCard.swift", "LinksPage.swift"].map(source).joined()
    for words in old { check(!all.contains(words), "the long label is gone: \(words)") }

    section("Short labels: the countdown fits the ask window's column")
    // Drawn offscreen in the font the window uses, at the default text size. The column is 262 pt, less nothing: the
    // words' VStack has no padding of its own.
    func width(_ line: String) -> CGFloat {
        let renderer = ImageRenderer(content: Text(line).font(.body).monospacedDigit().fixedSize())
        renderer.scale = 1
        return CGFloat(renderer.cgImage?.width ?? 0)
    }
    check(source(prompts).contains("Text(\"Session named itself.\\nNo answer in \\(left / 60)") && source(prompts).contains(".type(.body).monospacedDigit()"),
          "the countdown is two lines in the body font with even digits")
    for line in ["Session named itself.", "No answer in 1:30 means no.", "No answer in 5:00 means no."] {
        let w = width(line)
        check(w > 0 && w <= 262, "\"\(line)\" is one line in 262 pt (\(Int(w.rounded(.up))) pt)")
    }
    let joined = width("Session named itself. No answer in 1:30 means no.")
    check(joined > 262, "as one sentence it would wrap (\(Int(joined.rounded(.up))) pt), so it's two deliberate lines")
}
