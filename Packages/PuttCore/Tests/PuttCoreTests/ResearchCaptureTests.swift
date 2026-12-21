import XCTest
@testable import PuttCore

/// Stands in for the app's segment recorder: rotates segments every `segmentSeconds`, appends
/// frames, can drop frames, fail a segment or stop (storage full). SYNTHETIC: no video is encoded.
struct FakeRecorder {
    let model: ResearchCaptureModel
    var segmentSeconds = 2.0
    var segID = 0
    var segStart: Double?
    var segFrame = 0
    var source = 0
    var failSegments: Set<Int> = []
    var stopped = false

    init(model: ResearchCaptureModel) {
        self.model = model
        self.segmentSeconds = model.config.segmentSeconds
    }

    mutating func append(_ obs: FrameObservation, ball: BallCandidate?, analyzed: Bool = true) {
        source += 1
        guard !stopped else { return }
        if segStart == nil || obs.time - segStart! >= segmentSeconds {
            closeSegment()
            segID += 1
            segStart = obs.time
            segFrame = 0
            model.segmentStarted(id: segID, fileName: String(format: "seg-%05d.mov", segID), firstPTS: obs.time)
        }
        model.frameAppended(FrameRecord(sourceIndex: source, pts: obs.time, ptsValue: Int64((obs.time * 1e9).rounded()),
                                        timescale: 1_000_000_000, segmentID: segID, segmentFrameIndex: segFrame,
                                        analyzed: analyzed, ballX: ball?.center.x, ballY: ball?.center.y,
                                        ballDiameter: ball?.diameter, candidates: obs.candidates.count))
        segFrame += 1
    }

    mutating func drop() {
        source += 1
        model.framesDropped(count: 1)
    }

    mutating func closeSegment() {
        guard segStart != nil else { return }
        if failSegments.contains(segID) {
            model.segmentFailed(id: segID, reason: "simulated writer failure")
        } else {
            model.segmentFinalized(id: segID, bytes: 4_000_000)
        }
        segStart = nil
    }
}

/// Production path for one session: frame recorded first (as in the app), then the counting engine,
/// then attempt events into the capture model. Returns everything needed to export.
struct CaptureRun {
    let engine = CountingEngine(target: Vec2(1, 0))
    var ledger = CountLedger()
    var attempts: [AttemptRecord] = []
    let model: ResearchCaptureModel
    var recorder: FakeRecorder

    init(config: CaptureConfig = CaptureConfig()) {
        model = ResearchCaptureModel(config: config)
        recorder = FakeRecorder(model: model)
    }

    mutating func feed(_ frames: [FrameObservation], drop: (FrameObservation) -> Bool = { _ in false },
                       stopAt: Double? = nil) {
        for f in frames {
            if let s = stopAt, f.time >= s, !recorder.stopped {
                recorder.closeSegment()
                recorder.stopped = true
            }
            if drop(f) {
                recorder.drop()
            } else {
                recorder.append(f, ball: engine.classifier.currentBall)
            }
            let out = engine.process(f)
            for e in out.events {
                switch e {
                case .attemptStarted(let id, let t): model.attemptStarted(id: id, firstMotionTime: t)
                case .attemptClosed(let a):
                    attempts.append(a)
                    model.attemptClosed(a, intendedBlock: "free", wallTime: f.time)
                case .ready, .followThroughEnded: break
                }
            }
            CountingEngine.apply(out, to: &ledger, wallTime: f.time)
        }
    }

    mutating func end(_ reason: String = "session ended") {
        if !recorder.stopped { recorder.closeSegment() }
        model.finish(reason: reason)
    }
}

final class ResearchCaptureTests: XCTestCase {
    let c = TraceBuilder.center

    /// Ball placed after `idle` seconds of empty mat, armed, then putted slowly (≈0.25 s decision latency).
    private func puttTrace(fps: Double = 120, idle: Double = 8.0, speed: Double = 5, after: Double = 3.0,
                           seed: UInt64 = 21) -> (TraceBuilder, Double) {
        var b = TraceBuilder(fps: fps, jitter: 0.2, noisePx: 0.4, seed: seed)
        b.hold(idle)
        b.place(c)
        b.hold(2.0)
        let start = b.now
        b.roll(direction: Vec2(1, 0), speedDiamPerSec: speed, seconds: 1.5)
        b.remove()
        b.hold(after)
        return (b, start)
    }

    func testDelayedConfirmationPreservesTwoSecondsEitherSideOfOnset() {
        let (b, start) = puttTrace()
        var run = CaptureRun()
        run.feed(b.frames)
        run.end()
        XCTAssertEqual(run.ledger.count, 1)
        XCTAssertEqual(run.model.clips.count, 1)
        let clip = run.model.clips[0]
        let onset = clip.estimatedOnset!
        XCTAssertEqual(onset, start, accuracy: 3.0 / 120)                      // movement ≈ 10.00 s
        XCTAssertGreaterThan(clip.confirmationTime! - onset, 0.2)               // decision ≈ 0.25 s later
        XCTAssertEqual(clip.desiredStart, onset - 2, accuracy: 1e-9)            // ≈ 8.00 s
        XCTAssertEqual(clip.desiredEnd, onset + 2, accuracy: 1e-9)              // ≈ 12.00 s
        XCTAssertEqual(clip.status, .saved, clip.failureReason ?? "")
        XCTAssertEqual(clip.impactWindowOK, true)
        XCTAssertEqual(clip.impactGaps, 0)
        XCTAssertLessThanOrEqual(clip.availableStart!, clip.desiredStart + 2.0 / 120 + 1e-6)
        XCTAssertGreaterThanOrEqual(clip.availableEnd!, clip.desiredEnd - 2.0 / 120 - 1e-6)
        XCTAssertGreaterThan(clip.segmentIDs.count, 1)
        XCTAssertEqual(clip.frameCount, run.model.takeFinishedClipFrames()[clip.id]?.count)
    }

    func testInadequateHistoryIsLoggedAsIncomplete() {
        let (b, _) = puttTrace(idle: 0.0)
        let late = b.frames.filter { $0.time >= 1.0 }   // recording starts ~1 s before the putt
        var run = CaptureRun()
        run.feed(Array(late.prefix(5)))
        XCTAssertTrue(run.model.warmingUp)
        run.feed(Array(late.dropFirst(5)))
        run.end()
        XCTAssertEqual(run.ledger.count, 1)
        let clip = run.model.clips[0]
        XCTAssertEqual(clip.status, .incomplete)
        XCTAssertGreaterThan(clip.missingPreSeconds, 0.05)
        XCTAssertTrue(clip.failureReason?.contains("pre-roll") ?? false)
        XCTAssertEqual(clip.impactWindowOK, true)         // ±250 ms still intact
    }

    func testMissingFrameOnEachSideOfOnsetMarksImpactWindowUnusable() {
        let (b, start) = puttTrace()
        for side in [-0.1, 0.1] {
            var run = CaptureRun()
            var dropped = false
            run.feed(b.frames, drop: { f in
                if !dropped, f.time >= start + side { dropped = true; return true }
                return false
            })
            run.end()
            XCTAssertEqual(run.ledger.count, 1, "side \(side)")
            let clip = run.model.clips[0]
            XCTAssertEqual(clip.impactWindowOK, false, "side \(side)")
            XCTAssertGreaterThanOrEqual(clip.impactGaps, 1, "side \(side)")
            XCTAssertNotEqual(clip.status, .failed, "attempt retained, side \(side)")
        }
        // A drop well outside ±250 ms leaves the impact window usable.
        var run = CaptureRun()
        var dropped = false
        run.feed(b.frames, drop: { f in
            if !dropped, f.time >= start - 1.5 { dropped = true; return true }
            return false
        })
        run.end()
        XCTAssertEqual(run.model.clips[0].impactWindowOK, true)
    }

    func testOverlappingWindowsAreKeptSeparatelyByID() {
        var b = TraceBuilder(fps: 60, jitter: 0.2, seed: 4)
        b.hold(6)
        b.place(c)
        b.hold(1.0)
        b.roll(direction: Vec2(1, 0), speedDiamPerSec: 20, seconds: 0.6)
        b.remove()
        b.hold(0.4)
        b.place(c)
        b.hold(1.0)
        b.roll(direction: Vec2(1, 0), speedDiamPerSec: 20, seconds: 0.6)
        b.remove()
        b.hold(3)
        var run = CaptureRun()
        run.feed(b.frames)
        run.end()
        XCTAssertEqual(run.ledger.count, 2)
        XCTAssertEqual(run.model.clips.count, 2)
        let (a1, a2) = (run.model.clips[0], run.model.clips[1])
        XCTAssertNotEqual(a1.id, a2.id)
        XCTAssertLessThan(a2.desiredStart, a1.desiredEnd)            // windows overlap
        XCTAssertFalse(Set(a1.segmentIDs).isDisjoint(with: a2.segmentIDs))
        XCTAssertEqual(a1.status, .saved)
        XCTAssertEqual(a2.status, .saved)
    }

    func testRejectedCandidatesOnlyInDiagnosticModeAndUnderCap() {
        var b = TraceBuilder(fps: 60, seed: 9)
        b.hold(5)
        b.place(c)
        b.hold(1.0)
        b.move(to: c + Vec2(20, 0), over: 0.1)          // adjustment
        b.hold(3.0)
        var off = CaptureRun()
        off.feed(b.frames)
        off.end()
        XCTAssertTrue(off.model.clips.isEmpty)

        var cfg = CaptureConfig()
        cfg.retainRejectedClips = true
        var on = CaptureRun(config: cfg)
        on.feed(b.frames)
        on.end()
        XCTAssertEqual(on.model.clips.map(\.kind), [.rejected])
        XCTAssertEqual(on.ledger.count, 0)

        cfg.rejectedStorageCapBytes = 0
        var capped = CaptureRun(config: cfg)
        capped.feed(b.frames)
        capped.end()
        XCTAssertTrue(capped.model.clips.isEmpty)
    }

    func testManualSaveRecoversHistoryIndependentOfDetector() {
        var b = TraceBuilder(fps: 60, seed: 3)
        b.hold(14)                                     // nothing detected at all
        var run = CaptureRun()
        run.feed(b.frames)
        let now = b.frames.last!.time
        run.model.manualSave(now: now, intendedBlock: nil, wallTime: 0)
        var more = TraceBuilder(fps: 60, seed: 4)
        more.hold(2.5)
        run.feed(more.frames.map { FrameObservation(time: $0.time + now + 1.0 / 60, status: $0.status, candidates: $0.candidates, square: $0.square) })
        run.end()
        let clip = run.model.clips.first { $0.kind == .manual }!
        XCTAssertEqual(clip.id, "M1")
        XCTAssertEqual(clip.status, .saved, clip.failureReason ?? "")
        XCTAssertEqual(clip.desiredEnd - clip.desiredStart, run.model.config.historySeconds, accuracy: 1e-9)
        XCTAssertNil(clip.impactWindowOK)
        XCTAssertEqual(run.ledger.count, 0)
    }

    func testWriterFailureNeverChangesCountAndIsReported() {
        let (b, start) = puttTrace()
        var run = CaptureRun()
        // Fail whichever segment will contain the onset.
        let segForOnset = Int(((start - b.frames[0].time) / 2.0).rounded(.down)) + 1
        run.recorder.failSegments = [segForOnset]
        run.feed(b.frames)
        run.end()
        XCTAssertEqual(run.ledger.count, 1)
        let clip = run.model.clips[0]
        XCTAssertNotEqual(clip.status, .saved)
        XCTAssertTrue(clip.failureReason?.contains("simulated writer failure") ?? false, clip.failureReason ?? "nil")
        XCTAssertEqual(run.model.counts.confirmed, 1)
        XCTAssertEqual(run.model.counts.saved, 0)
    }

    func testStorageFullStopsRecordingButNotCounting() {
        let (b, start) = puttTrace()
        var run = CaptureRun()
        run.feed(b.frames, stopAt: start + 0.5)      // recording stops 0.5 s after onset
        run.end("storage full")
        XCTAssertEqual(run.ledger.count, 1)
        let clip = run.model.clips[0]
        XCTAssertEqual(clip.status, .incomplete)
        XCTAssertGreaterThan(clip.missingPostSeconds, 1.0)
        XCTAssertTrue(clip.failureReason?.contains("post-roll") ?? false)
    }

    func testSessionEndDuringPendingPostRollKeepsTheAttempt() {
        let (b, start) = puttTrace(after: 0)
        var run = CaptureRun()
        run.feed(b.frames.filter { $0.time <= start + 0.8 })
        XCTAssertEqual(run.model.counts.pending, 1)
        run.end("session ended")
        XCTAssertEqual(run.model.clips.count, 1)
        XCTAssertEqual(run.model.clips[0].status, .incomplete)
        XCTAssertEqual(run.model.counts.pending, 0)
        XCTAssertEqual(run.ledger.count, 1)
    }

    func testDuplicateAttemptCloseMakesOneClip() {
        let (b, _) = puttTrace()
        var run = CaptureRun()
        run.feed(b.frames)
        let a = run.attempts.first { $0.outcome == .confirmed }!
        XCTAssertNil(run.model.attemptClosed(a, intendedBlock: nil, wallTime: 0))
        XCTAssertEqual(run.model.clips.count, 1)
    }

    func testRetentionDeletesOldUnpinnedSegmentsOnly() {
        let (b, _) = puttTrace(idle: 20, after: 20)
        var run = CaptureRun()
        run.feed(b.frames)
        let deleted = run.model.takeDeletableSegments()
        XCTAssertFalse(deleted.isEmpty)
        let clip = run.model.clips[0]
        let remaining = Set(run.model.segments.map(\.id))
        XCTAssertTrue(Set(clip.segmentIDs).isSubset(of: remaining))
        XCTAssertGreaterThanOrEqual(run.model.historyAvailable, run.model.config.historySeconds - 2.5)
    }

    // MARK: - Export round trip (PV-038 / PV-040B fixture)

    private func export(_ run: CaptureRun, frames: [String: [FrameRecord]]) -> ([String: String], Set<String>) {
        let meta = SessionMeta(sessionID: "fixture", startWall: 0, endWall: 60, appVersion: "test",
                               deviceModelIdentifier: "synthetic", systemVersion: "n/a", countingMode: "classifier",
                               classifierConfig: ClassifierConfig(), captureConfig: run.model.config,
                               camera: CameraDescription(requestedMode: "1920x1080@120", width: 1920, height: 1080, requestedFPS: 120),
                               geometry: SetupGeometry(), thermal: ThermalSummary(), practice: "free")
        let segs = run.model.segments
        var inventory: [String: Int64] = [:]
        for s in segs where run.model.clips.contains(where: { $0.segmentIDs.contains(s.id) }) {
            inventory["segments/\(s.fileName)"] = s.bytes ?? 0
        }
        let files = SessionExport.files(meta: meta, clips: run.model.clips, clipFrames: frames, segments: segs,
                                        attempts: run.attempts, ledger: run.ledger,
                                        decisions: run.engine.classifier.log.records, extraInventory: inventory)
        return (files, Set(files.keys).union(inventory.keys))
    }

    func testEndToEndFixtureCaptureToExportToReadback() {
        let (b, _) = puttTrace()
        var run = CaptureRun()
        run.feed(b.frames)
        run.model.manualSave(now: b.frames.last!.time, intendedBlock: nil, wallTime: 0)
        run.end()
        let frames = run.model.takeFinishedClipFrames()
        let (files, present) = export(run, frames: frames)

        let report = SessionExportVerifier.verify(files: files, presentFiles: present)
        XCTAssertTrue(report.ok, report.errors.joined(separator: "\n"))
        XCTAssertEqual(report.clipsChecked, 2)
        XCTAssertEqual(report.framesChecked, frames.values.map(\.count).reduce(0, +))
        XCTAssertTrue(files["events.csv"]!.contains("A1,1,confirmed,confirmed,confirmed,free,"))
        XCTAssertTrue(files["manifest.json"]!.contains("\"schemaVersion\" : 1"))
        XCTAssertTrue(files["references.csv"]!.hasPrefix(SessionExport.referencesHeader))

        // Integrity checks catch damage (manifest/IDs/timestamps are verified apart from decodability).
        var missingSegment = present
        missingSegment.remove(present.first { $0.hasPrefix("segments/") }!)
        XCTAssertFalse(SessionExportVerifier.verify(files: files, presentFiles: missingSegment).ok)

        var dupEvents = files
        let lines = files["events.csv"]!.split(separator: "\n")
        dupEvents["events.csv"] = (lines + [lines[1]]).joined(separator: "\n") + "\n"
        XCTAssertFalse(SessionExportVerifier.verify(files: dupEvents, presentFiles: present).ok)

        var badTime = files
        badTime["frames.csv"] = files["frames.csv"]!.replacingOccurrences(of: ",1000000000,", with: ",600,")
        XCTAssertFalse(SessionExportVerifier.verify(files: badTime, presentFiles: present).ok)

        // Out-of-order frames are caught.
        var frameLines = files["frames.csv"]!.split(separator: "\n").map(String.init)
        frameLines.swapAt(1, 2)
        var swapped = files
        swapped["frames.csv"] = frameLines.joined(separator: "\n") + "\n"
        XCTAssertFalse(SessionExportVerifier.verify(files: swapped, presentFiles: present).ok)

        var interrupted = files
        interrupted["manifest.json"] = nil                   // export interrupted before the manifest was written
        XCTAssertFalse(SessionExportVerifier.verify(files: interrupted, presentFiles: present).ok)
    }
}

final class SetupModelTests: XCTestCase {
    func testCaptureModesFromReportedFormatsOnly() {
        let formats = [
            FormatDescriptor(index: 0, width: 1920, height: 1080, maxFPS: 30, fieldOfView: 70),
            FormatDescriptor(index: 1, width: 1920, height: 1080, maxFPS: 60, fieldOfView: 70),
            FormatDescriptor(index: 2, width: 1920, height: 1080, maxFPS: 240, isBinned: true, fieldOfView: 68),
            FormatDescriptor(index: 3, width: 3840, height: 2160, maxFPS: 60, fieldOfView: 70)
        ]
        let opts = Dictionary(uniqueKeysWithValues: CaptureModeCatalog.options(from: formats).map { ($0.mode.id, $0) })
        XCTAssertEqual(opts["1920x1080@30"]?.formatIndex, 0)       // lowest max fps that satisfies
        XCTAssertEqual(opts["1920x1080@60"]?.formatIndex, 1)
        XCTAssertEqual(opts["1920x1080@120"]?.formatIndex, 2)
        XCTAssertEqual(opts["1920x1080@240"]?.formatIndex, 2)
        XCTAssertEqual(opts["3840x2160@60"]?.formatIndex, 3)
        XCTAssertNil(opts["3840x2160@120"]?.formatIndex)
        XCTAssertEqual(opts["3840x2160@120"]?.unsupportedReason, "max 60 fps at this size")
        XCTAssertEqual(CaptureModeCatalog.options(from: []).filter(\.isSupported).count, 0)
    }

    func testCalibrationInvalidatedByGeometryChanges() {
        var g = SetupGeometry(squareNormalized: Rect(x: 0.4, y: 0.4, width: 0.2, height: 0.2))
        XCTAssertFalse(g.calibrationValid)                 // height unknown: counting still works, calibration doesn't
        g.lensHeightCm = LengthUnit.inches.toCentimeters(24)
        XCTAssertEqual(g.lensHeightCm!, 60.96, accuracy: 1e-9)
        g.markCalibrated()
        XCTAssertTrue(g.calibrationValid)
        var zoomed = g; zoomed.zoomFactor = 2
        XCTAssertFalse(zoomed.calibrationValid)
        var moved = g; moved.squareNormalized = Rect(x: 0.45, y: 0.4, width: 0.2, height: 0.2)
        XCTAssertFalse(moved.calibrationValid)
        var mode = g; mode.captureModeID = "1920x1080@240"
        XCTAssertFalse(mode.calibrationValid)
        var raised = g; raised.lensHeightCm = 63
        XCTAssertFalse(raised.calibrationValid)
        XCTAssertEqual(LengthUnit.centimeters.fromCentimeters(10), 10)
    }

    func testGuidedPlanAdvancesAndCorrectionsCountBack() {
        var p = PracticePlan.guided
        XCTAssertEqual(p.currentBlockName, "slow")
        var started: [String] = []
        var complete = false
        for i in 0..<30 {
            if i == 5 { _ = p.countChanged(by: -1); _ = p.countChanged(by: 1) }   // manual remove then re-add
            for e in p.countChanged(by: 1) {
                if case .blockStarted(let b, _) = e { started.append(b.name) }
                if case .planComplete = e { complete = true }
            }
        }
        XCTAssertEqual(started, ["medium", "firm"])
        XCTAssertTrue(complete)
        XCTAssertNil(p.currentBlockName)

        var free = PracticePlan.free
        XCTAssertEqual(free.currentBlockName, "free")
        XCTAssertTrue(free.countChanged(by: 1).isEmpty)
    }
}
