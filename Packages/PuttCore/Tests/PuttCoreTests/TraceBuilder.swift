import Foundation
@testable import PuttCore

/// SYNTHETIC observation traces. Every frame produced here is generated, not recorded:
/// these tests check decision logic, never the pixel detector or real-world accuracy.
///
/// Geometry mimics the app: a 1920x1080 buffer, a 160 px placement square in the middle,
/// a 50 px ball, and an acquisition ROI of the square plus two square widths on each side.
struct SplitMix64 {
    var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
    /// Uniform in [-1, 1].
    mutating func signedUnit() -> Double { Double(next() >> 11) / Double(1 << 53) * 2 - 1 }
}

struct TraceBuilder {
    let fps: Double
    /// Timestamp jitter as a fraction of the frame interval (uniform ±).
    let jitter: Double
    /// Position noise in pixels (uniform ±).
    let noisePx: Double
    var rng: SplitMix64

    static let bufferSize = Vec2(1920, 1080)
    static let center = Vec2(960, 540)
    static let squareSide = 160.0
    static let ballDiameter = 50.0
    var square = Rect(center: TraceBuilder.center, width: TraceBuilder.squareSide, height: TraceBuilder.squareSide)
    var roi: Rect {
        square.insetBy(dx: -2 * square.width, dy: -2 * square.height)
            .intersection(Rect(x: 0, y: 0, width: TraceBuilder.bufferSize.x, height: TraceBuilder.bufferSize.y))
    }

    private(set) var frames: [FrameObservation] = []
    private var frameIndex = 0
    private var lastTime = -1.0

    /// Current ball position (nil = not on the mat / not visible).
    var ball: Vec2?
    var diameter = TraceBuilder.ballDiameter

    init(fps: Double, jitter: Double = 0, noisePx: Double = 0.6, seed: UInt64 = 1) {
        self.fps = fps
        self.jitter = jitter
        self.noisePx = noisePx
        self.rng = SplitMix64(seed: seed)
    }

    var now: Double { Double(frameIndex) / fps }

    private mutating func nextTime() -> Double {
        let nominal = Double(frameIndex) / fps
        var t = nominal + rng.signedUnit() * jitter / fps
        if t <= lastTime { t = lastTime + 1e-4 }
        lastTime = t
        frameIndex += 1
        return t
    }

    /// Emits one frame with the current ball (if visible and inside the ROI) plus extras.
    mutating func frame(visible: Bool = true, extra: [BallCandidate] = [], status: FrameStatus = .ok) {
        emit(nextTime(), visible: visible, extra: extra, status: status)
    }

    private mutating func emit(_ t: Double, visible: Bool = true, extra: [BallCandidate] = [],
                               status: FrameStatus = .ok) {
        var cands: [BallCandidate] = []
        if visible, let b = ball {
            let p = Vec2(b.x + rng.signedUnit() * noisePx, b.y + rng.signedUnit() * noisePx)
            if roi.contains(p) {
                cands.append(BallCandidate(center: p, diameter: diameter + rng.signedUnit() * 0.5))
            }
        }
        cands += extra.filter { roi.contains($0.center) }
        frames.append(FrameObservation(time: t, status: status, candidates: status == .ok ? cands : [], square: square))
    }

    private func frameCount(_ seconds: Double) -> Int { max(1, Int((seconds * fps).rounded())) }

    /// Ball sits still (or stays absent) for `seconds`.
    mutating func hold(_ seconds: Double) {
        for _ in 0..<frameCount(seconds) { frame() }
    }

    /// Ball hidden (hand, putter, shadow) while it stays where it is.
    mutating func hidden(_ seconds: Double, extra: (Int) -> [BallCandidate] = { _ in [] }) {
        for i in 0..<frameCount(seconds) { frame(visible: false, extra: extra(i)) }
    }

    /// Ball placed at `p` (appears there).
    mutating func place(_ p: Vec2) {
        ball = p
        diameter = TraceBuilder.ballDiameter
    }

    mutating func remove() { ball = nil }

    /// Linear move to `p` over `seconds`, optionally changing apparent diameter.
    /// Positions follow each frame's actual (jittered) capture time, as a real camera would.
    mutating func move(to p: Vec2, over seconds: Double, diameterTo: Double? = nil) {
        guard let start = ball else { return }
        let n = frameCount(seconds)
        let d0 = diameter
        let t0 = max(lastTime, 0)
        for i in 1...n {
            let t = nextTime()
            let k = i == n ? 1 : min(1, max(0, (t - t0) / seconds))
            ball = start + (p - start) * k
            if let d1 = diameterTo { diameter = d0 + (d1 - d0) * k }
            emit(t)
        }
    }

    /// Rolls from the current position along `direction` at `speed` (diameters/s) with constant
    /// deceleration until it stops or `seconds` elapse. Leaves the ROI = no longer visible.
    /// Motion starts right after the previous frame; positions follow actual capture times.
    mutating func roll(direction: Vec2, speedDiamPerSec: Double, decelDiamPerSec2: Double = 0, seconds: Double) {
        guard let p0 = ball, let dir = direction.normalized else { return }
        let v0 = speedDiamPerSec * TraceBuilder.ballDiameter
        let a = decelDiamPerSec2 * TraceBuilder.ballDiameter
        let stopAfter = a > 0 ? v0 / a : Double.infinity
        let t0 = max(lastTime, 0)
        for _ in 0..<frameCount(seconds) {
            let t = nextTime()
            let tau = min(t - t0, stopAfter)
            ball = p0 + dir * (v0 * tau - 0.5 * a * tau * tau)
            emit(t)
        }
    }

    mutating func status(_ s: FrameStatus, _ seconds: Double) {
        for _ in 0..<frameCount(seconds) { frame(status: s) }
    }
}

/// Runs a trace through the production decision path: StrokeClassifier → CountLedger,
/// exactly as CameraController and CounterViewModel use them.
struct TraceResult {
    var events: [ClassifierEvent] = []
    var ledger = CountLedger()
    var readyCount: Int { events.filter { if case .ready = $0 { return true } else { return false } }.count }
    var attempts: [AttemptRecord] {
        events.compactMap { if case .attemptClosed(let a) = $0 { return a } else { return nil } }
    }
    var confirmed: [AttemptRecord] { attempts.filter { $0.outcome == .confirmed } }
    var count: Int { ledger.count }
}

func runClassifier(_ frames: [FrameObservation], target: Vec2? = Vec2(1, 0),
                   config: ClassifierConfig = ClassifierConfig()) -> (TraceResult, StrokeClassifier) {
    let engine = CountingEngine(mode: .classifier, config: config, target: target)
    var r = TraceResult()
    for f in frames {
        let out = engine.process(f)
        r.events += out.events
        CountingEngine.apply(out, to: &r.ledger, wallTime: f.time)
    }
    return (r, engine.classifier)
}

func runLegacy(_ frames: [FrameObservation]) -> Int {
    let engine = CountingEngine(mode: .legacy)
    var ledger = CountLedger()
    for f in frames { CountingEngine.apply(engine.process(f), to: &ledger, wallTime: f.time) }
    return ledger.count
}

/// Frame rates and timestamp jitter every scenario is run at.
let allRates: [(fps: Double, jitter: Double)] = [
    (30, 0), (60, 0), (120, 0), (240, 0), (30, 0.35), (60, 0.35), (120, 0.35), (240, 0.35)
]
