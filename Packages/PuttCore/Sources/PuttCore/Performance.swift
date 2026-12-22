import Foundation

// MARK: - PV-504: processing performance (pure accounting; the app measures)

/// Fixed-size window of recent samples (e.g. per-frame milliseconds). Bounded memory.
public struct PerfWindow: Sendable {
    public let capacity: Int
    private var samples: [Double] = []
    private var next = 0
    private var sum = 0.0

    public init(capacity: Int = 240) {
        self.capacity = Swift.max(1, capacity)
        samples.reserveCapacity(self.capacity)
    }

    public mutating func record(_ v: Double) {
        if samples.count < capacity {
            samples.append(v)
        } else {
            sum -= samples[next]
            samples[next] = v
        }
        sum += v
        next = (next + 1) % capacity
    }

    public mutating func reset() {
        samples.removeAll(keepingCapacity: true)
        next = 0
        sum = 0
    }

    public var count: Int { samples.count }
    public var mean: Double { samples.isEmpty ? 0 : sum / Double(samples.count) }
    public var max: Double { samples.max() ?? 0 }
}

/// How often to run the detector. The frame queue is serial, so over `k` delivered frames the work is
/// one analysis plus `k` × per-frame overhead (recording, bookkeeping, stats). That must fit in
/// `budgetFraction` of the `k` frame intervals:
///
///     k ≥ analysis / (budgetFraction × interval − overhead)
///
/// The stride rises at once when needed and only falls when the smaller stride would fit with margin
/// (`relaxFraction`), so it doesn't flap between values.
public enum StridePolicy {
    public static let budgetFraction = 0.8
    public static let relaxFraction = 0.65
    public static let maxStride = 8

    /// - Parameters:
    ///   - analysisSeconds: mean detector + classifier time per analysed frame.
    ///   - overheadSeconds: mean time per delivered frame outside analysis (recorder included).
    ///   - frameInterval: delivered frame interval, seconds.
    public static func next(current: Int, analysisSeconds: Double, overheadSeconds: Double,
                            frameInterval: Double) -> Int {
        guard frameInterval > 0, analysisSeconds > 0 else { return 1 }
        let budget = budgetFraction * frameInterval - overheadSeconds
        guard budget > 0 else { return maxStride }
        let needed = clamp(Int((analysisSeconds / budget).rounded(.up)))
        if needed >= current { return needed }
        let relaxed = relaxFraction * frameInterval - overheadSeconds
        guard relaxed > 0 else { return current }
        let comfortable = clamp(Int((analysisSeconds / relaxed).rounded(.up)))
        return Swift.max(needed, Swift.min(current, comfortable))
    }

    private static func clamp(_ k: Int) -> Int { Swift.min(maxStride, Swift.max(1, k)) }
}

/// Why AVFoundation dropped a frame (kCMSampleBufferAttachmentKey_DroppedFrameReason).
public enum DropReason: String, Codable, Sendable {
    /// The frame queue was still busy with earlier frames.
    case late
    /// The capture buffer pool was exhausted (frames held too long, e.g. by the encoder).
    case outOfBuffers
    /// A discontinuity in the capture (e.g. configuration change).
    case discontinuity
    case unknown
}

public struct DropCounts: Equatable, Sendable {
    public var late = 0
    public var outOfBuffers = 0
    public var discontinuity = 0
    public var unknown = 0

    public init() {}

    public var total: Int { late + outOfBuffers + discontinuity + unknown }

    public mutating func add(_ r: DropReason) {
        switch r {
        case .late: late += 1
        case .outOfBuffers: outOfBuffers += 1
        case .discontinuity: discontinuity += 1
        case .unknown: unknown += 1
        }
    }

    /// "12 (late 10, out of buffers 2)" or "0".
    public var summary: String {
        guard total > 0 else { return "0" }
        var parts: [String] = []
        if late > 0 { parts.append("late \(late)") }
        if outOfBuffers > 0 { parts.append("out of buffers \(outOfBuffers)") }
        if discontinuity > 0 { parts.append("discontinuity \(discontinuity)") }
        if unknown > 0 { parts.append("other \(unknown)") }
        return "\(total) (\(parts.joined(separator: ", ")))"
    }
}

/// Whole-callback timing for the diagnostics panel, milliseconds (means over the recent window).
public struct CallbackTiming: Equatable, Sendable {
    /// Entire capture callback per delivered frame.
    public var totalMs = 0.0
    public var totalMaxMs = 0.0
    /// Detector + classifier per analysed frame.
    public var analysisMs = 0.0
    /// Research recorder per delivered frame (0 when not recording).
    public var recorderMs = 0.0
    /// Everything else per delivered frame (stats, bookkeeping), recorder included.
    public var overheadMs = 0.0
    /// Capture time to callback start (host clock − frame PTS), when known.
    public var latencyMs: Double?
    /// Share of the frame interval the callback uses on average (1 = fully busy).
    public var load = 0.0

    public init() {}
}
