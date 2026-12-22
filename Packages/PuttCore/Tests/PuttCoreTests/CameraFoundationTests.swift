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
}
