import CoreGraphics

/// One display, in AppKit's global coordinates (origin bottom-left of the primary screen,
/// y up; secondary screens may have negative x or y).
public struct ScreenRect: Sendable, Equatable {
    public var frame: CGRect
    public var visibleFrame: CGRect
    public init(frame: CGRect, visibleFrame: CGRect) {
        self.frame = frame
        self.visibleFrame = visibleFrame
    }
}

/// Where the panel goes. Pure: the caller passes the live screen list and mouse location on
/// every show and every screen change, so nothing is cached from a detached screen.
public enum PanelGeometry {
    public static let width: CGFloat = 820
    /// The panel's top edge sits this far down the visible frame (upper third).
    public static let topFraction: CGFloat = 0.22
    /// The panel grows with its rows up to this share of the visible height, then scrolls.
    public static let maxHeightFraction: CGFloat = 0.60

    /// The screen under the mouse; else the one nearest to it; else the first (primary).
    public static func screen(containing mouse: CGPoint, in screens: [ScreenRect]) -> ScreenRect? {
        if let hit = screens.first(where: { contains($0.frame, mouse) }) { return hit }
        return screens.min { distance($0.frame, mouse) < distance($1.frame, mouse) }
    }

    /// Tallest panel allowed on `screen`.
    public static func maxHeight(on screen: ScreenRect) -> CGFloat {
        (screen.visibleFrame.height * maxHeightFraction).rounded(.down)
    }

    /// The fixed y of the panel's top edge on `screen`. The panel only ever grows downward from it.
    public static func top(on screen: ScreenRect) -> CGFloat {
        screen.visibleFrame.maxY - (screen.visibleFrame.height * topFraction).rounded()
    }

    /// The frame for `height` hanging from a fixed top edge (origin is bottom-left in AppKit).
    public static func frame(top: CGFloat, midX: CGFloat, width: CGFloat = width, height: CGFloat) -> CGRect {
        let h = height.rounded()
        return CGRect(x: (midX - width / 2).rounded(), y: top - h, width: width, height: h)
    }

    /// The panel frame for a desired content height on the screen with the mouse.
    /// Returns nil only when there are no screens at all.
    public static func frame(mouse: CGPoint, screens: [ScreenRect], desiredHeight: CGFloat) -> CGRect? {
        guard let s = screen(containing: mouse, in: screens) else { return nil }
        let vf = s.visibleFrame
        let w = min(width, vf.width)
        let h = min(max(desiredHeight, 1), maxHeight(on: s))
        return frame(top: top(on: s), midX: vf.midX, width: w, height: h)
    }

    /// AppKit's NSMouseInRect for unflipped coordinates: x in [minX, maxX), y in (minY, maxY].
    static func contains(_ r: CGRect, _ p: CGPoint) -> Bool {
        p.x >= r.minX && p.x < r.maxX && p.y > r.minY && p.y <= r.maxY
    }

    static func distance(_ r: CGRect, _ p: CGPoint) -> CGFloat {
        let dx = max(r.minX - p.x, 0, p.x - r.maxX)
        let dy = max(r.minY - p.y, 0, p.y - r.maxY)
        return (dx * dx + dy * dy).squareRoot()
    }
}
