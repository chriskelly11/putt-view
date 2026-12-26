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
    @State private var showSetup = false
    @State private var showReview = false
    @State private var showShots = false
    @State private var confirmEnd = false
    @Environment(\.scenePhase) private var scenePhase
    @ScaledMetric(relativeTo: .body) private var barThickness: CGFloat = 64

    var body: some View {
        GeometryReader { geo in
            let plan = viewModel.plan
            ZStack(alignment: .topLeading) {
                CameraPreview(viewModel: viewModel)
                ZoneOverlay(viewModel: viewModel)
                if viewModel.showFrameGuides, let roi = viewModel.roiViewRect {
                    Rectangle()
                        .stroke(.yellow, style: StrokeStyle(lineWidth: 1.5, dash: [8, 6]))
                        .frame(width: roi.width, height: roi.height)
                        .position(x: roi.midX, y: roi.midY)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }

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

                // Result of the last decided putt, under the status bar. Display only.
                if let card = viewModel.resultCard {
                    Text(card)
                        .font(.caption.monospacedDigit())
                        .lineLimit(2)
                        .minimumScaleFactor(0.7)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 10))
                        .frame(maxWidth: plan.statusBar.width)
                        .position(x: plan.statusBar.midX, y: plan.statusBar.maxY + 26)
                        .allowsHitTesting(false)
                        .accessibilityLabel("Last putt: \(card)")
                }

                // Needs review: stays until answered, so there is time to put the putter down.
                if let r = viewModel.pendingReview {
                    VStack(spacing: 8) {
                        Text("Needs review #\(r.id): \(CounterViewModel.reasonText(r)). Was it a putt?")
                            .font(.footnote.weight(.semibold))
                            .multilineTextAlignment(.center)
                            .fixedSize(horizontal: false, vertical: true)
                        HStack(spacing: 10) {
                            Button { viewModel.acceptPendingReview() } label: {
                                Text("Count it").frame(maxWidth: .infinity, minHeight: 44)
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(.orange)
                            Button { viewModel.dismissPendingReview() } label: {
                                Text("Not a putt").frame(maxWidth: .infinity, minHeight: 44)
                            }
                            .buttonStyle(.bordered)
                        }
                        .font(.body.weight(.semibold))
                    }
                    .padding(12)
                    .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 14))
                    .overlay(RoundedRectangle(cornerRadius: 14).stroke(.orange, lineWidth: 2))
                    .frame(maxWidth: min(geo.size.width - 24, 380))
                    .position(x: plan.controlBar.midX, y: plan.controlBar.minY - 70)
                }

                // Offer to set the aim from the last putts (aim = any).
                if viewModel.aimSuggestion != nil {
                    VStack(spacing: 8) {
                        Text(viewModel.aimSuggestionText)
                            .font(.footnote)
                            .multilineTextAlignment(.center)
                            .fixedSize(horizontal: false, vertical: true)
                        HStack(spacing: 8) {
                            Button("Use it") { viewModel.acceptAimSuggestion(flip: false) }
                                .buttonStyle(.borderedProminent)
                            Button("Flip") { viewModel.acceptAimSuggestion(flip: true) }
                                .buttonStyle(.bordered)
                            Button("Not now") { viewModel.dismissAimSuggestion() }
                                .buttonStyle(.bordered)
                        }
                        .font(.footnote.weight(.semibold))
                    }
                    .padding(12)
                    .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 14))
                    .frame(maxWidth: min(geo.size.width - 24, 380))
                    .position(x: plan.controlBar.midX,
                              y: plan.controlBar.minY - (viewModel.pendingReview == nil ? 70 : 190))
                }

                // Ruler check (testing): catches the two taps, shows what to tap and the first point.
                if viewModel.rulerTapStep > 0 {
                    Color.black.opacity(0.001)
                        .contentShape(Rectangle())
                        .onTapGesture(coordinateSpace: .local) { p in viewModel.rulerTapped(at: p) }
                    if let a = viewModel.rulerFirstTap, let p = viewModel.viewPoint(fromBuffer: a) {
                        Circle().stroke(.yellow, lineWidth: 3).frame(width: 22, height: 22)
                            .position(p).allowsHitTesting(false)
                    }
                    VStack(spacing: 8) {
                        Text(viewModel.rulerTapStep == 1
                             ? "Ruler check: tap the first mark (e.g. 6 ft)"
                             : "Now tap the second mark (e.g. 5.5 ft)")
                            .font(.footnote.weight(.semibold))
                        Button("Cancel") { viewModel.cancelRuler() }.buttonStyle(.bordered)
                    }
                    .padding(12)
                    .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 14))
                    .position(x: plan.controlBar.midX, y: plan.controlBar.minY - 70)
                }
                if let r = viewModel.ruler, viewModel.rulerTapStep == 0,
                   let a = viewModel.viewPoint(fromBuffer: r.a), let b = viewModel.viewPoint(fromBuffer: r.b) {
                    Path { p in p.move(to: a); p.addLine(to: b) }
                        .stroke(.yellow.opacity(0.7), style: StrokeStyle(lineWidth: 2, dash: [6, 4]))
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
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
        .sheet(isPresented: $showSetup) {
            SetupView(viewModel: viewModel)
        }
        .sheet(isPresented: $showShots) {
            ShotTableView(viewModel: viewModel).environmentObject(store)
        }
        .alert("Distance between the two marks", isPresented: $viewModel.showRulerLength) {
            TextField("inches", text: $viewModel.rulerLengthInches).keyboardType(.decimalPad)
            Button("Save") { viewModel.finishRuler() }
            Button("Cancel", role: .cancel) { viewModel.cancelRuler() }
        } message: {
            Text("In inches. The mat's 6 ft to 5.5 ft marks are 6 inches apart.")
        }
        .sheet(isPresented: $showReview) {
            ReviewView(viewModel: viewModel).environmentObject(store)
        }
        .confirmationDialog("End this session and export it?", isPresented: $confirmEnd, titleVisibility: .visible) {
            Button("End & export") { viewModel.endAndExport() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Clips are finished, packed into one ZIP in Files > Putt Counter > exports, and a new session starts.")
        }
        .onChange(of: scenePhase) { _, phase in viewModel.scenePhaseChanged(phase) }
    }

    private var recColor: Color {
        switch viewModel.research.health {
        case .recording: return .red
        case .warmingUp: return .orange
        case .storageLow, .failed: return .yellow
        case .off: return .gray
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

            VStack(spacing: 2) {
                Text(viewModel.research.health.label)
                    .font(.caption2.weight(.semibold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 3)
                    .background(recColor.opacity(0.35), in: Capsule())
                    .accessibilityLabel("Research: \(viewModel.research.health.label)")
                if let p = viewModel.practiceLabel {
                    Text(p).font(.caption2).lineLimit(1).minimumScaleFactor(0.6)
                        .accessibilityLabel("Block \(p)")
                }
                // PV-502 compact HUD, inside the existing bar so the square and putting area stay clear.
                Button { viewModel.drawerOpen.toggle() } label: {
                    let diag = viewModel.stats.diagnostics
                    HStack(spacing: 2) {
                        if !diag.warnings.isEmpty { Image(systemName: "exclamationmark.triangle.fill") }
                        Text(diag.hudText)
                    }
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(diag.warnings.isEmpty ? Color.white.opacity(0.85) : Color.orange)
                    .lineLimit(1)
                    .minimumScaleFactor(0.5)
                    .frame(maxWidth: 110)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Camera: \(viewModel.stats.diagnostics.hudText)\(viewModel.stats.diagnostics.warnings.isEmpty ? "" : ", \(viewModel.stats.diagnostics.warnings.count) warnings")")
                .accessibilityHint("Shows camera details")
            }

            VStack(spacing: -2) {
                Text("\(store.current.putts.count)")
                    .font(.system(.largeTitle, design: .rounded).weight(.bold))
                    .monospacedDigit()
                    .minimumScaleFactor(0.5)
                Text("putts").font(.caption2).foregroundStyle(.secondary)
            }
            .contentShape(Rectangle())
            .onTapGesture { showShots = true }
            .accessibilityElement(children: .combine)
            .accessibilityLabel("\(store.current.putts.count) putts this session")
            .accessibilityHint("Shows the putt table")
            .accessibilityAddTraits(.isButton)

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
            roundButton(viewModel.aim.symbol, label: viewModel.aim.label) { viewModel.cycleAim() }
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
            Button { showShots = true } label: { Label("Putt table", systemImage: "tablecells") }
            Button { showSetup = true } label: { Label("Setup", systemImage: "slider.horizontal.3") }
            Button { viewModel.saveRecent() } label: { Label("Save recent attempt", systemImage: "film") }
            Button { showReview = true } label: { Label("Review attempts", systemImage: "checklist") }
            Button { confirmEnd = true } label: {
                Label(viewModel.exportInProgress ? "Exporting…" : "End & export", systemImage: "shippingbox")
            }
            .disabled(viewModel.exportInProgress)
            Divider()
            Button { showHistory = true } label: { Label("History", systemImage: "clock.arrow.circlepath") }
            Button { viewModel.exportLog() } label: { Label("Export event log", systemImage: "square.and.arrow.up") }
            Button { viewModel.saveSnapshot() } label: { Label("Save snapshot", systemImage: "camera.viewfinder") }
            Button { viewModel.relearnMat() } label: { Label("Relearn mat", systemImage: "arrow.clockwise") }
            Button { viewModel.startRuler() } label: { Label("Ruler check (testing)", systemImage: "ruler") }
            if viewModel.learnedAim != nil {
                Button { viewModel.clearLearnedAim() } label: { Label("Clear learned aim", systemImage: "scope") }
            }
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
            Text(String(format: "View change %.0f%% · Vision trajectory %@",
                        s.sceneChange * 100, s.lastTrajectory))
            Text("Auto \(ledger.autoCount) · added \(ledger.manualAdds) · removed \(ledger.manualRemoves) · needs review \(viewModel.needsReviewCount)")
            Text(viewModel.mappingCheck)
            Text(String(format: "Preview rotation %@ · conversion %@ · %@",
                        viewModel.connectionRotation.map { String(format: "%.0f°", $0) } ?? "unknown",
                        viewModel.conversionUsed, viewModel.aim.label))
            Text(String(format: "Research %@ · clips %d saved / %d incomplete / %d failed · %.0f MB · history %.0f s",
                        viewModel.research.health.label, viewModel.research.counts.saved,
                        viewModel.research.counts.incomplete, viewModel.research.counts.failed,
                        Double(viewModel.research.bytesOnDisk) / 1_048_576, viewModel.research.historySeconds))
            // PV-502 detailed camera diagnostics.
            Text("Camera").font(.caption.weight(.bold)).padding(.top, 2)
            ForEach(s.diagnostics.warnings, id: \.self) { w in
                Label(w, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            }
            ForEach(s.diagnostics.detailLines, id: \.self) { Text($0) }
            Text(String(format: "Memory %.0f MB", viewModel.memorySamplesMB.last ?? 0))
            if let last = viewModel.recentAttempts.last {
                Text(String(format: "Last attempt #%d %@ (%@) · %.2f diam · %d obs · %.0f ms latency%@",
                            last.id, last.outcome.rawValue, last.reason.rawValue, last.forwardDiameters,
                            last.observations, last.decisionLatency * 1000,
                            last.offAimDegrees.map { String(format: " · %.0f° off aim", $0) } ?? ""))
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
