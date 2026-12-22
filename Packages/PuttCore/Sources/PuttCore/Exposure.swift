import Foundation

// MARK: - PV-503: exposure management (pure planning and timing; the app talks to AVFoundation)

/// Exposure choice in Setup. Auto keeps the camera's own exposure (locked once settled);
/// the others cap motion blur with a fixed shutter time and raise ISO to keep brightness.
public enum ExposureSetting: String, Codable, CaseIterable, Sendable {
    case auto
    case s500 = "1/500"
    case s1000 = "1/1000"
    case s2000 = "1/2000"

    /// Requested shutter time, seconds; nil for Auto.
    public var targetSeconds: Double? {
        switch self {
        case .auto: return nil
        case .s500: return 1.0 / 500
        case .s1000: return 1.0 / 1000
        case .s2000: return 1.0 / 2000
        }
    }

    public var label: String { self == .auto ? "Auto" : rawValue }
}

/// Hardware limits of the active format (AVCaptureDevice.Format min/max exposure and ISO).
public struct ExposureLimits: Equatable, Sendable {
    public var minSeconds: Double
    public var maxSeconds: Double
    public var minISO: Double
    public var maxISO: Double

    public init(minSeconds: Double, maxSeconds: Double, minISO: Double, maxISO: Double) {
        self.minSeconds = minSeconds
        self.maxSeconds = maxSeconds
        self.minISO = minISO
        self.maxISO = maxISO
    }
}

/// The exposure to apply, and how well it keeps the brightness auto exposure chose.
public struct ExposurePlan: Equatable, Sendable {
    public var setting: ExposureSetting
    public var seconds: Double
    public var iso: Double
    /// The shutter time asked for (nil for Auto).
    public var targetSeconds: Double?
    /// The shutter time had to change to fit the hardware or the frame interval.
    public var durationClamped: Bool
    /// ISO hit the hardware limit.
    public var isoClamped: Bool
    /// Image brightness relative to what auto exposure chose: (seconds × ISO) / (auto seconds × auto ISO).
    public var brightnessRatio: Double
    /// Brightness fell more than `ExposurePlanner.lowLightRatio` short: add light or use a slower setting.
    public var lowLight: Bool
    /// Auto exposure's choice the plan was made from.
    public var autoSeconds: Double
    public var autoISO: Double

    /// One line for the user, e.g. "1/1000 at ISO 1600" or "1/1000 at ISO 2304 (max): image 45% darker".
    public var summary: String {
        var s = "\(CameraDiagnostics.exposureText(seconds)) at ISO \(Int(iso.rounded()))"
        if isoClamped { s += " (max)" }
        if durationClamped, let t = targetSeconds {
            s += ", asked \(CameraDiagnostics.exposureText(t))"
        }
        if lowLight { s += String(format: ": image %.0f%% darker than auto", (1 - brightnessRatio) * 100) }
        return s
    }
}

public enum ExposurePlanner {
    /// More than about half a stop darker than auto exposure counts as insufficient light.
    public static let lowLightRatio = 0.7

    /// - Parameters:
    ///   - autoSeconds, autoISO: what continuous auto exposure settled on.
    ///   - frameSeconds: the frame interval; a longer exposure would lower the frame rate.
    public static func plan(setting: ExposureSetting, autoSeconds: Double, autoISO: Double,
                            limits: ExposureLimits, frameSeconds: Double) -> ExposurePlan {
        let longest = min(limits.maxSeconds, frameSeconds > 0 ? frameSeconds : limits.maxSeconds)
        func clampSeconds(_ s: Double) -> Double { min(max(s, limits.minSeconds), max(limits.minSeconds, longest)) }
        func clampISO(_ i: Double) -> Double { min(max(i, limits.minISO), limits.maxISO) }
        let safeAutoSeconds = autoSeconds > 0 ? autoSeconds : longest
        let safeAutoISO = autoISO > 0 ? autoISO : limits.minISO
        let autoProduct = safeAutoSeconds * safeAutoISO

        let wanted = setting.targetSeconds ?? safeAutoSeconds
        let seconds = clampSeconds(wanted)
        // Same image brightness: exposure time × ISO constant.
        let neededISO = autoProduct / seconds
        let iso = clampISO(neededISO)
        let ratio = autoProduct > 0 ? (seconds * iso) / autoProduct : 1
        return ExposurePlan(setting: setting, seconds: seconds, iso: iso, targetSeconds: setting.targetSeconds,
                            durationClamped: abs(seconds - wanted) > wanted * 0.01,
                            isoClamped: neededISO > limits.maxISO * 1.0001 || neededISO < limits.minISO * 0.9999,
                            brightnessRatio: ratio, lowLight: ratio < lowLightRatio,
                            autoSeconds: safeAutoSeconds, autoISO: safeAutoISO)
    }
}

/// Time-based exposure settling (seconds of capture time, never frame counts), so 30 and 240 fps
/// behave the same:
/// 1. auto exposure runs for at least `minAutoSettle` and until it stops adjusting (at most `maxAutoSettle`);
/// 2. the final exposure is applied (custom shutter + ISO, or Auto locked where it settled);
/// 3. ready once frames carry it (device sync time) plus `postApplySettle`, or after `applyTimeout`.
/// Background learning starts only after step 3, so the empty-mat image uses the final exposure.
public struct ExposureSettler: Sendable {
    public struct Timing: Equatable, Sendable {
        public var minAutoSettle = 0.5
        public var maxAutoSettle = 2.0
        public var postApplySettle = 0.1
        public var applyTimeout = 1.0
        public init() {}
    }

    public enum Phase: Equatable, Sendable {
        case idle
        case autoSettling(since: Double)
        case applying(since: Double)
        case waitingForSync(syncTime: Double)
        case ready(at: Double)
    }

    public enum Action: Equatable, Sendable {
        /// Put exposure, white balance and focus on continuous auto.
        case unlockAuto
        /// Read auto's result, plan, apply and lock.
        case applyFinalExposure
        /// Frames from this time on carry the final exposure: learning may start.
        case ready(at: Double)
    }

    public let timing: Timing
    public private(set) var phase: Phase = .idle
    /// The apply step timed out without the device confirming; exposure may not be final.
    public private(set) var timedOut = false

    public init(timing: Timing = Timing()) {
        self.timing = timing
    }

    public var isReady: Bool { if case .ready = phase { return true }; return false }
    /// Auto exposure is still settling (the only phase that needs the device's "adjusting" flag).
    public var isAutoSettling: Bool { if case .autoSettling = phase { return true }; return false }
    public var readyAt: Double? { if case .ready(let t) = phase { return t }; return nil }

    /// Start (or restart) settling.
    public mutating func begin(at t: Double) -> Action {
        phase = .autoSettling(since: t)
        timedOut = false
        return .unlockAuto
    }

    /// The device confirmed the final exposure; frames with time ≥ `syncTime` carry it.
    /// Nil sync time (no confirmation available): treated as `now`.
    public mutating func applied(syncTime: Double?, now: Double) {
        guard case .applying = phase else { return }
        phase = .waitingForSync(syncTime: syncTime ?? now)
    }

    /// Call on every frame. Returns at most one action.
    public mutating func frame(at t: Double, autoAdjusting: Bool) -> Action? {
        switch phase {
        case .idle, .ready:
            return nil
        case .autoSettling(let since):
            let elapsed = t - since
            if (elapsed >= timing.minAutoSettle && !autoAdjusting) || elapsed >= timing.maxAutoSettle {
                phase = .applying(since: t)
                return .applyFinalExposure
            }
            return nil
        case .applying(let since):
            if t - since >= timing.applyTimeout {
                timedOut = true
                phase = .ready(at: t)
                return .ready(at: t)
            }
            return nil
        case .waitingForSync(let sync):
            if t >= sync + timing.postApplySettle {
                phase = .ready(at: t)
                return .ready(at: t)
            }
            return nil
        }
    }
}

/// Background (empty-mat) learning window: starts only once the camera is ready and lasts at
/// least `minFrames` frames and `minSeconds` of capture time.
public struct LearningWindow: Sendable {
    public var minFrames = 20
    public var minSeconds = 0.3
    public private(set) var cameraReadyAt: Double?
    public private(set) var firstFrame: Double?
    public private(set) var frames = 0

    public init(minFrames: Int = 20, minSeconds: Double = 0.3) {
        self.minFrames = minFrames
        self.minSeconds = minSeconds
    }

    public mutating func reset() {
        cameraReadyAt = nil
        firstFrame = nil
        frames = 0
    }

    public mutating func cameraReady(at t: Double) { cameraReadyAt = t }

    /// Whether a frame at `t` should be averaged into the empty-mat image (and counts it).
    public mutating func accept(_ t: Double) -> Bool {
        guard let ready = cameraReadyAt, t >= ready else { return false }
        if firstFrame == nil { firstFrame = t }
        frames += 1
        return true
    }

    public func isComplete(at t: Double) -> Bool {
        guard let first = firstFrame else { return false }
        return frames >= minFrames && t - first >= minSeconds
    }
}
