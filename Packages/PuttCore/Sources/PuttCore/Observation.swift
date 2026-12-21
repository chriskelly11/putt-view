import Foundation

/// One ball-like region the detector found in a frame.
/// Coordinates are camera-buffer pixels in the buffer's native orientation (origin top-left).
public struct BallCandidate: Equatable, Codable, Sendable {
    public var center: Vec2
    /// Mean of the region's bounding-box width and height, in pixels.
    public var diameter: Double
    /// Region area / bounding-box area (a disc is about 0.785).
    public var fill: Double
    /// Bounding-box width / height.
    public var aspect: Double

    public init(center: Vec2, diameter: Double, fill: Double = 0.78, aspect: Double = 1) {
        self.center = center
        self.diameter = diameter
        self.fill = fill
        self.aspect = aspect
    }
}

public enum FrameStatus: String, Codable, Sendable {
    /// Detector ran on this frame.
    case ok
    /// The phone is moving (CoreMotion): positions are not trustworthy.
    case cameraMoving
    /// Detector not analysing (learning the mat, no square yet).
    case unavailable
}

/// What the detector observed in one captured frame. Observations only: no decisions.
public struct FrameObservation: Codable, Sendable {
    /// Capture presentation time in seconds (CMSampleBuffer PTS). Never a frame count or UI timer.
    public var time: Double
    public var status: FrameStatus
    /// Every ball-like region in the acquisition ROI (the square plus padding), not only the square.
    public var candidates: [BallCandidate]
    /// The placement square, in buffer pixels.
    public var square: Rect

    public init(time: Double, status: FrameStatus = .ok, candidates: [BallCandidate], square: Rect) {
        self.time = time
        self.status = status
        self.candidates = candidates
        self.square = square
    }
}
