import CoreGraphics
import Foundation

enum DetectorState: String {
    case learning = "Learning mat…"
    case empty = "Place a ball in the box"
    case settling = "Ball seen…"
    case ready = "Ready, putt!"
    case cooldown = "Counted"
}

enum DetectorEvent {
    case none
    case ballReady
    case putt
}

struct DetectorStats {
    var state: DetectorState = .learning
    var changedFraction: Double = 0
    var fps: Double = 0
}

/// Phase 1 detector: watches a small "start zone" and counts a putt when a ball
/// that was sitting in it leaves.
///
/// How it works:
/// 1. Learns what the empty zone looks like (a grid of brightness samples).
/// 2. A ball is "present" when enough samples become clearly brighter than that
///    baseline. Only brighter counts, so a dark putter head passing through is ignored.
/// 3. Ball present for 0.6 s -> armed. Armed ball gone for 0.25 s -> one putt.
///
/// Known limits (measured later with the +/- correction counts):
/// - Picking the ball up by hand also counts.
/// - A bright or chrome putter top can look like a ball.
/// - Big lighting changes need "Relearn mat".
final class BallPresenceDetector {
    /// Fraction of zone samples that must brighten for "ball present".
    var presentThreshold: Double = 0.06
    /// How much brighter (0-255 luma) a sample must be than the baseline to count as changed.
    var brightDelta: Float = 45

    private(set) var state: DetectorState = .learning
    private(set) var changedFraction: Double = 0

    private var baseline: [Float] = []
    private var current: [Float] = []
    private var gridW = 0
    private var gridH = 0
    private var lastZone: CGRect = .zero
    private var learnFrames = 0
    private var stateSince: Double = 0
    private var conditionSince: Double?

    var displayState: DetectorState {
        if state == .empty, conditionSince != nil { return .settling }
        return state
    }

    func resetBaseline() {
        baseline = []
        learnFrames = 0
        state = .learning
        conditionSince = nil
    }

    /// - Parameters:
    ///   - luma: plane 0 (Y) of a 420 bi-planar pixel buffer
    ///   - zone: normalized rect (0-1) in the buffer's native orientation
    func process(luma: UnsafePointer<UInt8>, width: Int, height: Int, bytesPerRow: Int,
                 zone: CGRect, time t: Double) -> DetectorEvent {
        let x0 = max(0, Int(zone.minX * CGFloat(width)))
        let x1 = min(width - 1, Int(zone.maxX * CGFloat(width)))
        let y0 = max(0, Int(zone.minY * CGFloat(height)))
        let y1 = min(height - 1, Int(zone.maxY * CGFloat(height)))
        guard x1 - x0 > 8, y1 - y0 > 8 else { return .none }

        // Sample at most ~48 x 48 points so this stays cheap at any zone size.
        let maxSamples = 48
        let stepX = max(1, (x1 - x0) / maxSamples)
        let stepY = max(1, (y1 - y0) / maxSamples)
        let gw = (x1 - x0) / stepX
        let gh = (y1 - y0) / stepY

        if gw != gridW || gh != gridH || zone != lastZone {
            gridW = gw
            gridH = gh
            lastZone = zone
            resetBaseline()
        }

        if current.count != gw * gh { current = [Float](repeating: 0, count: gw * gh) }
        for j in 0..<gh {
            let row = luma + (y0 + j * stepY) * bytesPerRow + x0
            for i in 0..<gw {
                current[j * gw + i] = Float(row[i * stepX])
            }
        }

        // Learning phase: average the empty zone for ~20 frames.
        if baseline.isEmpty {
            baseline = current
            learnFrames = 1
            state = .learning
            stateSince = t
            changedFraction = 0
            return .none
        }
        if state == .learning {
            blendBaseline(rate: 0.2)
            learnFrames += 1
            changedFraction = 0
            if learnFrames > 20 { enter(.empty, at: t) }
            return .none
        }

        var changed = 0
        for k in 0..<current.count where current[k] - baseline[k] > brightDelta {
            changed += 1
        }
        changedFraction = Double(changed) / Double(current.count)

        let present = changedFraction > presentThreshold
        let absent = changedFraction < presentThreshold * 0.35

        switch state {
        case .empty, .settling:
            // Slowly follow lighting drift while the zone is clearly empty.
            if absent { blendBaseline(rate: 0.02) }
            if present {
                if held(t, for: 0.6) {
                    enter(.ready, at: t)
                    return .ballReady
                }
            } else {
                conditionSince = nil
            }
        case .ready:
            if absent {
                if held(t, for: 0.25) {
                    enter(.cooldown, at: t)
                    return .putt
                }
            } else {
                conditionSince = nil
            }
        case .cooldown:
            if t - stateSince > 0.8 { enter(.empty, at: t) }
        case .learning:
            break
        }
        return .none
    }

    private func enter(_ s: DetectorState, at t: Double) {
        state = s
        stateSince = t
        conditionSince = nil
    }

    private func held(_ t: Double, for duration: Double) -> Bool {
        if conditionSince == nil { conditionSince = t }
        return t - (conditionSince ?? t) >= duration
    }

    private func blendBaseline(rate: Float) {
        for k in 0..<baseline.count {
            baseline[k] = baseline[k] * (1 - rate) + current[k] * rate
        }
    }
}
