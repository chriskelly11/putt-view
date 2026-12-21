import Accelerate
import AVFoundation
import CoreGraphics
import PuttCore
import Vision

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
    var bufferSize = Vec2(0, 0)
    var paused = false
}

/// What one frame decided, delivered on the main queue only when something happened.
struct FrameDecisions {
    var output: CountingEngine.Output
    /// Vision's trajectory detector also saw the ball leave (logged only; never decides the count).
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
    private var trajectoryRequest: VNDetectTrajectoriesRequest?
    private var trajectorySeen = false
    private var lastTrajectoryText = "–"
    private var bufferSize = Vec2(0, 0)
    private var paused = false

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

    /// Locks exposure, white balance and focus once the mat is learned, so brightness
    /// doesn't drift when a ball, putter or golfer moves through the frame.
    private func setCameraLocked(_ locked: Bool) {
        sessionQueue.async {
            guard let d = self.device else { return }
            do {
                try d.lockForConfiguration()
                if locked {
                    if d.isExposureModeSupported(.locked) { d.exposureMode = .locked }
                    if d.isWhiteBalanceModeSupported(.locked) { d.whiteBalanceMode = .locked }
                    if d.isFocusModeSupported(.locked) { d.focusMode = .locked }
                } else {
                    if d.isExposureModeSupported(.continuousAutoExposure) { d.exposureMode = .continuousAutoExposure }
                    if d.isWhiteBalanceModeSupported(.continuousAutoWhiteBalance) {
                        d.whiteBalanceMode = .continuousAutoWhiteBalance
                    }
                    if d.isFocusModeSupported(.continuousAutoFocus) { d.focusMode = .continuousAutoFocus }
                }
                d.unlockForConfiguration()
            } catch {
                // Leave the camera as it is; detection still works, just less steadily.
            }
        }
    }

    // MARK: - Frames

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer,
                       from connection: AVCaptureConnection) {
        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        let t = CMSampleBufferGetPresentationTimeStamp(sampleBuffer).seconds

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

        if let lock = frame.cameraLock {
            if !lock { trajectoryRequest = nil }
            setCameraLocked(lock)
        }

        let squarePx = Rect(x: Double(zone.minX) * Double(width), y: Double(zone.minY) * Double(height),
                            width: Double(zone.width) * Double(width), height: Double(zone.height) * Double(height))
        let obs = FrameObservation(time: t, status: frame.status, candidates: frame.candidates, square: squarePx)
        let out = engine.process(obs)
        handle(out)

        // Vision's trajectory detector needs consecutive frames, so run it the whole time a ball
        // is armed or tracked. Its result is logged next to each attempt, never used to count.
        let s = engine.classifier.state
        if s == .armed || s == .candidate, let request = trajectoryRequest {
            let handler = VNImageRequestHandler(cvPixelBuffer: pixelBuffer, orientation: .up, options: [:])
            try? handler.perform([request])
        }

        updateFPS(t)
        if t - lastStatsTime > 0.1 {
            lastStatsTime = t
            let c = engine.classifier
            let stats = DetectorStats(phase: detector.phase, classifierState: c.state,
                                      legacyState: engine.legacy.state.rawValue, mode: engine.mode, fps: fps,
                                      background: detector.background, threshold: detector.threshold,
                                      brightRegions: detector.brightRegions, candidateCount: frame.candidates.count,
                                      sceneChange: detector.sceneChange, lastTrajectory: lastTrajectoryText,
                                      ball: c.currentBall, address: c.address, track: c.track.map(\.center),
                                      bufferSize: bufferSize, paused: paused)
            DispatchQueue.main.async { self.onStats?(stats) }
        }
    }

    private func handle(_ out: CountingEngine.Output) {
        for e in out.events {
            switch e {
            case .ready(let a):
                detector.setExpectedBallDiameter(a.diameter)
                trajectorySeen = false
                trajectoryRequest = makeTrajectoryRequest(diameterPx: a.diameter)
            case .attemptClosed(let a) where a.outcome == .confirmed:
                lastTrajectoryText = trajectorySeen ? "seen" : "not seen"
                trajectoryRequest = nil
            default:
                break
            }
        }
        if out.legacyReady, engine.mode == .legacy, trajectoryRequest == nil {
            trajectorySeen = false
            trajectoryRequest = makeTrajectoryRequest(diameterPx: nil)
        }
        guard !out.events.isEmpty || out.legacyPutt || out.legacyReady else { return }
        let d = FrameDecisions(output: out, trajectorySeen: trajectorySeen)
        DispatchQueue.main.async { self.onDecisions?(d) }
    }

    private func updateFPS(_ t: Double) {
        if lastFrameTime > 0 {
            let dt = t - lastFrameTime
            if dt > 0 { fps = fps == 0 ? 1 / dt : fps * 0.9 + (1 / dt) * 0.1 }
        }
        lastFrameTime = t
    }

    // MARK: - Vision trajectory check

    private func makeTrajectoryRequest(diameterPx: Double?) -> VNDetectTrajectoriesRequest {
        let request = VNDetectTrajectoriesRequest(frameAnalysisSpacing: .zero, trajectoryLength: 6) { [weak self] req, _ in
            self?.handleTrajectories(req)
        }
        if let d = diameterPx, bufferSize.x > 0 {
            let radius = Float(d / 2 / bufferSize.x)
            request.objectMinimumNormalizedRadius = max(0.002, radius * 0.5)
            request.objectMaximumNormalizedRadius = min(0.5, radius * 2.0)
        }
        return request
    }

    /// Called synchronously during perform, on frameQueue.
    private func handleTrajectories(_ request: VNRequest) {
        guard let observations = request.results as? [VNTrajectoryObservation] else { return }
        let box = zone
        let near = box.insetBy(dx: -box.width * 0.5, dy: -box.height * 0.5)
        for o in observations where o.confidence > 0.5 {
            guard let first = o.detectedPoints.first, let last = o.detectedPoints.last else { continue }
            // Vision points: normalized, origin bottom-left. Box: origin top-left.
            let start = CGPoint(x: first.location.x, y: 1 - first.location.y)
            let end = CGPoint(x: last.location.x, y: 1 - last.location.y)
            if near.contains(start), !box.contains(end) { trajectorySeen = true }
        }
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
