import Foundation

public enum PreviewGravity: String, Codable, Sendable {
    /// Scale to cover the view, cropping the overflow (AVLayerVideoGravity.resizeAspectFill).
    case fill
    /// Scale to fit inside the view, letterboxing (AVLayerVideoGravity.resizeAspect).
    case fit
}

/// The single conversion between camera-buffer pixels and preview points. Used for the detector
/// ROI, the placement square, the ball marker and any trajectory, so they can never disagree.
///
/// `rotationDegrees` is the clockwise rotation that turns the native buffer into what is shown
/// (90 for the back camera with the phone in portrait). Mirroring is applied after rotation,
/// horizontally in display space.
public struct PreviewMapping: Equatable, Codable, Sendable {
    public var bufferSize: Vec2
    public var viewSize: Vec2
    public var rotationDegrees: Int
    public var mirrored: Bool
    public var gravity: PreviewGravity

    public init(bufferSize: Vec2, viewSize: Vec2, rotationDegrees: Int = 90,
                mirrored: Bool = false, gravity: PreviewGravity = .fill) {
        self.bufferSize = bufferSize
        self.viewSize = viewSize
        self.rotationDegrees = ((rotationDegrees % 360) + 360) % 360
        self.mirrored = mirrored
        self.gravity = gravity
    }

    public var isValid: Bool {
        bufferSize.x > 0 && bufferSize.y > 0 && viewSize.x > 0 && viewSize.y > 0 && rotationDegrees % 90 == 0
    }

    /// Buffer size after rotation.
    public var displaySize: Vec2 {
        rotationDegrees % 180 == 0 ? bufferSize : Vec2(bufferSize.y, bufferSize.x)
    }

    /// Preview points per buffer pixel.
    public var scale: Double {
        let d = displaySize
        guard d.x > 0, d.y > 0 else { return 1 }
        let sx = viewSize.x / d.x, sy = viewSize.y / d.y
        return gravity == .fill ? max(sx, sy) : min(sx, sy)
    }

    public var offset: Vec2 {
        let d = displaySize
        return Vec2((viewSize.x - d.x * scale) / 2, (viewSize.y - d.y * scale) / 2)
    }

    // MARK: Points

    public func viewPoint(fromBuffer p: Vec2) -> Vec2 {
        let w = bufferSize.x, h = bufferSize.y
        var d: Vec2
        switch rotationDegrees {
        case 90: d = Vec2(h - p.y, p.x)
        case 180: d = Vec2(w - p.x, h - p.y)
        case 270: d = Vec2(p.y, w - p.x)
        default: d = p
        }
        if mirrored { d.x = displaySize.x - d.x }
        return offset + d * scale
    }

    public func bufferPoint(fromView v: Vec2) -> Vec2 {
        let w = bufferSize.x, h = bufferSize.y
        var d = (v - offset) / scale
        if mirrored { d.x = displaySize.x - d.x }
        switch rotationDegrees {
        case 90: return Vec2(d.y, h - d.x)
        case 180: return Vec2(w - d.x, h - d.y)
        case 270: return Vec2(w - d.y, d.x)
        default: return d
        }
    }

    // MARK: Rects and vectors

    /// Axis-aligned bounds of a buffer rect in the view (exact for 90° multiples).
    public func viewRect(fromBuffer r: Rect) -> Rect {
        Rect.bounding(r.corners.map(viewPoint(fromBuffer:)))
    }

    public func bufferRect(fromView r: Rect) -> Rect {
        Rect.bounding(r.corners.map(bufferPoint(fromView:)))
    }

    /// A direction (not a point) from view space to buffer space, normalized.
    public func bufferDirection(fromView v: Vec2) -> Vec2? {
        let o = bufferPoint(fromView: Vec2(viewSize.x / 2, viewSize.y / 2))
        let p = bufferPoint(fromView: Vec2(viewSize.x / 2, viewSize.y / 2) + v)
        return (p - o).normalized
    }

    /// A direction through any point converter (for example the preview layer's own conversion):
    /// converts `origin` and `origin + v * step` and returns the normalized difference. Using the
    /// square's center as the origin makes the aim follow exactly the conversion the square used.
    public static func direction(at origin: Vec2, along v: Vec2, step: Double = 40,
                                 convert: (Vec2) -> Vec2) -> Vec2? {
        guard let u = v.normalized else { return nil }
        return (convert(origin + u * step) - convert(origin)).normalized
    }

    /// Clockwise rotation in whole quarter turns from a capture connection's rotation angle
    /// (AVCaptureConnection.videoRotationAngle), or nil if it is not a multiple of 90°.
    public static func quarterTurns(fromRotationAngle angle: Double) -> Int? {
        guard angle.isFinite else { return nil }
        let r = ((Int(angle.rounded()) % 360) + 360) % 360
        guard abs(angle.rounded() - angle) < 0.5, r % 90 == 0 else { return nil }
        return r
    }

    public func viewDirection(fromBuffer v: Vec2) -> Vec2? {
        let c = bufferSize / 2
        return (viewPoint(fromBuffer: c + v) - viewPoint(fromBuffer: c)).normalized
    }

    /// Buffer pixels in [0,1] (origin top-left, native orientation): the same space as
    /// AVCaptureVideoPreviewLayer's metadata-output rects.
    public func normalized(_ r: Rect) -> Rect {
        Rect(x: r.x / bufferSize.x, y: r.y / bufferSize.y, width: r.width / bufferSize.x, height: r.height / bufferSize.y)
    }

    public func pixels(fromNormalized r: Rect) -> Rect {
        Rect(x: r.x * bufferSize.x, y: r.y * bufferSize.y, width: r.width * bufferSize.x, height: r.height * bufferSize.y)
    }

    /// The part of the buffer that is visible in the view (all of it for .fit).
    public var visibleBufferRect: Rect {
        bufferRect(fromView: Rect(x: 0, y: 0, width: viewSize.x, height: viewSize.y))
            .intersection(Rect(x: 0, y: 0, width: bufferSize.x, height: bufferSize.y))
    }
}
