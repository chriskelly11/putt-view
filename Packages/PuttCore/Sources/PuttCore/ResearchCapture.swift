import Foundation

/// Research-capture settings. Times in seconds of capture (presentation) time.
public struct CaptureConfig: Codable, Equatable, Sendable {
    /// Clip window = [estimated onset − preRoll, estimated onset + postRoll].
    public var preRoll = 2.0
    public var postRoll = 2.0
    /// Half-width of the P0 window around estimated onset that must be intact for impact analysis.
    public var protectedHalfWindow = 0.25
    /// Rolling history kept on disk while nothing is pinned. Also the "Save recent attempt" window.
    public var historySeconds = 12.0
    /// Length of each encoded segment file.
    public var segmentSeconds = 2.0
    /// A gap between consecutive frames longer than gapFactor × nominal interval is a gap.
    public var gapFactor = 1.5
    /// How much of the desired window may be missing at either end and still count as complete
    /// (in nominal frame intervals).
    public var edgeToleranceFrames = 2.0
    /// Diagnostic mode: also keep clips of rejected / needs-review candidates.
    public var retainRejectedClips = false
    /// Storage cap for retained rejected-candidate clips (bytes of segments they alone keep).
    public var rejectedStorageCapBytes: Int64 = 500_000_000
    /// Stop recording (counting continues) when free space drops below this.
    public var minFreeBytes: Int64 = 1_000_000_000

    public init() {}
}

public enum SegmentStatus: String, Codable, Sendable { case open, finalized, failed }

public struct SegmentInfo: Codable, Equatable, Sendable {
    public var id: Int
    public var fileName: String
    public var firstPTS: Double
    public var lastPTS: Double?
    public var frameCount: Int
    public var status: SegmentStatus
    public var bytes: Int64?
    public var failureReason: String?
}

/// One captured frame as recorded: where it went and what the detector saw on it.
public struct FrameRecord: Codable, Equatable, Sendable {
    /// Monotonic index of frames delivered to the app in this session.
    public var sourceIndex: Int
    public var pts: Double
    public var ptsValue: Int64
    public var timescale: Int32
    public var segmentID: Int
    public var segmentFrameIndex: Int
    /// Frames the camera reported dropped immediately before this one (never written).
    public var droppedBefore: Int
    /// false = the detector did not run on this frame (processing stride), so "no ball" means nothing.
    public var analyzed: Bool
    public var ballX: Double?
    public var ballY: Double?
    public var ballDiameter: Double?
    public var candidates: Int

    public init(sourceIndex: Int, pts: Double, ptsValue: Int64, timescale: Int32, segmentID: Int,
                segmentFrameIndex: Int, droppedBefore: Int = 0, analyzed: Bool, ballX: Double? = nil,
                ballY: Double? = nil, ballDiameter: Double? = nil, candidates: Int = 0) {
        self.sourceIndex = sourceIndex
        self.pts = pts
        self.ptsValue = ptsValue
        self.timescale = timescale
        self.segmentID = segmentID
        self.segmentFrameIndex = segmentFrameIndex
        self.droppedBefore = droppedBefore
        self.analyzed = analyzed
        self.ballX = ballX
        self.ballY = ballY
        self.ballDiameter = ballDiameter
        self.candidates = candidates
    }
}

public enum ClipKind: String, Codable, Sendable { case confirmed, needsReview, rejected, manual }
public enum ClipStatus: String, Codable, Sendable { case pending, saved, incomplete, failed }

/// One preserved window. A clip is a time range over the original segment files plus the
/// per-frame mapping, so nothing is re-encoded and original timestamps survive.
public struct ClipRecord: Codable, Equatable, Sendable {
    public var id: String
    public var attemptID: Int?
    public var kind: ClipKind
    public var outcome: AttemptOutcome?
    public var reason: String
    public var intendedBlock: String?
    public var estimatedOnset: Double?
    public var firstMotionTime: Double?
    public var confirmationTime: Double?
    public var desiredStart: Double
    public var desiredEnd: Double
    public var availableStart: Double?
    public var availableEnd: Double?
    public var segmentIDs: [Int]
    public var status: ClipStatus
    public var failureReason: String?
    public var missingPreSeconds: Double
    public var missingPostSeconds: Double
    /// ±protectedHalfWindow around onset fully present with no gaps or drops. nil for manual clips.
    public var impactWindowOK: Bool?
    public var impactGaps: Int
    public var frameCount: Int
    public var nominalInterval: Double?
    public var wallTime: Double
}

public struct CaptureCounts: Equatable, Sendable {
    public var confirmed = 0
    public var saved = 0
    public var incomplete = 0
    public var failed = 0
    public var pending = 0
    public init() {}
}

/// Bookkeeping for automatic research clips (PV-033), independent of AVFoundation so it can be
/// tested. The recorder reports segments and frames; the counting engine reports attempts.
/// Saving never touches the count: this type has no access to the ledger.
public final class ResearchCaptureModel {
    public private(set) var config: CaptureConfig
    public private(set) var segments: [SegmentInfo] = []
    public private(set) var clips: [ClipRecord] = []
    /// Frames of clips that finished since the last `takeFinishedClipFrames()`.
    private var finishedFrames: [String: [FrameRecord]] = [:]
    private var frames: [FrameRecord] = []
    private var pins: [Int: Double] = [:]
    private var pendingDrops = 0
    private var manualCounter = 0
    public private(set) var lastPTS: Double?
    public private(set) var totalDropped = 0
    public private(set) var finished = false

    public init(config: CaptureConfig = CaptureConfig()) {
        self.config = config
    }

    // MARK: - History

    /// Seconds of continuous history currently retained.
    public var historyAvailable: Double {
        guard let first = frames.first?.pts, let last = lastPTS else { return 0 }
        return last - first
    }

    /// True until enough pre-roll exists for a complete clip.
    public var warmingUp: Bool { historyAvailable < config.preRoll }

    // MARK: - Recorder events

    public func segmentStarted(id: Int, fileName: String, firstPTS: Double) {
        segments.append(SegmentInfo(id: id, fileName: fileName, firstPTS: firstPTS, lastPTS: nil,
                                    frameCount: 0, status: .open, bytes: nil, failureReason: nil))
    }

    public func framesDropped(count: Int) {
        pendingDrops += count
        totalDropped += count
    }

    public func frameAppended(_ f: FrameRecord) {
        var f = f
        f.droppedBefore += pendingDrops
        pendingDrops = 0
        frames.append(f)
        lastPTS = f.pts
        if let i = segments.lastIndex(where: { $0.id == f.segmentID }) {
            segments[i].frameCount += 1
            segments[i].lastPTS = f.pts
        }
        pruneFrames()
    }

    @discardableResult
    public func segmentFinalized(id: Int, bytes: Int64?) -> [ClipRecord] {
        if let i = segments.firstIndex(where: { $0.id == id }) {
            segments[i].status = .finalized
            segments[i].bytes = bytes
        }
        return evaluatePending(final: false)
    }

    @discardableResult
    public func segmentFailed(id: Int, reason: String) -> [ClipRecord] {
        if let i = segments.firstIndex(where: { $0.id == id }) {
            segments[i].status = .failed
            segments[i].failureReason = reason
        }
        return evaluatePending(final: false)
    }

    // MARK: - Decision events

    /// Pin history on the first motion candidate so it cannot age out while the decision is pending.
    public func attemptStarted(id: Int, firstMotionTime: Double) {
        pins[id] = firstMotionTime - config.preRoll - 1.0
    }

    /// Creates a clip for confirmed attempts (and, in diagnostic mode, for the others).
    @discardableResult
    public func attemptClosed(_ a: AttemptRecord, intendedBlock: String?, wallTime: Double) -> ClipRecord? {
        pins[a.id] = nil
        let kind: ClipKind
        switch a.outcome {
        case .confirmed: kind = .confirmed
        case .needsReview: kind = .needsReview
        case .rejected: kind = .rejected
        }
        guard kind == .confirmed || config.retainRejectedClips else { return nil }
        if kind != .confirmed, rejectedBytesRetained() >= config.rejectedStorageCapBytes { return nil }
        guard !clips.contains(where: { $0.id == "A\(a.id)" }) else { return nil } // one clip per ID
        let clip = ClipRecord(id: "A\(a.id)", attemptID: a.id, kind: kind, outcome: a.outcome, reason: a.reason.rawValue,
                              intendedBlock: intendedBlock, estimatedOnset: a.estimatedOnset,
                              firstMotionTime: a.firstMotionTime,
                              confirmationTime: a.outcome == .confirmed ? a.decisionTime : nil,
                              desiredStart: a.estimatedOnset - config.preRoll,
                              desiredEnd: a.estimatedOnset + config.postRoll,
                              availableStart: nil, availableEnd: nil, segmentIDs: [], status: .pending,
                              failureReason: finished ? "session already ended" : nil,
                              missingPreSeconds: 0, missingPostSeconds: 0, impactWindowOK: nil, impactGaps: 0,
                              frameCount: 0, nominalInterval: nil, wallTime: wallTime)
        clips.append(clip)
        if finished { _ = evaluatePending(final: true) } else { _ = evaluatePending(final: false) }
        return clips.last(where: { $0.id == clip.id })
    }

    /// "Save recent attempt": keeps the whole retained history up to `now`, independent of the detector.
    @discardableResult
    public func manualSave(now: Double, intendedBlock: String?, wallTime: Double) -> ClipRecord {
        manualCounter += 1
        let clip = ClipRecord(id: "M\(manualCounter)", attemptID: nil, kind: .manual, outcome: nil,
                              reason: "manual save", intendedBlock: intendedBlock, estimatedOnset: nil,
                              firstMotionTime: nil, confirmationTime: nil,
                              desiredStart: now - config.historySeconds, desiredEnd: now,
                              availableStart: nil, availableEnd: nil, segmentIDs: [], status: .pending,
                              failureReason: nil, missingPreSeconds: 0, missingPostSeconds: 0, impactWindowOK: nil,
                              impactGaps: 0, frameCount: 0, nominalInterval: nil, wallTime: wallTime)
        clips.append(clip)
        _ = evaluatePending(final: finished)
        return clips.last!
    }

    /// Session ended, app backgrounded or capture interrupted. Call after the recorder has
    /// finalized (or failed) its open segment. Every pending clip is resolved with what exists:
    /// nothing confirmed is silently discarded.
    @discardableResult
    public func finish(reason: String) -> [ClipRecord] {
        finished = true
        return resolvePending(reason: reason)
    }

    /// Interruption (app backgrounded, camera interrupted, recording stopped for storage) without
    /// ending the session: pending clips are resolved with what exists; later clips work normally.
    @discardableResult
    public func resolvePending(reason: String) -> [ClipRecord] {
        pins.removeAll()
        for i in segments.indices where segments[i].status == .open {
            segments[i].status = .failed
            segments[i].failureReason = "not finalized: \(reason)"
        }
        let done = evaluatePending(final: true)
        for i in clips.indices where clips[i].status != .saved && clips[i].failureReason == nil {
            clips[i].failureReason = reason
        }
        return done
    }

    /// Frames of clips completed since the last call (the app writes them to disk, off the frame queue).
    public func takeFinishedClipFrames() -> [String: [FrameRecord]] {
        defer { finishedFrames = [:] }
        return finishedFrames
    }

    /// Segments no clip, pin or history window needs any more. Removed from the model; the app deletes the files.
    public func takeDeletableSegments() -> [SegmentInfo] {
        let keepFrom = retentionStart()
        var referenced = Set<Int>()
        for c in clips where c.status != .failed { referenced.formUnion(c.segmentIDs) }
        for c in clips where c.status == .pending {
            for s in segments where overlaps(s, c.desiredStart, c.desiredEnd) { referenced.insert(s.id) }
        }
        let gone = segments.filter { s in
            s.status != .open && !referenced.contains(s.id) && (s.lastPTS ?? s.firstPTS) < keepFrom
        }
        let ids = Set(gone.map(\.id))
        segments.removeAll { ids.contains($0.id) }
        return gone
    }

    public var counts: CaptureCounts {
        var c = CaptureCounts()
        c.confirmed = clips.filter { $0.kind == .confirmed }.count
        for clip in clips {
            switch clip.status {
            case .saved: c.saved += 1
            case .incomplete: c.incomplete += 1
            case .failed: c.failed += 1
            case .pending: c.pending += 1
            }
        }
        return c
    }

    // MARK: - Internals

    private func overlaps(_ s: SegmentInfo, _ a: Double, _ b: Double) -> Bool {
        let end = s.lastPTS ?? s.firstPTS
        return s.firstPTS <= b && end >= a
    }

    private func retentionStart() -> Double {
        var start = (lastPTS ?? 0) - config.historySeconds
        for p in pins.values { start = min(start, p) }
        for c in clips where c.status == .pending { start = min(start, c.desiredStart) }
        return start
    }

    private func pruneFrames() {
        let keepFrom = retentionStart()
        if let idx = frames.firstIndex(where: { $0.pts >= keepFrom }), idx > 256 {
            frames.removeFirst(idx)
        }
    }

    private func rejectedBytesRetained() -> Int64 {
        var ids = Set<Int>()
        for c in clips where c.kind != .confirmed && c.kind != .manual { ids.formUnion(c.segmentIDs) }
        let confirmedIDs = Set(clips.filter { $0.kind == .confirmed || $0.kind == .manual }.flatMap(\.segmentIDs))
        return segments.filter { ids.contains($0.id) && !confirmedIDs.contains($0.id) }.compactMap(\.bytes).reduce(0, +)
    }

    private func nominalInterval(_ fs: [FrameRecord]) -> Double? {
        guard fs.count >= 3 else { return nil }
        var diffs: [Double] = []
        for i in 1..<fs.count where fs[i].droppedBefore == 0 { diffs.append(fs[i].pts - fs[i - 1].pts) }
        let m = median(diffs)
        return m > 0 ? m : nil
    }

    private func evaluatePending(final: Bool) -> [ClipRecord] {
        var done: [ClipRecord] = []
        for i in clips.indices where clips[i].status == .pending {
            let c = clips[i]
            let overlapping = segments.filter { overlaps($0, c.desiredStart, c.desiredEnd) }
            let coveredToEnd = segments.contains { $0.status == .finalized && ($0.lastPTS ?? -Double.infinity) >= c.desiredEnd }
            let anyOpen = overlapping.contains { $0.status == .open }
            if !final && (!coveredToEnd || anyOpen) { continue }

            let failedSegs = overlapping.filter { $0.status == .failed }
            let usable = Set(overlapping.filter { $0.status == .finalized }.map(\.id))
            let fs = frames.filter { usable.contains($0.segmentID) && $0.pts >= c.desiredStart && $0.pts <= c.desiredEnd }

            var clip = c
            clip.segmentIDs = Array(Set(fs.map(\.segmentID))).sorted()
            clip.frameCount = fs.count
            clip.availableStart = fs.first?.pts
            clip.availableEnd = fs.last?.pts
            let interval = nominalInterval(fs)
            clip.nominalInterval = interval
            let tol = (interval ?? 1.0 / 30) * config.edgeToleranceFrames
            if let s = clip.availableStart, let e = clip.availableEnd {
                clip.missingPreSeconds = max(0, s - c.desiredStart)
                clip.missingPostSeconds = max(0, c.desiredEnd - e)
            } else {
                clip.missingPreSeconds = c.desiredEnd - c.desiredStart
                clip.missingPostSeconds = 0
            }

            if let onset = c.estimatedOnset {
                let w0 = onset - config.protectedHalfWindow, w1 = onset + config.protectedHalfWindow
                let inside = fs.filter { $0.pts >= w0 && $0.pts <= w1 }
                var gaps = 0
                let gapLimit = (interval ?? 1.0 / 30) * config.gapFactor
                for k in inside.indices {
                    if inside[k].droppedBefore > 0 { gaps += 1; continue }
                    if k > 0, inside[k].pts - inside[k - 1].pts > gapLimit { gaps += 1 }
                }
                // Edges: the frames just outside the window must exist close enough too.
                let coversStart = (clip.availableStart ?? .infinity) <= w0 + tol
                let coversEnd = (clip.availableEnd ?? -.infinity) >= w1 - tol
                clip.impactGaps = gaps
                clip.impactWindowOK = !inside.isEmpty && gaps == 0 && coversStart && coversEnd
            }

            if fs.isEmpty {
                clip.status = .failed
                clip.failureReason = failedSegs.isEmpty ? "no frames available for window" :
                    "segment failed: " + failedSegs.map { "\($0.id) \($0.failureReason ?? "")" }.joined(separator: "; ")
            } else if !failedSegs.isEmpty {
                clip.status = .incomplete
                clip.failureReason = "segment failed: " + failedSegs.map { "\($0.id) \($0.failureReason ?? "")" }.joined(separator: "; ")
            } else if clip.missingPreSeconds > tol || clip.missingPostSeconds > tol {
                clip.status = .incomplete
                var parts: [String] = []
                if clip.missingPreSeconds > tol { parts.append(String(format: "pre-roll short by %.3f s (history unavailable)", clip.missingPreSeconds)) }
                if clip.missingPostSeconds > tol { parts.append(String(format: "post-roll short by %.3f s", clip.missingPostSeconds)) }
                clip.failureReason = parts.joined(separator: "; ")
            } else {
                clip.status = .saved
            }
            clips[i] = clip
            finishedFrames[clip.id] = fs
            done.append(clip)
        }
        if !done.isEmpty { pruneFrames() }
        return done
    }
}
