import SwiftUI

struct CounterView: View {
    @EnvironmentObject private var store: SessionStore
    @StateObject private var viewModel = CounterViewModel()
    @State private var showHistory = false
    @State private var showDiagnostics = true

    var body: some View {
        ZStack {
            GeometryReader { geo in
                ZStack {
                    CameraPreview(viewModel: viewModel)
                    ZoneOverlay(viewModel: viewModel)
                }
                .onAppear {
                    viewModel.store = store
                    viewModel.start(viewSize: geo.size)
                }
            }
            .ignoresSafeArea()

            VStack(spacing: 12) {
                topBar
                if let toast = viewModel.toast {
                    Text(toast)
                        .font(.footnote)
                        .padding(8)
                        .background(.ultraThinMaterial, in: Capsule())
                }
                Spacer()
                bottomPanel
            }
            .padding()

            if let error = viewModel.cameraError {
                Text(error)
                    .padding()
                    .background(.red.opacity(0.85), in: RoundedRectangle(cornerRadius: 12))
                    .padding()
            }
        }
        .sheet(isPresented: $showHistory) {
            HistoryView().environmentObject(store)
        }
    }

    private var topBar: some View {
        HStack {
            Text(viewModel.stats.state.rawValue)
                .font(.headline)
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(color(for: viewModel.stats.state).opacity(0.85), in: Capsule())
                .foregroundStyle(.black)
            Spacer()
            Button { viewModel.saveSnapshot() } label: {
                Image(systemName: "camera.viewfinder").font(.title2)
            }
            .padding(10)
            .background(.ultraThinMaterial, in: Circle())
            Button { showHistory = true } label: {
                Image(systemName: "clock.arrow.circlepath").font(.title2)
            }
            .padding(10)
            .background(.ultraThinMaterial, in: Circle())
        }
    }

    private var bottomPanel: some View {
        VStack(spacing: 10) {
            HStack(alignment: .center, spacing: 24) {
                Button { viewModel.removeManual() } label: {
                    Image(systemName: "minus").font(.title).frame(width: 56, height: 56)
                }
                .background(.ultraThinMaterial, in: Circle())

                VStack(spacing: 0) {
                    Text("\(store.current.putts.count)")
                        .font(.system(size: 88, weight: .bold, design: .rounded))
                        .monospacedDigit()
                    Text("putts this session").font(.caption).foregroundStyle(.secondary)
                }

                Button { viewModel.addManual() } label: {
                    Image(systemName: "plus").font(.title).frame(width: 56, height: 56)
                }
                .background(.ultraThinMaterial, in: Circle())
            }

            if showDiagnostics { diagnostics }

            HStack {
                Button("Relearn mat") { viewModel.relearnMat() }
                Spacer()
                Button(showDiagnostics ? "Hide details" : "Details") { showDiagnostics.toggle() }
                Spacer()
                Button("New session") { store.endSession() }
            }
            .font(.callout.weight(.semibold))
        }
        .padding()
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 20))
    }

    private var diagnostics: some View {
        let s = viewModel.stats
        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Mat \(s.background) · cutoff \(s.threshold) · regions \(s.brightRegions)")
                Spacer()
                Text(String(format: "%.0f fps", s.fps))
            }
            .font(.caption.monospacedDigit())

            Group {
                if let b = s.blob {
                    Text(String(format: "Ball: size %.1f%% · round %.2f · shape %.2f", b.areaFraction * 100, b.fill, b.aspect))
                } else {
                    Text("Ball: none")
                }
            }
            .font(.caption.monospacedDigit())

            Text(String(format: "View change %.0f%% · last trajectory: %@ · Vision saw %d of %d",
                        s.sceneChange * 100, s.lastTrajectory,
                        viewModel.trajectoryConfirmed, viewModel.autoCountsThisRun))
                .font(.caption.monospacedDigit())

            HStack {
                Text("Ball brightness").font(.caption)
                Slider(value: $viewModel.brightnessDelta, in: 15...120, step: 1)
                Text("+\(Int(viewModel.brightnessDelta))")
                    .font(.caption.monospacedDigit())
                    .frame(width: 40)
            }

            HStack {
                Text("Auto \(store.current.autoDetected)   Added \(store.current.manualAdds)   Removed \(store.current.manualRemoves)")
                    .font(.caption.monospacedDigit())
                Spacer()
                Toggle("Sound", isOn: $viewModel.soundOn).labelsHidden()
                Image(systemName: viewModel.soundOn ? "speaker.wave.2" : "speaker.slash").font(.caption)
            }
        }
    }
}
