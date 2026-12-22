import Foundation

// MARK: - PV-501: capture mode persistence, verification and rates

/// One frame-rate range a camera format reports (AVFrameRateRange), frames per second.
public struct FrameRateRange: Codable, Equatable, Sendable {
    public var minFPS: Double
    public var maxFPS: Double

    public init(minFPS: Double, maxFPS: Double) {
        self.minFPS = minFPS
        self.maxFPS = maxFPS
    }

    /// Half a frame per second of slack: devices report 239.99 or 240.0004 for 240.
    public func contains(_ fps: Double) -> Bool {
        fps >= minFPS - 0.5 && fps <= maxFPS + 0.5
    }
}

extension FormatDescriptor {
    /// Whether this format can run at exactly `fps`: inside one of its reported ranges, or, when the
    /// ranges are unknown, at or below its maximum.
    public func supports(fps: Double) -> Bool {
        if let ranges = frameRateRanges, !ranges.isEmpty {
            return ranges.contains { $0.contains(fps) }
        }
        return maxFPS + 0.5 >= fps
    }
}

/// The capture configuration the user chose, saved between launches (UserDefaults, JSON).
/// Decoding is tolerant: a missing or unreadable field falls back to its default, so a newer or
/// older app version never loses the rest of the settings.
public struct CaptureSettings: Codable, Equatable, Sendable {
    public static let storageKey = "captureSettings.v1"

    /// `CaptureMode.id` of the chosen mode.
    public var modeID: String
    /// PV-503 exposure choice.
    public var exposure: ExposureSetting

    public init(modeID: String = CaptureMode.knownWorking.id, exposure: ExposureSetting = .auto) {
        self.modeID = modeID
        self.exposure = exposure
    }

    private enum CodingKeys: String, CodingKey { case modeID, exposure }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        modeID = (try? c.decodeIfPresent(String.self, forKey: .modeID)) ?? CaptureMode.knownWorking.id
        exposure = (try? c.decodeIfPresent(ExposureSetting.self, forKey: .exposure)) ?? .auto
    }

    /// Settings from stored data; defaults when there is none or it cannot be read.
    public static func load(_ data: Data?) -> CaptureSettings {
        guard let data, let s = try? JSONDecoder().decode(CaptureSettings.self, from: data) else {
            return CaptureSettings()
        }
        return s
    }

    public func encoded() -> Data? { try? JSONEncoder().encode(self) }
}

/// Which mode to run after restoring the saved choice, and why it differs if it does.
public struct CaptureResolution: Equatable, Sendable {
    public var option: CaptureModeOption
    /// Nil when the saved mode is used as is.
    public var fallbackReason: String?
}

extension CaptureModeCatalog {
    /// The saved mode if this camera supports it; otherwise the known-working mode (or, failing that,
    /// the first supported one), with the reason. Nil only when the camera offers nothing usable.
    public static func resolve(savedModeID: String, options: [CaptureModeOption]) -> CaptureResolution? {
        if let saved = options.first(where: { $0.mode.id == savedModeID }), saved.isSupported {
            return CaptureResolution(option: saved, fallbackReason: nil)
        }
        let why: String
        if let saved = options.first(where: { $0.mode.id == savedModeID }) {
            why = "\(saved.mode.label) unavailable: \(saved.unsupportedReason ?? "not supported")"
        } else {
            why = "saved mode \(savedModeID) is not offered by this camera"
        }
        if let known = options.first(where: { $0.mode == .knownWorking && $0.isSupported }) {
            return CaptureResolution(option: known, fallbackReason: why)
        }
        if let any = options.first(where: \.isSupported) {
            return CaptureResolution(option: any, fallbackReason: why)
        }
        return nil
    }

    /// Compares what the device reports after configuration with what was asked for.
    /// - Parameters:
    ///   - activeFrameSeconds: the device's active minimum frame duration, seconds.
    /// - Returns: nil if they match, else a short reason.
    public static func verify(requested: CaptureMode, activeWidth: Int, activeHeight: Int,
                              activeFrameSeconds: Double) -> String? {
        if activeWidth != requested.width || activeHeight != requested.height {
            return "camera reports \(activeWidth)x\(activeHeight), asked for \(requested.width)x\(requested.height)"
        }
        guard activeFrameSeconds > 0 else { return "camera reports no frame duration" }
        let fps = 1 / activeFrameSeconds
        if abs(fps - requested.fps) > 0.5 {
            return String(format: "camera reports %.1f fps, asked for %.0f", fps, requested.fps)
        }
        return nil
    }
}

/// Events per second over a sliding window of capture time. Bounded: keeps at most `capacity`
/// timestamps, never more than one window's worth.
public struct RateMeter: Sendable {
    public let window: Double
    public let capacity: Int
    private var times: [Double] = []
    private var head = 0

    public init(window: Double = 1.0, capacity: Int = 1024) {
        self.window = window
        self.capacity = max(2, capacity)
        times.reserveCapacity(self.capacity)
    }

    public mutating func record(_ t: Double) {
        times.append(t)
        prune(before: t - window)
    }

    /// Rate over the events inside the window ending at `t` (interval-based: (n − 1) / span).
    public func rate(at t: Double) -> Double {
        let live = times[head...].filter { $0 > t - window && $0 <= t }
        guard live.count >= 2, let first = live.first, let last = live.last, last > first else { return 0 }
        return Double(live.count - 1) / (last - first)
    }

    public var storedCount: Int { times.count - head }

    private mutating func prune(before cutoff: Double) {
        while head < times.count, times[head] <= cutoff { head += 1 }
        let overflow = (times.count - head) - capacity
        if overflow > 0 { head += overflow }
        // Compact occasionally so storage stays bounded.
        if head > capacity {
            times.removeFirst(head)
            head = 0
        }
    }
}

/// Requested (the mode), delivered (frames from the camera) and analyzed (frames the detector ran on).
public struct FrameRates: Equatable, Sendable {
    public var requested: Double
    public var delivered: Double
    public var analyzed: Double

    public init(requested: Double = 0, delivered: Double = 0, analyzed: Double = 0) {
        self.requested = requested
        self.delivered = delivered
        self.analyzed = analyzed
    }

    /// Delivered below 90% of requested once enough frames have arrived to tell.
    public var deliveredShort: Bool { requested > 0 && delivered > 0 && delivered < 0.9 * requested }
    /// Analysis keeps up with every delivered frame (within 10%).
    public var analyzingEveryFrame: Bool { delivered > 0 && analyzed >= 0.9 * delivered }
}
