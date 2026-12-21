import VideoToolbox
import AVFoundation
import Foundation
import PuttCore

enum RecorderHealth: Equatable {
    case off
    case warmingUp
    case recording
    case storageLow
    case failed(String)

    var label: String {
        switch self {
        case .off: return "REC off"
        case .warmingUp: return "REC warming up"
        case .recording: return "REC"
        case .storageLow: return "REC stopped: storage"
        case .failed: return "REC failed"
        }
    }
}

/// Clip state for the overlay, delivered on main.
struct ResearchStatus: Equatable {
    var health: RecorderHealth = .off
    var counts = CaptureCounts()
    /// Clips written to disk (Saved is announced only after this).
    var persisted = 0
    var historySeconds = 0.0
    var bytesOnDisk: Int64 = 0
    var droppedFrames = 0
}

/// One clip as stored on disk: clips/<id>.json. The export reads these, so clips survive restarts.
struct StoredClip: Codable {
    var clip: ClipRecord
    var frames: [FrameRecord]
    var segments: [SegmentInfo]
}

/// Research mode (PV-033): rolling encoded segments of the full camera frame (no UI, no crop, source
/// cadence), automatic per-attempt windows, atomic finalization. Bounded disk history instead of raw
/// frames in RAM. Everything except writer completion runs on the camera frame queue; saving never
/// blocks detection and has no access to the count.
final class ResearchRecorder {
    let sessionDir: URL
    let model: ResearchCaptureModel
    var onStatus: ((ResearchStatus) -> Void)?

    private let frameQueue: DispatchQueue
    private let ioQueue = DispatchQueue(label: "research.io", qos: .utility)
    private var current: (id: Int, writer: AVAssetWriter, input: AVAssetWriterInput, start: Double, url: URL)?
    private var prepared: (id: Int, writer: AVAssetWriter, input: AVAssetWriterInput, url: URL)?
    private var preparing = false
    private var nextSegmentID: Int
    private var segmentFrame = 0
    private var sourceIndex = 0
    private var formatHint: CMFormatDescription?
    private var settings: [String: Any] = [:]
    private var everStarted = false
    private var stopped = false
    private var storageLow = false
    private var failure: String?
    private var resolveAfterFinalize: (reason: String, end: Bool, done: (() -> Void)?)?
    private var persistedIDs = Set<String>()
    private var bytesOnDisk: Int64 = 0
    private var cameraDrops = 0
    private(set) var codec = "h264"
    var expectedFPS: Double = 30

    var segmentsDir: URL { sessionDir.appendingPathComponent("segments", isDirectory: true) }
    var clipsDir: URL { sessionDir.appendingPathComponent("clips", isDirectory: true) }

    init(sessionID: String, config: CaptureConfig, frameQueue: DispatchQueue) {
        sessionDir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("research", isDirectory: true)
            .appendingPathComponent(sessionID, isDirectory: true)
        model = ResearchCaptureModel(config: config)
        self.frameQueue = frameQueue
        try? FileManager.default.createDirectory(at: sessionDir.appendingPathComponent("segments", isDirectory: true), withIntermediateDirectories: true)
        try? FileManager.default.createDirectory(at: sessionDir.appendingPathComponent("clips", isDirectory: true), withIntermediateDirectories: true)
        nextSegmentID = ResearchRecorder.recover(sessionDir: sessionDir) + 1
    }

    // MARK: - Recovery

    /// After a crash or restart: clips still marked pending become incomplete (never deleted), and
    /// segment files no clip references are removed. Returns the highest segment ID found.
    static func recover(sessionDir: URL) -> Int {
        let fm = FileManager.default
        let clips = sessionDir.appendingPathComponent("clips")
        let segs = sessionDir.appendingPathComponent("segments")
        var referenced = Set<String>()
        for url in (try? fm.contentsOfDirectory(at: clips, includingPropertiesForKeys: nil)) ?? [] where url.pathExtension == "json" {
            guard let data = try? Data(contentsOf: url), var stored = try? JSONDecoder().decode(StoredClip.self, from: data) else { continue }
            if stored.clip.status == .pending {
                stored.clip.status = .incomplete
                stored.clip.failureReason = "app restarted before the clip was finalized"
                if let out = try? JSONEncoder().encode(stored) { try? out.write(to: url, options: .atomic) }
            }
            for s in stored.segments { referenced.insert(s.fileName) }
        }
        var maxID = 0
        for url in (try? fm.contentsOfDirectory(at: segs, includingPropertiesForKeys: nil)) ?? [] {
            let name = url.lastPathComponent
            if let id = Int(name.replacingOccurrences(of: "seg-", with: "").replacingOccurrences(of: ".mov", with: "")) {
                maxID = max(maxID, id)
            }
            if !referenced.contains(name) { try? fm.removeItem(at: url) }
        }
        return maxID
    }

    // MARK: - Per frame (frame queue)

    /// Appends the frame to the current segment before any analysis. nil = not recorded.
    func appendVideo(_ sb: CMSampleBuffer) -> (segmentID: Int, segmentFrame: Int)? {
        guard !stopped else { return nil }
        let pts = CMSampleBufferGetPresentationTimeStamp(sb)
        if formatHint == nil {
            formatHint = CMSampleBufferGetFormatDescription(sb)
            configureSettings()
            prepareNext()
            return nil
        }
        if let cur = current, cur.writer.status == .failed {
            failSegment(cur, reason: cur.writer.error?.localizedDescription ?? "writer failed")
            current = nil
        }
        if current == nil || pts.seconds - current!.start >= model.config.segmentSeconds {
            rotate(at: pts)
        }
        guard let cur = current else {
            if everStarted { model.framesDropped(count: 1) }
            return nil
        }
        guard cur.input.isReadyForMoreMediaData, cur.input.append(sb) else {
            model.framesDropped(count: 1)
            return nil
        }
        defer { segmentFrame += 1 }
        return (cur.id, segmentFrame)
    }

    /// Records what was written and what the detector saw on it (after analysis).
    func frameRecorded(_ at: (segmentID: Int, segmentFrame: Int), pts: CMTime, analyzed: Bool,
                       ball: BallCandidate?, candidates: Int) {
        sourceIndex += 1
        model.frameAppended(FrameRecord(sourceIndex: sourceIndex, pts: pts.seconds, ptsValue: pts.value,
                                        timescale: pts.timescale, segmentID: at.segmentID,
                                        segmentFrameIndex: at.segmentFrame, analyzed: analyzed,
                                        ballX: ball?.center.x, ballY: ball?.center.y,
                                        ballDiameter: ball?.diameter, candidates: candidates))
    }

    /// The camera dropped a frame before delivery (never written).
    func cameraDroppedFrame() {
        cameraDrops += 1
        if everStarted && !stopped { model.framesDropped(count: 1) }
    }

    func attemptStarted(id: Int, firstMotionTime: Double) {
        model.attemptStarted(id: id, firstMotionTime: firstMotionTime)
    }

    func attemptClosed(_ a: AttemptRecord, intendedBlock: String?) {
        if let clip = model.attemptClosed(a, intendedBlock: intendedBlock, wallTime: Date().timeIntervalSince1970) {
            persist([clip], frames: [:])  // pending marker first: a crash cannot lose a confirmed event
            if clip.status != .pending { afterResolution([]) }
        }
        publish()
    }

    func manualSave(now: Double, intendedBlock: String?) {
        let clip = model.manualSave(now: now, intendedBlock: intendedBlock, wallTime: Date().timeIntervalSince1970)
        persist([clip], frames: [:])
        publish()
    }

    // MARK: - Segments

    private func configureSettings() {
        guard let hint = formatHint else { return }
        let dims = CMVideoFormatDescriptionGetDimensions(hint)
        let w = Int(dims.width), h = Int(dims.height)
        let fps = max(1, expectedFPS)
        // High bitrate for analysis; HEVC only where H.264 cannot keep up (4K above 60 fps).
        let useHEVC = max(w, h) >= 3840 && fps > 60
        codec = useHEVC ? "hevc" : "h264"
        let bits = min(160_000_000, Int(Double(w * h) * fps * (useHEVC ? 0.12 : 0.2)))
        var props: [String: Any] = [
            AVVideoAverageBitRateKey: bits,
            AVVideoMaxKeyFrameIntervalDurationKey: 0.5,
            AVVideoAllowFrameReorderingKey: false,
            AVVideoExpectedSourceFrameRateKey: Int(fps)
        ]
        props[AVVideoProfileLevelKey] = useHEVC ? (kVTProfileLevel_HEVC_Main_AutoLevel as String) : AVVideoProfileLevelH264HighAutoLevel
        settings = [
            AVVideoCodecKey: useHEVC ? AVVideoCodecType.hevc : AVVideoCodecType.h264,
            AVVideoWidthKey: w,
            AVVideoHeightKey: h,
            AVVideoCompressionPropertiesKey: props
        ]
    }

    /// Creates the next writer off the frame queue so rotation never stalls capture.
    private func prepareNext() {
        guard !preparing, prepared == nil, !stopped, let hint = formatHint else { return }
        preparing = true
        let id = nextSegmentID
        nextSegmentID += 1
        let url = segmentsDir.appendingPathComponent(String(format: "seg-%05d.mov", id))
        let settings = self.settings
        let minFree = model.config.minFreeBytes
        ioQueue.async { [weak self] in
            guard let self else { return }
            let free = (try? self.sessionDir.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?
                .volumeAvailableCapacityForImportantUsage ?? Int64.max
            if free < minFree {
                self.frameQueue.async { self.storageLow = true; self.preparing = false; self.publish() }
                return
            }
            do {
                try? FileManager.default.removeItem(at: url)
                let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
                let input = AVAssetWriterInput(mediaType: .video, outputSettings: settings, sourceFormatHint: hint)
                input.expectsMediaDataInRealTime = true
                guard writer.canAdd(input) else { throw NSError(domain: "research", code: 1, userInfo: [NSLocalizedDescriptionKey: "cannot add video input"]) }
                writer.add(input)
                guard writer.startWriting() else { throw writer.error ?? NSError(domain: "research", code: 2) }
                self.frameQueue.async {
                    self.preparing = false
                    if self.stopped { writer.cancelWriting(); return }
                    self.prepared = (id, writer, input, url)
                }
            } catch {
                self.frameQueue.async {
                    self.preparing = false
                    self.failure = error.localizedDescription
                    self.publish()
                }
            }
        }
    }

    private func rotate(at pts: CMTime) {
        if let cur = current {
            finishSegment(cur)
            current = nil
        }
        if storageLow {
            stop(reason: "storage below \(model.config.minFreeBytes / 1_000_000) MB")
            return
        }
        guard let p = prepared else { prepareNext(); return }
        prepared = nil
        p.writer.startSession(atSourceTime: pts)
        current = (p.id, p.writer, p.input, pts.seconds, p.url)
        segmentFrame = 0
        everStarted = true
        model.segmentStarted(id: p.id, fileName: p.url.lastPathComponent, firstPTS: pts.seconds)
        prepareNext()
    }

    private func finishSegment(_ cur: (id: Int, writer: AVAssetWriter, input: AVAssetWriterInput, start: Double, url: URL)) {
        cur.input.markAsFinished()
        let writer = cur.writer
        let id = cur.id
        let url = cur.url
        writer.finishWriting { [self] in  // strong: an ended recorder must still finalize its clips
            let ok = writer.status == .completed
            let reason = writer.error?.localizedDescription ?? "writer status \(writer.status.rawValue)"
            let bytes = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.int64Value
            self.frameQueue.async {
                // self is retained until the last segment is resolved.
                let done = ok ? self.model.segmentFinalized(id: id, bytes: bytes) : self.model.segmentFailed(id: id, reason: reason)
                if ok { self.bytesOnDisk += bytes ?? 0 }
                self.afterResolution(done)
                if let r = self.resolveAfterFinalize, self.current == nil {
                    self.resolveAfterFinalize = nil
                    let more = r.end ? self.model.finish(reason: r.reason) : self.model.resolvePending(reason: r.reason)
                    self.afterResolution(more)
                    self.ioQueue.async { DispatchQueue.main.async { r.done?() } }
                }
            }
        }
    }

    private func failSegment(_ cur: (id: Int, writer: AVAssetWriter, input: AVAssetWriterInput, start: Double, url: URL), reason: String) {
        cur.writer.cancelWriting()
        afterResolution(model.segmentFailed(id: cur.id, reason: reason))
    }

    // MARK: - Stop / interrupt / end

    /// Stops recording (counting continues). Pending clips are resolved once the open segment is final.
    func stop(reason: String, endSession: Bool = false, completion: (() -> Void)? = nil) {
        stopped = true
        prepared?.writer.cancelWriting()
        prepared = nil
        if let cur = current {
            current = nil
            resolveAfterFinalize = (reason, endSession, completion)
            finishSegment(cur)
        } else {
            let done = endSession ? model.finish(reason: reason) : model.resolvePending(reason: reason)
            afterResolution(done)
            if let completion { ioQueue.async { DispatchQueue.main.async { completion() } } }
        }
        publish()
    }

    /// Resume after an interruption (app back in the foreground).
    func resume() {
        guard stopped, !storageLow, !model.finished else { return }
        stopped = false
        prepareNext()
        publish()
    }

    // MARK: - Persistence

    private func afterResolution(_ done: [ClipRecord]) {
        let frames = model.takeFinishedClipFrames()
        if !done.isEmpty { persist(done, frames: frames) }
        let gone = model.takeDeletableSegments()
        if !gone.isEmpty {
            let dir = segmentsDir
            ioQueue.async { for s in gone { try? FileManager.default.removeItem(at: dir.appendingPathComponent(s.fileName)) } }
            bytesOnDisk -= gone.compactMap(\.bytes).reduce(0, +)
        }
        publish()
    }

    /// Atomic write (temp file + rename via Data.write(.atomic)) on the io queue.
    private func persist(_ clips: [ClipRecord], frames: [String: [FrameRecord]]) {
        let segs = model.segments
        let dir = clipsDir
        let items = clips.map { c in
            StoredClip(clip: c, frames: frames[c.id] ?? [], segments: segs.filter { c.segmentIDs.contains($0.id) })
        }
        ioQueue.async { [weak self] in
            var written: [String] = []
            for item in items {
                guard let data = try? JSONEncoder().encode(item) else { continue }
                if (try? data.write(to: dir.appendingPathComponent("\(item.clip.id).json"), options: .atomic)) != nil,
                   item.clip.status != .pending {
                    written.append(item.clip.id)
                }
            }
            self?.frameQueue.async {
                guard let self else { return }
                self.persistedIDs.formUnion(written)
                self.publish()
            }
        }
    }

    private func publish() {
        var s = ResearchStatus()
        if let f = failure { s.health = .failed(f) }
        else if storageLow { s.health = .storageLow }
        else if stopped { s.health = .off }
        else { s.health = model.warmingUp ? .warmingUp : .recording }
        s.counts = model.counts
        s.persisted = persistedIDs.count
        s.historySeconds = model.historyAvailable
        s.bytesOnDisk = bytesOnDisk
        s.droppedFrames = model.totalDropped
        DispatchQueue.main.async { [weak self] in self?.onStatus?(s) }
    }

    /// Call periodically (frame queue) to refresh warm-up/history state on screen.
    func tick() { publish() }

    // MARK: - Export (called after stop/end, off the frame queue)

    /// Reads every stored clip of the session (all runs, survives restarts).
    static func loadClips(sessionDir: URL) -> [StoredClip] {
        let dir = sessionDir.appendingPathComponent("clips")
        let urls = ((try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.pathExtension == "json" }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
        return urls.compactMap { try? JSONDecoder().decode(StoredClip.self, from: Data(contentsOf: $0)) }
    }
}
