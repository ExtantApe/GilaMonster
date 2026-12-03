import CoreGraphics

/// The size and place of the question GilaMonster asks when you quit during a backup (K903).
///
/// Its buttons grow with the text, and each is as wide as its label. The panel is never narrower than its widest
/// button, so no label is cut at a large text size or with long wording. When its content changes size, it keeps its
/// bottom edge, so the buttons stay where they were (K860 review), and moves only as far as it must to stay on the
/// screen's usable area. Coordinates are AppKit's, with y growing upward.
public enum QuitPanelPlacement {
    /// The panel's padding on each side.
    public static let padding: CGFloat = 20

    /// How wide the panel's content is: the sheet's width at this text size, or wider when a button needs it.
    public static func width(sheet: CGFloat, widestButton: CGFloat) -> CGFloat {
        max(sheet, widestButton.isFinite ? widestButton + 2 * padding : 0)
    }

    /// The panel's frame once its content needs `size`: the same bottom-left corner, moved only to keep it inside
    /// `visible`. A panel taller than the usable area keeps its bottom, with the buttons, in view; one wider than it
    /// keeps its leading edge. With no usable area known, it stays where it was.
    public static func fitted(_ old: CGRect, to size: CGSize, visible: CGRect?) -> CGRect {
        var frame = CGRect(origin: old.origin, size: size)
        guard let area = visible, area.width > 0, area.height > 0 else { return frame }
        if frame.maxX > area.maxX { frame.origin.x = area.maxX - frame.width }
        if frame.minX < area.minX { frame.origin.x = area.minX }
        if frame.maxY > area.maxY { frame.origin.y = area.maxY - frame.height }
        if frame.minY < area.minY { frame.origin.y = area.minY }
        return frame
    }
}
