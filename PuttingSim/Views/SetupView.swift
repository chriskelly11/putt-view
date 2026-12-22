import PuttCore
import SwiftUI

/// PV-035 setup: capture mode from what this camera actually reports, research recording,
/// measurements with validity, rehearsal guides and practice structure. Nothing here changes
/// the camera until the user taps Apply.
struct SetupView: View {
    @ObservedObject var viewModel: CounterViewModel
    @Environment(\.dismiss) private var dismiss
    @State private var selectedModeID: String = ""

    var body: some View {
        NavigationStack {
            Form {
                captureSection
                exposureSection
                researchSection
                measurementSection
                rehearsalSection
                practiceSection
                cameraSection
            }
            .navigationTitle("Setup")
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .onAppear {
                selectedModeID = viewModel.activeModeID
                viewModel.refreshCaptureModes()
            }
        }
    }

    private var selectedOption: CaptureModeOption? {
        viewModel.captureOptions.first { $0.mode.id == selectedModeID }
    }

    private var captureSection: some View {
        Section {
            if viewModel.captureOptions.isEmpty {
                Text("Reading camera formats…").foregroundStyle(.secondary)
            }
            ForEach(viewModel.captureOptions, id: \.mode.id) { opt in
                Button {
                    if opt.isSupported { selectedModeID = opt.mode.id }
                } label: {
                    HStack {
                        VStack(alignment: .leading) {
                            Text(opt.mode.label + (opt.mode == .knownWorking ? " (known working)" : ""))
                                .foregroundStyle(opt.isSupported ? .primary : .secondary)
                            if let why = opt.unsupportedReason {
                                Text(why).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        Spacer()
                        if opt.mode.id == viewModel.activeModeID { Text("active").font(.caption).foregroundStyle(.green) }
                        if opt.mode.id == selectedModeID { Image(systemName: "checkmark") }
                    }
                }
                .disabled(!opt.isSupported)
            }
            Button("Apply selected mode") {
                if let o = selectedOption { viewModel.applyCaptureMode(o) }
            }
            .disabled(selectedOption == nil || selectedModeID == viewModel.activeModeID)
            if let m = viewModel.modeMessage { Text(m).font(.caption) }
            Text(String(format: "Requested %.0f · delivered %.1f · analyzed %.1f fps · %dx%d · every %d frame(s)",
                        viewModel.stats.requestedFPS, viewModel.stats.fps, viewModel.stats.analyzedFPS,
                        Int(viewModel.stats.bufferSize.x), Int(viewModel.stats.bufferSize.y),
                        viewModel.stats.analysisStride))
                .font(.caption.monospacedDigit())
            if !viewModel.stats.activeFormat.isEmpty {
                Text("Camera format: \(viewModel.stats.activeFormat)").font(.caption2).foregroundStyle(.secondary)
            }
        } header: {
            Text("Capture mode")
        } footer: {
            Text("Modes this camera does not report are disabled with the reason. The applied mode is saved and restored at launch; if it can't be restored, the app uses 1080p / 30 fps and says why. Requested, delivered and analyzed rates can differ.")
        }
    }

    /// PV-503 exposure choice.
    private var exposureSection: some View {
        let diag = viewModel.stats.diagnostics
        return Section {
            Picker("Exposure", selection: Binding(get: { viewModel.captureSettings.exposure },
                                                  set: { viewModel.setExposure($0) })) {
                ForEach(ExposureSetting.allCases, id: \.self) { Text($0.label).tag($0) }
            }
            .pickerStyle(.segmented)
            if let p = diag.exposurePlan {
                Text("Now: \(p.summary)")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(p.lowLight ? .orange : .primary)
            } else if !diag.settling.isEmpty {
                Text("Now: \(diag.settling)…").font(.caption)
            }
            if let p = diag.exposurePlan, p.lowLight {
                Label("Not enough light for \(p.setting.label). Add light on the mat or pick a slower exposure.",
                      systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(.orange)
            }
        } header: {
            Text("Exposure")
        } footer: {
            Text("A shorter exposure freezes a rolling ball; the app raises ISO to keep the image as bright as Auto would. Auto lets the camera choose (fast putts may blur indoors). Changing it settles the camera and relearns the mat (about a second; keep the square empty or the ball still).")
        }
    }

    private var researchSection: some View {
        Section {
            Toggle("Record research clips", isOn: $viewModel.researchEnabled)
            Toggle("Keep rejected/diagnostic clips", isOn: $viewModel.retainRejected)
                .disabled(!viewModel.researchEnabled)
            Toggle("Spoken prompts", isOn: $viewModel.spokenPrompts)
            Text("\(viewModel.research.health.label) · saved \(viewModel.research.counts.saved) · incomplete \(viewModel.research.counts.incomplete) · failed \(viewModel.research.counts.failed)")
                .font(.caption)
        } header: {
            Text("Research recording")
        } footer: {
            Text("Clips stay on this phone (Files > Putt Counter > research) until you export. Counting never waits for recording.")
        }
    }

    private func lengthBinding(_ key: WritableKeyPath<SetupGeometry, Double?>) -> Binding<String> {
        Binding(get: {
            guard let cm = viewModel.geometry[keyPath: key] else { return "" }
            return String(format: "%.1f", viewModel.geometry.displayUnit.fromCentimeters(cm))
        }, set: { text in
            let v = Double(text.replacingOccurrences(of: ",", with: "."))
            viewModel.geometry[keyPath: key] = v.map { viewModel.geometry.displayUnit.toCentimeters($0) }
        })
    }

    private var measurementSection: some View {
        Section {
            Picker("Units", selection: $viewModel.geometry.displayUnit) {
                Text("in").tag(LengthUnit.inches)
                Text("cm").tag(LengthUnit.centimeters)
            }
            .pickerStyle(.segmented)
            row("Lens height above mat", lengthBinding(\.lensHeightCm))
            row("Visible behind ball", lengthBinding(\.visibleBehindCm))
            row("Visible ahead of ball", lengthBinding(\.visibleAheadCm))
            HStack {
                Image(systemName: viewModel.geometry.calibrationValid ? "checkmark.seal.fill" : "exclamationmark.triangle")
                    .foregroundStyle(viewModel.geometry.calibrationValid ? .green : .orange)
                Text(viewModel.geometry.calibrationValid ? "Measurements match this setup"
                     : "Not current: measure again after moving the phone, square or mode")
            }
            .font(.caption)
            Button("Mark measurements current") { viewModel.geometry.markCalibrated() }
        } header: {
            Text("Measurements (optional)")
        } footer: {
            Text("Counting uses ball size in the image, not these numbers. They are recorded with each export.")
        }
    }

    private func row(_ title: String, _ binding: Binding<String>) -> some View {
        HStack {
            Text(title)
            Spacer()
            TextField(viewModel.geometry.displayUnit == .inches ? "in" : "cm", text: binding)
                .keyboardType(.decimalPad)
                .multilineTextAlignment(.trailing)
                .frame(width: 90)
        }
    }

    private var rehearsalSection: some View {
        Section {
            Toggle("Show tracking area", isOn: $viewModel.showFrameGuides)
            Toggle("Rehearsal: whole roll stays in view", isOn: $viewModel.geometry.framingConfirmed)
        } header: {
            Text("Framing")
        } footer: {
            Text("Roll a slow putt and a firm one. The dashed box is where the ball is tracked; confirm only if both stayed inside it.")
        }
    }

    private var practiceSection: some View {
        Section {
            Picker("Session", selection: Binding(get: { viewModel.practicePlan.isFree ? 0 : 1 },
                                                 set: { viewModel.setPractice(guided: $0 == 1) })) {
                Text("Free").tag(0)
                Text("Guided 10 slow / 10 medium / 10 firm").tag(1)
            }
            if let p = viewModel.practiceLabel { Text("Now: \(p)").font(.caption) }
        } header: {
            Text("Practice")
        }
    }

    private var cameraSection: some View {
        Section("Diagnostics") {
            Text(String(format: "Processing %.1f ms/frame · camera drops %d · research drops %d",
                        viewModel.stats.processMs, viewModel.stats.cameraDrops, viewModel.research.droppedFrames))
            Text(String(format: "History %.0f s · research on disk %.0f MB",
                        viewModel.research.historySeconds, Double(viewModel.research.bytesOnDisk) / 1_048_576))
            Text(viewModel.mappingCheck)
        }
        .font(.caption.monospacedDigit())
    }
}

/// Review of this session's closed attempts: confirm, reject, or change the intended block.
/// Corrections go through the ledger (never edit history); block changes are logged separately.
struct ReviewView: View {
    @ObservedObject var viewModel: CounterViewModel
    @EnvironmentObject private var store: SessionStore
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                if store.current.attempts.isEmpty {
                    Text("No attempts yet this session.").foregroundStyle(.secondary)
                }
                ForEach(store.current.attempts.reversed()) { a in
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text("#\(a.id)").bold()
                            Text(a.record.outcome.rawValue)
                            Text("(\(a.record.reason.rawValue))").foregroundStyle(.secondary)
                            Spacer()
                            Text(store.current.block(for: a.id) ?? "–").font(.caption)
                        }
                        Text(String(format: "%.1f diam · straightness %.2f · %d obs", a.record.forwardDiameters,
                                    a.record.straightness, a.record.observations))
                            .font(.caption.monospacedDigit())
                    }
                    .swipeActions(edge: .leading) {
                        Button("Was a putt") { viewModel.addManual(reason: "Review: was a putt", attemptID: a.id) }.tint(.green)
                    }
                    .swipeActions(edge: .trailing) {
                        Button("Not a putt") { viewModel.removeManual(reason: "Review: not a putt", attemptID: a.id) }.tint(.red)
                    }
                    .contextMenu {
                        ForEach(["slow", "medium", "firm", "free"], id: \.self) { b in
                            Button("Block: \(b)") { store.reclassify(attemptID: a.id, block: b) }
                        }
                    }
                }
            }
            .navigationTitle("Review attempts")
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
    }
}
