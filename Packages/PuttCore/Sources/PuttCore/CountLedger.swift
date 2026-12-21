import Foundation

/// Append-only record of every count change in a session. The count is derived from it, so raw
/// automatic events are never edited: corrections are new entries with a reason.
public struct LedgerEntry: Codable, Equatable, Sendable {
    public enum Kind: String, Codable, Sendable {
        case auto
        case manualAdd
        case manualRemove
    }

    public var kind: Kind
    /// Classifier attempt ID for auto entries; for corrections, the attempt being corrected if known.
    public var attemptID: Int?
    /// Wall-clock time (seconds since 1970) the entry was made.
    public var wallTime: Double
    /// Capture-clock times for auto entries.
    public var estimatedOnset: Double?
    public var confirmationTime: Double?
    public var reason: String

    public init(kind: Kind, attemptID: Int?, wallTime: Double, estimatedOnset: Double? = nil,
                confirmationTime: Double? = nil, reason: String) {
        self.kind = kind
        self.attemptID = attemptID
        self.wallTime = wallTime
        self.estimatedOnset = estimatedOnset
        self.confirmationTime = confirmationTime
        self.reason = reason
    }
}

public struct CountLedger: Codable, Equatable, Sendable {
    public private(set) var entries: [LedgerEntry] = []

    public init() {}

    public var autoCount: Int { entries.filter { $0.kind == .auto }.count }
    public var manualAdds: Int { entries.filter { $0.kind == .manualAdd }.count }
    public var manualRemoves: Int { entries.filter { $0.kind == .manualRemove }.count }
    public var count: Int { max(0, autoCount + manualAdds - manualRemoves) }
    public var maxAttemptID: Int { entries.compactMap(\.attemptID).max() ?? 0 }

    /// Records a confirmed stroke. Returns false (and changes nothing) if this attempt ID was
    /// already counted, so a duplicate callback can never add a second putt.
    @discardableResult
    public mutating func recordConfirmed(_ attempt: AttemptRecord, wallTime: Double) -> Bool {
        guard attempt.outcome == .confirmed else { return false }
        guard !entries.contains(where: { $0.kind == .auto && $0.attemptID == attempt.id }) else { return false }
        entries.append(LedgerEntry(kind: .auto, attemptID: attempt.id, wallTime: wallTime,
                                   estimatedOnset: attempt.estimatedOnset,
                                   confirmationTime: attempt.decisionTime, reason: "confirmed"))
        return true
    }

    /// Records a v0.2-fallback count (no attempt record). Uses a negative ID space so it never
    /// collides with classifier attempt IDs.
    public mutating func recordLegacy(wallTime: Double, captureTime: Double) {
        let id = -((entries.compactMap(\.attemptID).filter { $0 < 0 }.map { -$0 }.max() ?? 0) + 1)
        entries.append(LedgerEntry(kind: .auto, attemptID: id, wallTime: wallTime,
                                   confirmationTime: captureTime, reason: "v0.2 fallback"))
    }

    public mutating func addManual(reason: String, attemptID: Int? = nil, wallTime: Double) {
        entries.append(LedgerEntry(kind: .manualAdd, attemptID: attemptID, wallTime: wallTime, reason: reason))
    }

    /// Returns false if the count is already zero.
    @discardableResult
    public mutating func removeManual(reason: String, attemptID: Int? = nil, wallTime: Double) -> Bool {
        guard count > 0 else { return false }
        entries.append(LedgerEntry(kind: .manualRemove, attemptID: attemptID, wallTime: wallTime, reason: reason))
        return true
    }

    /// The most recent auto entry not already corrected by a removal naming it.
    public var lastUncorrectedAutoID: Int? {
        let removed = Set(entries.filter { $0.kind == .manualRemove }.compactMap(\.attemptID))
        return entries.last(where: { $0.kind == .auto && !removed.contains($0.attemptID ?? Int.min) })?.attemptID
    }

    public static let csvHeader = "kind,attempt_id,wall_time,estimated_onset_s,confirmation_s,reason"

    public func csv() -> String {
        let rows = entries.map { e in
            [e.kind.rawValue, e.attemptID.map(String.init) ?? "", String(format: "%.3f", e.wallTime),
             e.estimatedOnset.map { String(format: "%.6f", $0) } ?? "",
             e.confirmationTime.map { String(format: "%.6f", $0) } ?? "",
             e.reason.replacingOccurrences(of: ",", with: ";")].joined(separator: ",")
        }
        return ([Self.csvHeader] + rows).joined(separator: "\n") + "\n"
    }
}
