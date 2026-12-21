import PuttCore
import SwiftUI
import UIKit

/// Camera-first layout (PV-032). The preview fills the screen. Default chrome is a compact status
/// bar on one edge (state, recording health, count) and a control bar on the other. Telemetry lives
/// in a collapsed drawer. Nothing default may cover the placement square plus one ball radius:
/// OverlayLayout (PuttCore, unit-tested) decides every position.
struct CounterView: View {
    @EnvironmentObject private var store: SessionStore
    @StateObject private var viewModel = CounterViewModel()
    @State private var showHistory = false
    @ScaledMetric(relativeTo: .body) private var barThickness: CGFloat = 64

    var body: some View {
        GeometryReader { geo in
            let plan = viewModel.plan
            ZStack(alignment: .topLeading) {
                CameraPreview(viewModel: viewModel)
                ZoneOverlay(viewModel: viewModel)

                statusBar(plan)
                    .frame(width: plan.statusBar.width, height: plan.statusBar.height)
                    .position(x: plan.statusBar.midX, y: plan.statusBar.midY)

                controlBar(plan)
                    .frame(width: plan.controlBar.width, height: plan.controlBar.height)
                    .position(x: plan.controlBar.midX, y: plan.controlBar.midY)

                if let d = plan.drawer {
                    ScrollView { diagnostics.padding(12) }
                        .frame(width: d.width, height: d.height)
                        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 14))
                        .position(x: d.midX, y: d.midY)
                }

                if let toast = viewModel.toast, let t = plan.toast {
                    Text(toast)
                        .font(.footnote)
                        .lineLimit(2)
                        .minimumScaleFactor(0.7)
                        .padding(.horizontal, 10)
                        .frame(maxWidth: t.width, maxHeight: t.height)
                        .background(.ultraThinMaterial, in: Capsule())
                        .position(x: t.midX, y: t.midY)
                        .allowsHitTesting(false)
                }

                if let error = viewModel.cameraError {
                    Text(error)
                        .padding()
                        .background(.red.opacity(0.85), in: RoundedRectangle(cornerRadius: 12))
                        .padding()
                        .frame(width: geo.size.width)
                        .position(x: geo.size.width / 2, y: plan.controlBar.minY - 80)
                }
            }
            .frame(width: geo.size.width, height: geo.size.height)
            .onAppear {
                viewModel.store = store
                viewModel.safeInsets = Self.windowInsets()
                viewModel.barThickness = Double(barThickness)
                viewModel.start(viewSize: geo.size)
            }
            .onChange(of: geo.size) { _, newSize in
                viewModel.viewSize = newSize
                viewModel.safeInsets = Self.windowInsets()
                viewModel.pushZone()
            }
            .onChange(of: barThickness) { _, v in
                viewModel.barThickness = Double(v)
                viewModel.pushZone()
            }
        }
        .ignoresSafeArea()
        .sheet(isPresented: $showHistory) {
            HistoryView().environmentObject(store)
        }
        .sheet(isPresented: Binding(get: { viewModel.drawerOpen && viewModel.plan.drawerAsSheet },
                                    set: { if !$0 { viewModel.drawerOpen = false } })) {
            ScrollView { diagnostics.padding() }
                .presentationDetents([.medium, .large])
        }
        .sheet(isPresented: $viewModel.showShare) {
            ActivityView(items: viewModel.exportURLs)
        }
    }

    // MARK: - Bars

    private func barStack<Content: View>(_ plan: OverlayLayout, @ViewBuilder _ content: () -> Content) -> some View {
        let layout = plan.isLandscape ? AnyLayout(VStackLayout(spacing: 8)) : AnyLayout(HStackLayout(spacing: 8))
        return layout { content() }
            .padding(.horizontal, plan.isLandscape ? 4 : 10)
            .padding(.vertical, plan.isLandscape ? 10 : 4)
    }

    private func statusBar(_ plan: OverlayLayout) -> some View {
        let s = viewModel.status
        return barStack(plan) {
            HStack(spacing: 6) {
                Circle().fill(s.color).frame(width: 12, height: 12)
                Text(plan.toast == nil ? (viewModel.toast ?? s.text) : s.text)
                    .font(.headline)
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(s.color.opacity(0.25), in: Capsule())
            .overlay(Capsule().stroke(s.color, lineWidth: 1.5))
            .accessibilityElement(children: .combine)
            .accessibilityLabel("Status: \(s.text)")

            Spacer(minLength: 4)

            Text("REC off")
                .font(.caption2.weight(.semibold))
                .padding(.horizontal, 6)
                .padding(.vertical, 3)
                .background(.gray.opacity(0.35), in: Capsule())
                .accessibilityLabel("Research recording off")

            VStack(spacing: -2) {
                Text("\(store.current.putts.count)")
                    .font(.system(.largeTitle, design: .rounded).weight(.bold))
                    .monospacedDigit()
                    .minimumScaleFactor(0.5)
                Text("putts").font(.caption2).foregroundStyle(.secondary)
            }
            .accessibilityElement(children: .combine)
            .accessibilityLabel("\(store.current.putts.count) putts this session")

            Button { viewModel.drawerOpen.toggle() } label: {
                Image(systemName: viewModel.drawerOpen ? "chevron.up.circle.fill" : "info.circle")
                    .font(.title2)
                    .frame(width: 44, height: 44)
            }
            .accessibilityLabel(viewModel.drawerOpen ? "Hide details" : "Show details")
        }
        .background(.black.opacity(0.35), in: RoundedRectangle(cornerRadius: 14))
    }

    private func controlBar(_ plan: OverlayLayout) -> some View {
        barStack(plan) {
            roundButton("minus", label: "Remove one putt") { viewModel.removeManual(reason: "False count") }
                .contextMenu {
                    Button("False count") { viewModel.removeManual(reason: "False count") }
                    Button("Adjustment was counted") { viewModel.removeManual(reason: "Adjustment counted") }
                    Button("Pickup was counted") { viewModel.removeManual(reason: "Pickup counted") }
                    Button("Counted twice") { viewModel.removeManual(reason: "Duplicate count") }
                }
            Spacer(minLength: 2)
            roundButton(viewModel.paused ? "play.fill" : "pause.fill",
                        label: viewModel.paused ? "Resume counting" : "Pause counting") { viewModel.togglePause() }
            roundButton(viewModel.aim.symbol, label: viewModel.aim.label) { viewModel.aim = viewModel.aim.next }
            moreMenu
            Spacer(minLength: 2)
            roundButton("plus", label: "Add one putt") { viewModel.addManual(reason: "Missed putt") }
                .contextMenu {
                    Button("Missed putt") { viewModel.addManual(reason: "Missed putt") }
                    if let id = viewModel.lastNeedsReviewID {
                        Button("Needs-review #\(id) was a putt") { viewModel.addManual(reason: "Needs-review attempt was a putt") }
                    }
                }
        }
        .background(.black.opacity(0.35), in: RoundedRectangle(cornerRadius: 14))
    }

    private var moreMenu: some View {
        Menu {
            Button { showHistory = true } label: { Label("History", systemImage: "clock.arrow.circlepath") }
            Button { viewModel.exportLog() } label: { Label("Export event log", systemImage: "square.and.arrow.up") }
            Button { viewModel.saveSnapshot() } label: { Label("Save snapshot", systemImage: "camera.viewfinder") }
            Button { viewModel.relearnMat() } label: { Label("Relearn mat", systemImage: "arrow.clockwise") }
            Toggle(isOn: $viewModel.soundOn) { Label("Sound", systemImage: "speaker.wave.2") }
            Picker("Counting", selection: $viewModel.mode) {
                Text("v0.3 stroke classifier").tag(CountingMode.classifier)
                Text("v0.2 fallback").tag(CountingMode.legacy)
            }
            Button(role: .destructive) { viewModel.newSession() } label: { Label("New session", systemImage: "plus.square") }
        } label: {
            Image(systemName: "ellipsis.circle")
                .font(.title2)
                .frame(width: 52, height: 52)
                .background(.ultraThinMaterial, in: Circle())
        }
        .accessibilityLabel("More")
    }

    private func roundButton(_ symbol: String, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.title2)
                .frame(width: 52, height: 52)
                .background(.ultraThinMaterial, in: Circle())
        }
        .accessibilityLabel(label)
    }

    // MARK: - Drawer

    private var diagnostics: some View {
        let s = viewModel.stats
        let ledger = store.current.ledger
        return VStack(alignment: .leading, spacing: 6) {
            Text(String(format: "%.1f fps · %@ · %dx%d", s.fps, s.mode == .classifier ? "v0.3 classifier" : "v0.2 fallback",
                        Int(s.bufferSize.x), Int(s.bufferSize.y)))
            Text("State \(s.classifierState.rawValue) · v0.2 \(s.legacyState) · detector \(s.phase.rawValue)")
            Text("Mat \(s.background) · cutoff \(s.threshold) · regions \(s.brightRegions) · candidates \(s.candidateCount)")
            if let b = s.ball {
                Text(String(format: "Ball %.0f px · round %.2f · shape %.2f", b.diameter, b.fill, b.aspect))
            } else {
                Text("Ball: none")
            }
            if let a = s.address {
                Text(String(format: "Address noise %.3f diam · move threshold %.2f diam", a.noiseDiameters, a.jitterDiameters))
            }
            Text(String(format: "View change %.0f%% · Vision saw %d of %d · last %@",
                        s.sceneChange * 100, viewModel.trajectoryConfirmed, viewModel.autoCountsThisRun, s.lastTrajectory))
            Text("Auto \(ledger.autoCount) · added \(ledger.manualAdds) · removed \(ledger.manualRemoves) · needs review \(viewModel.needsReviewCount)")
            Text(viewModel.mappingCheck)
            if let last = viewModel.recentAttempts.last {
                Text(String(format: "Last attempt #%d %@ (%@) · %.2f diam · %d obs · %.0f ms latency",
                            last.id, last.outcome.rawValue, last.reason.rawValue, last.forwardDiameters,
                            last.observations, last.decisionLatency * 1000))
            }
            HStack {
                Text("Ball brightness")
                Slider(value: $viewModel.brightnessDelta, in: 15...120, step: 1)
                Text("+\(Int(viewModel.brightnessDelta))").frame(width: 40)
            }
        }
        .font(.caption.monospacedDigit())
    }

    static func windowInsets() -> LayoutInsets {
        let window = UIApplication.shared.connectedScenes
            .compactMap { ($0 as? UIWindowScene)?.keyWindow }
            .first
        let i = window?.safeAreaInsets ?? .zero
        return LayoutInsets(top: Double(i.top), left: Double(i.left), bottom: Double(i.bottom), right: Double(i.right))
    }
}

/// UIKit share sheet for exported files.
struct ActivityView: UIViewControllerRepresentable {
    let items: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}
