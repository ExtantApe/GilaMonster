import CoreGraphics
import Foundation

/// Where and when the session ask window gets the owner's attention (K679 follow-up, 2026-11-17).
///
/// On 2026-11-17 three asks timed out while the owner sat at the Mac. The log showed why: every GilaMonster
/// notification was held back by the scheduled Sleep Focus ("muted by DND suppression", no sound), and macOS turns
/// time-sensitive down for a locally signed build, so the notification never helped. The ask window did open each
/// time, but it was small, silent and stayed on whichever of the two screens it was first opened on. So the window
/// now moves to the screen the pointer is on, every time, and GilaMonster plays its own sound (which a Focus doesn't
/// mute) when an ask arrives and once more with a minute left.
public enum SessionAskPlacement {
    /// Gap between the top of the usable screen area and the window.
    public static let topGap: CGFloat = 48

    /// The window's frame: centered across the top of the screen the pointer is on, inside that screen's usable area
    /// (below the menu bar, clear of the Dock). Falls back to the first screen when the pointer is on none of them.
    /// Coordinates are AppKit's, with y growing upward.
    public static func frame(size: CGSize, pointer: CGPoint, screens: [(frame: CGRect, visible: CGRect)]) -> CGRect? {
        guard let screen = screens.first(where: { $0.frame.contains(pointer) }) ?? screens.first else { return nil }
        let area = screen.visible
        let width = min(size.width, area.width)
        let height = min(size.height, area.height)
        let x = area.minX + (area.width - width) / 2
        let y = max(area.minY, area.maxY - topGap - height)
        return CGRect(x: x.rounded(), y: y.rounded(), width: width, height: height)
    }

    /// The usable area of the screen most of this window is on.
    public static func area(of window: CGRect, screens: [(frame: CGRect, visible: CGRect)]) -> CGRect? {
        func shared(_ r: CGRect) -> CGFloat { let i = r.intersection(window); return i.isNull ? 0 : i.width * i.height }
        return screens.max(by: { shared($0.frame) < shared($1.frame) })?.visible
    }

    /// Where an open window goes when what's in it changes size (K820 recheck). The top edge stays put, so the words
    /// don't move, and so does the middle unless the new width would run off the side. It stays on the screen it is on,
    /// and grows only down to that screen's usable bottom. A window already reaching below that (dragged there) is
    /// never made shorter than it was while its content needs the room.
    public static func resized(_ old: CGRect, to size: CGSize, screens: [(frame: CGRect, visible: CGRect)]) -> CGRect? {
        guard let area = area(of: old, screens: screens) else { return nil }
        let width = min(size.width, area.width)
        let height = min(size.height, max(old.maxY - area.minY, old.height))
        var x = old.minX
        if abs(width - old.width) > 0.5 { x = min(max(old.midX - width / 2, area.minX), area.maxX - width).rounded() }
        return CGRect(x: x, y: old.maxY - height, width: width, height: height)
    }

    /// How wide the window's content is: what it asks for, but never wider than the usable screen. Narrower than it
    /// asks for, the words wrap and the buttons move under them, so Deny and Allow always fit across the window. This
    /// settles the width only. When the asks are taller than the screen the list scrolls (K902): the first ask's Deny
    /// and Allow are in view when the window opens, and the lower asks' buttons are reached by scrolling.
    public static func contentWidth(ideal: CGFloat, visible: CGFloat) -> CGFloat { max(0, min(ideal, visible)) }

    /// Whether a row's words and its buttons sit side by side at this width: only when the buttons, a gap and a
    /// readable column for the words all fit. Otherwise the buttons go under the words.
    public static func sideBySide(width: CGFloat, wordsAtLeast: CGFloat, buttons: CGFloat, gap: CGFloat) -> Bool {
        wordsAtLeast + gap + buttons <= width + 0.0001
    }

    /// When the reminder sound plays for an ask: one minute before the deadline, if that is at least 20 seconds after
    /// it was asked. Nil when the wait is too short for a second sound to mean anything.
    public static func reminder(asked: Date, deadline: Date) -> Date? {
        let at = deadline.addingTimeInterval(-60)
        return at.timeIntervalSince(asked) >= 20 ? at : nil
    }

    /// The click guard on Allow and Deny (K721): a click in the moment after the rows change is ignored, so a row that
    /// lapses and lets the next one move up under the pointer can't take a click meant for the old one. A key press
    /// can't land on the wrong row that way, so only pointer clicks wait.
    public static let clickGuard: TimeInterval = 0.8
    public static func accepts(pointer: Bool, sinceChange: TimeInterval) -> Bool { !pointer || sinceChange > clickGuard }
    /// The same guard for every press, whatever it came from, for a button that destroys something (K860 review: the
    /// quit question's Cancel Backup and Quit). A key or VoiceOver press can land on a button that took another's turn
    /// as easily as a click, and VoiceOver's presses carry no event to tell them apart. Fails closed: an unknown time
    /// (not a number) counts as too soon.
    public static func acceptsAnyPress(sinceChange: TimeInterval) -> Bool { sinceChange > clickGuard }
}
