import AVFoundation
import AudioToolbox
import SwiftUI
import UIKit

final class CounterViewModel: ObservableObject {
    /// Start zone in the preview view's coordinates (points).
    @Published var zoneRect: CGRect = .zero
    @Published var stats = DetectorStats()
    @Published var sensitivity: Double = 0.06 {
        didSet { camera.setSensitivity(sensitivity) }
    }
    @Published var cameraError: String?
    @Published var soundOn = true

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

        camera.onPutt = { [weak self] in self?.handlePutt() }
        camera.onBallReady = { [weak self] in self?.handleBallReady() }
        camera.onStats = { [weak self] stats in self?.stats = stats }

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
        let normalized = layer.metadataOutputRectConverted(fromLayerRect: zoneRect)
        camera.setZone(normalized)
    }

    func relearnMat() { camera.relearnMat() }

    func addManual() { store?.addPutt(auto: false) }

    func removeManual() { store?.removePutt() }

    private func handlePutt() {
        store?.addPutt(auto: true)
        successHaptic.notificationOccurred(.success)
        if soundOn { AudioServicesPlaySystemSound(1057) }
    }

    private func handleBallReady() {
        lightHaptic.impactOccurred()
        if soundOn { AudioServicesPlaySystemSound(1104) }
    }
}
