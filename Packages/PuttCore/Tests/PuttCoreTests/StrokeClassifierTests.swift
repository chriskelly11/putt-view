import XCTest
@testable import PuttCore

/// PV-031 / PV-040A. All traces are SYNTHETIC (see TraceBuilder). They run through
/// CountingEngine.process + CountingEngine.apply, the same calls the app makes.
final class StrokeClassifierTests: XCTestCase {
    let c = TraceBuilder.center
    let forward = Vec2(1, 0)

    private func settled(_ fps: Double, _ jitter: Double, at p: Vec2? = nil, seed: UInt64 = 7) -> TraceBuilder {
        var b = TraceBuilder(fps: fps, jitter: jitter, seed: seed)
        b.hold(0.3)                 // empty square
        b.place(p ?? c)
        b.hold(1.0)                 // ≥ 0.7 s stable → Ready
        return b
    }

    private func label(_ fps: Double, _ jitter: Double) -> String { "fps \(Int(fps)) jitter \(jitter)" }

    // MARK: Key sequence

    /// place → Ready → nudge → Ready → soft putt → return = exactly one count.
    func testKeySequenceCountsExactlyOnce() {
        for (fps, j) in allRates {
            var b = settled(fps, j)
            b.move(to: c + Vec2(25, 5), over: 0.12)       // nudge after Ready
            b.hold(1.2)                                   // stops: re-settle → Ready again
            b.roll(direction: forward, speedDiamPerSec: 6, decelDiamPerSec2: 1, seconds: 1.6)
            b.place(Vec2(1350, 545))                      // ball comes back from the far side
            b.roll(direction: Vec2(-1, 0), speedDiamPerSec: 6, seconds: 2.5)
            b.hold(1.0)
            let (r, _) = runClassifier(b.frames)
            XCTAssertEqual(r.count, 1, label(fps, j))
            XCTAssertEqual(r.readyCount, 2, label(fps, j))
            XCTAssertTrue(r.attempts.contains { $0.reason == .adjustment }, label(fps, j))
        }
    }

    // MARK: Placement and adjustments (no count)

    func testEntryAndContinuousAdjustmentNeverCounts() {
        for (fps, j) in allRates {
            var b = TraceBuilder(fps: fps, jitter: j, seed: 3)
            b.hold(0.3)
            b.place(c + Vec2(-30, 0))
            b.move(to: c + Vec2(-10, 10), over: 0.2)
            b.hold(0.15)
            b.move(to: c + Vec2(5, -5), over: 0.2)
            b.hold(0.2)
            b.move(to: c + Vec2(-20, 12), over: 0.3)   // a real move (32 px), not noise
            let stableFrom = b.now
            b.hold(1.2)
            let (r, cls) = runClassifier(b.frames)
            XCTAssertEqual(r.count, 0, label(fps, j))
            XCTAssertEqual(r.readyCount, 1, label(fps, j))
            XCTAssertEqual(cls.state, .armed, label(fps, j))
            let readyTimes = cls.log.records.filter { $0.to == .armed }.map(\.time)
            XCTAssertGreaterThanOrEqual(readyTimes.first ?? 0, stableFrom + 0.6 - 2.0 / fps, label(fps, j))
        }
    }

    func testPostReadyNudgeThenStopReSettles() {
        for (fps, j) in allRates {
            var b = settled(fps, j)
            b.move(to: c + Vec2(-20, 18), over: 0.1)
            b.hold(1.3)
            let (r, cls) = runClassifier(b.frames)
            XCTAssertEqual(r.count, 0, label(fps, j))
            XCTAssertEqual(r.readyCount, 2, label(fps, j))
            XCTAssertEqual(cls.state, .armed, label(fps, j))
            XCTAssertTrue(r.attempts.allSatisfy { $0.outcome == .rejected }, label(fps, j))
        }
    }

    func testPickupNeverCounts() {
        for (fps, j) in allRates {
            var b = settled(fps, j)
            b.move(to: c + Vec2(0, -25), over: 0.3, diameterTo: 85)
            b.remove()
            b.hold(1.5)
            let (r, _) = runClassifier(b.frames)
            XCTAssertEqual(r.count, 0, label(fps, j))
            XCTAssertTrue(r.attempts.allSatisfy { $0.outcome != .confirmed }, label(fps, j))
        }
    }

    func testHandCoveringBallNeverCounts() {
        for (fps, j) in allRates {
            var b = settled(fps, j)
            b.hidden(0.8)
            b.hold(1.0)
            b.hidden(1.5)                   // longer than the armed loss timeout
            b.hold(1.0)
            let (r, _) = runClassifier(b.frames)
            XCTAssertEqual(r.count, 0, label(fps, j))
            XCTAssertTrue(r.attempts.allSatisfy { $0.reason == .lostAtAddress }, label(fps, j))
        }
    }

    func testShadowAndOneFrameJumpNeverCount() {
        for (fps, j) in allRates {
            var b = settled(fps, j)
            b.hidden(0.05)                                                     // shadow
            b.hold(0.5)
            b.frame(visible: false, extra: [BallCandidate(center: c + Vec2(150, 0), diameter: 50)])  // one-frame jump
            b.hold(1.0)
            let (r, cls) = runClassifier(b.frames)
            XCTAssertEqual(r.count, 0, label(fps, j))
            XCTAssertEqual(cls.state, .armed, label(fps, j))
            XCTAssertTrue(r.attempts.allSatisfy { $0.reason == .returnedToAddress }, label(fps, j))
        }
    }

    func testCameraBumpNeverCounts() {
        for (fps, j) in allRates {
            var b = settled(fps, j)
            b.status(.cameraMoving, 0.4)
            b.place(c + Vec2(8, 4))                      // view shifted slightly
            b.hold(1.2)
            // bump in the middle of a candidate
            b.move(to: c + Vec2(40, 4), over: 0.05)
            b.status(.cameraMoving, 0.3)
            b.hold(1.2)
            let (r, _) = runClassifier(b.frames)
            XCTAssertEqual(r.count, 0, label(fps, j))
            XCTAssertGreaterThanOrEqual(r.readyCount, 2, label(fps, j))
        }
    }

    func testPracticeStrokeNeverCounts() {
        for (fps, j) in allRates {
            var b = settled(fps, j)
            // (a) ball stays visible; a ball-sized putter blob sweeps past it
            let n = max(2, Int(0.25 * fps))
            for i in 0..<n {
                let x = -150 + 300 * Double(i) / Double(n - 1)
                b.frame(extra: [BallCandidate(center: c + Vec2(x, 60), diameter: 50)])
            }
            b.hold(0.5)
            // (b) putter head hides the ball briefly; the head itself is not ball-sized
            b.hidden(0.12) { i in [BallCandidate(center: self.c + Vec2(Double(i) * 8, 0), diameter: 95, fill: 0.5)] }
            b.hold(1.0)
            let (r, cls) = runClassifier(b.frames)
            XCTAssertEqual(r.count, 0, label(fps, j))
            XCTAssertEqual(cls.state, .armed, label(fps, j))
        }
    }

    // MARK: Strokes

    func testPuttsAtAllSpeedsAndOffLineCountOnce() {
        let speeds: [Double] = [4, 12, 40, 70]                       // slow ... firm (diameters/s)
        let starts: [(Vec2, Vec2)] = [
            (Vec2(0, 0), Vec2(1, 0)),
            (Vec2(-30, 45), Vec2(cos(Double.pi / 6), sin(Double.pi / 6))),   // off-line start, 30° off target
            (Vec2(20, -40), Vec2(cos(-Double.pi / 4), sin(-Double.pi / 4)))  // 45° off target
        ]
        for (fps, j) in allRates {
            for s in speeds {
                for (offset, dir) in starts {
                    var b = settled(fps, j, at: c + offset)
                    b.roll(direction: dir, speedDiamPerSec: s, decelDiamPerSec2: s / 3, seconds: 3)
                    b.remove()
                    b.hold(1.0)
                    let (r, _) = runClassifier(b.frames)
                    let tag = "\(label(fps, j)) speed \(s) dir \(dir)"
                    XCTAssertEqual(r.count, 1, tag)
                    XCTAssertEqual(r.confirmed.count, 1, tag)
                    if let a = r.confirmed.first {
                        XCTAssertGreaterThanOrEqual(a.observations, 2, tag)
                        XCTAssertLessThanOrEqual(a.estimatedOnset, a.firstMotionTime ?? 0, tag)
                        XCTAssertLessThan(a.estimatedOnset, a.decisionTime, tag)
                        XCTAssertGreaterThanOrEqual(a.forwardDiameters, 1.25 * 0.99, tag)
                    }
                }
            }
        }
    }

    func testSlowContinuousProgressSurvives() {
        for (fps, j) in allRates {
            var b = settled(fps, j)
            b.roll(direction: forward, speedDiamPerSec: 2.5, seconds: 1.5)   // very slow, steady
            b.hold(0.5)
            let (r, _) = runClassifier(b.frames)
            XCTAssertEqual(r.count, 1, label(fps, j))
        }
    }

    func testTwoConsecutiveStrokesGetDistinctIDs() {
        for (fps, j) in allRates {
            var b = settled(fps, j)
            b.roll(direction: forward, speedDiamPerSec: 20, seconds: 1.0)
            b.remove()
            b.hold(1.0)
            b.place(c + Vec2(5, 0))
            b.hold(1.2)
            b.roll(direction: forward, speedDiamPerSec: 25, seconds: 1.0)
            b.remove()
            b.hold(1.0)
            let (r, _) = runClassifier(b.frames)
            XCTAssertEqual(r.count, 2, label(fps, j))
            XCTAssertEqual(Set(r.confirmed.map(\.id)).count, 2, label(fps, j))
        }
    }

    func testReturnPassDoesNotReArmOrCount() {
        for (fps, j) in allRates {
            var b = settled(fps, j)
            b.roll(direction: forward, speedDiamPerSec: 10, seconds: 1.0)
            // Ball rebounds and rolls back, stopping inside the square: fresh address, no count.
            b.place(Vec2(1350, 540))
            let d = (1350.0 - 960.0) / TraceBuilder.ballDiameter
            let v0 = 6.0
            b.roll(direction: Vec2(-1, 0), speedDiamPerSec: v0, decelDiamPerSec2: v0 * v0 / (2 * d), seconds: 3.5)
            b.hold(1.5)
            let (r, _) = runClassifier(b.frames)
            XCTAssertEqual(r.count, 1, label(fps, j))
            XCTAssertEqual(r.confirmed.count, 1, label(fps, j))
        }
    }

    func testWrongDirectionRejectedWhenTargetSetCountedWhenAny() {
        for (fps, j) in allRates {
            var b = settled(fps, j)
            b.roll(direction: Vec2(-1, 0), speedDiamPerSec: 15, seconds: 1.0)
            b.remove()
            b.hold(0.5)
            let (withTarget, _) = runClassifier(b.frames, target: forward)
            XCTAssertEqual(withTarget.count, 0, label(fps, j))
            XCTAssertTrue(withTarget.attempts.contains { $0.reason == .wrongDirection }, label(fps, j))
            let (anyDir, _) = runClassifier(b.frames, target: nil)
            XCTAssertEqual(anyDir.count, 1, label(fps, j))
        }
    }

    func testDecisionLatencyTwoFiftyMillisecondsKeepsOnsetSeparate() {
        // Movement starts at 10.00 s; confirmation may come later. Onset must stay near 10.00 s.
        var b = TraceBuilder(fps: 120, jitter: 0, noisePx: 0.3, seed: 11)
        b.hold(8.0)
        b.place(c)
        b.hold(2.0)                                  // now = 10.0 + one frame
        let start = b.now
        b.roll(direction: forward, speedDiamPerSec: 5, seconds: 1.0)
        let (r, _) = runClassifier(b.frames)
        XCTAssertEqual(r.count, 1)
        guard let a = r.confirmed.first else { return XCTFail("no confirmation") }
        XCTAssertEqual(a.estimatedOnset, start, accuracy: 2.0 / 120)
        XCTAssertGreaterThan(a.decisionTime - a.estimatedOnset, 0.2)   // ~0.25 s at 5 diam/s
    }

    func testPausedNeverCounts() {
        var b = settled(60, 0.2)
        let pauseAt = b.now
        b.roll(direction: forward, speedDiamPerSec: 20, seconds: 1.0)
        let engine = CountingEngine(target: forward)
        var ledger = CountLedger()
        for f in b.frames {
            if f.time >= pauseAt, engine.classifier.state != .paused { engine.classifier.setPaused(true, at: f.time) }
            CountingEngine.apply(engine.process(f), to: &ledger, wallTime: f.time)
        }
        XCTAssertEqual(ledger.count, 0)
    }

    func testDecisionLogRecordsTransitionsWithReasons() {
        var b = settled(60, 0)
        b.roll(direction: forward, speedDiamPerSec: 20, seconds: 1.0)
        let (_, cls) = runClassifier(b.frames)
        let csv = cls.log.csv()
        XCTAssertTrue(csv.hasPrefix(DecisionRecord.csvHeader))
        let reasons = cls.log.records.map(\.reason)
        XCTAssertEqual(Array(reasons.prefix(2)), [.ballFound, .settled])
        XCTAssertTrue(reasons.contains(.motionStarted))
        XCTAssertTrue(reasons.contains(.confirmed))
        XCTAssertNotNil(cls.log.records.first { $0.reason == .motionStarted }?.attemptID)
    }
}
