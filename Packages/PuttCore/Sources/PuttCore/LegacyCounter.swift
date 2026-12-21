import Foundation

/// The v0.2 counting state machine, ported unchanged in behaviour so it can be (a) kept as a
/// selectable fallback and (b) tested side by side with StrokeClassifier on the same traces.
///
/// v0.2 rules: ball at rest 0.5 s → Ready. Ball gone 0.1 s → Confirming. Still gone 0.5 s later →
/// one putt. Ball back near the Ready position during confirmation → Ready again.
/// Only the square is considered. Known failure: any 0.6 s disappearance after Ready counts
/// (hand covering the ball, ball nudged out of the square, pickup).
///
/// Port note: v0.2 measured distances in normalized buffer units of the box's larger side; this port
/// uses pixels divided by the square's larger pixel side. Thresholds are otherwise identical.
public final class LegacyCounter {
    public enum State: String, Codable, Sendable { case empty, settling, ready, confirming, counted }
    public enum Event: Equatable, Sendable { case none, ballReady, putt }

    public private(set) var state: State = .empty
    private var stateSince: Double = 0
    private var ballSince: Double?
    private var ballStartCenter = Vec2.zero
    private var missingSince: Double?
    private var readyCenter: Vec2?

    public init() {}

    public func process(_ obs: FrameObservation) -> Event {
        let t = obs.time
        guard obs.status == .ok else {
            if state != .empty { enter(.empty, t) }
            readyCenter = nil
            return .none
        }
        let side = max(obs.square.width, obs.square.height)
        func dz(_ a: Vec2, _ b: Vec2) -> Double { side > 0 ? a.distance(to: b) / side : 0 }
        let blob = obs.candidates.filter { obs.square.contains($0.center) }.max { $0.diameter < $1.diameter }

        switch state {
        case .empty, .settling:
            if let b = blob {
                if ballSince == nil || dz(b.center, ballStartCenter) > 0.15 {
                    ballSince = t
                    ballStartCenter = b.center
                }
                state = .settling
                if let since = ballSince, t - since >= 0.5 {
                    readyCenter = b.center
                    enter(.ready, t)
                    return .ballReady
                }
            } else {
                ballSince = nil
                state = .empty
            }
        case .ready:
            if blob != nil {
                missingSince = nil
            } else {
                if missingSince == nil { missingSince = t }
                if let since = missingSince, t - since >= 0.1 { enter(.confirming, t) }
            }
        case .confirming:
            if let b = blob, let r = readyCenter, dz(b.center, r) < 0.2 {
                enter(.ready, t)
            } else if t - stateSince >= 0.5 {
                enter(.counted, t)
                return .putt
            }
        case .counted:
            if t - stateSince > 0.7 { enter(.empty, t) }
        }
        return .none
    }

    private func enter(_ s: State, _ t: Double) {
        state = s
        stateSince = t
        ballSince = nil
        missingSince = nil
    }
}
