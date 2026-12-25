import Accelerate
import AVFoundation
import CoreGraphics
import PuttCore

enum CameraError: LocalizedError {
    case noCamera
    case cannotAddInput
    case cannotAddOutput

    var errorDescription: String? {
        switch self {
        case .noCamera: return "No back camera found."
        case .cannotAddInput: return "Could not attach the camera."
        case .cannotAddOutput: return "Could not read camera frames."
        }
    }
}

/// Telemetry for the overlay, throttled separately from capture (about 10 Hz).
struct DetectorStats {
    var phase: DetectorPhase = .learning
    var classifierState: ClassifierState = .search
    var legacyState: String = LegacyCounter.State.empty.rawValue
    var mode: CountingMode = .classifier
    var fps: Double = 0
    var background: Int = 0
    var threshold: Int = 0
    var brightRegions: Int = 0
    var candidateCount: Int = 0
    var sceneChange: Double = 0
    var lastTrajectory: String = "–"
    /// The ball the classifier follows, buffer pixels.
    var ball: BallCandidate?
    var address: Address?
    /// Current candidate track, buffer pixels.
    var track: [Vec2] = []
    /// The ball followed after its decision (address first), buffer pixels, and its attempt.
    var follow: [Vec2] = []
    var followAttemptID: Int?
    /// Capture time of the frame these stats describe.
    var time: Double = 0
    var bufferSize = Vec2(0, 0)
    var paused = false
    var analysisStride = 1
    var processMs = 0.0
    var cameraDrops = 0
    var requestedFPS = 30.0
    /// Frames per second the detector actually ran on (PV-501). `fps` is the delivered rate.
    var analyzedFPS = 0.0
    /// Active camera format as read back from the device, e.g. "1920x1080 · binned · 1–240 fps".
    var activeFormat = ""
    /// PV-502: everything the HUD and the detail panel show.
    var diagnostics = CameraDiagnostics()
}

/// What one frame decided, delivered on the main queue only when something happened.
struct FrameDecisions {
    var output: CountingEngine.Output
    /// Vision's trajectory detector also saw the ball leave. Always false since v0.5: the request was
    /// removed from the frame path (PV-504); the field stays so logs keep their shape.
    var trajectorySeen: Bool
}

/// Owns the capture session and runs detector → CountingEngine on every frame.
/// Checkpoint A keeps v0.2's 1080p at the default 30 fps (known working mode).
final class CameraController: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate {
    let session = AVCaptureSession()

    // Callbacks, always delivered on the main queue.
    var onDecisions: ((FrameDecisions) -> Void)?
    var onStats: ((DetectorStats) -> Void)?
    var onSnapshot: ((String?) -> Void)?

    private let sessionQueue = DispatchQueue(label: "camera.session")
    private let frameQueue = DispatchQueue(label: "camera.frames", qos: .userInitiated)
    private let snapshotQueue = DispatchQueue(label: "camera.snapshot", qos: .utility)
    private let detector = BallDetector()
    private let engine = CountingEngine()
    private let motion = MotionMonitor()
    private var device: AVCaptureDevice?
    private var configured = false

    // Touched only on frameQueue.
    private var zone = CGRect(x: 0.4, y: 0.4, width: 0.2, height: 0.2)
    private var lastFrameTime: Double = 0
    private var fps: Double = 0
    private var lastStatsTime: Double = 0
    private var snapshotRequested = false
    /// PV-504: the Vision trajectory request ran on the frame queue (skipped above 60 fps) and never
    /// decided a count; it was removed from the critical path. Kept as a constant for logs.
    private let trajectorySeen = false
    private let lastTrajectoryText = "off (v0.5)"
    private var bufferSize = Vec2(0, 0)
    private var paused = false

    // Research capture (checkpoint B). Touched only on frameQueue.
    private var recorder: ResearchRecorder?
    private var intendedBlock: String?
    /// Analyse every Nth frame when detection cannot keep up (logged per frame as analyzed=0/1).
    private var analysisStride = 1
    private var frameCounter = 0
    private var avgProcessSeconds = 0.0
    private var cameraDrops = 0
    private var lastResearchTick = 0.0
    private(set) var requestedMode = CaptureMode.knownWorking
    // PV-501: delivered and analyzed rates over the last second of capture time (frame queue).
    private var deliveredMeter = RateMeter(window: 1.0)
    private var analyzedMeter = RateMeter(window: 1.0)
    /// Read back from the device after each configuration. Touched only on the frame queue.
    private var activeFormatText = ""
    /// PV-502: mean research-recorder time per recorded frame (append + frame bookkeeping), seconds.
    private var avgRecorderSeconds = 0.0
    // PV-504 whole-callback accounting (frame queue). Bounded windows.
    private var callbackWindow = PerfWindow(capacity: 240)     // every delivered frame, seconds
    private var analysisWindow = PerfWindow(capacity: 120)     // analysed frames only, seconds
    private var overheadWindow = PerfWindow(capacity: 240)     // delivered frame minus analysis, seconds
    private var recorderWindow = PerfWindow(capacity: 240)
    private var latencyWindow = PerfWindow(capacity: 60)
    private var drops = DropCounts()
    private var lastStrideUpdate = 0.0
    // Stats go to main at most one at a time; a newer snapshot replaces one not yet delivered.
    private let statsLock = NSLock()
    private var pendingStats: DetectorStats?
    private var statsScheduled = false
    // PV-503 exposure. Touched only on the frame queue.
    private var exposureSetting: ExposureSetting = .auto
    private var settler = ExposureSettler()
    private var exposurePlan: ExposurePlan?
    var onResearch: ((ResearchStatus) -> Void)?

    // MARK: - Setup

    func configure() throws {
        guard !configured else { return }
        session.beginConfiguration()
        defer { session.commitConfiguration() }

        session.sessionPreset = .hd1920x1080

        guard let camera = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back) else {
            throw CameraError.noCamera
        }
        let input = try AVCaptureDeviceInput(device: camera)
        guard session.canAddInput(input) else { throw CameraError.cannotAddInput }
        session.addInput(input)
        device = camera

        let output = AVCaptureVideoDataOutput()
        output.videoSettings = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarFullRange
        ]
        output.alwaysDiscardsLateVideoFrames = true
        output.setSampleBufferDelegate(self, queue: frameQueue)
        guard session.canAddOutput(output) else { throw CameraError.cannotAddOutput }
        session.addOutput(output)

        if let connection = output.connection(with: .video), connection.isVideoStabilizationSupported {
            connection.preferredVideoStabilizationMode = .off
        }
        configured = true
        motion.start()
        setFormatText(Self.describe(camera))
    }

    private func setFormatText(_ text: String) {
        frameQueue.async { self.activeFormatText = text }
    }

    /// "1920x1080 · binned · FOV 68° · 1–240 fps · now 30 fps" for diagnostics.
    static func describe(_ d: AVCaptureDevice) -> String {
        let f = d.activeFormat
        let dims = CMVideoFormatDescriptionGetDimensions(f.formatDescription)
        let ranges = f.videoSupportedFrameRateRanges
            .map { String(format: "%.0f–%.0f", $0.minFrameRate, $0.maxFrameRate) }
            .joined(separator: ",")
        let now = d.activeVideoMinFrameDuration.seconds
        var parts = ["\(dims.width)x\(dims.height)"]
        if f.isVideoBinned { parts.append("binned") }
        parts.append(String(format: "FOV %.0f°", f.videoFieldOfView))
        parts.append("\(ranges) fps")
        if now > 0 { parts.append(String(format: "now %.0f fps", 1 / now)) }
        return parts.joined(separator: " · ")
    }

    func start() {
        sessionQueue.async {
            if !self.session.isRunning { self.session.startRunning() }
        }
    }

    func stop() {
        sessionQueue.async {
            if self.session.isRunning { self.session.stopRunning() }
        }
        motion.stop()
    }

    // MARK: - Controls (safe from any thread)

    /// Placement square, normalized buffer coordinates (native orientation, origin top-left).
    func setZone(_ rect: CGRect) {
        frameQueue.async {
            if rect != self.zone { _ = self.engine.classifier.reset(at: self.lastFrameTime) }
            self.zone = rect
        }
    }

    func relearnMat() {
        frameQueue.async { self.detector.requestRelearn() }
    }

    /// PV-503: Auto or a fixed shutter time. A change re-settles exposure and relearns the mat.
    func setExposureSetting(_ setting: ExposureSetting) {
        frameQueue.async {
            guard setting != self.exposureSetting else { return }
            self.exposureSetting = setting
            self.detector.requestRelearn()
        }
    }

    func setBrightnessDelta(_ delta: Int) {
        frameQueue.async { self.detector.brightnessDelta = delta }
    }

    func requestSnapshot() {
        frameQueue.async { self.snapshotRequested = true }
    }

    /// Target direction in buffer pixels, or nil for any direction.
    func setTarget(_ direction: Vec2?) {
        frameQueue.async { self.engine.classifier.setTarget(direction) }
    }

    func setMode(_ mode: CountingMode) {
        frameQueue.async { self.engine.mode = mode }
    }

    func setPaused(_ p: Bool) {
        frameQueue.async {
            self.paused = p
            _ = self.engine.classifier.setPaused(p, at: self.lastFrameTime)
        }
    }

    func setNextAttemptID(_ id: Int) {
        frameQueue.async { self.engine.classifier.nextAttemptID = max(self.engine.classifier.nextAttemptID, id) }
    }

    /// Recent decision log + config, read on the frame queue, delivered on main.
    func readLog(_ completion: @escaping ([DecisionRecord], ClassifierConfig, Vec2?, CountingMode) -> Void) {
        frameQueue.async {
            let c = self.engine.classifier
            let r = (c.log.records, c.config, c.target, self.engine.mode)
            DispatchQueue.main.async { completion(r.0, r.1, r.2, r.3) }
        }
    }

    // MARK: - Research capture controls

    func startResearch(sessionID: String, config: CaptureConfig) {
        frameQueue.async {
            if let r = self.recorder, r.sessionDir.lastPathComponent == sessionID { r.resume(); return }
            let r = ResearchRecorder(sessionID: sessionID, config: config, frameQueue: self.frameQueue)
            r.expectedFPS = self.requestedMode.fps
            r.onStatus = { [weak self] s in self?.onResearch?(s) }
            self.recorder = r
        }
    }

    /// Stops recording; with endSession, resolves every pending clip. Completion on main.
    func stopResearch(reason: String, endSession: Bool, completion: ((URL?) -> Void)? = nil) {
        frameQueue.async {
            guard let r = self.recorder else { DispatchQueue.main.async { completion?(nil) }; return }
            let dir = r.sessionDir
            r.stop(reason: reason, endSession: endSession) { completion?(dir) }
            if endSession { self.recorder = nil }
        }
    }

    func resumeResearch() {
        frameQueue.async { self.recorder?.resume() }
    }

    /// "Save recent attempt": keeps the retained history up to now, independent of the detector.
    func saveRecent() {
        frameQueue.async { self.recorder?.manualSave(now: self.lastFrameTime, intendedBlock: self.intendedBlock) }
    }

    func setIntendedBlock(_ name: String?) {
        frameQueue.async { self.intendedBlock = name }
    }

    // MARK: - Capture modes (PV-035)

    /// Modes the active camera actually offers, from its formats (never from the phone model).
    func captureModeOptions(_ completion: @escaping ([CaptureModeOption]) -> Void) {
        sessionQueue.async {
            let formats = (self.device?.formats ?? []).enumerated().map { i, f -> FormatDescriptor in
                let dims = CMVideoFormatDescriptionGetDimensions(f.formatDescription)
                let sub = CMFormatDescriptionGetMediaSubType(f.formatDescription)
                let maxFPS = f.videoSupportedFrameRateRanges.map(\.maxFrameRate).max() ?? 0
                let analysable = sub == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange ||
                    sub == kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
                let ranges = f.videoSupportedFrameRateRanges.map {
                    FrameRateRange(minFPS: $0.minFrameRate, maxFPS: $0.maxFrameRate)
                }
                return FormatDescriptor(index: i, width: Int(dims.width), height: Int(dims.height), maxFPS: maxFPS,
                                        isBinned: f.isVideoBinned, fieldOfView: Double(f.videoFieldOfView),
                                        supportsAnalysisPixelFormat: analysable, frameRateRanges: ranges)
            }
            let options = CaptureModeCatalog.options(from: formats)
            DispatchQueue.main.async { completion(options) }
        }
    }

    /// Switches format only when explicitly selected. Recording rotates to a new segment; the mat is relearned.
    /// Completion (main queue): an error message or nil, and the mode now running if it changed
    /// (the selected one, or the known-working mode after a fallback).
    func applyCaptureMode(_ option: CaptureModeOption, completion: @escaping (String?, CaptureMode?) -> Void) {
        guard let idx = option.formatIndex else { completion(option.unsupportedReason ?? "unsupported", nil); return }
        sessionQueue.async {
            guard let d = self.device, idx < d.formats.count else {
                DispatchQueue.main.async { completion("camera not ready", nil) }
                return
            }
            let format = d.formats[idx]
            let fps = option.mode.fps
            // The rate must sit inside one of the format's reported ranges, not just under its maximum.
            guard format.videoSupportedFrameRateRanges.contains(where: {
                FrameRateRange(minFPS: $0.minFrameRate, maxFPS: $0.maxFrameRate).contains(fps)
            }) else {
                DispatchQueue.main.async { completion("format does not offer \(Int(fps)) fps", nil) }
                return
            }
            let duration = CMTime(value: 1, timescale: CMTimeScale(fps.rounded()))
            self.session.beginConfiguration()
            do {
                self.session.sessionPreset = .inputPriority
                try d.lockForConfiguration()
                d.activeFormat = format
                d.activeVideoMinFrameDuration = duration
                d.activeVideoMaxFrameDuration = duration
                d.unlockForConfiguration()
                self.session.commitConfiguration()
            } catch {
                self.session.commitConfiguration()
                let reason = self.fallbackToKnownWorking(after: error.localizedDescription)
                DispatchQueue.main.async { completion(reason, .knownWorking) }
                return
            }
            // Read back what the device actually runs; anything else falls back to the known-working mode.
            let dims = CMVideoFormatDescriptionGetDimensions(d.activeFormat.formatDescription)
            if let mismatch = CaptureModeCatalog.verify(requested: option.mode, activeWidth: Int(dims.width),
                                                        activeHeight: Int(dims.height),
                                                        activeFrameSeconds: d.activeVideoMinFrameDuration.seconds) {
                let reason = self.fallbackToKnownWorking(after: mismatch)
                DispatchQueue.main.async { completion(reason, .knownWorking) }
                return
            }
            self.setFormatText(Self.describe(d))
            self.frameQueue.async {
                self.requestedMode = option.mode
                self.deliveredMeter = RateMeter(window: 1.0)
                self.analyzedMeter = RateMeter(window: 1.0)
                self.analysisStride = 1
                self.avgProcessSeconds = 0
                self.resetPerformanceWindows()
                self.detector.requestRelearn()
                if let r = self.recorder {
                    // New dimensions/cadence: close this research run's segments and start fresh ones.
                    let id = r.sessionDir.lastPathComponent
                    let cfg = r.model.config
                    r.stop(reason: "capture mode changed", endSession: false)
                    let fresh = ResearchRecorder(sessionID: id, config: cfg, frameQueue: self.frameQueue)
                    fresh.expectedFPS = option.mode.fps
                    fresh.onStatus = { [weak self] s in self?.onResearch?(s) }
                    self.recorder = fresh
                }
                DispatchQueue.main.async { completion(nil, option.mode) }
            }
        }
    }

    /// Safe fallback (PV-501): back to the v0.2 preset (1080p at the device default, 30 fps), relearn.
    /// Runs on the session queue. Returns the message for the user.
    private func fallbackToKnownWorking(after reason: String) -> String {
        session.beginConfiguration()
        session.sessionPreset = .hd1920x1080
        session.commitConfiguration()
        if let d = device { setFormatText(Self.describe(d)) }
        frameQueue.async {
            self.requestedMode = .knownWorking
            self.analysisStride = 1
            self.avgProcessSeconds = 0
            self.resetPerformanceWindows()
            self.deliveredMeter = RateMeter(window: 1.0)
            self.analyzedMeter = RateMeter(window: 1.0)
            self.detector.requestRelearn()
        }
        return "\(reason); using \(CaptureMode.knownWorking.label)"
    }

    /// Actual camera settings for the export manifest.
    func cameraDescription(deliveredFPS: Double?, _ completion: @escaping (CameraDescription) -> Void) {
        sessionQueue.async {
            let mode = self.requestedMode
            var desc = CameraDescription(requestedMode: mode.id, width: mode.width, height: mode.height,
                                         requestedFPS: mode.fps, deliveredFPS: deliveredFPS)
            if let d = self.device {
                let dims = CMVideoFormatDescriptionGetDimensions(d.activeFormat.formatDescription)
                desc.width = Int(dims.width)
                desc.height = Int(dims.height)
                desc.lens = "back \(d.deviceType.rawValue)"
                desc.zoomFactor = Double(d.videoZoomFactor)
                desc.exposureSeconds = d.exposureDuration.seconds
                desc.iso = Double(d.iso)
                desc.lensPosition = Double(d.lensPosition)
                desc.exposureLocked = d.exposureMode == .locked || d.exposureMode == .custom
            }
            let codec = self.recorderCodec
            desc.codec = codec
            DispatchQueue.main.async { completion(desc) }
        }
    }

    private var recorderCodec: String { frameQueue.sync { recorder?.codec ?? "h264" } }

    // MARK: - Exposure (PV-503)

    private func perform(_ action: ExposureSettler.Action, at t: Double) {
        switch action {
        case .unlockAuto: unlockCamera()
        case .applyFinalExposure: applyFinalExposure(exposureSetting, at: t)
        case .ready(let at): detector.cameraReady(at: at)
        }
    }

    /// Continuous auto exposure, white balance and focus while settling.
    private func unlockCamera() {
        sessionQueue.async {
            guard let d = self.device else { return }
            do {
                try d.lockForConfiguration()
                if d.isExposureModeSupported(.continuousAutoExposure) { d.exposureMode = .continuousAutoExposure }
                if d.isWhiteBalanceModeSupported(.continuousAutoWhiteBalance) {
                    d.whiteBalanceMode = .continuousAutoWhiteBalance
                }
                if d.isFocusModeSupported(.continuousAutoFocus) { d.focusMode = .continuousAutoFocus }
                d.unlockForConfiguration()
            } catch {
                // Leave the camera as it is; detection still works, just less steadily.
            }
        }
    }

    /// Reads where auto exposure settled, plans the final exposure within the format's limits and the
    /// frame interval (ISO compensates a shorter shutter), applies it and locks white balance and focus,
    /// so brightness doesn't drift when a ball, putter or golfer moves through the frame. Auto keeps
    /// auto's own values, frozen. The device's sync time tells the settler which frames carry it.
    private func applyFinalExposure(_ setting: ExposureSetting, at t: Double) {
        sessionQueue.async {
            guard let d = self.device else {
                self.frameQueue.async { self.settler.applied(syncTime: nil, now: self.lastFrameTime) }
                return
            }
            let f = d.activeFormat
            let limits = ExposureLimits(minSeconds: f.minExposureDuration.seconds, maxSeconds: f.maxExposureDuration.seconds,
                                        minISO: Double(f.minISO), maxISO: Double(f.maxISO))
            let frameSeconds = d.activeVideoMinFrameDuration.seconds
            let plan = ExposurePlanner.plan(setting: setting, autoSeconds: d.exposureDuration.seconds,
                                            autoISO: Double(d.iso), limits: limits,
                                            frameSeconds: frameSeconds.isFinite ? frameSeconds : 0)
            do {
                try d.lockForConfiguration()
                var confirmed = false
                if d.isExposureModeSupported(.custom) {
                    let duration = CMTime(seconds: plan.seconds, preferredTimescale: 1_000_000_000)
                    d.setExposureModeCustom(duration: duration, iso: Float(plan.iso)) { sync in
                        let syncSeconds = sync.isValid ? sync.seconds : nil
                        self.frameQueue.async { self.settler.applied(syncTime: syncSeconds, now: self.lastFrameTime) }
                    }
                    confirmed = true
                } else if d.isExposureModeSupported(.locked) {
                    d.exposureMode = .locked
                }
                if d.isWhiteBalanceModeSupported(.locked) { d.whiteBalanceMode = .locked }
                if d.isFocusModeSupported(.locked) { d.focusMode = .locked }
                d.unlockForConfiguration()
                self.frameQueue.async {
                    self.exposurePlan = plan
                    if !confirmed { self.settler.applied(syncTime: nil, now: self.lastFrameTime) }
                }
            } catch {
                self.frameQueue.async {
                    self.exposurePlan = nil
                    self.settler.applied(syncTime: nil, now: self.lastFrameTime)
                }
            }
        }
    }

    // MARK: - Frames

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer,
                       from connection: AVCaptureConnection) {
        let callbackStarted = CACurrentMediaTime()
        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        let t = pts.seconds
        // Capture-to-callback delay (frame PTS is on the host clock); ignored if implausible.
        let latency = callbackStarted - t
        if latency >= 0, latency < 1 { latencyWindow.record(latency) }

        // 1. Research recording first: the full, clean frame at source cadence, before any analysis.
        let recStarted = CACurrentMediaTime()
        let recorded = recorder?.appendVideo(sampleBuffer)
        var recorderSeconds = CACurrentMediaTime() - recStarted

        // 2. Analysis, every frame unless detection cannot keep up (then every Nth, logged).
        // PV-503: time-based exposure settling (reads the device only while auto is settling).
        if let action = settler.frame(at: t, autoAdjusting: settler.isAutoSettling && (device?.isAdjustingExposure ?? false)) {
            perform(action, at: t)
        }

        frameCounter += 1
        deliveredMeter.record(t)
        let analyze = frameCounter % analysisStride == 0
        if analyze { analyzedMeter.record(t) }
        var candidateCount = 0
        var analysisSeconds = 0.0
        if analyze {
            let started = CACurrentMediaTime()
            CVPixelBufferLockBaseAddress(pixelBuffer, .readOnly)
            guard let base = CVPixelBufferGetBaseAddressOfPlane(pixelBuffer, 0) else {
                CVPixelBufferUnlockBaseAddress(pixelBuffer, .readOnly)
                return
            }
            let width = CVPixelBufferGetWidthOfPlane(pixelBuffer, 0)
            let height = CVPixelBufferGetHeightOfPlane(pixelBuffer, 0)
            let bytesPerRow = CVPixelBufferGetBytesPerRowOfPlane(pixelBuffer, 0)
            let luma = UnsafePointer(base.assumingMemoryBound(to: UInt8.self))
            bufferSize = Vec2(Double(width), Double(height))

            let cs = engine.classifier.state
            let baselineOK = cs == .search || cs == .settling || cs == .paused
            let frame = detector.process(luma: luma, width: width, height: height, bytesPerRow: bytesPerRow,
                                         square: zone, time: t,
                                         secondsSinceBigMotion: motion.secondsSinceBigMotion(),
                                         allowBaselineUpdate: baselineOK)

            if snapshotRequested {
                snapshotRequested = false
                saveSnapshot(luma: luma, width: width, height: height, bytesPerRow: bytesPerRow)
            }
            CVPixelBufferUnlockBaseAddress(pixelBuffer, .readOnly)

            if frame.cameraLock == false {
                // Learning (re)started: settle exposure first; the detector waits for .ready.
                exposurePlan = nil
                perform(settler.begin(at: t), at: t)
            }

            let squarePx = Rect(x: Double(zone.minX) * Double(width), y: Double(zone.minY) * Double(height),
                                width: Double(zone.width) * Double(width), height: Double(zone.height) * Double(height))
            let obs = FrameObservation(time: t, status: frame.status, candidates: frame.candidates, square: squarePx)
            candidateCount = frame.candidates.count
            let out = engine.process(obs)
            handle(out)

            analysisSeconds = CACurrentMediaTime() - started
            analysisWindow.record(analysisSeconds)
            avgProcessSeconds = analysisWindow.mean
        }

        // 3. Frame mapping for the clip (what was written + what was seen on it).
        if let r = recorder, let at = recorded {
            let mapStarted = CACurrentMediaTime()
            r.frameRecorded(at, pts: pts, analyzed: analyze, ball: analyze ? (engine.classifier.currentBall ?? engine.classifier.followBall) : nil,
                            candidates: candidateCount)
            recorderSeconds += CACurrentMediaTime() - mapStarted
        }
        if recorder != nil {
            recorderWindow.record(recorderSeconds)
            avgRecorderSeconds = recorderWindow.mean
        } else if recorderWindow.count > 0 {
            recorderWindow.reset()
            avgRecorderSeconds = 0
        }

        updateFPS(t)
        if t - lastStatsTime > 0.1 {
            lastStatsTime = t
            let c = engine.classifier
            var stats = DetectorStats(phase: detector.phase, classifierState: c.state,
                                      legacyState: engine.legacy.state.rawValue, mode: engine.mode, fps: fps,
                                      background: detector.background, threshold: detector.threshold,
                                      brightRegions: detector.brightRegions, candidateCount: candidateCount,
                                      sceneChange: detector.sceneChange, lastTrajectory: lastTrajectoryText,
                                      ball: c.currentBall, address: c.address, track: c.track.map(\.center),
                                      bufferSize: bufferSize, paused: paused)
            stats.analysisStride = analysisStride
            stats.processMs = avgProcessSeconds * 1000
            stats.cameraDrops = cameraDrops
            stats.requestedFPS = requestedMode.fps
            stats.fps = deliveredMeter.rate(at: t)
            stats.analyzedFPS = analyzedMeter.rate(at: t)
            stats.activeFormat = activeFormatText
            var diag = CameraDiagnostics()
            diag.rates = FrameRates(requested: requestedMode.fps, delivered: stats.fps, analyzed: stats.analyzedFPS)
            diag.stride = analysisStride
            diag.analysisMs = avgProcessSeconds * 1000
            diag.recording = recorder != nil
            diag.recorderMs = avgRecorderSeconds * 1000
            diag.cameraDrops = cameraDrops
            if let d = device {
                // Read-only KVO properties; safe to sample from this queue.
                diag.exposureSeconds = d.exposureDuration.seconds
                diag.iso = Double(d.iso)
            }
            diag.thermal = Self.thermalLevel(ProcessInfo.processInfo.thermalState)
            diag.format = activeFormatText
            diag.exposureSetting = exposureSetting
            diag.exposurePlan = exposurePlan
            diag.exposureTimedOut = settler.timedOut
            if detector.phase == .learning {
                diag.settling = settler.isReady ? "learning mat" : "settling exposure"
            }
            var timing = CallbackTiming()
            timing.totalMs = callbackWindow.mean * 1000
            timing.totalMaxMs = callbackWindow.max * 1000
            timing.analysisMs = analysisWindow.mean * 1000
            timing.recorderMs = recorderWindow.mean * 1000
            timing.overheadMs = overheadWindow.mean * 1000
            timing.latencyMs = latencyWindow.count > 0 ? latencyWindow.mean * 1000 : nil
            if stats.fps > 0 { timing.load = callbackWindow.mean * stats.fps }
            diag.timing = timing
            diag.drops = drops
            stats.diagnostics = diag
            stats.follow = c.followTrack.map(\.center)
            stats.followAttemptID = c.followAttemptID
            stats.time = t
            deliverStats(stats)
        }
        if t - lastResearchTick > 0.5 {
            lastResearchTick = t
            recorder?.tick()
        }

        // PV-504: whole callback (recording, analysis, bookkeeping, stats) per delivered frame.
        let total = CACurrentMediaTime() - callbackStarted
        callbackWindow.record(total)
        overheadWindow.record(max(0, total - analysisSeconds))
        // Stride from the delivered interval, about twice a second of capture time.
        if t - lastStrideUpdate >= 0.5 {
            lastStrideUpdate = t
            let rate = deliveredMeter.rate(at: t)
            let interval = rate > 1 ? 1 / rate : (requestedMode.fps > 0 ? 1 / requestedMode.fps : 0)
            if analysisWindow.count >= 10 {
                analysisStride = StridePolicy.next(current: analysisStride, analysisSeconds: analysisWindow.mean,
                                                   overheadSeconds: overheadWindow.mean, frameInterval: interval)
            }
        }
    }

    /// Hands stats to the main queue without letting deliveries pile up behind a busy main thread.
    private func deliverStats(_ stats: DetectorStats) {
        statsLock.lock()
        pendingStats = stats
        let schedule = !statsScheduled
        statsScheduled = true
        statsLock.unlock()
        guard schedule else { return }
        DispatchQueue.main.async {
            self.statsLock.lock()
            let latest = self.pendingStats
            self.pendingStats = nil
            self.statsScheduled = false
            self.statsLock.unlock()
            if let latest { self.onStats?(latest) }
        }
    }

    /// Clears the performance windows after a mode change (old timings don't apply).
    private func resetPerformanceWindows() {
        callbackWindow.reset()
        analysisWindow.reset()
        overheadWindow.reset()
        recorderWindow.reset()
        latencyWindow.reset()
        lastStrideUpdate = 0
    }

    func captureOutput(_ output: AVCaptureOutput, didDrop sampleBuffer: CMSampleBuffer,
                       from connection: AVCaptureConnection) {
        cameraDrops += 1
        drops.add(Self.dropReason(sampleBuffer))
        recorder?.cameraDroppedFrame()
    }

    static func dropReason(_ sampleBuffer: CMSampleBuffer) -> DropReason {
        guard let r = CMGetAttachment(sampleBuffer, key: kCMSampleBufferAttachmentKey_DroppedFrameReason,
                                      attachmentModeOut: nil) as? String else { return .unknown }
        let late = kCMSampleBufferDroppedFrameReason_FrameWasLate as String
        let outOfBuffers = kCMSampleBufferDroppedFrameReason_OutOfBuffers as String
        let discontinuity = kCMSampleBufferDroppedFrameReason_Discontinuity as String
        if r == late { return .late }
        if r == outOfBuffers { return .outOfBuffers }
        if r == discontinuity { return .discontinuity }
        return .unknown
    }

    private func handle(_ out: CountingEngine.Output) {
        for e in out.events {
            switch e {
            case .ready(let a):
                detector.setExpectedBallDiameter(a.diameter)
            case .attemptStarted(let id, let t):
                recorder?.attemptStarted(id: id, firstMotionTime: t)
            case .attemptClosed(let a):
                // Clip bookkeeping only; the count is applied on main from the same output.
                recorder?.attemptClosed(a, intendedBlock: intendedBlock)
            case .followThroughEnded:
                break   // display and logging only (main queue)
            }
        }
        guard !out.events.isEmpty || out.legacyPutt || out.legacyReady else { return }
        let d = FrameDecisions(output: out, trajectorySeen: trajectorySeen)
        DispatchQueue.main.async { self.onDecisions?(d) }
    }

    static func thermalLevel(_ s: ProcessInfo.ThermalState) -> ThermalLevel {
        switch s {
        case .nominal: return .nominal
        case .fair: return .fair
        case .serious: return .serious
        case .critical: return .critical
        @unknown default: return .unknown
        }
    }

    private func updateFPS(_ t: Double) {
        if lastFrameTime > 0 {
            let dt = t - lastFrameTime
            if dt > 0 { fps = fps == 0 ? 1 / dt : fps * 0.9 + (1 / dt) * 0.1 }
        }
        lastFrameTime = t
    }

    // MARK: - Snapshot

    private func saveSnapshot(luma: UnsafePointer<UInt8>, width: Int, height: Int, bytesPerRow: Int) {
        let fw = 640
        let fh = max(1, fw * height / max(1, width))
        var frame = [UInt8](repeating: 0, count: fw * fh)
        var src = vImage_Buffer(data: UnsafeMutableRawPointer(mutating: luma),
                                height: vImagePixelCount(height), width: vImagePixelCount(width),
                                rowBytes: bytesPerRow)
        frame.withUnsafeMutableBytes { raw in
            var dst = vImage_Buffer(data: raw.baseAddress, height: vImagePixelCount(fh),
                                    width: vImagePixelCount(fw), rowBytes: fw)
            _ = vImageScale_Planar8(&src, &dst, nil, vImage_Flags(kvImageNoFlags))
        }
        drawRect(zone, into: &frame, width: fw, height: fh, value: 255)
        drawRect(detector.roi, into: &frame, width: fw, height: fh, value: 160)
        let ball = engine.classifier.currentBall
        if let b = ball {
            let r = CGRect(x: (b.center.x - b.diameter / 2) / Double(width), y: (b.center.y - b.diameter / 2) / Double(height),
                           width: b.diameter / Double(width), height: b.diameter / Double(height))
            drawRect(r, into: &frame, width: fw, height: fh, value: 0)
        }

        let debug = detector.debugImages()
        var info: [String: Any] = [
            "state": engine.classifier.state.rawValue,
            "detectorPhase": detector.phase.rawValue,
            "countingMode": engine.mode.rawValue,
            "frameSize": [width, height],
            "box": rectDict(zone),
            "roi": rectDict(detector.roi),
            "background": detector.background,
            "threshold": detector.threshold,
            "brightnessDelta": detector.brightnessDelta,
            "brightRegions": detector.brightRegions,
            "sceneChange": detector.sceneChange,
            "fps": fps,
            "lastTrajectory": lastTrajectoryText
        ]
        if let b = ball {
            info["ball"] = ["centerPx": [b.center.x, b.center.y], "diameterPx": b.diameter, "fill": b.fill, "aspect": b.aspect]
        }
        if let d = device {
            info["exposureSeconds"] = d.exposureDuration.seconds
            info["iso"] = Double(d.iso)
            info["lensPosition"] = Double(d.lensPosition)
        }
        snapshotQueue.async {
            let name = SnapshotWriter.write(frame: frame, frameWidth: fw, frameHeight: fh,
                                            zone: debug.zone, mask: debug.mask,
                                            gridWidth: debug.width, gridHeight: debug.height, info: info)
            DispatchQueue.main.async { self.onSnapshot?(name) }
        }
    }

    private func rectDict(_ r: CGRect) -> [String: Double] {
        ["x": Double(r.minX), "y": Double(r.minY), "w": Double(r.width), "h": Double(r.height)]
    }

    private func drawRect(_ r: CGRect, into pixels: inout [UInt8], width: Int, height: Int, value: UInt8) {
        let x0 = max(0, min(width - 1, Int(r.minX * CGFloat(width))))
        let x1 = max(0, min(width - 1, Int(r.maxX * CGFloat(width))))
        let y0 = max(0, min(height - 1, Int(r.minY * CGFloat(height))))
        let y1 = max(0, min(height - 1, Int(r.maxY * CGFloat(height))))
        guard x1 > x0, y1 > y0 else { return }
        for x in x0...x1 {
            pixels[y0 * width + x] = value
            pixels[y1 * width + x] = value
        }
        for y in y0...y1 {
            pixels[y * width + x0] = value
            pixels[y * width + x1] = value
        }
    }
}
