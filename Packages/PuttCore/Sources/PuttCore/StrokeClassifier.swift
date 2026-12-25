import Foundation

public enum ClassifierState: String, Codable, Sendable {
    case search
    case settling
    case armed
    case candidate
    case waitReset
    case paused

    /// Short on-screen label (always shown with a color, never color alone).
    public var displayLabel: String {
        switch self {
        case .search: return "Searching"
        case .settling: return "Settling"
        case .armed: return "Ready"
        case .candidate: return "Tracking"
        case .waitReset: return "Counted"
        case .paused: return "Paused"
        }
    }
}

public enum AttemptOutcome: String, Codable, Sendable {
    case confirmed
    /// Not a stroke (adjustment, pickup, occlusion, camera motion...).
    case rejected
    /// Might have been a stroke: kept for review and manual correction, not counted.
    case needsReview
}

public enum DecisionReason: String, Codable, Sendable {
    case ballFound
    case settleDrift
    case settleLoss
    case settled
    case cameraMotion
    case detectorUnavailable
    case paused
    case resumed
    case reset
    case motionStarted
    case confirmed
    case returnedToAddress
    case adjustment
    case sizeChange
    case reversal
    case wrongDirection
    case offTarget
    case erratic
    case lostAtAddress
    case lostEarly
    case lostDuringTrack
    case timeout
    case resetComplete
    /// v0.6: the tracked object stopped progressing and the ball was seen leaving the address
    /// elsewhere, so the attempt now follows that ball (same attempt ID, no count change).
    case trackSwitched
}

/// The ball at rest, measured while settling.
public struct Address: Codable, Equatable, Sendable {
    public var center: Vec2
    /// Median diameter in pixels: the unit for every classifier distance.
    public var diameter: Double
    /// RMS scatter of the center while settling, in diameters.
    public var noiseDiameters: Double
    /// Movement threshold at this address, in diameters.
    public var jitterDiameters: Double
    public var armedAt: Double
}

public struct TrackPoint: Codable, Equatable, Sendable {
    public var time: Double
    public var center: Vec2
    public var diameter: Double
}

/// One arming cycle that left the address: confirmed, rejected or needing review.
public struct AttemptRecord: Codable, Equatable, Sendable {
    public var id: Int
    public var outcome: AttemptOutcome
    public var reason: DecisionReason
    public var address: Address
    /// Estimated motion onset (interpolated between the last at-address frame and the first
    /// displaced frames). An estimate, not a measured contact time.
    public var estimatedOnset: Double
    /// Capture time of the first observation displaced from the address.
    public var firstMotionTime: Double?
    /// Capture time of the frame on which the decision was made.
    public var decisionTime: Double
    public var forwardDiameters: Double
    public var pathDiameters: Double
    public var straightness: Double
    /// Real displaced observations used.
    public var observations: Int
    public var confidence: Double
    /// Address point first, then each displaced observation.
    public var track: [TrackPoint]
    /// Unit direction of the net movement at the decision (address → last observation), buffer
    /// pixels. Nil if the ball never moved. Used to learn the aim; an observation, not a launch angle.
    public var launchDirection: Vec2? = nil
    /// Unsigned angle between that movement and the aim, in degrees. Nil when aim is "any".
    public var offAimDegrees: Double? = nil

    /// Decision latency: how long after estimated onset the decision was made.
    public var decisionLatency: Double { decisionTime - estimatedOnset }
}

/// Why following a ball after its decision stopped.
public enum FollowThroughEnd: String, Codable, Sendable {
    /// The ball came to rest.
    case stopped
    /// Not seen for `followLossTimeout`: it left the tracking area or was hidden.
    case lost
    /// Followed for `followMaxDuration` without stopping.
    case timeout
    /// A new ball armed in the square.
    case nextBall
    case cameraMotion
    case paused
    case reset
}

/// The ball followed after its attempt was decided (count already made or not made).
/// Display and logging only: it never changes the count.
public struct FollowThroughRecord: Codable, Equatable, Sendable {
    public var attemptID: Int
    /// The attempt's outcome at decision time (the follow-through cannot change it).
    public var outcome: AttemptOutcome
    public var endReason: FollowThroughEnd
    public var addressDiameter: Double
    /// Observed centers: address point first, then every observation through the end.
    public var raw: [TrackPoint]
    /// Smoothed estimate at the same times as the displaced raw points: per-axis quadratic in time
    /// (constant deceleration) fitted over the moving part. An estimate, not an observation.
    public var fitted: [TrackPoint]
    /// RMS distance between raw and fitted points, in ball diameters. Nil if too few points to fit.
    public var fitRMSDiameters: Double?
    public var launchDirection: Vec2?
    public var offAimDegrees: Double?

    /// Address → last observed point, in ball diameters.
    public var distanceDiameters: Double {
        guard let f = raw.first, let l = raw.last, addressDiameter > 0 else { return 0 }
        return l.center.distance(to: f.center) / addressDiameter
    }

    /// First displaced observation → last observation, seconds.
    public var duration: Double {
        guard raw.count >= 2 else { return 0 }
        return raw[raw.count - 1].time - raw[1].time
    }
}

public enum ClassifierEvent: Equatable, Sendable {
    /// Fresh stable address: the ball is armed.
    case ready(Address)
    /// Motion away from the address began; recording should pin history from here.
    case attemptStarted(id: Int, firstMotionTime: Double)
    /// The attempt ended. Only `.confirmed` outcomes change the count.
    case attemptClosed(AttemptRecord)
    /// Following the ball after its decision ended (display and logging only; never counts).
    case followThroughEnded(FollowThroughRecord)
}

/// Decides when a ball placed in the square was putted, from timestamped observations only.
///
/// search → settling → armed (Ready) → candidate (Tracking) → confirmed → waitReset → search.
/// A nudge after Ready is only a candidate; it is confirmed when the ball has moved
/// `confirmForwardDiameters` forward over at least `minTrackObservations` real, plausible,
/// fairly straight observations. Loss, disappearance, leaving the square or a timeout never
/// confirm on their own. A fresh stable address is required after every confirmation.
///
/// Not thread-safe: call from one queue (the camera frame queue in the app).
public final class StrokeClassifier {
    public private(set) var config: ClassifierConfig
    /// Unit target direction in buffer pixels, or nil for "any direction".
    public private(set) var target: Vec2?
    public private(set) var state: ClassifierState = .search
    public private(set) var stateSince: Double = 0
    public private(set) var address: Address?
    /// The ball the classifier is currently following (for the on-screen marker).
    public private(set) var currentBall: BallCandidate?
    /// The ball matched on this frame by the follow-through (after a decision); nil otherwise.
    /// Logged with each recorded frame so a clip keeps the whole roll, not only the frames before
    /// the count (v0.6).
    public private(set) var followBall: BallCandidate?
    /// The current candidate's track (address point first).
    public private(set) var track: [TrackPoint] = []
    /// The ball being followed after its decision (address point first); empty when none.
    public var followTrack: [TrackPoint] { follow?.points ?? [] }
    public var followAttemptID: Int? { follow?.id }
    public var nextAttemptID: Int
    public let log: DecisionLog

    private var settleSamples: [TrackPoint] = []
    private var settleAnchor: Vec2 = .zero
    private var settleStart: Double = 0
    private var settleOutsideSquareAllowed = false
    private var lastSeen: Double = 0
    private var lastAddressTime: Double = 0
    private var attemptID: Int?
    private var firstMotionTime: Double?
    private var maxForward: Double = 0
    private var lastTime: Double = 0

    private struct Follow {
        var id: Int
        var outcome: AttemptOutcome
        var diameter: Double
        var points: [TrackPoint]
        var started: Double
        var launch: Vec2?
        var offAim: Double?
    }
    private var follow: Follow?

    public init(config: ClassifierConfig = ClassifierConfig(), target: Vec2? = nil,
                nextAttemptID: Int = 1, logCapacity: Int = 2000) {
        self.config = config
        self.target = target?.normalized
        self.nextAttemptID = nextAttemptID
        self.log = DecisionLog(capacity: logCapacity)
    }

    // MARK: - Controls

    /// Sets the target direction (buffer pixels; normalized here). nil = any direction.
    /// Changing it mid-attempt does not affect a decision already made.
    public func setTarget(_ t: Vec2?) {
        target = t?.normalized
    }

    public func setConfig(_ c: ClassifierConfig) {
        config = c
    }

    /// Pause counting. An attempt in progress is rejected (it never counts).
    @discardableResult
    public func setPaused(_ paused: Bool, at t: Double) -> [ClassifierEvent] {
        var events: [ClassifierEvent] = []
        if paused, state != .paused {
            endFollow(.paused, at: t, &events)
            if state == .candidate { closeAttempt(.rejected, .paused, at: t, &events) }
            transition(to: .paused, at: t, reason: .paused)
            currentBall = nil
        } else if !paused, state == .paused {
            transition(to: .search, at: t, reason: .resumed)
        }
        return events
    }

    /// Forget the address (square moved, mat relearned). An attempt in progress is rejected.
    @discardableResult
    public func reset(at t: Double) -> [ClassifierEvent] {
        var events: [ClassifierEvent] = []
        endFollow(.reset, at: t, &events)
        if state == .candidate { closeAttempt(.rejected, .reset, at: t, &events) }
        if state != .paused && state != .search { transition(to: .search, at: t, reason: .reset) }
        address = nil
        currentBall = nil
        return events
    }

    // MARK: - Per frame

    public func process(_ obs: FrameObservation) -> [ClassifierEvent] {
        var events: [ClassifierEvent] = []
        let t = obs.time
        lastTime = t
        if state == .paused { return events }

        switch obs.status {
        case .cameraMoving:
            endFollow(.cameraMotion, at: t, &events)
            abort(reason: .cameraMotion, at: t, &events)
            return events
        case .unavailable:
            endFollow(.reset, at: t, &events)
            abort(reason: .detectorUnavailable, at: t, &events)
            return events
        case .ok:
            break
        }
        // Follow the last decided ball first, so a new arming on this frame ends it afterwards.
        followBall = nil
        stepFollow(obs, &events)

        switch state {
        case .search: stepSearch(obs, &events)
        case .settling: stepSettling(obs, &events)
        case .armed: stepArmed(obs, &events)
        case .candidate: stepCandidate(obs, &events)
        case .waitReset:
            currentBall = nil
            if t - stateSince >= config.resetMinimum {
                transition(to: .search, at: t, reason: .resetComplete)
            }
        case .paused: break
        }
        return events
    }

    // MARK: - States

    private func abort(reason: DecisionReason, at t: Double, _ events: inout [ClassifierEvent]) {
        currentBall = nil
        switch state {
        case .candidate:
            closeAttempt(.rejected, reason, at: t, &events)
            transition(to: .search, at: t, reason: reason)
        case .settling, .armed:
            transition(to: .search, at: t, reason: reason)
        case .search, .waitReset, .paused:
            break // a count already made stands; nothing else to undo
        }
        address = nil
    }

    private func stepSearch(_ obs: FrameObservation, _ events: inout [ClassifierEvent]) {
        let inSquare = obs.candidates.filter { obs.square.contains($0.center) }
        guard let b = inSquare.max(by: { $0.diameter < $1.diameter }) else {
            currentBall = nil
            return
        }
        currentBall = b
        beginSettling([TrackPoint(time: obs.time, center: b.center, diameter: b.diameter)],
                      outsideAllowed: false, at: obs.time, reason: .ballFound)
    }

    private func beginSettling(_ points: [TrackPoint], outsideAllowed: Bool, at t: Double,
                               reason: DecisionReason) {
        settleSamples = points
        settleAnchor = Vec2(median(points.map(\.center.x)), median(points.map(\.center.y)))
        settleStart = points.first?.time ?? t
        settleOutsideSquareAllowed = outsideAllowed
        lastSeen = points.last?.time ?? t
        address = nil
        transition(to: .settling, at: t, reason: reason)
    }

    private func stepSettling(_ obs: FrameObservation, _ events: inout [ClassifierEvent]) {
        let t = obs.time
        let d = max(1, median(settleSamples.map(\.diameter)))
        let nearest = obs.candidates
            .filter { $0.center.distance(to: settleAnchor) <= 1.5 * d }
            .min { $0.center.distance(to: settleAnchor) < $1.center.distance(to: settleAnchor) }

        guard let b = nearest else {
            currentBall = nil
            if t - lastSeen > config.settleLossTolerance {
                transition(to: .search, at: t, reason: .settleLoss)
                stepSearch(obs, &events)
            }
            return
        }
        currentBall = b
        let point = TrackPoint(time: t, center: b.center, diameter: b.diameter)
        let drift = b.center.distance(to: settleAnchor) / d
        let sizeOff = abs(b.diameter / d - 1) > config.diameterTolerance
        // Still sliding: moved noticeably over the last short window.
        let moving = settleSamples.last(where: { t - $0.time >= config.settleMotionWindow })
            .map { b.center.distance(to: $0.center) / d > config.settleMotionDiameters } ?? false
        if drift > config.settleDriftDiameters || sizeOff || moving {
            if obs.square.contains(b.center) || settleOutsideSquareAllowed {
                beginSettling([point], outsideAllowed: settleOutsideSquareAllowed, at: t, reason: .settleDrift)
            } else {
                transition(to: .search, at: t, reason: .settleDrift)
            }
            return
        }
        settleSamples.append(point)
        lastSeen = t
        if t - settleStart >= config.settleDuration { arm(at: t, &events) }
    }

    private func arm(at t: Double, _ events: inout [ClassifierEvent]) {
        let c = Vec2(median(settleSamples.map(\.center.x)), median(settleSamples.map(\.center.y)))
        let d = max(1, median(settleSamples.map(\.diameter)))
        let ms = settleSamples.map { $0.center.distance(to: c) * $0.center.distance(to: c) }
        let noise = (ms.reduce(0, +) / Double(max(1, ms.count))).squareRoot() / d
        let jitter = min(config.maxJitterDiameters, max(config.minJitterDiameters, config.noiseMultiplier * noise))
        let a = Address(center: c, diameter: d, noiseDiameters: noise, jitterDiameters: jitter, armedAt: t)
        endFollow(.nextBall, at: t, &events)
        address = a
        lastSeen = t
        lastAddressTime = t
        transition(to: .armed, at: t, reason: .settled, confidence: 1 - min(1, noise / jitter))
        events.append(.ready(a))
    }

    private func isSameSize(_ b: BallCandidate, _ a: Address) -> Bool {
        abs(b.diameter / a.diameter - 1) <= config.diameterTolerance
    }

    /// Farthest (in diameters) a ball leaving the address can be at time t: it starts from rest,
    /// so it cannot be farther than a fast putt would have carried it since it was last seen there.
    /// Capped at searchRadiusDiameters when starting an attempt; uncapped when deciding whether a
    /// ball seen later is the one that left the address.
    private func launchAllowance(at t: Double, capped: Bool = true) -> Double {
        let carried = config.launchSpeedDiametersPerSecond * max(0, t - lastAddressTime)
        let reach = max(config.launchMinStepDiameters, carried)
        return capped ? min(config.searchRadiusDiameters, reach) : reach
    }

    /// How much farther from the address the track has moved since its first displaced point,
    /// in diameters (negative if it came back).
    private func travelSinceFirst(_ a: Address) -> Double {
        guard track.count >= 2, let last = track.last else { return 0 }
        return (last.center.distance(to: a.center) - track[1].center.distance(to: a.center)) / a.diameter
    }

    private func stepArmed(_ obs: FrameObservation, _ events: inout [ClassifierEvent]) {
        guard let a = address else { transition(to: .search, at: obs.time, reason: .reset); return }
        let t = obs.time
        let plausible = obs.candidates.filter { isSameSize($0, a) }
        func dist(_ b: BallCandidate) -> Double { b.center.distance(to: a.center) / a.diameter }

        // Ball still at the address (checked first, so a putter blob elsewhere cannot start an attempt).
        if let atAddress = plausible.filter({ dist($0) <= a.jitterDiameters }).min(by: { dist($0) < dist($1) }) {
            currentBall = atAddress
            lastSeen = t
            lastAddressTime = t
            return
        }
        // Ball displaced from the address: a candidate, never an immediate count.
        let allowance = launchAllowance(at: t)
        if let moved = plausible.filter({ dist($0) <= allowance }).min(by: { dist($0) < dist($1) }) {
            let id = nextAttemptID
            nextAttemptID += 1
            attemptID = id
            firstMotionTime = t
            maxForward = 0
            track = [TrackPoint(time: lastAddressTime, center: a.center, diameter: a.diameter)]
            transition(to: .candidate, at: t, reason: .motionStarted, attemptID: id, movement: dist(moved))
            events.append(.attemptStarted(id: id, firstMotionTime: t))
            addTrackPoint(moved, obs, &events)
            return
        }
        currentBall = nil
        if t - lastSeen > config.armedLossTimeout {
            // Vanished without ever being seen moving: occlusion or pickup, not a stroke.
            let id = nextAttemptID
            nextAttemptID += 1
            attemptID = id
            firstMotionTime = nil
            maxForward = 0
            track = [TrackPoint(time: lastAddressTime, center: a.center, diameter: a.diameter)]
            closeAttempt(.rejected, .lostAtAddress, at: t, &events)
            transition(to: .search, at: t, reason: .lostAtAddress, attemptID: id)
            address = nil
        }
    }

    private func stepCandidate(_ obs: FrameObservation, _ events: inout [ClassifierEvent]) {
        guard let a = address, let last = track.last else {
            transition(to: .search, at: obs.time, reason: .reset)
            return
        }
        let t = obs.time
        let dt = max(0, t - last.time)
        var velocity = Vec2.zero
        if track.count >= 2 {
            let prev = track[track.count - 2]
            let pdt = last.time - prev.time
            if pdt > 0 { velocity = (last.center - prev.center) / pdt }
        }
        let predicted = last.center + velocity * dt
        let gate = 1.5 * a.diameter + 0.5 * velocity.length * dt
        let maxStep = config.maxSpeedDiametersPerSecond * a.diameter * max(dt, 1.0 / 1000)

        let nearest = obs.candidates
            .filter { $0.center.distance(to: predicted) <= gate && $0.center.distance(to: last.center) <= maxStep }
            .min { $0.center.distance(to: predicted) < $1.center.distance(to: predicted) }

        if travelSinceFirst(a) < config.confirmTravelDiameters {
            // Not progressing yet (v0.6). The tracked object may not be the ball: a putter feature
            // that appeared at contact, or the putter covering the ball at address.
            func dist(_ b: BallCandidate) -> Double { b.center.distance(to: a.center) / a.diameter }
            let lastDist = last.center.distance(to: a.center) / a.diameter
            if let back = obs.candidates.filter({ isSameSize($0, a) && dist($0) <= a.jitterDiameters })
                .min(by: { dist($0) < dist($1) }) {
                // The ball is still (or again) at the address: whatever moved was not the ball.
                currentBall = back
                closeAttempt(.rejected, .returnedToAddress, at: t, &events)
                lastSeen = t
                lastAddressTime = t
                transition(to: .armed, at: t, reason: .returnedToAddress)
                return
            }
            let continuing = nearest.map { dist($0) > lastDist + 0.05 } ?? false
            let allowance = launchAllowance(at: t, capped: false)
            if !continuing, let leaving = obs.candidates.filter({
                $0 != nearest && isSameSize($0, a) && dist($0) > lastDist + 0.1 && dist($0) <= allowance
                    && $0.center.distance(to: last.center) > a.diameter
            }).max(by: { dist($0) < dist($1) }) {
                // The tracked object is not moving away, and a ball-sized object is leaving the
                // address farther along, within reach of a ball launched from rest: follow it.
                track = [track[0]]
                maxForward = 0
                transition(to: .candidate, at: t, reason: .trackSwitched, movement: dist(leaving))
                addTrackPoint(leaving, obs, &events)
                return
            }
        }

        if let b = nearest {
            if b.center.distance(to: a.center) / a.diameter <= a.jitterDiameters && isSameSize(b, a) {
                // Back at the address: the putter or a hand hid it, or it was rocked and settled back.
                currentBall = b
                closeAttempt(.rejected, .returnedToAddress, at: t, &events)
                lastSeen = t
                lastAddressTime = t
                transition(to: .armed, at: t, reason: .returnedToAddress)
                return
            }
            addTrackPoint(b, obs, &events)
            if state != .candidate { return }
        } else if let back = obs.candidates.filter({ isSameSize($0, a) })
                    .first(where: { $0.center.distance(to: a.center) / a.diameter <= a.jitterDiameters }) {
            // Track lost and the ball is at the address again (one-frame jump, putter blob, shadow).
            currentBall = back
            closeAttempt(.rejected, .returnedToAddress, at: t, &events)
            lastSeen = t
            lastAddressTime = t
            transition(to: .armed, at: t, reason: .returnedToAddress)
            return
        } else {
            currentBall = nil
            if t - last.time > config.candidateLossTimeout {
                let m = metrics(a)
                if track.count - 1 >= 1 && m.forward >= 0.5 * config.confirmForwardDiameters {
                    closeAttempt(.needsReview, .lostDuringTrack, at: t, &events)
                    transition(to: .search, at: t, reason: .lostDuringTrack)
                } else {
                    closeAttempt(.rejected, .lostEarly, at: t, &events)
                    transition(to: .search, at: t, reason: .lostEarly)
                }
                address = nil
                return
            }
        }

        if let first = firstMotionTime, t - first > config.candidateMaxDuration {
            rejectAndResettle(.timeout, obs, &events)
        }
    }

    private func addTrackPoint(_ b: BallCandidate, _ obs: FrameObservation, _ events: inout [ClassifierEvent]) {
        guard let a = address else { return }
        let t = obs.time
        currentBall = b
        lastSeen = t
        if !isSameSize(b, a) {
            track.append(TrackPoint(time: t, center: b.center, diameter: b.diameter))
            rejectAndResettle(.sizeChange, obs, &events, resettle: false)
            return
        }
        track.append(TrackPoint(time: t, center: b.center, diameter: b.diameter))
        let m = metrics(a)
        maxForward = max(maxForward, m.forward)
        let displaced = track.count - 1
        let confirmD = config.confirmForwardDiameters
        let travelled = travelSinceFirst(a) >= config.confirmTravelDiameters

        // Backwards (more than wrongDirectionDegrees from the aim, e.g. dragged back): not a putt.
        if target != nil, m.forward < -max(a.jitterDiameters, 0.5),
           (m.angleDegrees ?? 180) >= config.wrongDirectionDegrees {
            rejectAndResettle(.wrongDirection, obs, &events)
            return
        }
        // Rolled a real distance but well off the aim: never a silent reject. Kept for review
        // (not counted) with its angle, so a wrong aim setting shows up instead of hiding putts.
        if let angle = m.angleDegrees, angle > config.maxOffTargetDegrees, m.net >= confirmD {
            if displaced >= config.minTrackObservations, travelled {
                decide(.needsReview, .offTarget, at: t, &events)
            }
            return
        }
        if maxForward > a.jitterDiameters, maxForward - m.forward > max(a.jitterDiameters, 0.5), m.forward < confirmD {
            rejectAndResettle(.reversal, obs, &events)
            return
        }
        if m.forward >= confirmD, displaced >= config.minTrackObservations, travelled {
            if m.straightness >= config.minStraightness {
                decide(.confirmed, .confirmed, at: t, &events)
            } else {
                decide(.needsReview, .erratic, at: t, &events)
            }
            return
        }

        // Stopped short of confirmation: an adjustment. Re-settle where it stopped.
        let recent = track.dropFirst().filter { t - $0.time <= config.stopWindow + 1e-6 }
        if let oldest = recent.first, t - oldest.time >= config.stopWindow * 0.8, recent.count >= 2 {
            let pts = Array(recent)
            let c = Vec2(pts.map(\.center.x).reduce(0, +) / Double(pts.count),
                         pts.map(\.center.y).reduce(0, +) / Double(pts.count))
            let spread = pts.map { $0.center.distance(to: c) }.max() ?? 0
            if spread / a.diameter <= a.jitterDiameters {
                // A nudge moves the ball continuously from the address. A track whose first point
                // was already far away began while the ball was hidden (e.g. the putter over it):
                // that object is not known to be the ball, so look for the ball again instead of
                // settling on it (v0.6).
                let continuous = track.count >= 2
                    && track[1].center.distance(to: a.center) / a.diameter <= config.launchMinStepDiameters
                closeAttempt(.rejected, .adjustment, at: t, &events)
                if continuous {
                    beginSettling(pts, outsideAllowed: true, at: t, reason: .adjustment)
                } else {
                    transition(to: .search, at: t, reason: .adjustment)
                    address = nil
                }
            }
        }
    }

    /// Close a stroke-like attempt and keep following the ball (display and logging only).
    private func decide(_ outcome: AttemptOutcome, _ reason: DecisionReason, at t: Double,
                        _ events: inout [ClassifierEvent]) {
        guard let a = address else { return }
        let kept = track
        guard let record = closeAttempt(outcome, reason, at: t, &events) else { return }
        if outcome == .confirmed {
            transition(to: .waitReset, at: t, reason: reason, attemptID: nil)
        } else {
            transition(to: .search, at: t, reason: reason)
        }
        address = nil
        endFollow(.nextBall, at: t, &events)
        follow = Follow(id: record.id, outcome: outcome, diameter: a.diameter, points: kept, started: t,
                        launch: record.launchDirection, offAim: record.offAimDegrees)
    }

    // MARK: - Follow-through (after the decision; never changes the count)

    private func stepFollow(_ obs: FrameObservation, _ events: inout [ClassifierEvent]) {
        guard var f = follow, let last = f.points.last else { return }
        let t = obs.time
        let d = f.diameter
        let dt = max(0, t - last.time)
        var velocity = Vec2.zero
        if f.points.count >= 2 {
            let prev = f.points[f.points.count - 2]
            let pdt = last.time - prev.time
            if pdt > 0 { velocity = (last.center - prev.center) / pdt }
        }
        let predicted = last.center + velocity * dt
        let gate = 1.5 * d + 0.5 * velocity.length * dt
        let maxStep = config.maxSpeedDiametersPerSecond * d * max(dt, 1.0 / 1000)
        let nearest = obs.candidates
            .filter { abs($0.diameter / d - 1) <= config.diameterTolerance }
            .filter { $0.center.distance(to: predicted) <= gate && $0.center.distance(to: last.center) <= maxStep }
            .min { $0.center.distance(to: predicted) < $1.center.distance(to: predicted) }
        if let b = nearest {
            followBall = b
            f.points.append(TrackPoint(time: t, center: b.center, diameter: b.diameter))
            follow = f
            // At rest: every point of the last followStopWindow within followStopDiameters of their mean.
            let recent = f.points.dropFirst().filter { t - $0.time <= config.followStopWindow + 1e-6 }
            if let oldest = recent.first, t - oldest.time >= config.followStopWindow * 0.8, recent.count >= 3 {
                let n = Double(recent.count)
                let c = Vec2(recent.map(\.center.x).reduce(0, +) / n, recent.map(\.center.y).reduce(0, +) / n)
                if (recent.map { $0.center.distance(to: c) }.max() ?? 0) / d <= config.followStopDiameters {
                    endFollow(.stopped, at: t, &events)
                    return
                }
            }
        } else if t - last.time > config.followLossTimeout {
            endFollow(.lost, at: t, &events)
            return
        }
        if t - f.started > config.followMaxDuration { endFollow(.timeout, at: t, &events) }
    }

    private func endFollow(_ reason: FollowThroughEnd, at t: Double, _ events: inout [ClassifierEvent]) {
        guard let f = follow else { return }
        follow = nil
        let fit = TrackFit.quadratic(f.points, diameter: f.diameter, restDiameters: config.followStopDiameters)
        events.append(.followThroughEnded(FollowThroughRecord(
            attemptID: f.id, outcome: f.outcome, endReason: reason, addressDiameter: f.diameter,
            raw: f.points, fitted: fit.points, fitRMSDiameters: fit.rmsDiameters,
            launchDirection: f.launch, offAimDegrees: f.offAim)))
    }

    /// Reject the attempt; if the ball is visible, settle wherever it is now.
    private func rejectAndResettle(_ reason: DecisionReason, _ obs: FrameObservation,
                                   _ events: inout [ClassifierEvent], resettle: Bool = true) {
        let t = obs.time
        closeAttempt(.rejected, reason, at: t, &events)
        if resettle, let b = currentBall {
            beginSettling([TrackPoint(time: t, center: b.center, diameter: b.diameter)],
                          outsideAllowed: true, at: t, reason: reason)
        } else {
            transition(to: .search, at: t, reason: reason)
            address = nil
        }
    }

    // MARK: - Attempt bookkeeping

    private struct Metrics {
        var net: Double
        var forward: Double
        var path: Double
        var straightness: Double
        var angleDegrees: Double?
        var direction: Vec2?
    }

    private func metrics(_ a: Address) -> Metrics {
        guard let last = track.last else { return Metrics(net: 0, forward: 0, path: 0, straightness: 1) }
        let netV = last.center - a.center
        let net = netV.length / a.diameter
        var path = 0.0
        for i in 1..<max(1, track.count) {
            path += track[i].center.distance(to: track[i - 1].center)
        }
        path /= a.diameter
        let straight = path > 1e-9 ? min(1, net / path) : 1
        var forward = net
        var angle: Double?
        if let tgt = target {
            forward = netV.dot(tgt) / a.diameter
            if let dir = netV.normalized {
                angle = acos(max(-1, min(1, dir.dot(tgt)))) * 180 / Double.pi
            }
        }
        return Metrics(net: net, forward: forward, path: path, straightness: straight, angleDegrees: angle,
                       direction: netV.normalized)
    }

    /// Onset estimate: back-extrapolate the first displaced observations to zero displacement,
    /// clamped between the last at-address frame and the first displaced frame.
    /// The ball can already be moving while still inside the jitter radius, so the last
    /// "at address" frame is not a lower bound; the arming time is.
    private func estimateOnset(_ a: Address) -> Double {
        guard track.count >= 2 else { return track.first?.time ?? lastTime }
        let t0 = track[0].time
        let p1 = track[1]
        let pts = Array(track.dropFirst().prefix(4))
        if pts.count >= 2 {
            // Least-squares line of distance-from-address against time, extrapolated to zero.
            let ts = pts.map(\.time)
            let ds = pts.map { $0.center.distance(to: a.center) }
            let n = Double(pts.count)
            let mt = ts.reduce(0, +) / n, md = ds.reduce(0, +) / n
            var sxy = 0.0, sxx = 0.0
            for i in 0..<pts.count {
                sxy += (ts[i] - mt) * (ds[i] - md)
                sxx += (ts[i] - mt) * (ts[i] - mt)
            }
            if sxx > 0, sxy > 0 {
                let v = sxy / sxx
                let onset = mt - md / v
                return min(p1.time, max(a.armedAt, onset))
            }
        }
        return (t0 + p1.time) / 2
    }

    @discardableResult
    private func closeAttempt(_ outcome: AttemptOutcome, _ reason: DecisionReason, at t: Double,
                              _ events: inout [ClassifierEvent]) -> AttemptRecord? {
        guard let id = attemptID, let a = address else { return nil }
        let m = metrics(a)
        let obsCount = max(0, track.count - 1)
        let sizeDev = track.dropFirst().map { abs($0.diameter / a.diameter - 1) }.max() ?? 0
        var conf = min(1, Double(obsCount) / 4) * m.straightness
        conf *= 1 - 0.5 * min(1, sizeDev / max(1e-6, config.diameterTolerance))
        let record = AttemptRecord(id: id, outcome: outcome, reason: reason, address: a,
                                   estimatedOnset: estimateOnset(a), firstMotionTime: firstMotionTime,
                                   decisionTime: t, forwardDiameters: m.forward, pathDiameters: m.path,
                                   straightness: m.straightness, observations: obsCount,
                                   confidence: conf, track: track,
                                   launchDirection: obsCount > 0 ? m.direction : nil, offAimDegrees: m.angleDegrees)
        events.append(.attemptClosed(record))
        log.append(DecisionRecord(time: t, from: state, to: state, attemptID: id, confidence: conf,
                                  movementDiameters: m.forward, reason: reason))
        attemptID = nil
        firstMotionTime = nil
        track = []
        return record
    }

    private func transition(to s: ClassifierState, at t: Double, reason: DecisionReason,
                            attemptID id: Int? = nil, confidence: Double? = nil, movement: Double? = nil) {
        log.append(DecisionRecord(time: t, from: state, to: s, attemptID: id ?? attemptID,
                                  confidence: confidence, movementDiameters: movement, reason: reason))
        state = s
        stateSince = t
    }
}
