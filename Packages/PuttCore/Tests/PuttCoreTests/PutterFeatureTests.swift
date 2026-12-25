import XCTest
@testable import PuttCore

/// v0.6 SYNTHETIC tests for the two field failures of 2026-12-21 (A93, A95). The frames are
/// generated, modelled on what the recorded clips showed: a ball-sized bright putter feature (the
/// alignment stripes) about 1.75 diameters behind the ball at contact (A93), and the putter set over
/// the ball at address so it is hidden while the stripes sit still 3 diameters away (A95).
final class PutterFeatureTests: XCTestCase {
    let c = TraceBuilder.center
    let d = TraceBuilder.ballDiameter
    let square = Rect(center: TraceBuilder.center, width: TraceBuilder.squareSide, height: TraceBuilder.squareSide)
    let rates: [Double] = [30, 60, 120, 240]

    private struct Gen {
        let fps: Double
        let square: Rect
        var frames: [FrameObservation] = []
        var i = 0
        var t: Double { Double(i) / fps }
        mutating func frame(_ cands: [BallCandidate]) {
            frames.append(FrameObservation(time: t, candidates: cands, square: square))
            i += 1
        }
        mutating func repeatFor(_ seconds: Double, _ cands: (Double) -> [BallCandidate]) {
            let start = t
            for _ in 0..<max(1, Int((seconds * fps).rounded())) { frame(cands(t - start)) }
        }
    }

    private func ball(_ p: Vec2, _ diameter: Double = TraceBuilder.ballDiameter) -> BallCandidate {
        BallCandidate(center: p, diameter: diameter)
    }

    /// A93: at contact the ball is hidden for one frame and the stripes appear behind it; the ball
    /// then rolls forward while the stripes follow slowly. Must count once, following the ball.
    func testPutterFeatureBehindTheBallAtContactFollowsTheRealBall() {
        for fps in rates {
            var g = Gen(fps: fps, square: square)
            g.repeatFor(1.5) { _ in [self.ball(self.c)] }
            let stripes0 = c + Vec2(-1.75 * d, 0)
            g.frame([ball(stripes0, 0.8 * d)])                      // contact: ball hidden
            let speed = 64 * d                                     // ~2.7 m/s
            g.repeatFor(0.4) { dt in
                let tb = dt + 1 / fps
                var out = [self.ball(stripes0 + Vec2(4 * self.d * tb, 0), 0.8 * self.d)]
                let p = self.c + Vec2(speed * tb, 0)
                if p.x < self.c.x + 380 { out.append(self.ball(p)) }
                return out
            }
            g.repeatFor(1.0) { _ in [] }
            let (r, _) = runClassifier(g.frames, target: nil)
            XCTAssertEqual(r.count, 1, "fps \(fps)")
            XCTAssertEqual(r.confirmed.count, 1, "fps \(fps)")
            if let a = r.confirmed.first {
                XCTAssertGreaterThan(a.launchDirection?.x ?? 0, 0.9, "fps \(fps): must follow the ball forward")
            }
        }
    }

    /// The same contact with an aim set must also count (and not be rejected as wrong direction).
    func testPutterFeatureBehindTheBallCountsWithAimSet() {
        var g = Gen(fps: 240, square: square)
        g.repeatFor(1.5) { _ in [self.ball(self.c)] }
        let stripes0 = c + Vec2(-1.75 * d, 0)
        g.frame([ball(stripes0, 0.8 * d)])
        g.repeatFor(0.4) { dt in
            let tb = dt + 1.0 / 240
            var out = [self.ball(stripes0 + Vec2(4 * self.d * tb, 0), 0.8 * self.d)]
            let p = self.c + Vec2(64 * self.d * tb, 0)
            if p.x < self.c.x + 380 { out.append(self.ball(p)) }
            return out
        }
        g.repeatFor(1.0) { _ in [] }
        let (r, _) = runClassifier(g.frames, target: Vec2(1, 0))
        XCTAssertEqual(r.count, 1)
        XCTAssertFalse(r.attempts.contains { $0.reason == .wrongDirection })
    }

    /// A95: the putter is set over the ball at address (ball hidden) while the stripes sit still
    /// away from it, then the putter lifts and the ball is there. Never a count. A real putt after
    /// it still counts.
    func testPutterOverTheBallAtAddressNeverCounts() {
        for fps in rates {
            var g = Gen(fps: fps, square: square)
            g.repeatFor(1.5) { _ in [self.ball(self.c)] }
            g.repeatFor(1.3) { _ in [self.ball(self.c + Vec2(-3 * self.d, 0), 1.1 * self.d)] }
            g.repeatFor(1.5) { _ in [self.ball(self.c)] }
            let (before, _) = runClassifier(g.frames, target: nil)
            XCTAssertEqual(before.count, 0, "fps \(fps)")

            g.repeatFor(0.6) { dt in
                let p = self.c + Vec2(40 * self.d * (dt + 1 / fps), 0)
                return p.x < self.c.x + 380 ? [self.ball(p)] : []
            }
            g.repeatFor(1.0) { _ in [] }
            let (after, _) = runClassifier(g.frames, target: nil)
            XCTAssertEqual(after.count, 1, "fps \(fps)")
        }
    }

    /// A ball-sized object that appears displaced and then sits still (or creeps back) never counts.
    func testObjectThatAppearsDisplacedAndDoesNotKeepMovingNeverCounts() {
        for fps in rates {
            var g = Gen(fps: fps, square: square)
            g.repeatFor(1.5) { _ in [self.ball(self.c)] }
            g.repeatFor(0.8) { dt in [self.ball(self.c + Vec2(-2 * self.d + 0.5 * self.d * dt, 0))] }
            g.repeatFor(1.5) { _ in [self.ball(self.c)] }
            let (r, _) = runClassifier(g.frames, target: nil)
            XCTAssertEqual(r.count, 0, "fps \(fps)")
        }
    }

    /// After a count, the follow-through's ball is reported every frame it is seen, so recorded
    /// frames keep the whole roll.
    func testFollowBallIsReportedAfterConfirmation() {
        var g = Gen(fps: 240, square: square)
        g.repeatFor(1.5) { _ in [self.ball(self.c)] }
        g.repeatFor(0.3) { dt in
            let p = self.c + Vec2(20 * self.d * (dt + 1.0 / 240), 0)
            return [self.ball(p)]
        }
        let engine = CountingEngine(mode: .classifier, config: ClassifierConfig(), target: nil)
        var confirmedAt: Double?
        var followSeen = 0, afterFrames = 0
        for f in g.frames {
            let out = engine.process(f)
            if confirmedAt != nil {
                afterFrames += 1
                if engine.classifier.followBall != nil { followSeen += 1 }
            }
            for e in out.events {
                if case .attemptClosed(let a) = e, a.outcome == .confirmed { confirmedAt = f.time }
            }
        }
        XCTAssertNotNil(confirmedAt)
        XCTAssertGreaterThan(afterFrames, 10)
        XCTAssertEqual(followSeen, afterFrames)
        XCTAssertNil(engine.classifier.currentBall, "the count's ball is reported as followBall, not currentBall")
    }

    func testDisplayedPathIsSmoothedButKeepsItsEnds() {
        var raw: [Vec2] = []
        for i in 0..<20 { raw.append(Vec2(Double(i) * 20, i % 2 == 0 ? 0 : 4)) }   // 4 px zigzag
        let s = PathDisplay.smoothed(raw)
        XCTAssertEqual(s.count, raw.count)
        XCTAssertEqual(s.first, raw.first)
        XCTAssertEqual(s.last, raw.last)
        let zig = (1..<(raw.count - 1)).map { abs(s[$0].y - 2) }.max() ?? 0
        XCTAssertLessThan(zig, 1.4)                                                  // interior points within 0.67 px of the midline
        XCTAssertEqual(PathDisplay.smoothed(Array(raw.prefix(2))), Array(raw.prefix(2)))
    }
}
