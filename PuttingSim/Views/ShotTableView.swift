import PuttCore
import SwiftUI

/// v0.7 putt table: every decided putt this session with its launch speed and start direction.
/// All numbers are ESTIMATES from the camera until checked against a ruler or launch monitor.
struct ShotTableView: View {
    @ObservedObject var viewModel: CounterViewModel
    @EnvironmentObject private var store: SessionStore
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section { summary } footer: {
                    Text("Estimates, not yet checked against a ruler or launch monitor. Speed is measured over the first 0.1 s after the ball leaves the putter. Direction is left or right of the aim, looking toward the hole.")
                }
                Section {
                    header
                    if rows.isEmpty {
                        Text("No putts measured yet this session.").foregroundStyle(.secondary)
                    }
                    ForEach(rows) { item in
                        line(item.number, item.row)
                            .swipeActions(edge: .trailing) {
                                if viewModel.isCounted(item.row.id) {
                                    Button("Not a putt") { viewModel.removeFromTable(item.row.id) }.tint(.red)
                                }
                            }
                    }
                }
            }
            .navigationTitle("Putts")
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
    }

    private struct Numbered: Identifiable {
        var number: Int
        var row: CounterViewModel.ShotRow
        var id: Int { row.id }
    }

    /// Newest first, numbered in the order they were hit.
    private var rows: [Numbered] {
        viewModel.shots.enumerated().map { Numbered(number: $0.offset + 1, row: $0.element) }.reversed()
    }

    private var countedShots: [CounterViewModel.ShotRow] {
        viewModel.shots.filter { viewModel.isCounted($0.id) }
    }

    @ViewBuilder private var summary: some View {
        let k = viewModel.mmPerPixel
        VStack(alignment: .leading, spacing: 6) {
            Text("\(store.current.putts.count) putts counted").font(.title3.bold())
            if let k, let s = SpeedSummary(countedShots.map { $0.metrics.speedMPH(mmPerPixel: k) }) {
                Text(String(format: "Ball speed %.1f mph ± %.1f (avg of %d)", s.mean, s.standardDeviation, s.count))
            } else {
                Text("Ball speed: waiting for a putt").foregroundStyle(.secondary)
            }
            if let d = SpeedSummary(countedShots.compactMap(\.degreesVsAim)) {
                Text(String(format: "Start direction %@ ± %.1f°", Self.direction(d.mean), d.standardDeviation))
            } else {
                Text("Start direction: set an aim to measure it").foregroundStyle(.secondary)
            }
            if let r = viewModel.ruler, let k, let pct = r.percentDifference(ballMMPerPixel: k) {
                Text(String(format: "Ruler check: ball scale %.1f%% %@ than the ruler", abs(pct), pct >= 0 ? "larger" : "smaller"))
                    .font(.footnote).foregroundStyle(abs(pct) <= 3 ? Color.green : Color.orange)
            }
            let fps = viewModel.stats.diagnostics.rates
            if fps.deliveredShort {
                Label(String(format: "Camera at %.0f fps, not %.0f: add light or use Auto exposure", fps.delivered, fps.requested),
                      systemImage: "exclamationmark.triangle.fill")
                    .font(.footnote).foregroundStyle(.orange)
            }
        }
        .monospacedDigit()
    }

    private var header: some View {
        HStack {
            Text("#").frame(width: 30, alignment: .leading)
            Text("Speed").frame(width: 70, alignment: .trailing)
            Text("Start").frame(width: 62, alignment: .trailing)
            Text("Roll seen").frame(width: 66, alignment: .trailing)
            Spacer()
            Text("Result")
        }
        .font(.caption.weight(.semibold))
        .foregroundStyle(.secondary)
    }

    private func line(_ number: Int, _ row: CounterViewModel.ShotRow) -> some View {
        let k = viewModel.mmPerPixel
        let m = row.metrics
        let counted = viewModel.isCounted(row.id)
        return HStack {
            Text("\(number)").frame(width: 30, alignment: .leading)
            Text(k.map { String(format: "%.1f mph", m.speedMPH(mmPerPixel: $0)) } ?? "–")
                .frame(width: 70, alignment: .trailing)
            Text(row.degreesVsAim.map(Self.direction) ?? "–").frame(width: 62, alignment: .trailing)
            Text(k.map { String(format: "%.0f in", m.rollSeenInches(mmPerPixel: $0)) } ?? "–")
                .frame(width: 66, alignment: .trailing)
            Spacer()
            Text(counted ? "Counted" : (m.outcome == .needsReview ? "Review" : "Removed"))
                .font(.caption)
                .foregroundStyle(counted ? Color.primary : Color.orange)
        }
        .font(.callout.monospacedDigit())
        .accessibilityElement(children: .combine)
    }

    /// "1.2° R", "0.4° L", "0.0°".
    static func direction(_ d: Double) -> String {
        let a = abs(d)
        if a < 0.05 { return "0.0°" }
        return String(format: "%.1f° %@", a, d > 0 ? "R" : "L")
    }
}
