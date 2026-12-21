import XCTest
@testable import PuttCore

final class CountLedgerTests: XCTestCase {
    private func confirmedAttempt(id: Int) -> AttemptRecord {
        let a = Address(center: .zero, diameter: 50, noiseDiameters: 0.01, jitterDiameters: 0.3, armedAt: 1)
        return AttemptRecord(id: id, outcome: .confirmed, reason: .confirmed, address: a, estimatedOnset: 2,
                             firstMotionTime: 2.01, decisionTime: 2.2, forwardDiameters: 1.4, pathDiameters: 1.4,
                             straightness: 1, observations: 5, confidence: 1, track: [])
    }

    func testDuplicateCallbackCannotDoubleCount() {
        var l = CountLedger()
        let a = confirmedAttempt(id: 7)
        XCTAssertTrue(l.recordConfirmed(a, wallTime: 100))
        XCTAssertFalse(l.recordConfirmed(a, wallTime: 100.01))
        XCTAssertEqual(l.count, 1)
        XCTAssertEqual(l.entries.count, 1)
    }

    func testEngineApplyIsIdempotentForTheSameOutput() {
        var l = CountLedger()
        let out = CountingEngine.Output(events: [.attemptClosed(confirmedAttempt(id: 3))], legacyPutt: false,
                                        legacyReady: false, time: 2.2, mode: .classifier)
        XCTAssertEqual(CountingEngine.apply(out, to: &l, wallTime: 1), 1)
        XCTAssertEqual(CountingEngine.apply(out, to: &l, wallTime: 1), 0)   // duplicate delivery
        XCTAssertEqual(l.count, 1)
    }

    func testNonConfirmedOutcomesNeverCount() {
        var l = CountLedger()
        var a = confirmedAttempt(id: 1)
        a.outcome = .needsReview
        XCTAssertFalse(l.recordConfirmed(a, wallTime: 0))
        a.outcome = .rejected
        XCTAssertFalse(l.recordConfirmed(a, wallTime: 0))
        XCTAssertEqual(l.count, 0)
    }

    func testManualCorrectionsAppendWithReasonAndPreserveRawEvents() {
        var l = CountLedger()
        l.recordConfirmed(confirmedAttempt(id: 1), wallTime: 10)
        l.recordConfirmed(confirmedAttempt(id: 2), wallTime: 20)
        XCTAssertEqual(l.lastUncorrectedAutoID, 2)
        XCTAssertTrue(l.removeManual(reason: "false count: adjustment", attemptID: 2, wallTime: 21))
        XCTAssertEqual(l.lastUncorrectedAutoID, 1)
        l.addManual(reason: "missed putt", wallTime: 30)
        XCTAssertEqual(l.count, 2)
        XCTAssertEqual(l.entries.map(\.kind), [.auto, .auto, .manualRemove, .manualAdd])
        XCTAssertEqual(l.entries[1].attemptID, 2)               // raw auto entry untouched
        XCTAssertEqual(l.entries[1].reason, "confirmed")
        XCTAssertEqual(l.entries[2].reason, "false count: adjustment")
        XCTAssertTrue(l.csv().contains("manualRemove,2,"))
    }

    func testRemoveAtZeroIsRefused() {
        var l = CountLedger()
        XCTAssertFalse(l.removeManual(reason: "x", wallTime: 0))
        XCTAssertEqual(l.count, 0)
        XCTAssertTrue(l.entries.isEmpty)
    }

    func testLegacyIDsNeverCollideWithClassifierIDs() {
        var l = CountLedger()
        l.recordLegacy(wallTime: 0, captureTime: 1)
        l.recordLegacy(wallTime: 1, captureTime: 2)
        l.recordConfirmed(confirmedAttempt(id: 1), wallTime: 3)
        XCTAssertEqual(l.entries.compactMap(\.attemptID), [-1, -2, 1])
        XCTAssertEqual(l.count, 3)
    }

    func testCodableRoundTrip() throws {
        var l = CountLedger()
        l.recordConfirmed(confirmedAttempt(id: 4), wallTime: 5)
        l.addManual(reason: "missed", wallTime: 6)
        let back = try JSONDecoder().decode(CountLedger.self, from: JSONEncoder().encode(l))
        XCTAssertEqual(back, l)
    }
}

final class EventLogExportTests: XCTestCase {
    func testExportContainsAllFilesAndRows() {
        var b = TraceBuilder(fps: 60, seed: 2)
        b.hold(0.3)
        b.place(TraceBuilder.center)
        b.hold(1.0)
        b.move(to: TraceBuilder.center + Vec2(20, 0), over: 0.1)   // adjustment
        b.hold(1.2)
        b.roll(direction: Vec2(1, 0), speedDiamPerSec: 15, seconds: 1)
        let (r, cls) = runClassifier(b.frames)
        let files = EventLogExport.files(decisions: cls.log.records, attempts: r.attempts, ledger: r.ledger,
                                         config: cls.config, mode: .classifier, target: cls.target, appVersion: "test")
        XCTAssertEqual(Set(files.keys), ["decisions.csv", "attempts.csv", "ledger.csv", "tracks.csv", "meta.json"])
        let attemptLines = files["attempts.csv"]!.split(separator: "\n")
        XCTAssertEqual(attemptLines.count, 1 + r.attempts.count)
        XCTAssertTrue(files["attempts.csv"]!.contains(",adjustment,"))
        XCTAssertTrue(files["attempts.csv"]!.contains(",confirmed,confirmed,"))
        XCTAssertTrue(files["meta.json"]!.contains("\"count\" : 1"))
        XCTAssertTrue(files["meta.json"]!.contains("confirmForwardDiameters"))
    }
}
