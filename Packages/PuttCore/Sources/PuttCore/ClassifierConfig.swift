import Foundation

/// Every stroke-classifier threshold in one place. Distances are in ball diameters (measured at
/// address), times in seconds of capture time. All values are logged with each session so a
/// result can be traced to the thresholds that produced it.
public struct ClassifierConfig: Codable, Equatable, Sendable {
    /// Continuous stable visibility needed before Ready.
    public var settleDuration = 0.7
    /// Restart settling if the ball moves this far from where settling started.
    /// Measured from a fixed anchor so a series of small steps cannot walk the address.
    public var settleDriftDiameters = 0.35
    /// Restart settling if the ball moved more than settleMotionDiameters over the last
    /// settleMotionWindow seconds (it is still sliding, even if it has not drifted far yet).
    public var settleMotionWindow = 0.1
    public var settleMotionDiameters = 0.15
    /// A gap in visibility longer than this restarts settling.
    public var settleLossTolerance = 0.12
    /// Movement threshold at address is max(minJitterDiameters, noiseMultiplier * measured noise),
    /// capped at maxJitterDiameters.
    public var minJitterDiameters = 0.3
    public var maxJitterDiameters = 0.6
    public var noiseMultiplier = 4.0
    /// Net forward displacement needed to confirm a stroke (provisional, tune on device).
    public var confirmForwardDiameters = 1.25
    /// Real displaced observations needed after motion onset before a stroke can be confirmed.
    public var minTrackObservations = 2
    /// Net displacement / total path length needed to confirm.
    public var minStraightness = 0.7
    /// With a target arrow set: largest angle between motion and target still counted. A roll that
    /// travels confirmForwardDiameters further off than this is kept as Needs review (never counted,
    /// never silently dropped), with its angle.
    public var maxOffTargetDegrees = 60.0
    /// With a target arrow set: motion back toward the golfer by more than this angle is rejected.
    public var wrongDirectionDegrees = 120.0
    /// Follow-through (after the decision; display and logging only): the ball is at rest when every
    /// observation over followStopWindow stays within followStopDiameters of their mean.
    public var followStopWindow = 0.5
    public var followStopDiameters = 0.2
    /// Follow-through ends when the ball is unseen this long (left the tracking area or hidden).
    public var followLossTimeout = 0.5
    /// Follow-through never runs longer than this.
    public var followMaxDuration = 12.0
    /// Faster apparent motion than this between two observations is treated as a detection jump.
    public var maxSpeedDiametersPerSecond = 150.0
    /// Relative diameter change tolerated for the same ball (bigger = lifted toward the camera).
    public var diameterTolerance = 0.35
    /// A candidate that stays within the jitter radius this long without confirming is an adjustment.
    public var stopWindow = 0.3
    /// A tracked candidate unseen this long ends the attempt (never counts on its own).
    public var candidateLossTimeout = 0.4
    /// A candidate that has not confirmed after this long is rejected.
    public var candidateMaxDuration = 4.0
    /// Ball unseen at address this long while Ready ends the arming cycle without a count.
    public var armedLossTimeout = 1.0
    /// Farthest the first displaced observation may be from the address.
    public var searchRadiusDiameters = 4.0
    /// After a confirmation, wait at least this long before looking for a fresh address.
    public var resetMinimum = 0.8
    /// v0.6 "no teleporting": a putted ball starts from rest, so its first displaced observation
    /// must be within max(launchMinStepDiameters, launchSpeedDiametersPerSecond × time since it was
    /// last seen at the address) of the address (and within searchRadiusDiameters). Stops a bright
    /// putter feature (alignment stripes, a white sight line) that appears away from the ball at
    /// contact from starting an attempt. 120 diameters/s is about 5 m/s, faster than any putt.
    public var launchMinStepDiameters = 1.0
    public var launchSpeedDiametersPerSecond = 120.0
    /// v0.6 "must keep moving": a confirmation (or off-target review) also needs the ball to have
    /// moved this much farther from the address after its first displaced observation, so an
    /// object that appears displaced and then sits still or comes back never counts.
    public var confirmTravelDiameters = 0.5

    public init() {}
}
