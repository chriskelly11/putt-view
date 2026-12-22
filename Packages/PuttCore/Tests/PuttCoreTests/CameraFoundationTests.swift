import XCTest
@testable import PuttCore

/// v0.5 Pass A (camera foundation). Pure logic only; device behaviour is checked on the phone.
final class CameraFoundationTests: XCTestCase {

    // MARK: - PV-501 capture mode persistence

    private func formats() -> [FormatDescriptor] {
        [
            FormatDescriptor(index: 0, width: 1920, height: 1080, maxFPS: 30,
                             frameRateRanges: [FrameRateRange(minFPS: 1, maxFPS: 30)]),
            FormatDescriptor(index: 1, width: 1920, height: 1080, maxFPS: 60,
                             frameRateRanges: [FrameRateRange(minFPS: 1, maxFPS: 60)]),
            // A high-speed format that only runs between 120 and 240 fps.
            FormatDescriptor(index: 2, width: 1920, height: 1080, maxFPS: 240, isBinned: true,
                             frameRateRanges: [FrameRateRange(minFPS: 120, maxFPS: 240)]),
            FormatDescriptor(index: 3, width: 3840, height: 2160, maxFPS: 30,
                             frameRateRanges: [FrameRateRange(minFPS: 1, maxFPS: 30)])
        ]
    }

    func testFrameRateMustSitInsideAReportedRange() {
        let highSpeed = formats()[2]
        XCTAssertTrue(highSpeed.supports(fps: 240))
        XCTAssertTrue(highSpeed.supports(fps: 239.9))
        XCTAssertTrue(highSpeed.supports(fps: 120))
        XCTAssertFalse(highSpeed.supports(fps: 60), "below the range minimum")
        XCTAssertFalse(highSpeed.supports(fps: 30))
        // Unknown ranges: only the maximum is checked (the old behaviour).
        XCTAssertTrue(FormatDescriptor(index: 9, width: 1920, height: 1080, maxFPS: 240).supports(fps: 30))
    }

    func testCatalogPicksTheFormatWhoseRangeContainsTheRate() {
        let options = CaptureModeCatalog.options(from: formats())
        func pick(_ id: String) -> Int? { options.first { $0.mode.id == id }?.formatIndex }
        XCTAssertEqual(pick("1920x1080@30"), 0)
        XCTAssertEqual(pick("1920x1080@60"), 1, "the 120–240 format must not be picked for 60")
        XCTAssertEqual(pick("1920x1080@120"), 2)
        XCTAssertEqual(pick("1920x1080@240"), 2)
        XCTAssertNil(pick("3840x2160@60"))
    }

    func testSavedModeIsRestoredWhenSupported() throws {
        let options = CaptureModeCatalog.options(from: formats())
        let r = try XCTUnwrap(CaptureModeCatalog.resolve(savedModeID: "1920x1080@240", options: options))
        XCTAssertEqual(r.option.mode.id, "1920x1080@240")
        XCTAssertNil(r.fallbackReason)
    }

    func testUnsupportedSavedModeFallsBackToKnownWorkingWithReason() throws {
        let options = CaptureModeCatalog.options(from: formats())
        let r = try XCTUnwrap(CaptureModeCatalog.resolve(savedModeID: "3840x2160@60", options: options))
        XCTAssertEqual(r.option.mode, .knownWorking)
        XCTAssertTrue(r.fallbackReason?.contains("unavailable") == true, r.fallbackReason ?? "")

        let unknown = try XCTUnwrap(CaptureModeCatalog.resolve(savedModeID: "1280x720@999", options: options))
        XCTAssertEqual(unknown.option.mode, .knownWorking)
        XCTAssertNotNil(unknown.fallbackReason)
    }

    func testFallbackUsesAnySupportedModeWhenKnownWorkingIsMissing() throws {
        let only60 = [FormatDescriptor(index: 0, width: 1920, height: 1080, maxFPS: 60,
                                       frameRateRanges: [FrameRateRange(minFPS: 50, maxFPS: 60)])]
        let options = CaptureModeCatalog.options(from: only60)
        let r = try XCTUnwrap(CaptureModeCatalog.resolve(savedModeID: "1920x1080@240", options: options))
        XCTAssertEqual(r.option.mode.id, "1920x1080@60")
        XCTAssertNil(CaptureModeCatalog.resolve(savedModeID: "x", options: CaptureModeCatalog.options(from: [])))
    }

    func testVerifyComparesReadBackFormatAndRate() {
        let m = CaptureMode(width: 1920, height: 1080, fps: 240)
        XCTAssertNil(CaptureModeCatalog.verify(requested: m, activeWidth: 1920, activeHeight: 1080,
                                               activeFrameSeconds: 1.0 / 240))
        XCTAssertNotNil(CaptureModeCatalog.verify(requested: m, activeWidth: 1920, activeHeight: 1080,
                                                  activeFrameSeconds: 1.0 / 30), "device kept 30 fps")
        XCTAssertNotNil(CaptureModeCatalog.verify(requested: m, activeWidth: 1280, activeHeight: 720,
                                                  activeFrameSeconds: 1.0 / 240))
        XCTAssertNotNil(CaptureModeCatalog.verify(requested: m, activeWidth: 1920, activeHeight: 1080,
                                                  activeFrameSeconds: 0))
    }

    func testCaptureSettingsRoundTripAndTolerantDecoding() throws {
        let s = CaptureSettings(modeID: "1920x1080@240")
        XCTAssertEqual(CaptureSettings.load(s.encoded()), s)
        XCTAssertEqual(CaptureSettings.load(nil), CaptureSettings())
        XCTAssertEqual(CaptureSettings.load(Data("not json".utf8)).modeID, CaptureMode.knownWorking.id)
        // Missing or unknown fields keep defaults.
        XCTAssertEqual(CaptureSettings.load(Data("{}".utf8)).modeID, CaptureMode.knownWorking.id)
        XCTAssertEqual(CaptureSettings.load(Data(#"{"modeID":"1920x1080@120","future":1}"#.utf8)).modeID,
                       "1920x1080@120")
    }

    func testRateMeterSeparatesDeliveredFromAnalyzed() {
        var delivered = RateMeter(window: 1.0)
        var analyzed = RateMeter(window: 1.0)
        for i in 0..<480 {            // 2 s at 240 fps, every 3rd frame analysed
            let t = Double(i) / 240
            delivered.record(t)
            if i % 3 == 0 { analyzed.record(t) }
        }
        let t = 479.0 / 240
        XCTAssertEqual(delivered.rate(at: t), 240, accuracy: 0.5)
        XCTAssertEqual(analyzed.rate(at: t), 80, accuracy: 1.5)
        let rates = FrameRates(requested: 240, delivered: delivered.rate(at: t), analyzed: analyzed.rate(at: t))
        XCTAssertFalse(rates.deliveredShort)
        XCTAssertFalse(rates.analyzingEveryFrame)
        XCTAssertTrue(FrameRates(requested: 240, delivered: 120, analyzed: 120).deliveredShort)
    }

    func testRateMeterIsBoundedAndForgetsOldFrames() {
        var m = RateMeter(window: 1.0, capacity: 64)
        for i in 0..<10_000 { m.record(Double(i) / 1000) }
        XCTAssertLessThanOrEqual(m.storedCount, 64)
        XCTAssertEqual(m.rate(at: 9.999), 1000, accuracy: 1)
        // No frames for 2 s: rate drops to 0.
        XCTAssertEqual(m.rate(at: 12), 0)
    }

    // MARK: - PV-502 runtime diagnostics

    func testExposureTextIsAFraction() {
        XCTAssertEqual(CameraDiagnostics.exposureText(1.0 / 1000), "1/1000")
        XCTAssertEqual(CameraDiagnostics.exposureText(0.0333), "1/30")
        XCTAssertEqual(CameraDiagnostics.exposureText(0.6), "0.6 s")
        XCTAssertEqual(CameraDiagnostics.exposureText(nil), "–")
        XCTAssertEqual(CameraDiagnostics.exposureText(0), "–")
    }

    func testHUDShowsDeliveredAnalyzedAndExposure() {
        var d = CameraDiagnostics()
        XCTAssertEqual(d.hudText, "– fps · A – · –", "nothing known yet")
        d.rates = FrameRates(requested: 240, delivered: 239.6, analyzed: 239.6)
        d.exposureSeconds = 1.0 / 1000
        XCTAssertEqual(d.hudText, "240 fps · A 240 · 1/1000")
        XCTAssertLessThanOrEqual(d.hudText.count, 26, "must stay compact for the top bar")
    }

    func testHealthyCaptureHasNoWarnings() {
        var d = CameraDiagnostics()
        d.rates = FrameRates(requested: 240, delivered: 240, analyzed: 239)
        d.exposureSeconds = 1.0 / 1000
        d.thermal = .fair
        XCTAssertEqual(d.warnings, [])
    }

    func testWarningsNameEachProblem() {
        var d = CameraDiagnostics()
        d.rates = FrameRates(requested: 240, delivered: 120, analyzed: 30)
        d.stride = 4
        d.exposureSeconds = 1.0 / 30
        d.thermal = .serious
        let w = d.warnings
        XCTAssertEqual(w.count, 4, "\(w)")
        XCTAssertTrue(w[0].contains("120 of 240"))
        XCTAssertTrue(w[1].contains("30 of 120") && w[1].contains("every 4"))
        XCTAssertTrue(w[2].contains("1/30") && w[2].contains("blur"))
        XCTAssertTrue(w[3].contains("serious"))
    }

    func testDetailLinesCoverEveryMeasurement() {
        var d = CameraDiagnostics()
        d.rates = FrameRates(requested: 240, delivered: 238.5, analyzed: 119.2)
        d.stride = 2
        d.analysisMs = 3.25
        d.recording = true
        d.recorderMs = 0.75
        d.cameraDrops = 7
        d.exposureSeconds = 1.0 / 2000
        d.iso = 1250
        d.thermal = .nominal
        d.format = "1920x1080 · binned"
        let text = d.detailLines.joined(separator: "\n")
        for needle in ["requested 240", "delivered 238.5", "analyzed 119.2", "every 2", "1/2000", "ISO 1250",
                       "analysis 3.25 ms", "recorder 0.75 ms", "Dropped by camera: 7", "Thermal: nominal",
                       "Format: 1920x1080 · binned"] {
            XCTAssertTrue(text.contains(needle), "missing \(needle) in\n\(text)")
        }
        d.recording = false
        XCTAssertTrue(d.detailLines.joined().contains("recorder off"))
    }

    // MARK: - PV-503 exposure management

    private let limits = ExposureLimits(minSeconds: 1.0 / 50_000, maxSeconds: 1.0 / 3, minISO: 32, maxISO: 3072)

    func testAutoKeepsWhatAutoExposureChose() {
        let p = ExposurePlanner.plan(setting: .auto, autoSeconds: 1.0 / 60, autoISO: 400, limits: limits,
                                     frameSeconds: 1.0 / 30)
        XCTAssertEqual(p.seconds, 1.0 / 60, accuracy: 1e-9)
        XCTAssertEqual(p.iso, 400, accuracy: 1e-6)
        XCTAssertEqual(p.brightnessRatio, 1, accuracy: 1e-9)
        XCTAssertFalse(p.lowLight)
        XCTAssertNil(p.targetSeconds)
    }

    func testFixedShutterCompensatesWithISO() {
        // Auto 1/100 at ISO 100 → 1/1000 needs ISO 1000 for the same brightness.
        let p = ExposurePlanner.plan(setting: .s1000, autoSeconds: 1.0 / 100, autoISO: 100, limits: limits,
                                     frameSeconds: 1.0 / 240)
        XCTAssertEqual(p.seconds, 1.0 / 1000, accuracy: 1e-9)
        XCTAssertEqual(p.iso, 1000, accuracy: 0.01)
        XCTAssertEqual(p.brightnessRatio, 1, accuracy: 1e-6)
        XCTAssertFalse(p.isoClamped)
        XCTAssertFalse(p.lowLight)
        XCTAssertEqual(p.summary, "1/1000 at ISO 1000")
    }

    func testInsufficientLightIsFlaggedWhenISOHitsTheLimit() {
        // Dim room: auto 1/30 at ISO 800 → 1/2000 would need ISO 53,333; the sensor stops at 3072.
        let p = ExposurePlanner.plan(setting: .s2000, autoSeconds: 1.0 / 30, autoISO: 800, limits: limits,
                                     frameSeconds: 1.0 / 30)
        XCTAssertEqual(p.iso, 3072, accuracy: 1e-6)
        XCTAssertTrue(p.isoClamped)
        XCTAssertTrue(p.lowLight)
        XCTAssertEqual(p.brightnessRatio, (1.0 / 2000 * 3072) / (1.0 / 30 * 800), accuracy: 1e-9)
        XCTAssertTrue(p.summary.contains("(max)") && p.summary.contains("darker"), p.summary)
        // Diagnostics turn it into a warning.
        var d = CameraDiagnostics()
        d.exposurePlan = p
        XCTAssertTrue(d.warnings.contains { $0.hasPrefix("Low light for 1/2000") }, "\(d.warnings)")
    }

    func testShutterRespectsHardwareAndFrameInterval() {
        // A format that can't go shorter than 1/1000.
        let slow = ExposureLimits(minSeconds: 1.0 / 1000, maxSeconds: 0.5, minISO: 50, maxISO: 6400)
        let p = ExposurePlanner.plan(setting: .s2000, autoSeconds: 1.0 / 250, autoISO: 100, limits: slow,
                                     frameSeconds: 1.0 / 240)
        XCTAssertEqual(p.seconds, 1.0 / 1000, accuracy: 1e-9)
        XCTAssertTrue(p.durationClamped)
        XCTAssertTrue(p.summary.contains("asked 1/2000"), p.summary)
        // Auto can never exceed the frame interval (that would lower the frame rate).
        let a = ExposurePlanner.plan(setting: .auto, autoSeconds: 1.0 / 30, autoISO: 200, limits: limits,
                                     frameSeconds: 1.0 / 240)
        XCTAssertLessThanOrEqual(a.seconds, 1.0 / 240 + 1e-12)
        XCTAssertEqual(a.iso, min(3072, 200 * 8), accuracy: 0.01, "ISO raised to keep brightness")
        // Bright light: ISO would go below the minimum.
        let b = ExposurePlanner.plan(setting: .s500, autoSeconds: 1.0 / 8000, autoISO: 32, limits: limits,
                                     frameSeconds: 1.0 / 30)
        XCTAssertEqual(b.iso, 32, accuracy: 1e-9)
        XCTAssertTrue(b.isoClamped)
        XCTAssertGreaterThan(b.brightnessRatio, 1)
        XCTAssertFalse(b.lowLight)
    }

    func testSettlerIsTimeBasedNotFrameBased() {
        // Same settling time at 30 and 240 fps.
        for fps in [30.0, 240.0] {
            var s = ExposureSettler()
            XCTAssertEqual(s.begin(at: 10), .unlockAuto)
            var applyAt: Double?
            var t = 10.0
            while t < 13, applyAt == nil {
                t += 1 / fps
                if s.frame(at: t, autoAdjusting: false) == .applyFinalExposure { applyAt = t }
            }
            XCTAssertEqual(try XCTUnwrap(applyAt) - 10, 0.5, accuracy: 1 / fps + 1e-9, "fps \(fps)")
        }
    }

    func testSettlerWaitsWhileAutoIsAdjustingButNotForever() {
        var s = ExposureSettler()
        _ = s.begin(at: 0)
        XCTAssertNil(s.frame(at: 0.6, autoAdjusting: true), "still adjusting after the minimum")
        XCTAssertNil(s.frame(at: 1.9, autoAdjusting: true))
        XCTAssertEqual(s.frame(at: 2.0, autoAdjusting: true), .applyFinalExposure, "maximum reached")
    }

    func testReadyOnlyAfterFramesCarryTheFinalExposure() {
        var s = ExposureSettler()
        _ = s.begin(at: 0)
        XCTAssertEqual(s.frame(at: 0.5, autoAdjusting: false), .applyFinalExposure)
        XCTAssertNil(s.frame(at: 0.55, autoAdjusting: false), "not confirmed yet")
        s.applied(syncTime: 0.62, now: 0.56)
        XCTAssertNil(s.frame(at: 0.65, autoAdjusting: false), "before sync + settle")
        XCTAssertEqual(s.frame(at: 0.73, autoAdjusting: false), .ready(at: 0.73))
        XCTAssertTrue(s.isReady)
        XCTAssertFalse(s.timedOut)
        XCTAssertNil(s.frame(at: 0.8, autoAdjusting: false))
        // Restart (relearn) starts over.
        XCTAssertEqual(s.begin(at: 5), .unlockAuto)
        XCTAssertFalse(s.isReady)
    }

    func testApplyTimeoutStillEndsSettling() {
        var s = ExposureSettler()
        _ = s.begin(at: 0)
        _ = s.frame(at: 0.5, autoAdjusting: false)
        XCTAssertNil(s.frame(at: 1.4, autoAdjusting: false))
        XCTAssertEqual(s.frame(at: 1.5, autoAdjusting: false), .ready(at: 1.5))
        XCTAssertTrue(s.timedOut)
        // A confirmation arriving late is ignored.
        s.applied(syncTime: 1.6, now: 1.6)
        XCTAssertTrue(s.isReady)
    }

    func testLearningStartsOnlyUnderTheFinalExposure() {
        var w = LearningWindow()
        XCTAssertFalse(w.accept(1.0), "camera not ready: nothing averaged")
        w.cameraReady(at: 2.0)
        XCTAssertFalse(w.accept(1.99), "frame from before the final exposure")
        // At 240 fps, 20 frames take 83 ms: the 0.3 s minimum decides.
        var t = 2.0
        while !w.isComplete(at: t) {
            XCTAssertTrue(w.accept(t))
            t += 1.0 / 240
        }
        XCTAssertEqual(t - 2.0, 0.3, accuracy: 1.0 / 240 + 1e-9)
        XCTAssertGreaterThanOrEqual(w.frames, 72)
        // At 30 fps, 20 frames take 0.63 s: the frame minimum decides.
        var slow = LearningWindow()
        slow.cameraReady(at: 0)
        var u = 0.0
        while !slow.isComplete(at: u) { _ = slow.accept(u); u += 1.0 / 30 }
        XCTAssertEqual(slow.frames, 20)
        w.reset()
        XCTAssertNil(w.cameraReadyAt)
        XCTAssertFalse(w.accept(10))
    }

    func testExposureSettingIsSavedAndOldSettingsDefaultToAuto() {
        let s = CaptureSettings(modeID: "1920x1080@240", exposure: .s1000)
        XCTAssertEqual(CaptureSettings.load(s.encoded()), s)
        // Settings saved by PV-501 (no exposure key) keep their mode and get Auto.
        let old = CaptureSettings.load(Data(#"{"modeID":"1920x1080@120"}"#.utf8))
        XCTAssertEqual(old.modeID, "1920x1080@120")
        XCTAssertEqual(old.exposure, .auto)
        XCTAssertEqual(CaptureSettings.load(Data(#"{"modeID":"1920x1080@120","exposure":"1/4"}"#.utf8)).exposure, .auto)
        XCTAssertEqual(ExposureSetting.allCases.map(\.label), ["Auto", "1/500", "1/1000", "1/2000"])
    }

    // MARK: - PV-504 processing performance

    func testPerfWindowIsBoundedAndTracksRecentSamples() {
        var w = PerfWindow(capacity: 4)
        XCTAssertEqual(w.mean, 0)
        XCTAssertEqual(w.max, 0)
        for v in [1.0, 2, 3, 4] { w.record(v) }
        XCTAssertEqual(w.mean, 2.5, accuracy: 1e-12)
        XCTAssertEqual(w.max, 4)
        for v in [10.0, 10, 10, 10] { w.record(v) }   // old samples replaced
        XCTAssertEqual(w.count, 4)
        XCTAssertEqual(w.mean, 10, accuracy: 1e-9)
        for _ in 0..<100_000 { w.record(1) }
        XCTAssertEqual(w.count, 4)
        XCTAssertEqual(w.mean, 1, accuracy: 1e-6, "running sum must not drift")
        w.reset()
        XCTAssertEqual(w.count, 0)
    }

    func testStrideOneWhenAnalysisFitsTheFrame() {
        // 240 fps: 4.17 ms interval, 80% = 3.33 ms. 2 ms analysis + 0.3 ms overhead fits.
        XCTAssertEqual(StridePolicy.next(current: 1, analysisSeconds: 0.002, overheadSeconds: 0.0003,
                                         frameInterval: 1.0 / 240), 1)
        // 30 fps has a lot of room.
        XCTAssertEqual(StridePolicy.next(current: 1, analysisSeconds: 0.02, overheadSeconds: 0.001,
                                         frameInterval: 1.0 / 30), 1)
        XCTAssertEqual(StridePolicy.next(current: 3, analysisSeconds: 0, overheadSeconds: 0, frameInterval: 0), 1)
    }

    func testOverheadIncludingRecorderCountsAgainstTheBudget() {
        // 3 ms analysis fits 3.33 ms alone, but not with 1 ms recorder overhead: (3.33 − 1) → 2 frames.
        XCTAssertEqual(StridePolicy.next(current: 1, analysisSeconds: 0.003, overheadSeconds: 0,
                                         frameInterval: 1.0 / 240), 1)
        XCTAssertEqual(StridePolicy.next(current: 1, analysisSeconds: 0.003, overheadSeconds: 0.001,
                                         frameInterval: 1.0 / 240), 2)
        // Overhead alone exceeds the budget: analyse as rarely as allowed.
        XCTAssertEqual(StridePolicy.next(current: 1, analysisSeconds: 0.001, overheadSeconds: 0.004,
                                         frameInterval: 1.0 / 240), StridePolicy.maxStride)
        XCTAssertEqual(StridePolicy.next(current: 1, analysisSeconds: 1, overheadSeconds: 0,
                                         frameInterval: 1.0 / 240), StridePolicy.maxStride, "clamped")
    }

    func testStrideFallsOnlyWithMarginSoItDoesNotFlap() {
        let interval = 1.0 / 240
        // 3.2 ms: fits stride 1 at 80% (3.33) but not at the 65% relax budget (2.71): stays at 2.
        XCTAssertEqual(StridePolicy.next(current: 2, analysisSeconds: 0.0032, overheadSeconds: 0,
                                         frameInterval: interval), 2)
        // 2 ms fits the relax budget: back to 1.
        XCTAssertEqual(StridePolicy.next(current: 2, analysisSeconds: 0.002, overheadSeconds: 0,
                                         frameInterval: interval), 1)
        // Rises at once.
        XCTAssertEqual(StridePolicy.next(current: 1, analysisSeconds: 0.006, overheadSeconds: 0,
                                         frameInterval: interval), 2)
    }

    func testDropCountsByReason() {
        var d = DropCounts()
        XCTAssertEqual(d.summary, "0")
        d.add(.late); d.add(.late); d.add(.outOfBuffers); d.add(.unknown)
        XCTAssertEqual(d.total, 4)
        XCTAssertEqual(d.summary, "4 (late 2, out of buffers 1, other 1)")
    }

    func testCallbackTimingAppearsInDiagnostics() {
        var diag = CameraDiagnostics()
        diag.rates = FrameRates(requested: 240, delivered: 240, analyzed: 240)
        diag.exposureSeconds = 1.0 / 1000
        diag.timing.totalMs = 3.9
        diag.timing.totalMaxMs = 7.5
        diag.timing.overheadMs = 0.8
        diag.timing.latencyMs = 6.2
        diag.timing.load = 3.9 / (1000.0 / 240)
        diag.drops.add(.late)
        let text = diag.detailLines.joined(separator: "\n")
        XCTAssertTrue(text.contains("Callback: 3.90 ms mean · 7.50 ms max · other 0.80 ms · load 94% · delay 6.2 ms"), text)
        XCTAssertTrue(text.contains("Dropped by camera: 1 (late 1)"), text)
        XCTAssertTrue(diag.warnings.contains { $0.contains("94%") }, "\(diag.warnings)")
        diag.timing.load = 0.5
        diag.drops.add(.outOfBuffers)
        XCTAssertEqual(diag.warnings.count, 1)
        XCTAssertTrue(diag.warnings[0].contains("out of buffers"))
    }
}
