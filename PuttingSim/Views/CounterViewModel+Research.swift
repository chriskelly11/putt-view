import Foundation
import PuttCore
import SwiftUI
import UIKit

/// Checkpoint B: research capture, setup, guided practice, export.
extension CounterViewModel {
    var sessionID: String { store?.current.id.uuidString ?? "unknown" }

    var captureConfig: CaptureConfig {
        var c = CaptureConfig()
        c.retainRejectedClips = retainRejected
        return c
    }

    func startResearchIfEnabled() {
        guard researchEnabled else { return }
        camera.startResearch(sessionID: sessionID, config: captureConfig)
    }

    func saveRecent() {
        guard researchEnabled else { showToast("Turn on research recording in Setup first"); return }
        camera.saveRecent()
        showToast("Saving the last \(Int(captureConfig.historySeconds)) s…")
    }

    // MARK: Status from the recorder

    func researchUpdated(_ s: ResearchStatus) {
        let old = research
        research = s
        if s.persisted > old.persisted {
            flash = ("Saved", .teal, Date().addingTimeInterval(0.8))
            coach.say("Saved")
        }
        if s.counts.failed > old.counts.failed {
            showToast("A clip failed to save; the count is unaffected")
            coach.say("Clip failed")
        }
        if s.counts.incomplete > old.counts.incomplete {
            showToast("Clip saved incomplete (see details)")
        }
        if case .storageLow = s.health, old.health != s.health {
            showToast("Recording stopped: storage low. Counting continues.")
            coach.say("Recording stopped, storage low")
        }
    }

    // MARK: Practice blocks

    func setPractice(guided: Bool) {
        practicePlan = guided ? .guided : .free
        store?.setPractice(guided ? "guided" : "free")
        camera.setIntendedBlock(practicePlan.currentBlockName)
        if guided { coach.say("Guided session. Ten slow putts.") }
    }

    var practiceLabel: String? {
        guard !practicePlan.isFree else { return nil }
        if practicePlan.complete { return "blocks done" }
        let b = practicePlan.blocks[practicePlan.index]
        return "\(b.name) \(practicePlan.doneInBlock)/\(b.target)"
    }

    func countChanged(by delta: Int) {
        for e in practicePlan.countChanged(by: delta) {
            switch e {
            case .blockStarted(let b, _):
                camera.setIntendedBlock(b.name)
                showToast("Next: \(b.target) \(b.name) putts")
                coach.say("Block done. Next, \(b.target) \(b.name) putts.")
            case .planComplete:
                camera.setIntendedBlock(nil)
                showToast("All blocks done. End and export when ready.")
                coach.say("All blocks done.")
            case .progress(let done, let of):
                if done == of / 2 { coach.say("\(done) of \(of)") }
            }
        }
    }

    // MARK: Capture modes

    func refreshCaptureModes() {
        camera.captureModeOptions { [weak self] opts in self?.captureOptions = opts }
    }

    /// - Parameter persist: save the choice for the next launch (false when restoring a fallback).
    func applyCaptureMode(_ option: CaptureModeOption, persist: Bool = true) {
        modeMessage = "Switching to \(option.mode.label)…"
        camera.applyCaptureMode(option) { [weak self] error, running in
            guard let self else { return }
            if let running {
                self.activeModeID = running.id
                self.geometry.captureModeID = running.id
                self.stats.bufferSize = Vec2(0, 0)   // re-derive mapping from the new frames
            }
            if let error {
                self.modeMessage = running == nil ? "Not changed: \(error)" : "Fell back: \(error)"
                if running != nil { self.showToast("Camera mode fell back: \(error)") }
            } else {
                if persist { self.captureSettings.modeID = option.mode.id }
                self.modeMessage = "Selected \(option.mode.label) (saved for next launch). Delivered and analyzed fps show below after a second."
            }
        }
    }

    /// PV-501: re-applies the saved capture mode at launch. An unsupported saved mode falls back to
    /// the known-working mode with the reason; the saved choice is kept so it returns if it becomes
    /// available again (another camera, OS update).
    func restoreCaptureSettings() {
        let saved = captureSettings.modeID
        guard saved != CaptureMode.knownWorking.id else { return }
        camera.captureModeOptions { [weak self] opts in
            guard let self else { return }
            self.captureOptions = opts
            guard let r = CaptureModeCatalog.resolve(savedModeID: saved, options: opts) else {
                self.modeMessage = "No usable camera mode found"
                return
            }
            if let why = r.fallbackReason {
                self.modeMessage = "Saved mode not restored: \(why). Using \(r.option.mode.label)."
                self.showToast("Camera: \(why)")
            }
            if r.option.mode != .knownWorking { self.applyCaptureMode(r.option, persist: r.fallbackReason == nil) }
        }
    }

    // MARK: Frame guides (rehearsal)

    /// The detector's tracking area (square + 2 square widths each side) in preview points.
    var roiViewRect: CGRect? {
        guard zoneRect.width > 0 else { return nil }
        let roi = zoneRect.insetBy(dx: -2 * zoneRect.width, dy: -2 * zoneRect.height)
        guard let m = mapping else { return roi }
        let full = m.viewRect(fromBuffer: Rect(x: 0, y: 0, width: m.bufferSize.x, height: m.bufferSize.y)).cg
        return roi.intersection(full)
    }

    // MARK: Lifecycle

    func scenePhaseChanged(_ phase: ScenePhase) {
        switch phase {
        case .background:
            if researchEnabled { camera.stopResearch(reason: "app backgrounded", endSession: false) }
        case .active:
            if researchEnabled { camera.resumeResearch() }
        default:
            break
        }
    }

    func startThermalTracking() {
        NotificationCenter.default.addObserver(forName: ProcessInfo.thermalStateDidChangeNotification, object: nil,
                                               queue: .main) { [weak self] _ in self?.noteThermal() }
        Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in
            guard let self else { return }
            self.memorySamplesMB.append(Self.memoryFootprintMB())
            if self.memorySamplesMB.count > 240 { self.memorySamplesMB.removeFirst() }
        }
    }

    func noteThermal() {
        let now = Date()
        thermalSeconds[Self.name(thermalState), default: 0] += now.timeIntervalSince(thermalSince)
        thermalSince = now
        thermalState = ProcessInfo.processInfo.thermalState
        if thermalState.rawValue > worstThermal.rawValue { worstThermal = thermalState }
        if thermalState == .serious || thermalState == .critical {
            showToast("Phone is hot (\(Self.name(thermalState))): frame drops likely")
        }
    }

    static func name(_ s: ProcessInfo.ThermalState) -> String {
        switch s {
        case .nominal: return "nominal"
        case .fair: return "fair"
        case .serious: return "serious"
        case .critical: return "critical"
        @unknown default: return "unknown"
        }
    }

    static func memoryFootprintMB() -> Double {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let kr = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        return kr == KERN_SUCCESS ? Double(info.phys_footprint) / 1_048_576 : 0
    }

    // MARK: End → Export

    func endAndExport() {
        guard let store, !exportInProgress else { return }
        exportInProgress = true
        noteThermal()
        showToast("Finishing clips…")
        let fallbackDir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("research").appendingPathComponent(sessionID)
        camera.stopResearch(reason: "session ended", endSession: true) { [weak self] dir in
            guard let self else { return }
            self.camera.readLog { decisions, config, target, mode in
                self.camera.cameraDescription(deliveredFPS: self.stats.fps > 0 ? self.stats.fps : nil) { cam in
                    var geo = self.geometry
                    geo.targetDirectionBuffer = target
                    var session = store.current
                    session.end = Date()
                    let version = (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?") +
                        " (" + (Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "?") + ")"
                    let mem = self.memorySamplesMB
                    var meta = SessionMeta(
                        sessionID: session.id.uuidString, startWall: session.start.timeIntervalSince1970,
                        endWall: Date().timeIntervalSince1970, appVersion: version,
                        deviceModelIdentifier: Self.machineIdentifier(), systemVersion: UIDevice.current.systemVersion,
                        countingMode: mode.rawValue, classifierConfig: config, captureConfig: self.captureConfig,
                        camera: cam, geometry: geo,
                        thermal: ThermalSummary(worst: Self.name(self.worstThermal), secondsByState: self.thermalSeconds),
                        practice: session.practice,
                        notes: ["calibrationValid": geo.calibrationValid ? "yes" : "no",
                                "framing": geo.framingStatus,
                                "mappingCheck": self.mappingCheck,
                                "researchRecording": self.researchEnabled ? "on" : "off",
                                "analysisStride": String(self.stats.analysisStride),
                                "processingMsAvg": String(format: "%.2f", self.stats.processMs),
                                "cameraDroppedFrames": String(self.stats.cameraDrops),
                                "memoryMB_first_last_max": mem.isEmpty ? "n/a" :
                                    String(format: "%.0f / %.0f / %.0f", mem.first!, mem.last!, mem.max()!)])
                    meta.preview = self.previewRecord
                    let sessionDir = dir ?? (FileManager.default.fileExists(atPath: fallbackDir.path) ? fallbackDir : nil)
                    SessionExporter.export(sessionDir: sessionDir, session: session, meta: meta, decisions: decisions,
                                           followThroughs: self.followThroughs,
                                           shotsCSV: self.shotsCSV()) { result in
                        self.exportInProgress = false
                        switch result {
                        case .success(let url):
                            self.exportURLs = [url]
                            self.showShare = true
                            self.showToast("Exported \(url.lastPathComponent) to Files > Putt Counter > exports")
                            self.newSession()
                        case .failure(let e):
                            self.showToast("Export failed: \(e.localizedDescription). Session and clips kept; recording paused until New session.")
                        }
                    }
                }
            }
        }
    }
}
