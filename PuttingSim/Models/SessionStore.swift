import Foundation

/// One practice session: every counted putt plus how many counts were corrected by hand.
/// The correction counts are the accuracy data for the detector.
struct PuttSession: Codable, Identifiable {
    var id = UUID()
    var start: Date
    var end: Date?
    var putts: [Date] = []
    var autoDetected: Int = 0
    var manualAdds: Int = 0
    var manualRemoves: Int = 0

    var duration: TimeInterval { (end ?? Date()).timeIntervalSince(start) }
}

final class SessionStore: ObservableObject {
    @Published private(set) var sessions: [PuttSession] = []
    @Published private(set) var current: PuttSession

    private let url: URL

    init() {
        url = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("sessions.json")
        current = PuttSession(start: Date())
        load()
    }

    func addPutt(auto: Bool) {
        current.putts.append(Date())
        if auto { current.autoDetected += 1 } else { current.manualAdds += 1 }
        save()
    }

    func removePutt() {
        guard !current.putts.isEmpty else { return }
        current.putts.removeLast()
        current.manualRemoves += 1
        save()
    }

    func endSession() {
        if !current.putts.isEmpty {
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
    }

    private func load() {
        guard let data = try? Data(contentsOf: url),
              let saved = try? JSONDecoder().decode(Saved.self, from: data) else { return }
        sessions = saved.sessions
        current = saved.current
    }

    private func save() {
        guard let data = try? JSONEncoder().encode(Saved(sessions: sessions, current: current)) else { return }
        try? data.write(to: url, options: .atomic)
    }
}
