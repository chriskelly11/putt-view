import XCTest
@testable import PuttCore

final class PreviewMappingTests: XCTestCase {
    let buffer = Vec2(1920, 1080)

    private func assertClose(_ a: Vec2, _ b: Vec2, _ tol: Double = 1e-6, _ msg: String = "",
                             file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(a.x, b.x, accuracy: tol, msg, file: file, line: line)
        XCTAssertEqual(a.y, b.y, accuracy: tol, msg, file: file, line: line)
    }

    func testRoundTripAllConfigurations() {
        let views = [Vec2(375, 667), Vec2(390, 844), Vec2(440, 956), Vec2(956, 440)]
        let points = [Vec2(0, 0), Vec2(1920, 1080), Vec2(960, 540), Vec2(123.5, 987.25), Vec2(1700, 40)]
        for v in views {
            for rot in [0, 90, 180, 270] {
                for mirrored in [false, true] {
                    for g in [PreviewGravity.fill, .fit] {
                        let m = PreviewMapping(bufferSize: buffer, viewSize: v, rotationDegrees: rot, mirrored: mirrored, gravity: g)
                        for p in points {
                            assertClose(m.bufferPoint(fromView: m.viewPoint(fromBuffer: p)), p, 1e-6,
                                        "view \(v) rot \(rot) mirror \(mirrored) \(g)")
                        }
                    }
                }
            }
        }
    }

    /// Portrait back camera (rotation 90, aspect fill): the buffer's top edge is on the right of
    /// the screen and its left edge at the top. Matches the metadata-output convention
    /// x = viewY / H, y = 1 − viewX / W before cropping.
    func testPortraitKnownPoints() {
        let view = Vec2(390, 844)
        let m = PreviewMapping(bufferSize: buffer, viewSize: view, rotationDegrees: 90, gravity: .fill)
        // Buffer rotated is 1080 x 1920; fill scale = max(390/1080, 844/1920) = 0.4396.
        XCTAssertEqual(m.scale, 844.0 / 1920.0, accuracy: 1e-9)
        assertClose(m.viewPoint(fromBuffer: Vec2(960, 540)), Vec2(195, 422))           // center ↔ center
        // Buffer top-left corner → display top-right (cropped off-screen to the right for fill).
        let tl = m.viewPoint(fromBuffer: Vec2(0, 0))
        XCTAssertEqual(tl.y, 0, accuracy: 1e-9)
        XCTAssertGreaterThan(tl.x, view.x)
        // Moving +x in the buffer moves down the screen; +y moves left.
        let p = m.viewPoint(fromBuffer: Vec2(1060, 540))
        XCTAssertEqual(p.x, 195, accuracy: 1e-9)
        XCTAssertGreaterThan(p.y, 422)
        let q = m.viewPoint(fromBuffer: Vec2(960, 640))
        XCTAssertLessThan(q.x, 195)
    }

    func testFitLetterboxesAndShowsWholeBuffer() {
        let m = PreviewMapping(bufferSize: buffer, viewSize: Vec2(390, 844), rotationDegrees: 90, gravity: .fit)
        let r = m.visibleBufferRect
        XCTAssertEqual(r.width, 1920, accuracy: 1e-6)
        XCTAssertEqual(r.height, 1080, accuracy: 1e-6)
    }

    func testFillVisibleRectIsCropped() {
        let m = PreviewMapping(bufferSize: buffer, viewSize: Vec2(390, 844), rotationDegrees: 90, gravity: .fill)
        let r = m.visibleBufferRect
        XCTAssertEqual(r.width, 1920, accuracy: 1e-6)        // full height of the portrait screen
        XCTAssertLessThan(r.height, 1080)                     // sides cropped
    }

    func testRectAndDirectionMapping() {
        let m = PreviewMapping(bufferSize: buffer, viewSize: Vec2(390, 844), rotationDegrees: 90, gravity: .fill)
        let square = Rect(center: Vec2(960, 540), width: 160, height: 160)
        let v = m.viewRect(fromBuffer: square)
        let back = m.bufferRect(fromView: v)
        XCTAssertEqual(back.x, square.x, accuracy: 1e-6)
        XCTAssertEqual(back.width, square.width, accuracy: 1e-6)
        // Screen "up" is buffer −x for portrait back camera.
        let up = m.bufferDirection(fromView: Vec2(0, -1))!
        assertClose(up, Vec2(-1, 0), 1e-9)
        let right = m.bufferDirection(fromView: Vec2(1, 0))!
        assertClose(right, Vec2(0, -1), 1e-9)
        assertClose(m.viewDirection(fromBuffer: Vec2(-1, 0))!, Vec2(0, -1), 1e-9)
    }

    func testNormalizedRoundTrip() {
        let m = PreviewMapping(bufferSize: buffer, viewSize: Vec2(390, 844))
        let r = Rect(x: 100, y: 200, width: 300, height: 400)
        let back = m.pixels(fromNormalized: m.normalized(r))
        XCTAssertEqual(back.x, r.x, accuracy: 1e-9)
        XCTAssertEqual(back.height, r.height, accuracy: 1e-9)
    }
}
