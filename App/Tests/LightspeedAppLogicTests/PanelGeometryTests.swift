import CoreGraphics
import LightspeedAppLogic
import Testing

@Suite struct PanelGeometryTests {
    // Primary 1512x982 laptop, menu bar 33 pt, Dock at the bottom.
    let laptop = ScreenRect(
        frame: CGRect(x: 0, y: 0, width: 1512, height: 982),
        visibleFrame: CGRect(x: 0, y: 70, width: 1512, height: 879))
    // External 2560x1440 to the LEFT of the laptop: negative x.
    let leftMonitor = ScreenRect(
        frame: CGRect(x: -2560, y: -200, width: 2560, height: 1440),
        visibleFrame: CGRect(x: -2560, y: -200, width: 2560, height: 1415))
    // External above the laptop.
    let aboveMonitor = ScreenRect(
        frame: CGRect(x: 0, y: 982, width: 1920, height: 1080),
        visibleFrame: CGRect(x: 0, y: 982, width: 1920, height: 1055))

    private func inside(_ f: CGRect, _ s: ScreenRect) -> Bool { s.visibleFrame.contains(f) }

    @Test func mouseOnPrimaryCentersInUpperThird() throws {
        let f = try #require(PanelGeometry.frame(mouse: CGPoint(x: 700, y: 500), screens: [laptop, leftMonitor], desiredHeight: 400))
        #expect(f.width == 820)
        #expect(f.midX == laptop.visibleFrame.midX)
        #expect(f.maxY == laptop.visibleFrame.maxY - (879 * PanelGeometry.topFraction).rounded())
        #expect(f.maxY == PanelGeometry.top(on: laptop))
        #expect(inside(f, laptop))
    }

    @Test func mouseOnSecondaryToTheLeftWithNegativeX() throws {
        let f = try #require(PanelGeometry.frame(mouse: CGPoint(x: -1000, y: 300), screens: [laptop, leftMonitor], desiredHeight: 400))
        #expect(f.minX < 0)
        #expect(f.midX == leftMonitor.visibleFrame.midX)
        #expect(inside(f, leftMonitor))
    }

    @Test func mouseOnScreenAbove() throws {
        let f = try #require(PanelGeometry.frame(mouse: CGPoint(x: 100, y: 1500), screens: [laptop, aboveMonitor], desiredHeight: 400))
        #expect(inside(f, aboveMonitor))
    }

    @Test func topEdgeOfAScreenBelongsToThatScreen() {
        // y == maxY is inside (NSMouseInRect semantics); y == minY of the screen above is not.
        let s = PanelGeometry.screen(containing: CGPoint(x: 10, y: 982), in: [laptop, aboveMonitor])
        #expect(s == laptop)
    }

    @Test func heightCapsAtSixtyPercentOfVisibleHeight() throws {
        let f = try #require(PanelGeometry.frame(mouse: CGPoint(x: 700, y: 500), screens: [laptop], desiredHeight: 5000))
        #expect(f.height == (879 * 0.6).rounded(.down))
        #expect(inside(f, laptop))
    }

    @Test func screenRemovedWhileVisibleFallsBackToARemainingScreen() throws {
        // Panel was on the left monitor; it's unplugged and the mouse is still at its old coordinates.
        let f = try #require(PanelGeometry.frame(mouse: CGPoint(x: -1000, y: 300), screens: [laptop], desiredHeight: 400))
        #expect(inside(f, laptop))
    }

    @Test func growingAndShrinkingKeepsTheTopEdge() {
        let top = PanelGeometry.top(on: laptop)
        let tops = [120.0, 410, 87, 530].map { PanelGeometry.frame(top: top, midX: 756, height: $0).maxY }
        #expect(Set(tops) == [top])
    }

    @Test func noScreensGivesNil() {
        #expect(PanelGeometry.frame(mouse: .zero, screens: [], desiredHeight: 100) == nil)
    }
}
