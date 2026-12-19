import CoreMotion
import Foundation

/// Uses the phone's motion sensors (CoreMotion) to tell when the phone itself is being
/// picked up or moved, so camera movement is never mistaken for a putt.
/// Thresholds are set high enough that footsteps or a putt stroke near the stand don't trip it.
final class MotionMonitor {
    private let manager = CMMotionManager()
    private let queue = OperationQueue()
    private let lock = NSLock()
    private var lastBigMovement: TimeInterval = 0

    /// rad/s of rotation and g of acceleration that count as "the phone is being moved".
    var rotationThreshold = 0.35
    var accelerationThreshold = 0.12

    func start() {
        guard manager.isDeviceMotionAvailable, !manager.isDeviceMotionActive else { return }
        queue.maxConcurrentOperationCount = 1
        manager.deviceMotionUpdateInterval = 1.0 / 30.0
        manager.startDeviceMotionUpdates(to: queue) { [weak self] motion, _ in
            guard let self, let motion else { return }
            let r = motion.rotationRate
            let a = motion.userAcceleration
            let rotation = (r.x * r.x + r.y * r.y + r.z * r.z).squareRoot()
            let acceleration = (a.x * a.x + a.y * a.y + a.z * a.z).squareRoot()
            if rotation > self.rotationThreshold || acceleration > self.accelerationThreshold {
                self.lock.lock()
                self.lastBigMovement = ProcessInfo.processInfo.systemUptime
                self.lock.unlock()
            }
        }
    }

    func stop() { manager.stopDeviceMotionUpdates() }

    func secondsSinceBigMotion() -> TimeInterval {
        lock.lock()
        defer { lock.unlock() }
        return ProcessInfo.processInfo.systemUptime - lastBigMovement
    }
}
