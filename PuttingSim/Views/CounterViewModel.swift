import AVFoundation
import AudioToolbox
import PuttCore
import SwiftUI
import UIKit

/// Target arrow. Tap cycles any → up → right → down → left (→ learned, when one is set) → any.
/// Screen directions are converted to buffer pixels through the same conversion as the square;
/// "learned" is already in buffer pixels (the median launch direction of your putts).
enum AimDirection: String, CaseIterable {
    case any, up, right, down, left, learned

    /// Direction in preview (screen) points.
    var viewVector: Vec2? {
        switch self {
        case .any: return nil
        case .up: return Vec2(0, -1)
        case .right: return Vec2(1, 0)
        case .down: return Vec2(0, 1)
        case .left: return Vec2(-1, 0)
        case .learned: return nil
        }
    }

    var symbol: String {
        switch self {
        case .any: return "arrow.up.and.down.and.arrow.left.and.right"
        case .up: return "arrow.up"
        case .right: return "arrow.right"
        case .down: return "arrow.down"
        case .left: return "arrow.left"
        case .learned: return "scope"
        }
    }

    var label: String {
        switch self {
        case .any: return "Aim: any"
        case .learned: return "Aim: learned from your putts"
        default: return "Aim: \(rawValue)"
        }
    }

    func next(hasLearned: Bool) -> AimDirection {
        let order: [AimDirection] = [.any, .up, .right, .down, .left] + (hasLearned ? [.learned] : [])
        guard let i = order.firstIndex(of: self) else { return .any }
        return order[(i + 1) % order.count]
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
            if aim == .learned, learnedAim == nil { aim = .any; return }
            UserDefaults.standard.set(aim.rawValue, forKey: "aim")
            pushTarget()
        }
    }
    /// Aim learned from confirmed putts, buffer pixels (unit). Persisted.
    @Published var learnedAim: Vec2? = {
        guard let a = UserDefaults.standard.array(forKey: "learnedAim") as? [Double], a.count == 2 else { return nil }
        return Vec2(a[0], a[1]).normalized
    }() {
        didSet {
            if let l = learnedAim { UserDefaults.standard.set([l.x, l.y], forKey: "learnedAim") }
            else { UserDefaults.standard.removeObject(forKey: "learnedAim") }
        }
    }
    /// The aim as drawn on screen (unit, screen points, y down); nil for "any".
    @Published private(set) var aimViewVector: Vec2?
    /// The aim handed to the classifier (unit, buffer pixels); nil for "any".
    private(set) var aimBuffer: Vec2?
    /// Offer to set the aim from the last putts (median launch direction, buffer pixels).
    @Published private(set) var aimSuggestion: Vec2?
    private var anyAimLaunches: [Vec2] = []
    private var suggestionDismissed = false

    /// The persistent path line (v0.4), in preview points, and its opacity (fades when idle).
    @Published private(set) var pathPoints: [CGPoint] = []
    @Published private(set) var pathOpacity: Double = 0
    @Published private(set) var pathOutcome: AttemptOutcome?
    private var path = PathDisplay()
    /// Small result card for the last decided putt; cleared when the next ball arms.
    @Published private(set) var resultCard: String?
    private var cardAttempt: AttemptRecord?
    private var cardTitle = ""
    /// The latest needs-review attempt, kept on screen until the user decides (it never expires,
    /// so there is time to put the putter down). Older ones stay in More → Review attempts.
    @Published private(set) var pendingReview: AttemptRecord?
    /// Follow-throughs this session, for the export (memory only, capped).
    private(set) var followThroughs: [FollowThroughRecord] = []

    // MARK: v0.7 putt table (estimates, not validated)

    /// Session pixel scale from the ball at rest (median of every settled address).
    @Published private(set) var ballScale = BallScale()
    /// Launch speed and direction of each decided putt this session.
    @Published private(set) var shots: [ShotRow] = []
    /// Testing only: two tapped points of known distance (e.g. the mat's 6 ft and 5.5 ft marks).
    @Published private(set) var ruler: RulerCalibration?
    /// Ruler tapping: 0 = off, 1 = waiting for the first tap, 2 = waiting for the second.
    @Published private(set) var rulerTapStep = 0
    @Published private(set) var rulerFirstTap: Vec2?
    @Published var showRulerLength = false
    @Published var rulerLengthInches = "6"
    private var rulerSecondTap: Vec2?
    private var lowFPSWarned = false

    struct ShotRow: Identifiable, Equatable {
        var metrics: ShotMetrics
        /// Signed degrees from the aim set when the putt was hit (screen, + = right). Nil if aim was "any".
        var degreesVsAim: Double?
        var id: Int { metrics.attemptID }
    }
    /// Largest square corner difference between the pure mapping and the preview layer.
    private(set) var crossCheckDiff: Double?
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
    /// PV-501: the chosen capture configuration, saved between launches and re-applied at start.
    @Published var captureSettings = CaptureSettings.load(UserDefaults.standard.data(forKey: CaptureSettings.storageKey)) {
        didSet {
            if let d = captureSettings.encoded() { UserDefaults.standard.set(d, forKey: CaptureSettings.storageKey) }
        }
    }
    /// PV-503: a low-light warning is shown once per exposure plan, not every stats tick.
    private var lowLightWarned = false

    /// PV-503: Auto or a fixed shutter time; saved, then exposure re-settles and the mat is relearned.
    func setExposure(_ e: ExposureSetting) {
        guard e != captureSettings.exposure else { return }
        captureSettings.exposure = e
        lowLightWarned = false
        camera.setExposureSetting(e)
    }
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

    /// Rotation the preview connection reports (buffer → screen, clockwise degrees), if any.
    var connectionRotation: Double? {
        guard let c = previewLayer?.connection else { return nil }
        return Double(c.videoRotationAngle)
    }

    /// The pure buffer ↔ preview conversion. Rotation and mirroring come from the live preview
    /// connection (90° / not mirrored only if it reports nothing). Cross-checked against the
    /// preview layer in pushZone; if they disagree, the layer's own conversion is used instead.
    var mapping: PreviewMapping? {
        guard stats.bufferSize.x > 0, viewSize.width > 0 else { return nil }
        let rotation = connectionRotation.flatMap(PreviewMapping.quarterTurns(fromRotationAngle:)) ?? 90
        let mirrored = previewLayer?.connection?.isVideoMirrored ?? false
        let m = PreviewMapping(bufferSize: stats.bufferSize, viewSize: Vec2(viewSize.width, viewSize.height),
                               rotationDegrees: rotation, mirrored: mirrored, gravity: .fill)
        return m.isValid ? m : nil
    }

    // MARK: The one conversion path (square, ball marker, track, path and aim all use these)

    /// Buffer pixels → preview points, through whichever conversion the square uses.
    func viewPoint(fromBuffer b: Vec2) -> CGPoint? {
        let size = stats.bufferSize
        guard size.x > 0, size.y > 0 else { return nil }
        if useLayerConversion, let layer = previewLayer {
            return layer.layerPointConverted(fromCaptureDevicePoint: CGPoint(x: b.x / size.x, y: b.y / size.y))
        }
        return mapping?.viewPoint(fromBuffer: b).cg
    }

    /// Preview points → buffer pixels, through whichever conversion the square uses.
    func bufferPoint(fromView p: CGPoint) -> Vec2? {
        let size = stats.bufferSize
        guard size.x > 0, size.y > 0 else { return nil }
        if useLayerConversion, let layer = previewLayer {
            let d = layer.captureDevicePointConverted(fromLayerPoint: p)
            return Vec2(Double(d.x) * size.x, Double(d.y) * size.y)
        }
        return mapping?.bufferPoint(fromView: Vec2(Double(p.x), Double(p.y)))
    }

    /// A buffer direction as drawn on screen, converted at the square's center.
    func viewDirection(fromBuffer d: Vec2) -> Vec2? {
        guard let origin = bufferPoint(fromView: CGPoint(x: zoneRect.midX, y: zoneRect.midY)) else { return nil }
        var ok = true
        let v = PreviewMapping.direction(at: origin, along: d) { b in
            guard let p = self.viewPoint(fromBuffer: b) else { ok = false; return .zero }
            return Vec2(Double(p.x), Double(p.y))
        }
        return ok ? v : nil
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
                    self.camera.setExposureSetting(self.captureSettings.exposure)
                    try self.camera.configure()
                    self.previewLayer?.session = self.camera.session
                    self.camera.start()
                    self.restoreCaptureSettings()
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
            crossCheckDiff = Double(diff)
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

    /// Converts the aim with exactly the conversion the square used (two points through it,
    /// from the square's center), so the classifier's aim always matches the arrow on screen.
    func pushTarget() {
        var buffer: Vec2?
        var drawn: Vec2?
        switch aim {
        case .any:
            break
        case .learned:
            buffer = learnedAim
            drawn = learnedAim.flatMap(viewDirection(fromBuffer:))
        default:
            if let v = aim.viewVector {
                drawn = v
                var ok = true
                let origin = Vec2(Double(zoneRect.midX), Double(zoneRect.midY))
                let b = PreviewMapping.direction(at: origin, along: v) { p in
                    guard let q = self.bufferPoint(fromView: p.cg) else { ok = false; return .zero }
                    return q
                }
                buffer = ok ? b : nil
            }
        }
        aimBuffer = buffer
        aimViewVector = drawn
        // No buffer yet → nil (any direction) until pushZone runs again on the first frame.
        camera.setTarget(buffer)
    }

    func cycleAim() { aim = aim.next(hasLearned: learnedAim != nil) }

    func acceptAimSuggestion(flip: Bool) {
        guard let s = aimSuggestion else { return }
        learnedAim = flip ? s * -1 : s
        aimSuggestion = nil
        if aim == .learned { pushTarget() } else { aim = .learned }
        showToast(flip ? "Aim set: opposite of your putts" : "Aim set from your putts")
    }

    func dismissAimSuggestion() {
        aimSuggestion = nil
        suggestionDismissed = true
    }

    func clearLearnedAim() {
        learnedAim = nil
        anyAimLaunches = []
        suggestionDismissed = false
        if aim == .learned { aim = .any }
        showToast("Learned aim cleared: aim is any direction")
    }

    /// "Set aim from your putts?" text, e.g. "They roll toward screen up, 3° right."
    var aimSuggestionText: String {
        guard let s = aimSuggestion else { return "" }
        let n = anyAimLaunches.count
        guard let v = viewDirection(fromBuffer: s), let axis = Aim.nearestScreenAxis(v) else {
            return "Set the aim from your last \(n) putts?"
        }
        return "Your last \(n) putts rolled \(Self.describe(axis.degrees, from: "screen \(axis.name)")). Use that as the aim?"
    }

    /// "on screen up" / "4° right of screen up". Positive = clockwise on screen, which is to the
    /// right for someone facing that way.
    static func describe(_ degrees: Double, from reference: String) -> String {
        let d = Int(abs(degrees).rounded())
        return d == 0 ? "straight along \(reference)" : "\(d)° \(degrees > 0 ? "right" : "left") of \(reference)"
    }

    // MARK: - Putt table and ruler check (v0.7)

    /// Ball-scale mm per buffer pixel; nil until a ball has settled this session.
    var mmPerPixel: Double? { ballScale.mmPerPixel }

    /// Signed degrees of a putt from the ruler line (screen, + = right looking along the roll).
    func degreesVsRuler(_ m: ShotMetrics) -> Double? {
        guard let rd = ruler?.direction, let rv = viewDirection(fromBuffer: rd),
              let lv = viewDirection(fromBuffer: m.direction) else { return nil }
        return ShotMetrics.degrees(lv, fromLine: rv)
    }

    /// True when the attempt counted and has not been removed since.
    func isCounted(_ id: Int) -> Bool {
        guard let entries = store?.current.ledger.entries else { return false }
        let added = entries.contains { ($0.kind == .auto || $0.kind == .manualAdd) && $0.attemptID == id }
        let removed = entries.contains { $0.kind == .manualRemove && $0.attemptID == id }
        return added && !removed
    }

    /// "Not a putt" from the table: removes the count through the correction log.
    func removeFromTable(_ id: Int) {
        guard isCounted(id) else { return }
        removeManual(reason: "Putt table: not a putt", attemptID: id)
        showToast("Putt #\(id) removed")
    }

    func startRuler() {
        drawerOpen = false
        rulerFirstTap = nil
        rulerSecondTap = nil
        rulerTapStep = 1
    }

    func cancelRuler() {
        rulerTapStep = 0
        rulerFirstTap = nil
        rulerSecondTap = nil
        showRulerLength = false
    }

    func rulerTapped(at p: CGPoint) {
        guard rulerTapStep > 0, let b = bufferPoint(fromView: p) else { return }
        if rulerTapStep == 1 {
            rulerFirstTap = b
            rulerTapStep = 2
        } else {
            rulerSecondTap = b
            rulerTapStep = 0
            showRulerLength = true
        }
    }

    func finishRuler() {
        defer { rulerFirstTap = nil; rulerSecondTap = nil; showRulerLength = false }
        let inches = Double(rulerLengthInches.replacingOccurrences(of: ",", with: ".")) ?? 0
        guard let a = rulerFirstTap, let b = rulerSecondTap, inches > 0 else {
            showToast("Ruler not saved")
            return
        }
        let r = RulerCalibration(a: a, b: b, lengthMM: inches * Golf.mmPerInch)
        guard r.isValid else { showToast("Taps too close: ruler not saved"); return }
        ruler = r
        if let k = ballScale.mmPerPixel, let pct = r.percentDifference(ballMMPerPixel: k) {
            showToast(String(format: "Ruler %.0f px = %g in. Ball scale is %.1f%% %@.", r.pixels, inches, abs(pct),
                             pct >= 0 ? "larger" : "smaller"))
        } else {
            showToast(String(format: "Ruler %.0f px = %g in. Set a ball down to compare.", r.pixels, inches))
        }
    }

    /// shots.csv for the export: one row per measured putt, with both scales and both angles.
    func shotsCSV() -> String {
        let k = ballScale.mmPerPixel
        var lines = [ShotMetrics.csvHeader]
        for s in shots {
            lines.append(s.metrics.csvRow(ballMMPerPixel: k, ruler: ruler, degreesVsAim: s.degreesVsAim,
                                          degreesVsRuler: degreesVsRuler(s.metrics)))
        }
        var notes = ["# estimates, not validated; speed over the first 0.1 s after the ball left the address",
                     "# angles on screen, + = right looking along the roll"]
        if let r = ruler {
            notes.append(String(format: "# ruler: (%.1f,%.1f)-(%.1f,%.1f) px = %.1f mm (%.2f mm/px)",
                                r.a.x, r.a.y, r.b.x, r.b.y, r.lengthMM, r.mmPerPixel ?? 0))
        }
        if let d = ballScale.medianDiameterPx {
            notes.append(String(format: "# ball scale: median %.2f px from %d settled addresses", d, ballScale.samples.count))
        }
        return (lines + notes).joined(separator: "\n") + "\n"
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
        if id != nil, id == pendingReview?.id { pendingReview = nil }
        countChanged(by: 1)
    }

    /// "Count it" on the needs-review card: adds the putt through the correction log.
    func acceptPendingReview() {
        guard let a = pendingReview else { return }
        pendingReview = nil
        addManual(reason: "Needs-review attempt was a putt", attemptID: a.id)
        showToast("Attempt #\(a.id) counted")
    }

    /// "Not a putt": it was never counted, so the count is unchanged; the card just goes away.
    func dismissPendingReview() {
        pendingReview = nil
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
        pendingReview = nil
        followThroughs = []
        path = PathDisplay()
        pathPoints = []
        resultCard = nil
        cardAttempt = nil
        anyAimLaunches = []
        aimSuggestion = nil
        suggestionDismissed = false
        shots = []
        ballScale.reset()
        ruler = nil
        cancelRuler()
        lowFPSWarned = false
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
        let rates = s.diagnostics.rates
        if rates.deliveredShort, !lowFPSWarned {
            lowFPSWarned = true
            showToast(String(format: "Camera at %.0f fps, not %.0f. Add light over the mat, or set exposure to Auto.",
                             rates.delivered, rates.requested))
        }
        if let p = s.diagnostics.exposurePlan {
            if p.lowLight, !lowLightWarned {
                lowLightWarned = true
                showToast(String(format: "Low light for %@: image %.0f%% darker. Add light or pick a slower exposure.",
                                 p.setting.label, (1 - p.brightnessRatio) * 100))
            } else if !p.lowLight {
                lowLightWarned = false
            }
        }
        if firstBuffer || !zonePushedWithMapping { if mapping != nil { pushZone() } }
        if useLayerConversion, let layer = previewLayer {
            ballRect = s.ball.map { b in
                let r = CGRect(x: (b.center.x - b.diameter / 2) / s.bufferSize.x, y: (b.center.y - b.diameter / 2) / s.bufferSize.y,
                               width: b.diameter / s.bufferSize.x, height: b.diameter / s.bufferSize.y)
                return layer.layerRectConverted(fromMetadataOutputRect: r)
            }
        } else if let m = mapping {
            ballRect = s.ball.map { b in
                m.viewRect(fromBuffer: Rect(center: b.center, width: b.diameter, height: b.diameter)).cg
            }
        } else {
            ballRect = nil
        }
        trackPoints = s.track.compactMap(viewPoint(fromBuffer:))
        path.follow(s.follow, attemptID: s.followAttemptID)
        refreshPath(at: s.time)
    }

    private func refreshPath(at t: Double) {
        let o = path.opacity(at: t)
        pathOpacity = o
        pathOutcome = path.outcome
        pathPoints = o > 0 ? path.displayPoints.compactMap(viewPoint(fromBuffer:)) : []
        if o <= 0, path.endedAt != nil, resultCard != nil { resultCard = nil }
    }

    private func handle(_ d: FrameDecisions) {
        let out = d.output
        path.apply(out.events, at: out.time)
        for e in out.events {
            switch e {
            case .ready(let address):
                ballScale.add(diameterPx: address.diameter)
                resultCard = nil
                cardAttempt = nil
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
                guard out.mode == .classifier else { break }
                switch a.outcome {
                case .needsReview:
                    needsReviewCount += 1
                    lastNeedsReviewID = a.id
                    flash = ("Needs review: \(Self.reasonText(a))", .orange, Date().addingTimeInterval(2.5))
                    pendingReview = a
                    coach.say("Needs review")
                    cardAttempt = a
                    cardTitle = "Review #\(a.id)"
                    resultCard = card(for: a, followThrough: nil)
                case .rejected:
                    // Every arming cycle that ends without a count says why, briefly.
                    flash = ("Not counted: \(Self.reasonText(a))", .gray, Date().addingTimeInterval(1.5))
                case .confirmed:
                    if aim == .any, let l = a.launchDirection {
                        anyAimLaunches.append(l)
                        if anyAimLaunches.count > 15 { anyAimLaunches.removeFirst() }
                        if !suggestionDismissed, aimSuggestion == nil, anyAimLaunches.count >= Aim.minimumPutts {
                            aimSuggestion = Aim.medianDirection(anyAimLaunches)
                        }
                    }
                }
            case .followThroughEnded(let f):
                followThroughs.append(f)
                if followThroughs.count > 300 { followThroughs.removeFirst(followThroughs.count - 300) }
                if f.outcome != .rejected, let m = ShotMetrics.measure(f) {
                    let lv = viewDirection(fromBuffer: m.direction)
                    let vsAim: Double? = (aimViewVector != nil && lv != nil)
                        ? Aim.signedDegrees(from: aimViewVector!, to: lv!) : nil
                    shots.append(ShotRow(metrics: m, degreesVsAim: vsAim))
                    if shots.count > 500 { shots.removeFirst(shots.count - 500) }
                }
                if let a = cardAttempt, a.id == f.attemptID { resultCard = card(for: a, followThrough: f) }
            }
        }
        refreshPath(at: out.time)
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
            if let a = out.confirmedAttempts.last {
                cardAttempt = a
                cardTitle = "Putt \(store?.current.putts.count ?? 0)"
                resultCard = card(for: a, followThrough: nil)
            }
        }
    }

    // MARK: - Result card and reasons

    /// "Putt N · 3° right of aim · tracked 410 px ≈ 35 cm by ball size · speed: not calibrated"
    private func card(for a: AttemptRecord, followThrough f: FollowThroughRecord?) -> String {
        var parts = [cardTitle]
        if let l = a.launchDirection, let lv = viewDirection(fromBuffer: l) {
            if let av = aimViewVector {
                parts.append(Self.describe(Aim.signedDegrees(from: av, to: lv), from: "aim"))
            } else if let axis = Aim.nearestScreenAxis(lv) {
                parts.append(Self.describe(axis.degrees, from: "screen \(axis.name)"))
            }
        }
        let d = a.address.diameter
        if let f {
            let px = f.distanceDiameters * d
            // A golf ball is 42.67 mm across: the only scale available without calibration.
            parts.append(String(format: "tracked %.0f px ≈ %.0f cm by ball size", px, f.distanceDiameters * 4.267))
        } else {
            parts.append(String(format: "tracked %.0f px so far", a.pathDiameters * d))
        }
        if let f, let m = ShotMetrics.measure(f), let k = ballScale.mmPerPixel {
            parts.append(String(format: "≈ %.1f mph (est.)", m.speedMPH(mmPerPixel: k)))
        }
        return parts.joined(separator: " · ")
    }

    static func reasonText(_ a: AttemptRecord) -> String {
        switch a.reason {
        case .offTarget: return a.offAimDegrees.map { "\(Int($0.rounded()))° off aim" } ?? "off aim"
        case .wrongDirection: return "rolled backwards vs aim"
        case .adjustment: return "ball adjusted"
        case .returnedToAddress: return "ball back at address"
        case .lostAtAddress: return "ball hidden or picked up"
        case .sizeChange: return "ball lifted"
        case .reversal: return "rolled back"
        case .erratic: return "path not straight"
        case .lostEarly: return "lost right after moving"
        case .lostDuringTrack: return "lost while rolling"
        case .timeout: return "too slow to decide"
        case .cameraMotion: return "phone moved"
        case .paused: return "paused"
        case .reset: return "square moved"
        case .detectorUnavailable: return "detector not ready"
        default: return a.reason.rawValue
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
                        "exposureSetting": self.captureSettings.exposure.label,
                        "exposurePlan": self.stats.diagnostics.exposurePlan?.summary ?? "none",
                        "captureMode": self.activeModeID,
                        "visionTrajectory": "off (removed from the frame path in v0.5)",
                        "aimScreen": self.aim.rawValue,
                        "aimViewVector": self.aimViewVector.map { String(format: "%.4f,%.4f", $0.x, $0.y) } ?? "any",
                        "previewRotationDegrees": self.connectionRotation.map { String(format: "%.0f", $0) } ?? "unknown",
                        "conversionUsed": self.conversionUsed,
                        "fps": String(format: "%.1f", self.stats.fps),
                        "bufferSize": "\(Int(self.stats.bufferSize.x))x\(Int(self.stats.bufferSize.y))"],
                followThroughs: self.followThroughs)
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

    var conversionUsed: String { useLayerConversion ? "previewLayer" : "mapping" }

    /// Preview conversion and aim, for the session manifest.
    var previewRecord: PreviewRecord {
        PreviewRecord(connectionRotationDegrees: connectionRotation,
                      mappingRotationDegrees: mapping?.rotationDegrees ?? 90,
                      mirrored: mapping?.mirrored ?? false, crossCheckDifference: crossCheckDiff,
                      conversionUsed: conversionUsed, aimSetting: aim.rawValue,
                      aimView: aimViewVector, aimBuffer: aimBuffer)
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
