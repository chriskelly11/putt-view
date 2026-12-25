import Foundation

/// What the on-screen path line shows (v0.4). Pure, so the rules are unit-tested:
/// - a decided attempt (counted or needs review) shows its path; it is never cleared at confirmation;
/// - while the ball is followed after the decision, the path grows with it;
/// - it stays until the next ball arms in the square, which clears it at once;
/// - if no new ball arms, it fades out over `fadeSeconds` once the follow-through has ended.
/// Rejected attempts (adjustments, pickups) never replace a path that is showing.
/// Points are buffer pixels; times are any one clock (the app uses capture time).
public struct PathDisplay: Equatable, Sendable {
    public static let fadeSeconds = 5.0

    public private(set) var attemptID: Int?
    public private(set) var outcome: AttemptOutcome?
    public private(set) var points: [Vec2] = []
    /// When the follow-through ended (fade starts); nil while still following.
    public private(set) var endedAt: Double?

    public init() {}

    public mutating func apply(_ events: [ClassifierEvent], at t: Double) {
        for e in events {
            switch e {
            case .ready:
                self = PathDisplay()
            case .attemptStarted:
                break
            case .attemptClosed(let a):
                guard a.outcome != .rejected, a.track.count >= 2 else { continue }
                attemptID = a.id
                outcome = a.outcome
                points = a.track.map(\.center)
                endedAt = nil
            case .followThroughEnded(let f):
                guard f.attemptID == attemptID else { continue }
                if f.raw.count >= points.count { points = f.raw.map(\.center) }
                endedAt = t
            }
        }
    }

    /// Live follow-through points (address first) for the attempt being shown.
    public mutating func follow(_ track: [Vec2], attemptID id: Int?) {
        guard let id, id == attemptID, endedAt == nil, track.count >= points.count else { return }
        points = track
    }

    /// The points to draw: a light 3-point moving average of `points` (first and last kept), so a
    /// single frame's detection noise cannot put a kink in the line (v0.6). Display only: records
    /// and exports keep the raw observations.
    public var displayPoints: [Vec2] { Self.smoothed(points) }

    public static func smoothed(_ p: [Vec2]) -> [Vec2] {
        guard p.count >= 3 else { return p }
        var out = p
        for i in 1..<(p.count - 1) {
            out[i] = Vec2((p[i - 1].x + p[i].x + p[i + 1].x) / 3, (p[i - 1].y + p[i].y + p[i + 1].y) / 3)
        }
        return out
    }

    /// 1 while shown, falling to 0 over `fadeSeconds` after the follow-through ended.
    public func opacity(at t: Double) -> Double {
        guard points.count >= 2 else { return 0 }
        guard let e = endedAt else { return 1 }
        return max(0, min(1, 1 - (t - e) / Self.fadeSeconds))
    }
}
