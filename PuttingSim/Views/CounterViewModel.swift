import AVFoundation
import AudioToolbox
import PuttCore
import SwiftUI
import UIKit

/// Target arrow, set on screen. Reversible: tap cycles any → up → right → down → left.
enum AimDirection: String, CaseIterable {
    case any, up, right, down, left

    /// Direction in preview (screen) points.
    var viewVector: Vec2? {
        switch self {
        case .any: return nil
        case .up: return Vec2(0, -1)
        case .right: return Vec2(1, 0)
        case .down: return Vec2(0, 1)
        case .left: return Vec2(-1, 0)
        }
    }

    var symbol: String {
        switch self {
        case .any: return "arrow.up.and.down.and.arrow.left.and.right"
        case .up: return "arrow.up"
        case .right: return "arrow.right"
        case .down: return "arrow.down"
        case .left: return "arrow.left"
        }
    }

    var label: String { self == .any ? "Aim: any" : "Aim: \(rawValue)" }

    var next: AimDirection {
        let all = AimDirection.allCases
        return all[(all.firstIndex(of: self)! + 1) % all.count]
    }
}

final class CounterViewModel: ObservableObject {
    /// Placement square in the preview view's coordinates (points).
    @Published var zoneRect: CGRect = .zero
    /// Where the classifier's ball is, in the same coordinates. Nil when no ball is followed.
    @Published var ballRect: CGRect?
    @Published var trackPoints: [CGPoint] = []
    @Published var stats = DetectorStats()
    @Published var brightnessDelta: Double = 50 {
        didSet { camera.setBrightnessDelta(Int(brightnessDelta)) }
    }
    @Published var cameraError: String?
    @Published var toast: String?
    @Published var soundOn = true
    @Published var trajectoryConfirmed = 0
    @Published var autoCountsThisRun = 0
    @Published var paused = false
    @Published var aim: AimDirection = AimDirection(rawValue: UserDefaults.standard.string(forKey: "aim") ?? "") ?? .any {
        didSet {
            UserDefaults.standard.set(aim.rawValue, forKey: "aim")
            pushTarget()
        }
    }
    @Published var mode: CountingMode = CountingMode(rawValue: UserDefaults.standard.string(forKey: "countingMode") ?? "") ?? .classifier {
        didSet {
            UserDefaults.standard.set(mode.rawValue, forKey: "countingMode")
            camera.setMode(mode)
        }
    }
    @Published private(set) var recentAttempts: [AttemptRecord] = []
    @Published private(set) var needsReviewCount = 0
    @Published private(set) var lastNeedsReviewID: Int?
    @Published var mappingCheck = "–"
    @Published var exportURLs: [URL] = []
    @Published var showShare = false
    @Published var drawerOpen = false

    // MARK: Research capture and setup (checkpoint B)
    @Published var research = ResearchStatus()
    /// Opt-in. Off by default; counting never depends on it.
    @Published var researchEnabled = UserDefaults.standard.bool(forKey: "researchEnabled") {
        didSet {
            UserDefaults.standard.set(researchEnabled, forKey: "researchEnabled")
            if researchEnabled { startResearchIfEnabled() } else { camera.stopResearch(reason: "research mode turned off", endSession: false) }
        }
    }
    /// Diagnostic mode: also keep rejected-candidate clips (under a storage cap). Applies to new research runs.
    @Published var retainRejected = UserDefaults.standard.bool(forKey: "retainRejected") {
        didSet { UserDefaults.standard.set(retainRejected, forKey: "retainRejected") }
    }
    @Published var spokenPrompts = UserDefaults.standard.bool(forKey: "spokenPrompts") {
        didSet {
            UserDefaults.standard.set(spokenPrompts, forKey: "spokenPrompts")
            coach.enabled = spokenPrompts
        }
    }
    @Published var practicePlan = PracticePlan.free
    @Published var geometry: SetupGeometry = {
        guard let d = UserDefaults.standard.data(forKey: "geometry"),
              let g = try? JSONDecoder().decode(SetupGeometry.self, from: d) else { return SetupGeometry() }
        return g
    }() {
        didSet { if let d = try? JSONEncoder().encode(geometry) { UserDefaults.standard.set(d, forKey: "geometry") } }
    }
    @Published var captureOptions: [CaptureModeOption] = []
    @Published var activeModeID = CaptureMode.knownWorking.id
    @Published var modeMessage: String?
    @Published var showFrameGuides = false
    @Published var exportInProgress = false
    let coach = SpeechCoach()
    var thermalState = ProcessInfo.processInfo.thermalState
    var thermalSince = Date()
    var thermalSeconds: [String: Double] = [:]
    var worstThermal = ProcessInfo.ThermalState.nominal
    var memorySamplesMB: [Double] = []

    /// Layout inputs, set by the view.
    @Published var viewSize: CGSize = .zero
    @Published var safeInsets = LayoutInsets()
    @Published var barThickness: Double = 64

    let camera = CameraController()
    weak var previewLayer: AVCaptureVideoPreviewLayer?
    weak var store: SessionStore?

    private var started = false
    private var useLayerConversion = false
    private var zonePushedWithMapping = false
    var flash: (text: String, color: Color, until: Date)?
    private let successHaptic = UINotificationFeedbackGenerator()
    private let lightHaptic = UIImpactFeedbackGenerator(style: .light)

    // MARK: - Geometry

    /// The single buffer ↔ preview conversion (portrait app, back camera, aspect fill).
    var mapping: PreviewMapping? {
        guard stats.bufferSize.x > 0, viewSize.width > 0 else { return nil }
        let m = PreviewMapping(bufferSize: stats.bufferSize, viewSize: Vec2(viewSize.width, viewSize.height),
                               rotationDegrees: 90, mirrored: false, gravity: .fill)
        return m.isValid ? m : nil
    }

    /// Ball radius in preview points (measured at address when known).
    var ballRadius: CGFloat {
        if let a = stats.address, let m = mapping { return CGFloat(a.diameter * m.scale / 2) }
        return max(8, zoneRect.width / 5)
    }

    var protectedRect: CGRect { zoneRect.insetBy(dx: -ballRadius, dy: -ballRadius) }

    var plan: OverlayLayout {
        OverlayLayout(.init(viewSize: Vec2(viewSize.width, viewSize.height), safeInsets: safeInsets,
                            protectedRect: Rect(protectedRect), barThickness: barThickness,
                            drawerOpen: drawerOpen, drawerPreferred: 230))
    }

    /// Keeps the protected area clear of the bars by moving the square (never shrinking it unless
    /// it cannot fit at all).
    func clampZone() {
        guard viewSize.width > 0, zoneRect.width > 0 else { return }
        let pad = ballRadius
        let clamped = OverlayLayout.clamp(Rect(zoneRect.insetBy(dx: -pad, dy: -pad)), into: plan.squareRegion)
        let z = clamped.cg.insetBy(dx: pad, dy: pad)
        if z != zoneRect { zoneRect = z }
    }

    // MARK: - Lifecycle

    func start(viewSize: CGSize) {
        guard !started else { return }
        started = true
        self.viewSize = viewSize

        let side = min(viewSize.width, viewSize.height) * 0.3
        zoneRect = CGRect(x: viewSize.width / 2 - side / 2,
                          y: viewSize.height * 0.42 - side / 2,
                          width: side, height: side)

        camera.onDecisions = { [weak self] d in self?.handle(d) }
        camera.onStats = { [weak self] stats in self?.update(stats) }
        camera.onSnapshot = { [weak self] name in
            self?.showToast(name.map { "Saved snapshot \($0) to Files" } ?? "Snapshot failed")
        }
        camera.setMode(mode)
        if let s = store { camera.setNextAttemptID(s.nextAttemptID) }
        camera.onResearch = { [weak self] s in self?.researchUpdated(s) }
        coach.enabled = spokenPrompts
        practicePlan = store?.current.practice == "guided" ? .guided : .free
        camera.setIntendedBlock(practicePlan.currentBlockName)
        startThermalTracking()
        startResearchIfEnabled()

        UIApplication.shared.isIdleTimerDisabled = true

        AVCaptureDevice.requestAccess(for: .video) { [weak self] granted in
            DispatchQueue.main.async {
                guard let self else { return }
                guard granted else {
                    self.cameraError = "Camera access is off. Turn it on in Settings > Privacy & Security > Camera > Putt Counter."
                    return
                }
                do {
                    try self.camera.configure()
                    self.previewLayer?.session = self.camera.session
                    self.camera.start()
                    // The preview layer can only convert coordinates once frames are flowing.
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { self.pushZone() }
                } catch {
                    self.cameraError = error.localizedDescription
                }
            }
        }
    }

    /// Send the on-screen square to the detector in normalized buffer coordinates, and the aim.
    /// The pure mapping is cross-checked against AVCaptureVideoPreviewLayer; if they disagree by
    /// more than 2% of the frame, the layer's conversion is used for everything and flagged.
    func pushZone() {
        guard zoneRect.width > 0 else { return }
        clampZone()
        let viaLayer = previewLayer.map { $0.metadataOutputRectConverted(fromLayerRect: zoneRect) }
        guard let m = mapping else {
            if let l = viaLayer, l.width > 0 { camera.setZone(l) }
            return
        }
        let viaMapping = m.normalized(m.bufferRect(fromView: Rect(zoneRect))).cg
        var use = viaMapping
        if let l = viaLayer, l.width > 0 {
            let diff = max(abs(l.minX - viaMapping.minX), abs(l.minY - viaMapping.minY),
                           abs(l.maxX - viaMapping.maxX), abs(l.maxY - viaMapping.maxY))
            useLayerConversion = diff > 0.02
            mappingCheck = String(format: "mapping vs preview layer: %.2f%% of frame%@", diff * 100,
                                  useLayerConversion ? " (MISMATCH: using layer)" : "")
            if useLayerConversion { use = l }
        } else {
            mappingCheck = "mapping only (layer not ready)"
        }
        zonePushedWithMapping = true
        camera.setZone(use)
        geometry.squareNormalized = Rect(use)
        pushTarget()
    }

    private func pushTarget() {
        guard let v = aim.viewVector else { camera.setTarget(nil); return }
        camera.setTarget(mapping?.bufferDirection(fromView: v))
    }

    // MARK: - Controls

    func relearnMat() { camera.relearnMat() }
    func saveSnapshot() { camera.requestSnapshot() }

    func togglePause() {
        paused.toggle()
        camera.setPaused(paused)
        showToast(paused ? "Counting paused" : "Counting resumed")
    }

    func addManual(reason: String, attemptID: Int? = nil) {
        let id = attemptID ?? (reason.hasPrefix("Needs-review") ? lastNeedsReviewID : nil)
        store?.addManual(reason: reason, attemptID: id)
        if id != nil, id == lastNeedsReviewID { lastNeedsReviewID = nil }
        countChanged(by: 1)
    }

    func removeManual(reason: String, attemptID: Int? = nil) {
        let before = store?.current.putts.count ?? 0
        store?.removeManual(reason: reason, attemptID: attemptID ?? store?.current.ledger.lastUncorrectedAutoID)
        if (store?.current.putts.count ?? 0) < before { countChanged(by: -1) }
    }

    func newSession() {
        camera.stopResearch(reason: "new session", endSession: true)
        store?.endSession()
        store?.setPractice(practicePlan.isFree ? "free" : "guided")
        practicePlan = practicePlan.isFree ? .free : .guided
        camera.setIntendedBlock(practicePlan.currentBlockName)
        startResearchIfEnabled()
        recentAttempts = []
        needsReviewCount = 0
        lastNeedsReviewID = nil
        autoCountsThisRun = 0
        trajectoryConfirmed = 0
    }

    // MARK: - Status

    /// Short label plus color (always both). Transient Counted / Needs review flashes win briefly.
    var status: (text: String, color: Color) {
        if let f = flash, f.until > Date() { return (f.text, f.color) }
        if stats.paused { return ("Paused", .gray) }
        switch stats.phase {
        case .learning: return ("Learning mat", .orange)
        case .cameraMoving: return ("Hold still", .red)
        case .active: break
        }
        if stats.mode == .legacy {
            switch stats.legacyState {
            case "settling": return ("v0.2 Settling", .yellow)
            case "ready": return ("v0.2 Ready", .green)
            case "confirming": return ("v0.2 Ball left", .mint)
            case "counted": return ("v0.2 Counted", .blue)
            default: return ("v0.2 Searching", .white)
            }
        }
        let s = stats.classifierState
        let color: Color
        switch s {
        case .search: color = .white
        case .settling: color = .yellow
        case .armed: color = .green
        case .candidate: color = .mint
        case .waitReset: color = .blue
        case .paused: color = .gray
        }
        return (s.displayLabel, color)
    }

    // MARK: - Frame results

    private func update(_ s: DetectorStats) {
        let firstBuffer = stats.bufferSize.x == 0 && s.bufferSize.x > 0
        stats = s
        if firstBuffer || !zonePushedWithMapping { if mapping != nil { pushZone() } }
        if useLayerConversion, let layer = previewLayer {
            ballRect = s.ball.map { b in
                let r = CGRect(x: (b.center.x - b.diameter / 2) / s.bufferSize.x, y: (b.center.y - b.diameter / 2) / s.bufferSize.y,
                               width: b.diameter / s.bufferSize.x, height: b.diameter / s.bufferSize.y)
                return layer.layerRectConverted(fromMetadataOutputRect: r)
            }
            trackPoints = s.track.map { p in
                layer.layerPointConverted(fromCaptureDevicePoint: CGPoint(x: p.x / s.bufferSize.x, y: p.y / s.bufferSize.y))
            }
        } else if let m = mapping {
            ballRect = s.ball.map { b in
                m.viewRect(fromBuffer: Rect(center: b.center, width: b.diameter, height: b.diameter)).cg
            }
            trackPoints = s.track.map { m.viewPoint(fromBuffer: $0).cg }
        } else {
            ballRect = nil
            trackPoints = []
        }
    }

    private func handle(_ d: FrameDecisions) {
        let out = d.output
        for e in out.events {
            switch e {
            case .ready:
                if out.mode == .classifier {
                    readyCue()
                    coach.say("Ready")
                }
            case .attemptStarted(let id, _):
                store?.noteAttemptID(id)
            case .attemptClosed(let a):
                store?.noteAttemptID(a.id)
                store?.recordAttempt(a, block: practicePlan.currentBlockName)
                recentAttempts.append(a)
                if recentAttempts.count > 300 { recentAttempts.removeFirst(recentAttempts.count - 300) }
                if a.outcome == .needsReview, out.mode == .classifier {
                    needsReviewCount += 1
                    lastNeedsReviewID = a.id
                    flash = ("Needs review", .orange, Date().addingTimeInterval(1.5))
                    showToast("Attempt #\(a.id) needs review: hold + if it was a putt")
                }
            }
        }
        if out.mode == .legacy, out.legacyReady { readyCue() }

        // The only place an automatic count is added. Idempotent per attempt ID.
        let added = store?.apply(out) ?? 0
        if added > 0 {
            autoCountsThisRun += added
            if d.trajectorySeen { trajectoryConfirmed += 1 }
            flash = ("Counted", .blue, Date().addingTimeInterval(0.8))
            successHaptic.notificationOccurred(.success)
            if soundOn { AudioServicesPlaySystemSound(1057) }
            countChanged(by: added)
        }
    }

    private func readyCue() {
        lightHaptic.impactOccurred()
        if soundOn { AudioServicesPlaySystemSound(1104) }
    }

    func showToast(_ text: String) {
        toast = text
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
            if self?.toast == text { self?.toast = nil }
        }
    }

    // MARK: - Export (recent-event log, before any video exists)

    func exportLog() {
        guard let store else { return }
        camera.readLog { [weak self] decisions, config, target, mode in
            guard let self else { return }
            let version = (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?") +
                " (" + (Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "?") + ")"
            let files = EventLogExport.files(
                decisions: decisions, attempts: self.recentAttempts, ledger: store.current.ledger, config: config,
                mode: mode, target: target, appVersion: version,
                notes: ["deviceModelIdentifier": Self.machineIdentifier(),
                        "systemVersion": UIDevice.current.systemVersion,
                        "mappingCheck": self.mappingCheck,
                        "visionTrajectory": "\(self.trajectoryConfirmed) of \(self.autoCountsThisRun) counted putts",
                        "aimScreen": self.aim.rawValue,
                        "fps": String(format: "%.1f", self.stats.fps),
                        "bufferSize": "\(Int(self.stats.bufferSize.x))x\(Int(self.stats.bufferSize.y))"])
            let formatter = DateFormatter()
            formatter.dateFormat = "yyyyMMdd-HHmmss"
            let dir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
                .appendingPathComponent("logs", isDirectory: true)
                .appendingPathComponent(formatter.string(from: Date()), isDirectory: true)
            do {
                try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                var urls: [URL] = []
                for (name, text) in files.sorted(by: { $0.key < $1.key }) {
                    let u = dir.appendingPathComponent(name)
                    try text.write(to: u, atomically: true, encoding: .utf8)
                    urls.append(u)
                }
                self.exportURLs = urls
                self.showShare = true
                self.showToast("Log saved to Files > Putt Counter > logs")
            } catch {
                self.showToast("Log export failed: \(error.localizedDescription)")
            }
        }
    }

    static func machineIdentifier() -> String {
        var info = utsname()
        uname(&info)
        return withUnsafeBytes(of: &info.machine) { raw in
            String(decoding: raw.prefix { $0 != 0 }, as: UTF8.self)
        }
    }
}

// MARK: - PuttCore ↔ CoreGraphics

extension Rect {
    init(_ r: CGRect) { self.init(x: Double(r.minX), y: Double(r.minY), width: Double(r.width), height: Double(r.height)) }
    var cg: CGRect { CGRect(x: x, y: y, width: width, height: height) }
}

extension Vec2 {
    var cg: CGPoint { CGPoint(x: x, y: y) }
}
