import Foundation
import PuttCore

/// One practice session: every counted putt plus the append-only ledger of count changes.
/// `putts` and the three counters are kept for History and v0.2 data; the ledger is the
/// source of truth from v0.3 (automatic events are never edited, corrections are appended).
struct PuttSession: Codable, Identifiable {
    var id = UUID()
    var start: Date
    var end: Date?
    var putts: [Date] = []
    var autoDetected: Int = 0
    var manualAdds: Int = 0
    var manualRemoves: Int = 0
    var ledger = CountLedger()
    /// Every closed attempt (tracks stripped), with the intended block at the time.
    var attempts: [SessionAttempt] = []
    /// Later changes of intended block; originals are never edited.
    var reclassifications: [Reclassification] = []
    var practice: String = "free"

    var duration: TimeInterval { (end ?? Date()).timeIntervalSince(start) }

    init(start: Date) {
        self.start = start
    }

    /// Intended block after any reclassification.
    func block(for attemptID: Int) -> String? {
        reclassifications.last(where: { $0.attemptID == attemptID })?.block ??
            attempts.first(where: { $0.record.id == attemptID })?.block
    }

    private enum CodingKeys: String, CodingKey {
        case id, start, end, putts, autoDetected, manualAdds, manualRemoves, ledger, attempts, reclassifications, practice
    }

    // v0.2 files have no ledger: decode what is there and default the rest.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        start = try c.decode(Date.self, forKey: .start)
        end = try c.decodeIfPresent(Date.self, forKey: .end)
        putts = try c.decodeIfPresent([Date].self, forKey: .putts) ?? []
        autoDetected = try c.decodeIfPresent(Int.self, forKey: .autoDetected) ?? 0
        manualAdds = try c.decodeIfPresent(Int.self, forKey: .manualAdds) ?? 0
        manualRemoves = try c.decodeIfPresent(Int.self, forKey: .manualRemoves) ?? 0
        ledger = try c.decodeIfPresent(CountLedger.self, forKey: .ledger) ?? CountLedger()
        attempts = try c.decodeIfPresent([SessionAttempt].self, forKey: .attempts) ?? []
        reclassifications = try c.decodeIfPresent([Reclassification].self, forKey: .reclassifications) ?? []
        practice = try c.decodeIfPresent(String.self, forKey: .practice) ?? "free"
    }
}

struct SessionAttempt: Codable, Identifiable {
    var record: AttemptRecord
    var block: String?
    var id: Int { record.id }
}

struct Reclassification: Codable {
    var attemptID: Int
    var block: String
    var wallTime: Double
}

final class SessionStore: ObservableObject {
    @Published private(set) var sessions: [PuttSession] = []
    @Published private(set) var current: PuttSession
    /// Next classifier attempt ID, unique across sessions on this install.
    private(set) var nextAttemptID = 1

    private let url: URL

    init() {
        url = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("sessions.json")
        current = PuttSession(start: Date())
        load()
    }

    /// Applies one frame's count decisions (the only way an automatic count is added).
    /// Returns how many putts were added; duplicates of an attempt ID add nothing.
    @discardableResult
    func apply(_ out: CountingEngine.Output) -> Int {
        let added = CountingEngine.apply(out, to: &current.ledger, wallTime: Date().timeIntervalSince1970)
        guard added > 0 else { return 0 }
        for _ in 0..<added { current.putts.append(Date()) }
        current.autoDetected += added
        save()
        return added
    }

    func recordAttempt(_ a: AttemptRecord, block: String?) {
        guard !current.attempts.contains(where: { $0.record.id == a.id }) else { return }
        var stripped = a
        stripped.track = []
        current.attempts.append(SessionAttempt(record: stripped, block: block))
        save()
    }

    func reclassify(attemptID: Int, block: String) {
        current.reclassifications.append(Reclassification(attemptID: attemptID, block: block,
                                                          wallTime: Date().timeIntervalSince1970))
        save()
    }

    func setPractice(_ name: String) {
        current.practice = name
        save()
    }

    func noteAttemptID(_ id: Int) {
        if id + 1 > nextAttemptID {
            nextAttemptID = id + 1
            save()
        }
    }

    func addManual(reason: String, attemptID: Int? = nil) {
        current.ledger.addManual(reason: reason, attemptID: attemptID, wallTime: Date().timeIntervalSince1970)
        current.putts.append(Date())
        current.manualAdds += 1
        save()
    }

    func removeManual(reason: String, attemptID: Int? = nil) {
        guard !current.putts.isEmpty else { return }
        current.ledger.removeManual(reason: reason, attemptID: attemptID, wallTime: Date().timeIntervalSince1970)
        current.putts.removeLast()
        current.manualRemoves += 1
        save()
    }

    func endSession() {
        if !current.putts.isEmpty || !current.ledger.entries.isEmpty {
            var finished = current
            finished.end = Date()
            sessions.insert(finished, at: 0)
        }
        current = PuttSession(start: Date())
        save()
    }

    // MARK: - Persistence

    private struct Saved: Codable {
        var sessions: [PuttSession]
        var current: PuttSession
        var nextAttemptID: Int?
    }

    private func load() {
        guard let data = try? Data(contentsOf: url),
              let saved = try? JSONDecoder().decode(Saved.self, from: data) else { return }
        sessions = saved.sessions
        current = saved.current
        let maxSeen = (saved.sessions + [saved.current]).map(\.ledger.maxAttemptID).max() ?? 0
        nextAttemptID = max(saved.nextAttemptID ?? 1, maxSeen + 1)
    }

    private func save() {
        let saved = Saved(sessions: sessions, current: current, nextAttemptID: nextAttemptID)
        guard let data = try? JSONEncoder().encode(saved) else { return }
        try? data.write(to: url, options: .atomic)
    }
}
