import Foundation

/// One classifier transition: time, state change, attempt, confidence, movement and why.
public struct DecisionRecord: Codable, Equatable, Sendable {
    public var time: Double
    public var from: ClassifierState
    public var to: ClassifierState
    public var attemptID: Int?
    public var confidence: Double?
    public var movementDiameters: Double?
    public var reason: DecisionReason

    public static let csvHeader = "time_s,from,to,attempt_id,confidence,movement_diam,reason"

    public var csvRow: String {
        [String(format: "%.6f", time), from.rawValue, to.rawValue,
         attemptID.map(String.init) ?? "",
         confidence.map { String(format: "%.3f", $0) } ?? "",
         movementDiameters.map { String(format: "%.3f", $0) } ?? "",
         reason.rawValue].joined(separator: ",")
    }
}

/// Bounded in-memory log of recent decisions (oldest dropped first).
public final class DecisionLog {
    public let capacity: Int
    public private(set) var records: [DecisionRecord] = []
    public private(set) var droppedCount = 0

    public init(capacity: Int = 2000) {
        self.capacity = max(1, capacity)
    }

    public func append(_ r: DecisionRecord) {
        records.append(r)
        if records.count > capacity {
            let extra = records.count - capacity
            records.removeFirst(extra)
            droppedCount += extra
        }
    }

    public func csv() -> String {
        ([DecisionRecord.csvHeader] + records.map(\.csvRow)).joined(separator: "\n") + "\n"
    }
}
