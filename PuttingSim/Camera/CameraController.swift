import AVFoundation
import CoreGraphics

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

/// Owns the capture session and feeds every frame's brightness plane to the detector.
/// Phase 1 runs 1080p at the default 30 fps: plenty for counting, and cool-running.
/// 240 fps capture arrives in Phase 2.
final class CameraController: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate {
    let session = AVCaptureSession()

    /// Called on the main queue.
    var onPutt: (() -> Void)?
    var onBallReady: (() -> Void)?
    var onStats: ((DetectorStats) -> Void)?

    private let sessionQueue = DispatchQueue(label: "camera.session")
    private let frameQueue = DispatchQueue(label: "camera.frames", qos: .userInitiated)
    private let detector = BallPresenceDetector()

    // Touched only on frameQueue.
    private var zone = CGRect(x: 0.4, y: 0.4, width: 0.2, height: 0.2)
    private var lastFrameTime: Double = 0
    private var fps: Double = 0
    private var lastStatsTime: Double = 0
    private var configured = false

    func configure() throws {
        guard !configured else { return }
        session.beginConfiguration()
        defer { session.commitConfiguration() }

        session.sessionPreset = .hd1920x1080

        guard let device = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back) else {
            throw CameraError.noCamera
        }
        let input = try AVCaptureDeviceInput(device: device)
        guard session.canAddInput(input) else { throw CameraError.cannotAddInput }
        session.addInput(input)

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
    }

    /// Normalized rect in the buffer's native (landscape) orientation,
    /// as returned by AVCaptureVideoPreviewLayer.metadataOutputRectConverted(fromLayerRect:).
    func setZone(_ rect: CGRect) {
        frameQueue.async {
            self.zone = rect
            self.detector.resetBaseline()
        }
    }

    func relearnMat() {
        frameQueue.async { self.detector.resetBaseline() }
    }

    func setSensitivity(_ threshold: Double) {
        frameQueue.async { self.detector.presentThreshold = threshold }
    }

    // MARK: - Frames

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer,
                       from connection: AVCaptureConnection) {
        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        let t = CMSampleBufferGetPresentationTimeStamp(sampleBuffer).seconds

        CVPixelBufferLockBaseAddress(pixelBuffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddressOfPlane(pixelBuffer, 0) else { return }

        let width = CVPixelBufferGetWidthOfPlane(pixelBuffer, 0)
        let height = CVPixelBufferGetHeightOfPlane(pixelBuffer, 0)
        let bytesPerRow = CVPixelBufferGetBytesPerRowOfPlane(pixelBuffer, 0)
        let luma = UnsafePointer(base.assumingMemoryBound(to: UInt8.self))

        let event = detector.process(luma: luma, width: width, height: height,
                                     bytesPerRow: bytesPerRow, zone: zone, time: t)

        if lastFrameTime > 0 {
            let dt = t - lastFrameTime
            if dt > 0 { fps = fps == 0 ? 1 / dt : fps * 0.9 + (1 / dt) * 0.1 }
        }
        lastFrameTime = t

        switch event {
        case .putt: DispatchQueue.main.async { self.onPutt?() }
        case .ballReady: DispatchQueue.main.async { self.onBallReady?() }
        case .none: break
        }

        if t - lastStatsTime > 0.1 {
            lastStatsTime = t
            let stats = DetectorStats(state: detector.displayState,
                                      changedFraction: detector.changedFraction,
                                      fps: fps)
            DispatchQueue.main.async { self.onStats?(stats) }
        }
    }
}
