import XCTest
@testable import PuttCore

/// The v0.2 failures, reproduced on SYNTHETIC traces before the classifier change (PV-031 step 1).
/// Each test asserts that v0.2 (LegacyCounter, the ported fallback) false-counts and that the
/// v0.3 classifier does not, on the identical trace.
final class LegacyBaselineTests: XCTestCase {
    let c = TraceBuilder.center

    private func settled(_ fps: Double, at p: Vec2? = nil) -> TraceBuilder {
        var b = TraceBuilder(fps: fps, jitter: 0.2, seed: 5)
        b.hold(0.3)
        b.place(p ?? c)
        b.hold(1.0)
        return b
    }

    func testHandCoveringBallAfterReady() {
        for fps in [30.0, 60, 120, 240] {
            var b = settled(fps)
            b.hidden(0.8)              // hand adjusts / covers the ball
            b.hold(1.0)
            XCTAssertEqual(runLegacy(b.frames), 1, "v0.2 false count reproduced at \(fps)")
            XCTAssertEqual(runClassifier(b.frames).0.count, 0, "v0.3 at \(fps)")
        }
    }

    func testNudgeOutOfSquareAfterReady() {
        for fps in [30.0, 60, 120, 240] {
            var b = settled(fps, at: c + Vec2(45, 0))
            b.move(to: c + Vec2(95, 0), over: 0.15)   // 1 diameter, ends outside the square
            b.hold(1.5)
            XCTAssertEqual(runLegacy(b.frames), 1, "v0.2 false count reproduced at \(fps)")
            let (r, _) = runClassifier(b.frames)
            XCTAssertEqual(r.count, 0, "v0.3 at \(fps)")
            XCTAssertEqual(r.readyCount, 2, "v0.3 re-settles at the new spot at \(fps)")
        }
    }

    func testPickupAfterReady() {
        for fps in [30.0, 60, 120, 240] {
            var b = settled(fps)
            b.move(to: c + Vec2(0, -25), over: 0.3, diameterTo: 85)
            b.remove()
            b.hold(1.5)
            XCTAssertEqual(runLegacy(b.frames), 1, "v0.2 false count reproduced at \(fps)")
            XCTAssertEqual(runClassifier(b.frames).0.count, 0, "v0.3 at \(fps)")
        }
    }

    func testLegacyStillCountsARealPutt() {
        var b = settled(60)
        b.roll(direction: Vec2(1, 0), speedDiamPerSec: 20, seconds: 1)
        b.remove()
        b.hold(1)
        XCTAssertEqual(runLegacy(b.frames), 1)
    }
}
