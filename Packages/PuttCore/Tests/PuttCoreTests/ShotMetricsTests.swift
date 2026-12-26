import XCTest
@testable import PuttCore

/// v0.7 putt-table maths. All traces SYNTHETIC; physical validation is pending (ruler, Mevo).
final class ShotMetricsTests: XCTestCase {
    private func record(speed: Double, angleDeg: Double, fps: Double, seconds: Double,
                        noise: Double = 0, seed: UInt64 = 1) -> FollowThroughRecord {
        let a = Vec2(900, 500)
        let r = angleDeg * Double.pi / 180
        let dir = Vec2(sin(r), -cos(r))
        var rng = seed
        func n() -> Double {   // deterministic uniform noise in ±noise
            rng = rng &* 6364136223846793005 &+ 1442695040888963407
            return (Double(rng >> 11) / Double(1 << 53) * 2 - 1) * noise
        }
        var raw = [TrackPoint(time: 10, center: a, diameter: 74)]
        let count = Int(seconds * fps)
        for i in 1...count {
            let t = Double(i) / fps
            raw.append(TrackPoint(time: 10 + t, center: a + dir * (speed * t) + Vec2(n(), n()), diameter: 74))
        }
        return FollowThroughRecord(attemptID: 7, outcome: .confirmed, endReason: .lost, addressDiameter: 74,
                                   raw: raw, fitted: [], fitRMSDiameters: nil, launchDirection: dir, offAimDegrees: nil)
    }

    func testSpeedAndDirectionFromACleanTrack() {
        for fps in [60.0, 120, 240] {
            let f = record(speed: 4385, angleDeg: 3, fps: fps, seconds: 0.12)
            guard let m = ShotMetrics.measure(f) else { return XCTFail("fps \(fps)") }
            XCTAssertEqual(m.speedPxPerSecond, 4385, accuracy: 1, "fps \(fps)")
            XCTAssertEqual(atan2(m.direction.x, -m.direction.y) * 180 / Double.pi, 3, accuracy: 0.01)
            XCTAssertGreaterThanOrEqual(m.pointsUsed, ShotMetrics.minPoints)
            XCTAssertLessThanOrEqual(m.spanSeconds, ShotMetrics.window + 1e-9)
        }
    }

    /// Field wobble was ~2 px sideways at 240 fps: speed and direction must stay within a few %.
    func testSpeedSurvivesTwoPixelNoise() {
        for seed in UInt64(1)...20 {
            let f = record(speed: 4385, angleDeg: -1, fps: 233, seconds: 0.12, noise: 3.5, seed: seed)
            guard let m = ShotMetrics.measure(f) else { return XCTFail("seed \(seed)") }
            XCTAssertEqual(m.speedPxPerSecond / 4385, 1, accuracy: 0.02, "seed \(seed)")
            XCTAssertEqual(atan2(m.direction.x, -m.direction.y) * 180 / Double.pi, -1, accuracy: 0.5, "seed \(seed)")
        }
    }

    func testTooFewPointsGivesNoMeasurement() {
        let f = record(speed: 4000, angleDeg: 0, fps: 240, seconds: 2.0 / 240)
        XCTAssertNil(ShotMetrics.measure(f))
    }

    func testUnitConversions() {
        let f = record(speed: 1000, angleDeg: 0, fps: 240, seconds: 0.1)
        let m = ShotMetrics.measure(f)!
        XCTAssertEqual(m.speedMetresPerSecond(mmPerPixel: 1), 1, accuracy: 1e-6)
        XCTAssertEqual(m.speedMPH(mmPerPixel: 1), 2.236936, accuracy: 1e-5)
        XCTAssertEqual(m.rollSeenInches(mmPerPixel: 25.4), m.rollSeenPx, accuracy: 1e-9)
    }

    /// One bad address size must not move the session scale (field: 49–93 px for one ball).
    func testBallScaleUsesTheMedian() {
        var s = BallScale()
        XCTAssertNil(s.mmPerPixel)
        for d in [74.0, 73, 75, 74, 49, 93, 74] { s.add(diameterPx: d) }
        XCTAssertEqual(s.medianDiameterPx, 74)
        XCTAssertEqual(s.mmPerPixel!, Golf.ballDiameterMM / 74, accuracy: 1e-12)
        s.add(diameterPx: .nan)
        s.add(diameterPx: -3)
        XCTAssertEqual(s.samples.count, 7)
        s.reset()
        XCTAssertNil(s.medianDiameterPx)
    }

    func testRulerScaleDirectionAndComparison() {
        let r = RulerCalibration(a: Vec2(100, 200), b: Vec2(100, 580), lengthMM: 6 * 25.4)
        XCTAssertEqual(r.pixels, 380, accuracy: 1e-9)
        XCTAssertEqual(r.mmPerPixel!, 152.4 / 380, accuracy: 1e-12)
        XCTAssertEqual(r.direction!.y, 1, accuracy: 1e-12)
        // Ball says 6 in = 372 px → ball mm/px larger by 380/372 − 1 ≈ 2.15 %.
        XCTAssertEqual(r.percentDifference(ballMMPerPixel: 152.4 / 372)!, (380.0 / 372 - 1) * 100, accuracy: 1e-9)
        XCTAssertNil(RulerCalibration(a: Vec2(1, 1), b: Vec2(1, 1), lengthMM: 10).mmPerPixel)
    }

    /// A line has no direction: the angle is the same whichever end was tapped first.
    func testAngleFromALineIgnoresTapOrder() {
        let roll = Aim.rotate(Vec2(1, 0), degrees: 2)   // 2° clockwise on screen = right
        XCTAssertEqual(ShotMetrics.degrees(roll, fromLine: Vec2(1, 0)), 2, accuracy: 1e-9)
        XCTAssertEqual(ShotMetrics.degrees(roll, fromLine: Vec2(-1, 0)), 2, accuracy: 1e-9)
    }

    func testSpeedSummary() {
        XCTAssertNil(SpeedSummary([]))
        let s = SpeedSummary([5, 6, 7])!
        XCTAssertEqual(s.mean, 6, accuracy: 1e-12)
        XCTAssertEqual(s.standardDeviation, 1, accuracy: 1e-12)
        XCTAssertEqual(SpeedSummary([4])!.standardDeviation, 0)
    }

    /// End to end through the classifier: a 40 diameters/s putt reads back at 40 diameters/s.
    func testClassifierFollowThroughGivesTheRollSpeed() {
        for fps in [120.0, 240] {
            var b = TraceBuilder(fps: fps, jitter: 0.3, seed: 5)
            b.hold(0.3)
            b.place(TraceBuilder.center)
            b.hold(1.0)
            b.roll(direction: Vec2(1, 0), speedDiamPerSec: 40, seconds: 0.4)
            b.remove()
            b.hold(1.0)
            let (r, _) = runClassifier(b.frames)
            XCTAssertEqual(r.count, 1, "fps \(fps)")
            let f = r.events.compactMap { e -> FollowThroughRecord? in
                if case .followThroughEnded(let f) = e { return f } else { return nil }
            }
            guard let m = f.first.flatMap(ShotMetrics.measure) else { return XCTFail("fps \(fps)") }
            XCTAssertEqual(m.speedPxPerSecond / (40 * TraceBuilder.ballDiameter), 1, accuracy: 0.03, "fps \(fps)")
            XCTAssertEqual(m.direction.x, 1, accuracy: 0.01, "fps \(fps)")
            let k = Golf.ballDiameterMM / TraceBuilder.ballDiameter
            XCTAssertEqual(m.speedMetresPerSecond(mmPerPixel: k), 40 * 0.04267, accuracy: 0.06, "fps \(fps)")
        }
    }

    func testCSVRowHasEveryColumn() {
        let m = ShotMetrics.measure(record(speed: 2000, angleDeg: 0, fps: 240, seconds: 0.1))!
        let row = m.csvRow(ballMMPerPixel: 0.58, ruler: nil, degreesVsAim: nil, degreesVsRuler: 1.5)
        XCTAssertEqual(row.split(separator: ",", omittingEmptySubsequences: false).count,
                       ShotMetrics.csvHeader.split(separator: ",").count)
    }
}
