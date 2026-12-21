import XCTest
@testable import PuttCore

/// PV-032: the protected area (square + one ball radius) never intersects a default control,
/// status, drawer or toast, on compact and large screens, with safe areas and larger text.
final class OverlayLayoutTests: XCTestCase {
    struct Device { let name: String; let size: Vec2; let insets: LayoutInsets }

    let devices = [
        Device(name: "compact 4.7\"", size: Vec2(375, 667), insets: LayoutInsets(top: 20, bottom: 0)),
        Device(name: "mini", size: Vec2(375, 812), insets: LayoutInsets(top: 50, bottom: 34)),
        Device(name: "standard", size: Vec2(393, 852), insets: LayoutInsets(top: 59, bottom: 34)),
        Device(name: "Pro Max", size: Vec2(440, 956), insets: LayoutInsets(top: 62, bottom: 34)),
        Device(name: "landscape short", size: Vec2(667, 375), insets: LayoutInsets(left: 0, right: 0)),
        Device(name: "landscape large", size: Vec2(956, 440), insets: LayoutInsets(left: 62, bottom: 21, right: 62))
    ]
    /// Bar thickness for default, large and accessibility text sizes.
    let bars: [Double] = [64, 80, 104]

    private func protectedRects(_ d: Device) -> [Rect] {
        let w = d.size.x, h = d.size.y
        let side = min(w, h) * 0.3
        let pad = side / 5                   // ball radius ≈ square / 5 at default size
        let centers = [Vec2(w / 2, h * 0.42), Vec2(w / 2, 10), Vec2(w / 2, h - 10), Vec2(10, h / 2), Vec2(w - 10, h / 2)]
        return centers.map { Rect(center: $0, width: side + 2 * pad, height: side + 2 * pad) }
    }

    func testProtectedAreaNeverIntersectsDefaultElements() {
        for d in devices {
            for bar in bars {
                for p in protectedRects(d) {
                    for drawerOpen in [false, true] {
                        let plan = OverlayLayout(.init(viewSize: d.size, safeInsets: d.insets, protectedRect: p,
                                                       barThickness: bar, drawerOpen: drawerOpen))
                        let tag = "\(d.name) bar \(bar) drawer \(drawerOpen) p \(p)"
                        for e in plan.defaultElements {
                            XCTAssertFalse(e.intersects(plan.protectedRect), "\(tag) element \(e)")
                        }
                        XCTAssertTrue(plan.squareRegion.contains(plan.protectedRect), tag)
                        if drawerOpen { XCTAssertTrue(plan.drawer != nil || plan.drawerAsSheet, tag) }
                        if let dr = plan.drawer {
                            XCTAssertFalse(dr.intersects(plan.statusBar), tag)
                            XCTAssertFalse(dr.intersects(plan.controlBar), tag)
                            XCTAssertGreaterThanOrEqual(dr.height, OverlayLayout.minimumDrawer - 1e-9, tag)
                        }
                        if let t = plan.toast, let dr = plan.drawer { XCTAssertFalse(t.intersects(dr), tag) }
                    }
                }
            }
        }
    }

    func testBarsRespectSafeAreaAndTouchTargets() {
        for d in devices {
            let plan = OverlayLayout(.init(viewSize: d.size, safeInsets: d.insets,
                                           protectedRect: Rect(center: d.size / 2, width: 100, height: 100)))
            XCTAssertGreaterThanOrEqual(plan.statusBar.minY, d.insets.top)
            XCTAssertLessThanOrEqual(plan.controlBar.maxY, d.size.y - d.insets.bottom + 1e-9)
            XCTAssertGreaterThanOrEqual(plan.controlBar.minX, d.insets.left)
            XCTAssertLessThanOrEqual(plan.controlBar.maxX, d.size.x - d.insets.right + 1e-9)
            XCTAssertGreaterThanOrEqual(min(plan.controlBar.width, plan.controlBar.height), 44)
        }
    }

    func testClampMovesWithoutShrinkingWhenItFits() {
        let region = Rect(x: 0, y: 100, width: 400, height: 500)
        let r = OverlayLayout.clamp(Rect(x: -20, y: 50, width: 120, height: 120), into: region)
        XCTAssertEqual(r.width, 120)
        XCTAssertEqual(r.height, 120)
        XCTAssertTrue(region.contains(r))
    }

    func testDefaultSquareIsNotMovedOnPortraitPhones() {
        // The app's default square (30% of the short side at 42% height) already fits: no jump on launch.
        for d in devices where d.size.y > d.size.x {
            let side = d.size.x * 0.3
            let p = Rect(center: Vec2(d.size.x / 2, d.size.y * 0.42), width: side * 1.4, height: side * 1.4)
            let plan = OverlayLayout(.init(viewSize: d.size, safeInsets: d.insets, protectedRect: p))
            XCTAssertEqual(plan.protectedRect, p, d.name)
        }
    }
}
