import Foundation

// MARK: - Capture modes (PV-035)

/// What the app learned about one AVCaptureDevice.Format (filled in by the app).
public struct FormatDescriptor: Codable, Equatable, Sendable {
    /// Index in AVCaptureDevice.formats.
    public var index: Int
    public var width: Int
    public var height: Int
    public var maxFPS: Double
    public var isBinned: Bool
    public var fieldOfView: Double
    /// The format offers the app's analysis pixel format (420 bi-planar full range).
    public var supportsAnalysisPixelFormat: Bool
    /// Every frame-rate range the format reports (videoSupportedFrameRateRanges). Nil = unknown:
    /// only `maxFPS` is checked.
    public var frameRateRanges: [FrameRateRange]?

    public init(index: Int, width: Int, height: Int, maxFPS: Double, isBinned: Bool = false,
                fieldOfView: Double = 0, supportsAnalysisPixelFormat: Bool = true,
                frameRateRanges: [FrameRateRange]? = nil) {
        self.frameRateRanges = frameRateRanges
        self.index = index
        self.width = width
        self.height = height
        self.maxFPS = maxFPS
        self.isBinned = isBinned
        self.fieldOfView = fieldOfView
        self.supportsAnalysisPixelFormat = supportsAnalysisPixelFormat
    }
}

public struct CaptureMode: Codable, Hashable, Sendable {
    public var width: Int
    public var height: Int
    public var fps: Double

    public init(width: Int, height: Int, fps: Double) {
        self.width = width
        self.height = height
        self.fps = fps
    }

    public var id: String { "\(width)x\(height)@\(Int(fps))" }
    public var label: String {
        let res = height >= 2160 ? "4K" : "\(height)p"
        return "\(res) / \(Int(fps)) fps"
    }

    /// The v0.2 mode: known to work on every supported phone.
    public static let knownWorking = CaptureMode(width: 1920, height: 1080, fps: 30)
}

public struct CaptureModeOption: Equatable, Sendable {
    public var mode: CaptureMode
    /// The device format to use, or nil when unsupported.
    public var formatIndex: Int?
    public var unsupportedReason: String?
    public var isSupported: Bool { formatIndex != nil }
}

/// Builds the list of modes to offer from what the device actually reports. Never by model name.
public enum CaptureModeCatalog {
    /// Explored separately, as the sprint asks: 1080p/120, 1080p/240 and 4K/120 included.
    public static let candidates: [CaptureMode] = [
        CaptureMode(width: 1920, height: 1080, fps: 30),
        CaptureMode(width: 1920, height: 1080, fps: 60),
        CaptureMode(width: 1920, height: 1080, fps: 120),
        CaptureMode(width: 1920, height: 1080, fps: 240),
        CaptureMode(width: 3840, height: 2160, fps: 30),
        CaptureMode(width: 3840, height: 2160, fps: 60),
        CaptureMode(width: 3840, height: 2160, fps: 120)
    ]

    public static func options(from formats: [FormatDescriptor]) -> [CaptureModeOption] {
        candidates.map { mode in
            let sameSize = formats.filter { $0.width == mode.width && $0.height == mode.height }
            if sameSize.isEmpty {
                return CaptureModeOption(mode: mode, formatIndex: nil, unsupportedReason: "camera has no \(mode.width)x\(mode.height) format")
            }
            let analysable = sameSize.filter(\.supportsAnalysisPixelFormat)
            if analysable.isEmpty {
                return CaptureModeOption(mode: mode, formatIndex: nil, unsupportedReason: "no format with the analysis pixel format")
            }
            let fast = analysable.filter { $0.supports(fps: mode.fps) }
            guard !fast.isEmpty else {
                let best = analysable.map(\.maxFPS).max() ?? 0
                return CaptureModeOption(mode: mode, formatIndex: nil,
                                         unsupportedReason: String(format: "max %.0f fps at this size", best))
            }
            // Prefer full (unbinned) readout, then the lowest max fps that still satisfies, then widest view.
            let pick = fast.sorted {
                if $0.isBinned != $1.isBinned { return !$0.isBinned }
                if $0.maxFPS != $1.maxFPS { return $0.maxFPS < $1.maxFPS }
                return $0.fieldOfView > $1.fieldOfView
            }.first!
            return CaptureModeOption(mode: mode, formatIndex: pick.index, unsupportedReason: nil)
        }
    }
}

// MARK: - Stand geometry and calibration validity

public enum LengthUnit: String, Codable, CaseIterable, Sendable {
    case inches, centimeters
    public func toCentimeters(_ v: Double) -> Double { self == .inches ? v * 2.54 : v }
    public func fromCentimeters(_ v: Double) -> Double { self == .inches ? v / 2.54 : v }
}

/// Measured setup. Every value is optional: counting and recording work with all of them unknown.
public struct SetupGeometry: Codable, Equatable, Sendable {
    /// Lens height above the mat, centimeters, if measured.
    public var lensHeightCm: Double?
    /// Measured visible mat distance behind and ahead of the ball along the target line, centimeters.
    public var visibleBehindCm: Double?
    public var visibleAheadCm: Double?
    public var displayUnit: LengthUnit
    /// Placement square, normalized buffer coordinates.
    public var squareNormalized: Rect?
    public var targetDirectionBuffer: Vec2?
    public var captureModeID: String
    public var zoomFactor: Double
    /// Signature of the geometry when the measurements above were taken.
    public var calibratedSignature: String?
    /// Framing check by the user (putter head and early roll stay in frame during rehearsal).
    public var framingConfirmed: Bool

    public init(lensHeightCm: Double? = nil, visibleBehindCm: Double? = nil, visibleAheadCm: Double? = nil,
                displayUnit: LengthUnit = .inches, squareNormalized: Rect? = nil, targetDirectionBuffer: Vec2? = nil,
                captureModeID: String = CaptureMode.knownWorking.id, zoomFactor: Double = 1,
                calibratedSignature: String? = nil, framingConfirmed: Bool = false) {
        self.lensHeightCm = lensHeightCm
        self.visibleBehindCm = visibleBehindCm
        self.visibleAheadCm = visibleAheadCm
        self.displayUnit = displayUnit
        self.squareNormalized = squareNormalized
        self.targetDirectionBuffer = targetDirectionBuffer
        self.captureModeID = captureModeID
        self.zoomFactor = zoomFactor
        self.calibratedSignature = calibratedSignature
        self.framingConfirmed = framingConfirmed
    }

    /// Anything that changes what a pixel means. Rounded so drag jitter of a pixel does not matter.
    public var signature: String {
        let sq = squareNormalized.map { String(format: "%.3f,%.3f,%.3f,%.3f", $0.x, $0.y, $0.width, $0.height) } ?? "none"
        let h = lensHeightCm.map { String(format: "%.1f", $0) } ?? "none"
        return "\(captureModeID)|zoom \(String(format: "%.2f", zoomFactor))|square \(sq)|height \(h)"
    }

    /// Calibration inputs are valid only while the geometry is unchanged since they were measured.
    public var calibrationValid: Bool {
        guard let s = calibratedSignature else { return false }
        return s == signature && lensHeightCm != nil
    }

    /// Record that the current measurements match the current geometry.
    public mutating func markCalibrated() { calibratedSignature = signature }

    /// Framing limits are separate from measurement confidence.
    public var framingStatus: String { framingConfirmed ? "confirmed by rehearsal" : "not checked" }
}

// MARK: - Practice plan (PV-034)

public struct PracticeBlock: Codable, Equatable, Sendable {
    /// Intended category ("slow", "medium", "firm"). Intent only, never measured truth.
    public var name: String
    public var target: Int

    public init(name: String, target: Int) {
        self.name = name
        self.target = target
    }
}

public enum PracticeEvent: Equatable, Sendable {
    case blockStarted(PracticeBlock, index: Int)
    case progress(done: Int, of: Int)
    case planComplete
}

/// Guided blocks (10 slow, 10 medium, 10 firm) or free practice.
public struct PracticePlan: Codable, Equatable, Sendable {
    public var blocks: [PracticeBlock]
    public private(set) var index = 0
    public private(set) var doneInBlock = 0
    public private(set) var complete = false

    public static let guided = PracticePlan(blocks: [
        PracticeBlock(name: "slow", target: 10), PracticeBlock(name: "medium", target: 10), PracticeBlock(name: "firm", target: 10)
    ])
    public static let free = PracticePlan(blocks: [])

    public init(blocks: [PracticeBlock]) {
        self.blocks = blocks
    }

    public var isFree: Bool { blocks.isEmpty }
    /// Label stored with each attempt as its intended category.
    public var currentBlockName: String? { isFree || complete ? (isFree ? "free" : nil) : blocks[index].name }

    /// Apply a change in the session count (+1 confirmed or manual add, −1 manual remove).
    public mutating func countChanged(by delta: Int) -> [PracticeEvent] {
        guard !isFree, !complete, delta != 0 else { return [] }
        doneInBlock = max(0, doneInBlock + delta)
        var events: [PracticeEvent] = [.progress(done: doneInBlock, of: blocks[index].target)]
        if doneInBlock >= blocks[index].target {
            if index + 1 < blocks.count {
                index += 1
                doneInBlock = 0
                events.append(.blockStarted(blocks[index], index: index))
            } else {
                complete = true
                events.append(.planComplete)
            }
        }
        return events
    }
}
