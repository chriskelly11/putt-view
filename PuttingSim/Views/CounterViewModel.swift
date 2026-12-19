import AVFoundation
import AudioToolbox
import SwiftUI
import UIKit

final class CounterViewModel: ObservableObject {
    /// Start box in the preview view's coordinates (points).
    @Published var zoneRect: CGRect = .zero
    /// Where the detector thinks the ball is, in the same coordinates. Nil when no ball is seen.
    @Published var ballRect: CGRect?
    @Published var stats = DetectorStats()
    @Published var brightnessDelta: Double = 50 {
        didSet { camera.setBrightnessDelta(Int(brightnessDelta)) }
    }
    @Published var cameraError: String?
    @Published var toast: String?
    @Published var soundOn = true
    @Published var trajectoryConfirmed = 0
    @Published var autoCountsThisRun = 0

    let camera = CameraController()
    weak var previewLayer: AVCaptureVideoPreviewLayer?
    weak var store: SessionStore?

    private var started = false
    private let successHaptic = UINotificationFeedbackGenerator()
    private let lightHaptic = UIImpactFeedbackGenerator(style: .light)

    func start(viewSize: CGSize) {
        guard !started else { return }
        started = true

        let side = min(viewSize.width, viewSize.height) * 0.3
        zoneRect = CGRect(x: viewSize.width / 2 - side / 2,
                          y: viewSize.height * 0.42 - side / 2,
                          width: side, height: side)

        camera.onPutt = { [weak self] trajectorySeen in self?.handlePutt(trajectorySeen: trajectorySeen) }
        camera.onBallReady = { [weak self] in self?.handleBallReady() }
        camera.onStats = { [weak self] stats in self?.update(stats) }
        camera.onSnapshot = { [weak self] name in
            self?.showToast(name.map { "Saved snapshot \($0) to Files" } ?? "Snapshot failed")
        }

        UIApplication.shared.isIdleTimerDisabled = true

        AVCaptureDevice.requestAccess(for: .video) { [weak self] granted in
            DispatchQueue.main.async {
                guard let self else { return }
                guard granted else {
                    self.cameraError = "Camera access is off. Turn it on in Settings > Privacy & Security > Camera > Putt Counter."
                    return
                }
                do {
                    try self.camera.configure()
                    self.previewLayer?.session = self.camera.session
                    self.camera.start()
                    // The preview layer can only convert coordinates once frames are flowing.
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { self.pushZone() }
                } catch {
                    self.cameraError = error.localizedDescription
                }
            }
        }
    }

    /// Send the on-screen box to the detector in camera-buffer coordinates.
    func pushZone() {
        guard let layer = previewLayer, zoneRect.width > 0 else { return }
        camera.setZone(layer.metadataOutputRectConverted(fromLayerRect: zoneRect))
    }

    func relearnMat() { camera.relearnMat() }
    func saveSnapshot() { camera.requestSnapshot() }
    func addManual() { store?.addPutt(auto: false) }
    func removeManual() { store?.removePutt() }

    private func update(_ s: DetectorStats) {
        stats = s
        if let b = s.blob, let layer = previewLayer {
            ballRect = layer.layerRectConverted(fromMetadataOutputRect: b.rect)
        } else {
            ballRect = nil
        }
    }

    private func handlePutt(trajectorySeen: Bool) {
        store?.addPutt(auto: true)
        autoCountsThisRun += 1
        if trajectorySeen { trajectoryConfirmed += 1 }
        successHaptic.notificationOccurred(.success)
        if soundOn { AudioServicesPlaySystemSound(1057) }
    }

    private func handleBallReady() {
        lightHaptic.impactOccurred()
        if soundOn { AudioServicesPlaySystemSound(1104) }
    }

    private func showToast(_ text: String) {
        toast = text
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
            if self?.toast == text { self?.toast = nil }
        }
    }
}
