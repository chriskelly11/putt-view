import XCTest
@testable import PuttCore

/// v0.4 field-test fixes. All traces are SYNTHETIC (see TraceBuilder): they check the decision
/// and geometry logic, never the pixel detector or real-world accuracy.
final class FieldFixTests: XCTestCase {
    let buffer = Vec2(1920, 1080)
    let view = Vec2(390, 844)
    let c = TraceBuilder.center
    let screenAims: [(String, Vec2)] = [("up", Vec2(0, -1)), ("right", Vec2(1, 0)), ("down", Vec2(0, 1)), ("left", Vec2(-1, 0))]
    let setups: [(rotation: Int, mirrored: Bool)] = [0, 90, 180, 270].flatMap { r in [(r, false), (r, true)] }

    private func assertClose(_ a: Vec2, _ b: Vec2, _ tol: Double, _ msg: String = "", line: UInt = #line) {
        XCTAssertEqual(a.x, b.x, accuracy: tol, msg, line: line)
        XCTAssertEqual(a.y, b.y, accuracy: tol, msg, line: line)
    }

    private func settled(_ fps: Double, _ jitter: Double, square: Rect? = nil, seed: UInt64 = 7) -> TraceBuilder {
        var b = TraceBuilder(fps: fps, jitter: jitter, seed: seed)
        if let s = square { b.square = s }
        b.hold(0.3)
        b.place(b.square.center)
        b.hold(1.0)
        return b
    }

    private func followThroughs(_ r: TraceResult) -> [FollowThroughRecord] {
        r.events.compactMap { if case .followThroughEnded(let f) = $0 { return f } else { return nil } }
    }

    // MARK: Task 1: square, ball marker, track and aim agree at every rotation

    func testSquareMarkerTrackAndAimAgreeAtEveryRotation() {
        for s in setups {
            let m = PreviewMapping(bufferSize: buffer, viewSize: view, rotationDegrees: s.rotation,
                                   mirrored: s.mirrored, gravity: .fill)
            let tag = "rotation \(s.rotation) mirrored \(s.mirrored)"
            // The square the user drew, in view points, and what the detector gets.
            let viewCenter = Vec2(view.x / 2, view.y * 0.45)
            let viewSquare = Rect(center: viewCenter, width: 70, height: 70)
            let bufSquare = m.bufferRect(fromView: viewSquare)
            let back = m.viewRect(fromBuffer: bufSquare)
            assertClose(back.center, viewSquare.center, 1e-6, tag)
            XCTAssertEqual(back.width, viewSquare.width, accuracy: 1e-6, tag)

            for (name, aim) in screenAims {
                let t = "\(tag) aim \(name)"
                guard let bAim = m.bufferDirection(fromView: aim) else { return XCTFail(t) }
                // The aim through the square's own conversion (two points) is the same vector.
                let viaPoints = PreviewMapping.direction(at: viewCenter, along: aim, convert: m.bufferPoint(fromView:))!
                assertClose(viaPoints, bAim, 1e-9, t)
                // A ball rolling along the buffer aim is drawn moving along the screen aim,
                // and its marker sits on its track point.
                for k in [30.0, 120.0, 300.0] {
                    let ball = bufSquare.center + bAim * k
                    let p = m.viewPoint(fromBuffer: ball)
                    assertClose((p - viewCenter).normalized!, aim, 1e-9, t)
                    let marker = m.viewRect(fromBuffer: Rect(center: ball, width: 50, height: 50))
                    assertClose(marker.center, p, 1e-9, t)
                }
                // And the drawn arrow for a buffer aim points the same way on screen.
                assertClose(m.viewDirection(fromBuffer: bAim)!, aim, 1e-9, t)
            }
        }
    }

    func testQuarterTurnsFromConnectionAngle() {
        XCTAssertEqual(PreviewMapping.quarterTurns(fromRotationAngle: 90), 90)
        XCTAssertEqual(PreviewMapping.quarterTurns(fromRotationAngle: 0), 0)
        XCTAssertEqual(PreviewMapping.quarterTurns(fromRotationAngle: 270), 270)
        XCTAssertEqual(PreviewMapping.quarterTurns(fromRotationAngle: 360), 0)
        XCTAssertEqual(PreviewMapping.quarterTurns(fromRotationAngle: -90), 270)
        XCTAssertNil(PreviewMapping.quarterTurns(fromRotationAngle: 45))
        XCTAssertNil(PreviewMapping.quarterTurns(fromRotationAngle: .nan))
    }

    /// A putt at each rotation, with the aim set the way the ball rolls on screen, counts.
    /// The same putt with the aim a quarter turn off is kept for review with its angle, never dropped.
    func testPuttCountsWithAimSetAtEveryRotation() {
        for s in setups {
            let m = PreviewMapping(bufferSize: buffer, viewSize: view, rotationDegrees: s.rotation,
                                   mirrored: s.mirrored, gravity: .fill)
            // The detector's square is whatever the drawn square converts to.
            let viewSquare = Rect(center: m.viewPoint(fromBuffer: c), width: 160 * m.scale, height: 160 * m.scale)
            let square = m.bufferRect(fromView: viewSquare)
            for (name, aim) in screenAims {
                let bAim = m.bufferDirection(fromView: aim)!
                for fps in [30.0, 120.0] {
                    let tag = "rotation \(s.rotation) mirrored \(s.mirrored) aim \(name) fps \(Int(fps))"
                    var b = settled(fps, 0.2, square: square)
                    b.roll(direction: bAim, speedDiamPerSec: 8, decelDiamPerSec2: 4, seconds: 2.5)
                    b.hold(1.0)
                    let (r, _) = runClassifier(b.frames, target: bAim)
                    XCTAssertEqual(r.count, 1, tag)
                    XCTAssertEqual(r.confirmed.first?.offAimDegrees ?? 99, 0, accuracy: 3, tag)

                    // Aim a quarter turn wrong: not counted, but Needs review at ~90°.
                    let wrong = Aim.rotate(bAim, degrees: 90)
                    let (rw, _) = runClassifier(b.frames, target: wrong)
                    XCTAssertEqual(rw.count, 0, tag)
                    let review = rw.attempts.first { $0.outcome == .needsReview }
                    XCTAssertEqual(review?.reason, .offTarget, tag)
                    XCTAssertEqual(review?.offAimDegrees ?? 0, 90, accuracy: 5, tag)
                }
            }
        }
    }

    // MARK: Task 3: off-target becomes Needs review; backwards stays a reject

    func testOffTargetPuttIsNeedsReviewWithItsAngle() {
        for (fps, j) in allRates {
            for deg in [75.0, 100.0] {
                var b = settled(fps, j)
                b.roll(direction: Aim.rotate(Vec2(1, 0), degrees: deg), speedDiamPerSec: 12, seconds: 1.0)
                b.remove()
                b.hold(0.6)
                let (r, _) = runClassifier(b.frames, target: Vec2(1, 0))
                let tag = "fps \(Int(fps)) jitter \(j) at \(Int(deg))°"
                XCTAssertEqual(r.count, 0, tag)
                let review = r.attempts.filter { $0.outcome == .needsReview }
                XCTAssertEqual(review.count, 1, tag)
                XCTAssertEqual(review.first?.reason, .offTarget, tag)
                XCTAssertEqual(review.first?.offAimDegrees ?? 0, deg, accuracy: 4, tag)
                XCTAssertFalse(r.attempts.contains { $0.reason == .wrongDirection }, tag)
            }
        }
    }

    func testWithinSixtyDegreesStillCountsAndRecordsAngle() {
        for (fps, j) in allRates {
            var b = settled(fps, j)
            b.roll(direction: Aim.rotate(Vec2(1, 0), degrees: -40), speedDiamPerSec: 12, seconds: 1.0)
            b.remove()
            b.hold(0.6)
            let (r, _) = runClassifier(b.frames, target: Vec2(1, 0))
            XCTAssertEqual(r.count, 1, "fps \(fps) jitter \(j)")
            XCTAssertEqual(r.confirmed.first?.offAimDegrees ?? 0, 40, accuracy: 4)
        }
    }

    func testBackwardsIsStillRejected() {
        for (fps, j) in allRates {
            var b = settled(fps, j)
            b.roll(direction: Aim.rotate(Vec2(1, 0), degrees: 170), speedDiamPerSec: 12, seconds: 1.0)
            b.remove()
            b.hold(0.6)
            let (r, _) = runClassifier(b.frames, target: Vec2(1, 0))
            XCTAssertEqual(r.count, 0)
            XCTAssertTrue(r.attempts.contains { $0.outcome == .rejected && $0.reason == .wrongDirection }, "fps \(fps) jitter \(j)")
            XCTAssertFalse(r.attempts.contains { $0.outcome == .needsReview })
        }
    }

    // MARK: Task 4: follow-through after confirmation

    func testFollowThroughContinuesUntilTheBallStopsAndNeverChangesTheCount() {
        for (fps, j) in allRates {
            let tag = "fps \(Int(fps)) jitter \(j)"
            var b = settled(fps, j)
            // 6 diam/s, decelerating to rest after 2 s, 6 diameters out: inside the tracking area.
            b.roll(direction: Vec2(1, 0), speedDiamPerSec: 6, decelDiamPerSec2: 3, seconds: 2.4)
            b.hold(1.2)
            let (r, cls) = runClassifier(b.frames)
            XCTAssertEqual(r.count, 1, tag)
            let f = followThroughs(r)
            XCTAssertEqual(f.count, 1, tag)
            guard let ft = f.first, let confirmed = r.confirmed.first else { return XCTFail(tag) }
            XCTAssertEqual(ft.attemptID, confirmed.id, tag)
            XCTAssertEqual(ft.outcome, .confirmed, tag)
            XCTAssertEqual(ft.endReason, .stopped, tag)
            XCTAssertGreaterThan(ft.raw.count, confirmed.track.count + 5, tag)
            XCTAssertEqual(ft.distanceDiameters, 6, accuracy: 0.3, tag)
            XCTAssertEqual(ft.fitted.count, ft.raw.count - 1, tag)
            XCTAssertLessThan(ft.fitRMSDiameters ?? 1, 0.1, tag)
            XCTAssertTrue(cls.followTrack.isEmpty, tag)
            // The follow-through ended after the count, and nothing after it touched the ledger.
            let iConfirm = r.events.firstIndex { if case .attemptClosed(let a) = $0 { return a.outcome == .confirmed } else { return false } }!
            let iFollow = r.events.firstIndex { if case .followThroughEnded = $0 { return true } else { return false } }!
            XCTAssertLessThan(iConfirm, iFollow, tag)
            XCTAssertEqual(r.ledger.autoCount, 1, tag)
        }
    }

    func testFollowThroughEndsWhenTheBallLeavesTheTrackingArea() {
        for (fps, j) in allRates {
            var b = settled(fps, j)
            b.roll(direction: Vec2(1, 0), speedDiamPerSec: 20, seconds: 1.0)   // well past the ROI
            b.remove()
            b.hold(1.0)
            let (r, _) = runClassifier(b.frames)
            XCTAssertEqual(r.count, 1)
            XCTAssertEqual(followThroughs(r).first?.endReason, .lost, "fps \(fps) jitter \(j)")
        }
    }

    func testFollowThroughEndsWhenTheNextBallArms() {
        var b = settled(60, 0.2)
        b.roll(direction: Vec2(1, 0), speedDiamPerSec: 3, seconds: 0.8)     // confirms on the way
        let first = b.ball!
        b.place(c)                                                          // next ball in the square
        for i in 1...96 {                                                   // first ball still creeping on
            let q = first + Vec2(1.2 * TraceBuilder.ballDiameter * Double(i) / 60, 0)
            b.frame(extra: [BallCandidate(center: q, diameter: TraceBuilder.ballDiameter)])
        }
        let (r, _) = runClassifier(b.frames)
        XCTAssertEqual(r.count, 1)
        XCTAssertEqual(r.readyCount, 2)
        XCTAssertEqual(followThroughs(r).first?.endReason, .nextBall)
    }

    // MARK: Task 5: the path persists until the next ball arms

    func testPathPersistsAfterConfirmationUntilTheNextBallArms() {
        var b = settled(60, 0.2)
        b.roll(direction: Vec2(1, 0), speedDiamPerSec: 6, decelDiamPerSec2: 3, seconds: 2.4)
        b.hold(1.0)
        let restEnd = b.frames.count
        b.place(c)
        b.hold(1.2)

        let engine = CountingEngine(mode: .classifier, target: nil)
        var path = PathDisplay()
        var fullWhileFollowing = true      // opacity 1 from confirmation until the follow-through ends
        var visibleUntilNextReady = true   // never cleared before the next ball arms
        var grewAfterConfirm = false
        var confirmed = false
        var followEnded = false
        var clearedOnReady = false
        var pointsAtConfirm = 0
        for (i, f) in b.frames.enumerated() {
            let out = engine.process(f)
            path.apply(out.events, at: f.time)
            path.follow(engine.classifier.followTrack.map(\.center), attemptID: engine.classifier.followAttemptID)
            if out.events.contains(where: { if case .attemptClosed(let a) = $0 { return a.outcome == .confirmed } else { return false } }) {
                confirmed = true
                pointsAtConfirm = path.points.count
            }
            if out.events.contains(where: { if case .followThroughEnded = $0 { return true } else { return false } }) { followEnded = true }
            let ready = out.events.contains(where: { if case .ready = $0 { return true } else { return false } })
            if confirmed, !followEnded, path.opacity(at: f.time) != 1 { fullWhileFollowing = false }
            if confirmed, !ready, i < restEnd, path.opacity(at: f.time) <= 0 { visibleUntilNextReady = false }
            if confirmed, path.points.count > pointsAtConfirm + 10 { grewAfterConfirm = true }
            if ready, confirmed { clearedOnReady = path.points.isEmpty }
        }
        XCTAssertTrue(confirmed)
        XCTAssertTrue(followEnded)
        XCTAssertTrue(fullWhileFollowing)
        XCTAssertTrue(visibleUntilNextReady)
        XCTAssertTrue(grewAfterConfirm)
        XCTAssertTrue(clearedOnReady)
    }

    func testPathFadesOverFiveSecondsWhenNoNewBall() {
        var b = settled(60, 0)
        b.roll(direction: Vec2(1, 0), speedDiamPerSec: 6, decelDiamPerSec2: 3, seconds: 2.4)
        b.hold(1.0)
        let (r, _) = runClassifier(b.frames)
        var path = PathDisplay()
        path.apply(r.events.filter { if case .ready = $0 { return false } else { return true } }, at: 10)
        XCTAssertGreaterThan(path.points.count, 20)
        XCTAssertEqual(path.opacity(at: 10), 1, accuracy: 1e-9)
        XCTAssertEqual(path.opacity(at: 12.5), 0.5, accuracy: 1e-9)
        XCTAssertEqual(path.opacity(at: 15.1), 0, accuracy: 1e-9)
    }

    func testRejectedAdjustmentDoesNotReplaceTheShownPath() {
        var p = PathDisplay()
        let a = Address(center: c, diameter: 50, noiseDiameters: 0.01, jitterDiameters: 0.3, armedAt: 0)
        let tr = [TrackPoint(time: 0, center: c, diameter: 50), TrackPoint(time: 0.1, center: c + Vec2(80, 0), diameter: 50)]
        let putt = AttemptRecord(id: 1, outcome: .confirmed, reason: .confirmed, address: a, estimatedOnset: 0,
                                 firstMotionTime: 0.05, decisionTime: 0.1, forwardDiameters: 1.6, pathDiameters: 1.6,
                                 straightness: 1, observations: 1, confidence: 1, track: tr)
        p.apply([.attemptClosed(putt)], at: 0.1)
        var nudge = putt
        nudge.id = 2; nudge.outcome = .rejected; nudge.reason = .adjustment
        p.apply([.attemptClosed(nudge)], at: 0.5)
        XCTAssertEqual(p.attemptID, 1)
        XCTAssertEqual(p.points.count, 2)
    }

    // MARK: Task 2: auto-aim

    func testMedianAimFromPutts() {
        let dirs = [Vec2(1, 0.10), Vec2(1, -0.05), Vec2(1, 0.02), Vec2(1, 0.9)]   // one wild putt
        let d = Aim.medianDirection(dirs)!
        XCTAssertEqual(atan2(d.y, d.x) * 180 / .pi, (atan2(0.02, 1) + atan2(0.10, 1)) / 2 * 180 / .pi, accuracy: 0.5)
        XCTAssertNil(Aim.medianDirection([Vec2(1, 0), Vec2(-1, 0)]))
        XCTAssertNil(Aim.medianDirection([]))
        // Learned from real confirmed attempts, in buffer space, at a rotation.
        let m = PreviewMapping(bufferSize: buffer, viewSize: view, rotationDegrees: 90, gravity: .fill)
        let bAim = m.bufferDirection(fromView: Vec2(0, -1))!
        var launches: [Vec2] = []
        for seed in 1...3 as ClosedRange<UInt64> {
            var b = settled(60, 0.2, seed: seed)
            b.roll(direction: Aim.rotate(bAim, degrees: Double(seed) * 2 - 4), speedDiamPerSec: 8, seconds: 1)
            b.remove()
            b.hold(0.5)
            let (r, _) = runClassifier(b.frames, target: nil)
            launches += r.confirmed.compactMap(\.launchDirection)
        }
        XCTAssertEqual(launches.count, Aim.minimumPutts)
        let learned = Aim.medianDirection(launches)!
        XCTAssertLessThan(abs(Aim.signedDegrees(from: bAim, to: learned)), 3)
        XCTAssertEqual(Aim.nearestScreenAxis(m.viewDirection(fromBuffer: learned)!)?.name, "up")
    }

    func testNearestScreenAxis() {
        let r = Aim.nearestScreenAxis(Aim.rotate(Vec2(0, -1), degrees: 7))!
        XCTAssertEqual(r.name, "up")
        XCTAssertEqual(r.degrees, 7, accuracy: 1e-9)        // clockwise on screen = toward the right
        XCTAssertEqual(Aim.nearestScreenAxis(Vec2(-1, 0.2))?.name, "left")
        XCTAssertNil(Aim.nearestScreenAxis(.zero))
    }

    // MARK: Fit and export

    func testQuadraticFitRecoversConstantDecelerationAndHandlesRest() {
        var pts = [TrackPoint(time: 0, center: Vec2(0, 0), diameter: 50)]
        for i in 1...40 {
            let t = Double(i) / 60
            let tau = min(t, 0.5)
            let x = 400 * tau - 400 * tau * tau          // stops at t = 0.5 (x = 100)
            pts.append(TrackPoint(time: t, center: Vec2(x, 0.5 * x), diameter: 50))
        }
        let fit = TrackFit.quadratic(pts, diameter: 50, restDiameters: 0.05)
        XCTAssertEqual(fit.points.count, 40)
        XCTAssertLessThan(fit.rmsDiameters!, 0.01)
        assertClose(fit.points.last!.center, Vec2(100, 50), 0.5)
        XCTAssertNil(TrackFit.quadratic(Array(pts.prefix(2)), diameter: 50, restDiameters: 0.2).rmsDiameters)
    }

    func testTracksAndPreviewRecordAreExported() {
        var b = settled(60, 0)
        b.roll(direction: Vec2(1, 0), speedDiamPerSec: 6, decelDiamPerSec2: 3, seconds: 2.4)
        b.hold(1.0)
        let (r, cls) = runClassifier(b.frames)
        let f = followThroughs(r)
        var meta = SessionMeta(sessionID: "S", startWall: 0, endWall: 1, appVersion: "t", deviceModelIdentifier: "iPhone18,2",
                               systemVersion: "26", countingMode: "classifier", classifierConfig: cls.config,
                               captureConfig: CaptureConfig(),
                               camera: CameraDescription(requestedMode: "1920x1080@30", width: 1920, height: 1080, requestedFPS: 30),
                               geometry: SetupGeometry(), thermal: ThermalSummary(), practice: "free")
        meta.preview = PreviewRecord(connectionRotationDegrees: 90, mappingRotationDegrees: 90, mirrored: false,
                                     crossCheckDifference: 0.004, conversionUsed: "mapping", aimSetting: "up",
                                     aimView: Vec2(0, -1), aimBuffer: Vec2(-1, 0))
        let files = SessionExport.files(meta: meta, clips: [], clipFrames: [:], segments: [], attempts: r.attempts,
                                        ledger: r.ledger, decisions: cls.log.records, extraInventory: [:],
                                        followThroughs: f)
        let tracks = files["tracks.csv"]!.split(separator: "\n")
        XCTAssertEqual(tracks.first.map(String.init), SessionExport.tracksHeader)
        XCTAssertEqual(tracks.filter { $0.contains(",raw,") }.count, f[0].raw.count)
        XCTAssertEqual(tracks.filter { $0.contains(",fitted,") }.count, f[0].fitted.count)
        let manifest = files["manifest.json"]!
        XCTAssertTrue(manifest.contains("\"connectionRotationDegrees\" : 90"))
        XCTAssertTrue(manifest.contains("\"conversionUsed\" : \"mapping\""))
        XCTAssertTrue(manifest.contains("\"deviceModelIdentifier\" : \"iPhone18,2\""))
        XCTAssertTrue(files["attempts.csv"]!.hasPrefix(AttemptRecord.csvHeader))
        XCTAssertTrue(AttemptRecord.csvHeader.hasSuffix("launch_dx,launch_dy,off_aim_deg"))
        let report = SessionExportVerifier.verify(files: files, presentFiles: Set(files.keys))
        XCTAssertTrue(report.ok, report.errors.joined(separator: "\n"))
    }
}
