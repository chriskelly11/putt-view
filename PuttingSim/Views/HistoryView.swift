import SwiftUI

struct HistoryView: View {
    @EnvironmentObject private var store: SessionStore
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section("Today's total") {
                    Text("\(todayTotal) putts").font(.title2.bold())
                }
                Section("Current session") {
                    row(store.current)
                }
                if !store.sessions.isEmpty {
                    Section("Past sessions") {
                        ForEach(store.sessions) { row($0) }
                    }
                }
            }
            .navigationTitle("History")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }

    private var todayTotal: Int {
        let all = store.sessions + [store.current]
        return all.flatMap(\.putts).filter { Calendar.current.isDateInToday($0) }.count
    }

    private func row(_ s: PuttSession) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(s.start, style: .date)
                Text(s.start, style: .time)
                Spacer()
                Text("\(s.putts.count) putts").bold()
            }
            Text(detail(s)).font(.caption).foregroundStyle(.secondary)
        }
    }

    private func detail(_ s: PuttSession) -> String {
        let minutes = max(s.duration / 60, 0.01)
        let rate = Double(s.putts.count) / minutes
        let corrections = s.manualAdds + s.manualRemoves
        let accuracy = s.autoDetected > 0
            ? String(format: "%.0f%%", 100 * Double(max(0, s.autoDetected - s.manualRemoves)) / Double(s.autoDetected + s.manualAdds))
            : "n/a"
        return String(format: "%.0f min · %.1f putts/min · %d corrections · detector %@", minutes, rate, corrections, accuracy)
    }
}
