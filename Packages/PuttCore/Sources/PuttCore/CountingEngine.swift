import Foundation

public enum CountingMode: String, Codable, CaseIterable, Sendable {
    /// v0.3 stroke classifier (default).
    case classifier
    /// v0.2 square-only counter, kept as a fallback.
    case legacy
}

/// The production decision path: observations in, count decisions out. The app's camera queue
/// calls `process`; the main thread applies the result with `apply(_:to:)`. Tests drive the
/// same two calls. Rendering, saving and recording never touch the count.
public final class CountingEngine {
    public let classifier: StrokeClassifier
    public let legacy = LegacyCounter()
    public var mode: CountingMode

    public struct Output: Equatable, Sendable {
        public var events: [ClassifierEvent]
        /// The v0.2 counter fired on this frame (always computed, for side-by-side logs).
        public var legacyPutt: Bool
        public var legacyReady: Bool
        public var time: Double
        public var mode: CountingMode

        public var confirmedAttempts: [AttemptRecord] {
            events.compactMap { if case .attemptClosed(let a) = $0, a.outcome == .confirmed { return a } else { return nil } }
        }
    }

    public init(mode: CountingMode = .classifier, config: ClassifierConfig = ClassifierConfig(),
                target: Vec2? = nil, nextAttemptID: Int = 1) {
        self.mode = mode
        classifier = StrokeClassifier(config: config, target: target, nextAttemptID: nextAttemptID)
    }

    public func process(_ obs: FrameObservation) -> Output {
        let events = classifier.process(obs)
        let l = legacy.process(obs)
        return Output(events: events, legacyPutt: l == .putt, legacyReady: l == .ballReady, time: obs.time, mode: mode)
    }

    /// Applies one frame's decisions to the ledger. Returns the number of putts added.
    /// Idempotent per attempt ID, so a duplicated callback cannot double count.
    @discardableResult
    public static func apply(_ out: Output, to ledger: inout CountLedger, wallTime: Double) -> Int {
        switch out.mode {
        case .classifier:
            return out.confirmedAttempts.reduce(0) { $0 + (ledger.recordConfirmed($1, wallTime: wallTime) ? 1 : 0) }
        case .legacy:
            guard out.legacyPutt else { return 0 }
            ledger.recordLegacy(wallTime: wallTime, captureTime: out.time)
            return 1
        }
    }
}
