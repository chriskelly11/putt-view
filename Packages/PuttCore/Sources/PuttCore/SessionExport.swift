import Foundation

/// Everything the device knows about the session that is not per-frame. Optional fields stay
/// null in the export; nothing is invented.
public struct SessionMeta: Codable, Equatable, Sendable {
    public var sessionID: String
    public var startWall: Double
    public var endWall: Double?
    public var appVersion: String
    public var deviceModelIdentifier: String
    public var systemVersion: String
    public var countingMode: String
    public var classifierConfig: ClassifierConfig
    public var captureConfig: CaptureConfig
    public var camera: CameraDescription
    public var geometry: SetupGeometry
    public var thermal: ThermalSummary
    public var practice: String
    /// Free-form environment notes (memory trend, processing stride, ...), all optional.
    public var notes: [String: String] = [:]
    /// How the preview, the square and the aim were converted to buffer pixels (v0.4).
    public var preview: PreviewRecord? = nil

    public init(sessionID: String, startWall: Double, endWall: Double?, appVersion: String,
                deviceModelIdentifier: String, systemVersion: String, countingMode: String,
                classifierConfig: ClassifierConfig, captureConfig: CaptureConfig, camera: CameraDescription,
                geometry: SetupGeometry, thermal: ThermalSummary, practice: String, notes: [String: String] = [:]) {
        self.notes = notes
        self.sessionID = sessionID
        self.startWall = startWall
        self.endWall = endWall
        self.appVersion = appVersion
        self.deviceModelIdentifier = deviceModelIdentifier
        self.systemVersion = systemVersion
        self.countingMode = countingMode
        self.classifierConfig = classifierConfig
        self.captureConfig = captureConfig
        self.camera = camera
        self.geometry = geometry
        self.thermal = thermal
        self.practice = practice
    }
}

/// The buffer ↔ screen conversion actually in use, for the record. No logic reads it back.
public struct PreviewRecord: Codable, Equatable, Sendable {
    /// Clockwise rotation from the buffer to the screen, as reported by the preview connection
    /// (videoRotationAngle); nil if the connection did not report one.
    public var connectionRotationDegrees: Double?
    /// Rotation used by the pure mapping.
    public var mappingRotationDegrees: Int
    public var mirrored: Bool
    /// Largest corner difference between the pure mapping and the preview layer for the square,
    /// as a fraction of the frame; nil if the layer was not ready.
    public var crossCheckDifference: Double?
    /// "mapping" or "previewLayer": which conversion the square, ball marker, track and aim used.
    public var conversionUsed: String
    /// "any", "up", "right", "down", "left" or "learned".
    public var aimSetting: String
    /// Aim as a unit vector in screen points (y down) and in buffer pixels; nil for "any".
    public var aimView: Vec2?
    public var aimBuffer: Vec2?

    public init(connectionRotationDegrees: Double?, mappingRotationDegrees: Int, mirrored: Bool,
                crossCheckDifference: Double?, conversionUsed: String, aimSetting: String,
                aimView: Vec2?, aimBuffer: Vec2?) {
        self.connectionRotationDegrees = connectionRotationDegrees
        self.mappingRotationDegrees = mappingRotationDegrees
        self.mirrored = mirrored
        self.crossCheckDifference = crossCheckDifference
        self.conversionUsed = conversionUsed
        self.aimSetting = aimSetting
        self.aimView = aimView
        self.aimBuffer = aimBuffer
    }
}

/// Actual camera mode as delivered, plus settings when the device reports them.
public struct CameraDescription: Codable, Equatable, Sendable {
    public var requestedMode: String
    public var width: Int
    public var height: Int
    public var requestedFPS: Double
    public var deliveredFPS: Double?
    public var codec: String
    public var orientation: String
    public var lens: String
    public var zoomFactor: Double?
    public var stabilization: String
    public var exposureSeconds: Double?
    public var iso: Double?
    public var lensPosition: Double?
    public var exposureLocked: Bool?

    public init(requestedMode: String, width: Int, height: Int, requestedFPS: Double, deliveredFPS: Double? = nil,
                codec: String = "h264", orientation: String = "buffer native landscape; display rotated 90° clockwise (portrait)",
                lens: String = "back wide", zoomFactor: Double? = nil, stabilization: String = "off",
                exposureSeconds: Double? = nil, iso: Double? = nil, lensPosition: Double? = nil, exposureLocked: Bool? = nil) {
        self.requestedMode = requestedMode
        self.width = width
        self.height = height
        self.requestedFPS = requestedFPS
        self.deliveredFPS = deliveredFPS
        self.codec = codec
        self.orientation = orientation
        self.lens = lens
        self.zoomFactor = zoomFactor
        self.stabilization = stabilization
        self.exposureSeconds = exposureSeconds
        self.iso = iso
        self.lensPosition = lensPosition
        self.exposureLocked = exposureLocked
    }
}

public struct ThermalSummary: Codable, Equatable, Sendable {
    /// Worst ProcessInfo.ThermalState seen: nominal, fair, serious, critical.
    public var worst: String
    /// Seconds spent in each state.
    public var secondsByState: [String: Double]

    public init(worst: String = "nominal", secondsByState: [String: Double] = [:]) {
        self.worst = worst
        self.secondsByState = secondsByState
    }
}

/// Session export (PV-038). Pure: builds file contents; the app writes them and the segment files.
public enum SessionExport {
    public static let schemaVersion = 1

    public static let eventsHeader =
        "clip_id,attempt_id,kind,outcome,reason,intended_block,estimated_onset_s,first_motion_s,confirmation_s," +
        "decision_latency_s,count_corrections,desired_start_s,desired_end_s,available_start_s,available_end_s," +
        "segment_files,status,failure_reason,missing_pre_s,missing_post_s,impact_window_ok,impact_gaps,frames"

    public static let framesHeader =
        "clip_id,attempt_id,source_index,pts_s,pts_value,timescale,segment_id,segment_file,segment_frame_index," +
        "segment_time_s,gap_before_s,dropped_before,analyzed,ball_x_px,ball_y_px,ball_diameter_px,candidates,crop"

    public static let referencesHeader =
        "attempt_id,clip_id,mevo_launch_speed,mevo_speed_unit,mevo_launch_direction,mevo_direction_unit," +
        "mevo_distance,mevo_distance_unit,mevo_no_read,tape_offset,tape_offset_unit,notes"

    public static let tracksHeader =
        "attempt_id,outcome,end_reason,kind,index,time_s,x_px,y_px,diameter_px,fit_rms_diam"

    /// tracks.csv: every follow-through as raw observations, then the fitted estimate.
    public static func tracksCSV(_ records: [FollowThroughRecord]) -> String {
        var rows = [tracksHeader]
        for r in records {
            let rms = num(r.fitRMSDiameters, 4)
            for (kind, pts) in [("raw", r.raw), ("fitted", r.fitted)] {
                for (i, p) in pts.enumerated() {
                    rows.append([String(r.attemptID), r.outcome.rawValue, r.endReason.rawValue, kind, String(i),
                                 num(p.time), num(p.center.x, 2), num(p.center.y, 2), num(p.diameter, 2), rms]
                        .joined(separator: ","))
                }
            }
        }
        return rows.joined(separator: "\n") + "\n"
    }

    static func clean(_ s: String) -> String {
        s.replacingOccurrences(of: ",", with: ";").replacingOccurrences(of: "\n", with: " ")
    }

    static func num(_ v: Double?, _ p: Int = 6) -> String { v.map { String(format: "%.\(p)f", $0) } ?? "" }

    /// - Parameters:
    ///   - clipFrames: frames per clip ID, as recorded.
    ///   - segmentFiles: file name (relative to `segments/`) per segment ID that is included.
    ///   - extraInventory: other files written by the app (path → bytes), e.g. segment videos.
    public static func files(meta: SessionMeta, clips: [ClipRecord], clipFrames: [String: [FrameRecord]],
                             segments: [SegmentInfo], attempts: [AttemptRecord], ledger: CountLedger,
                             decisions: [DecisionRecord], extraInventory: [String: Int64],
                             followThroughs: [FollowThroughRecord] = []) -> [String: String] {
        let segByID = Dictionary(segments.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })

        // events.csv: one row per clip, plus confirmed/needs-review attempts that have no clip.
        var eventRows: [String] = []
        let attemptByID = Dictionary(attempts.map { ($0.id, $0) }, uniquingKeysWith: { _, b in b })
        func corrections(_ id: Int?) -> String {
            guard let id else { return "" }
            return ledger.entries.filter { $0.attemptID == id && $0.kind != .auto }
                .map { "\($0.kind.rawValue):\(clean($0.reason))" }.joined(separator: "|")
        }
        for c in clips {
            let a = c.attemptID.flatMap { attemptByID[$0] }
            let files = c.segmentIDs.compactMap { segByID[$0]?.fileName }.map { "segments/\($0)" }.joined(separator: ";")
            eventRows.append([
                c.id, c.attemptID.map(String.init) ?? "", c.kind.rawValue, c.outcome?.rawValue ?? "", clean(c.reason),
                clean(c.intendedBlock ?? ""), num(c.estimatedOnset), num(c.firstMotionTime), num(c.confirmationTime),
                num(a?.decisionLatency), corrections(c.attemptID), num(c.desiredStart), num(c.desiredEnd),
                num(c.availableStart), num(c.availableEnd), files, c.status.rawValue, clean(c.failureReason ?? ""),
                num(c.missingPreSeconds, 4), num(c.missingPostSeconds, 4),
                c.impactWindowOK.map { $0 ? "1" : "0" } ?? "", String(c.impactGaps), String(c.frameCount)
            ].joined(separator: ","))
        }
        let clipped = Set(clips.compactMap(\.attemptID))
        for a in attempts where a.outcome != .rejected && !clipped.contains(a.id) {
            eventRows.append([
                "", String(a.id), a.outcome == .confirmed ? "confirmed" : "needsReview", a.outcome.rawValue,
                a.reason.rawValue, "", num(a.estimatedOnset), num(a.firstMotionTime),
                num(a.outcome == .confirmed ? a.decisionTime : nil), num(a.decisionLatency), corrections(a.id),
                "", "", "", "", "", "no_clip", "research recording off or not retained", "", "", "", "0", "0"
            ].joined(separator: ","))
        }

        // frames.csv
        var frameRows: [String] = []
        for c in clips {
            let fs = clipFrames[c.id] ?? []
            var prev: Double?
            for f in fs {
                let seg = segByID[f.segmentID]
                frameRows.append([
                    c.id, c.attemptID.map(String.init) ?? "", String(f.sourceIndex), num(f.pts), String(f.ptsValue),
                    String(f.timescale), String(f.segmentID), seg.map { "segments/\($0.fileName)" } ?? "",
                    String(f.segmentFrameIndex), num(seg.map { f.pts - $0.firstPTS }), num(prev.map { f.pts - $0 }),
                    String(f.droppedBefore), f.analyzed ? "1" : "0", num(f.ballX, 2), num(f.ballY, 2),
                    num(f.ballDiameter, 2), String(f.candidates), "none"
                ].joined(separator: ","))
                prev = f.pts
            }
        }

        let refRows = clips.filter { $0.kind != .rejected }.map {
            [$0.attemptID.map(String.init) ?? "", $0.id, "", "", "", "", "", "", "", "", "", ""].joined(separator: ",")
        }

        var out: [String: String] = [
            "events.csv": ([eventsHeader] + eventRows).joined(separator: "\n") + "\n",
            "frames.csv": ([framesHeader] + frameRows).joined(separator: "\n") + "\n",
            "references.csv": ([referencesHeader] + refRows).joined(separator: "\n") + "\n",
            "ledger.csv": ledger.csv(),
            "decisions.csv": ([DecisionRecord.csvHeader] + decisions.map(\.csvRow)).joined(separator: "\n") + "\n",
            "attempts.csv": ([AttemptRecord.csvHeader] + attempts.map(\.csvRow)).joined(separator: "\n") + "\n",
            "tracks.csv": tracksCSV(followThroughs),
            "README.txt": readme
        ]

        // manifest.json last, with the inventory of everything above plus the app's extra files.
        var inventory: [[String: Any]] = out.keys.sorted().map { ["path": $0, "bytes": out[$0]!.utf8.count, "kind": "text"] }
        for (path, bytes) in extraInventory.sorted(by: { $0.key < $1.key }) {
            inventory.append(["path": path, "bytes": bytes, "kind": path.hasSuffix(".mov") ? "video" : "other"])
        }
        let counts = clips.reduce(into: [String: Int]()) { $0[$1.status.rawValue, default: 0] += 1 }
        var manifest: [String: Any] = [
            "schemaVersion": schemaVersion,
            "timing": ["units": "seconds", "clock": "capture presentation time (CMSampleBuffer PTS, host clock)",
                       "ptsValueTimescale": "pts_s = pts_value / timescale"],
            "dataKind": "device observations and decisions; estimates are labelled; not physically validated",
            "counts": ["ledgerCount": ledger.count, "auto": ledger.autoCount, "manualAdds": ledger.manualAdds,
                       "manualRemoves": ledger.manualRemoves, "clips": counts],
            "segments": segments.map { s -> [String: Any] in
                var d: [String: Any] = ["id": s.id, "file": "segments/\(s.fileName)", "firstPTS": s.firstPTS,
                                        "frames": s.frameCount, "status": s.status.rawValue]
                d["lastPTS"] = s.lastPTS ?? NSNull()
                d["bytes"] = s.bytes ?? NSNull()
                d["failureReason"] = s.failureReason ?? NSNull()
                return d
            },
            "files": inventory
        ]
        if let data = try? JSONEncoder().encode(meta), let obj = try? JSONSerialization.jsonObject(with: data) {
            manifest["session"] = obj
        }
        let json = (try? JSONSerialization.data(withJSONObject: manifest, options: [.prettyPrinted, .sortedKeys]))
            .flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
        out["manifest.json"] = json + "\n"
        return out
    }

    public static let readme = """
    Putt Counter research session export (schema 1)

    manifest.json   session, build, config, actual camera mode, timing units, geometry and calibration
                    validity, environment, thermal summary, segment list and file inventory.
    events.csv      one row per preserved clip (and per confirmed / needs-review attempt without a clip):
                    IDs, intended block, estimated onset, confirmation, decision, corrections, clip range,
                    completeness and failure reason. impact_window_ok = the ±0.25 s around estimated onset is
                    present with no gaps or drops. Onset is an estimate, not a measured contact time.
    frames.csv      every frame of every clip: original presentation time (pts_value / timescale), source
                    index, segment file + frame index, gaps and drops, whether the detector analysed it and
                    what it saw. analyzed=0 means never analysed (not a miss).
    references.csv  optional reference measurements (e.g. Mevo+) to fill in later, paired by attempt_id.
                    Empty cells mean no value. Never pair by row order.
    segments/       original encoded video segments (H.264 .mov), uncut, full scene, no UI. A clip's frames
                    are found through frames.csv; segments may extend beyond the clip window.
    ledger.csv, attempts.csv, decisions.csv   count changes, all attempts and classifier transitions.
                    attempts.csv launch_dx/launch_dy = unit direction of the net movement at the decision
                    (buffer pixels); off_aim_deg = its angle from the aim (empty when aim is "any").
    tracks.csv      the ball followed after each decided attempt, until it stopped, was lost or a new
                    ball armed: kind=raw rows are observations (buffer pixels, capture time); kind=fitted
                    rows are an estimate (per-axis quadratic in time over the moving part). Display and
                    logging only: the follow-through never changes the count.
    shots.csv       (v0.7) launch speed and start direction per decided putt, ESTIMATES: least-squares
                    over the first 0.1 s after the ball left the address. speed_mph_ball_scale uses the
                    session's median ball size; speed_mph_ruler_scale uses the tapped ruler (testing).
                    Angles on screen, + = right looking along the roll. Comment lines start with #.

    Verify on Windows (PowerShell, from the repo):
      powershell -ExecutionPolicy Bypass -File tools\\Verify-PuttSession.ps1 -Path <export.zip or folder>
    Private recordings stay out of Git.

    """
}

/// Reads an export back and checks it (used by tests; mirrored by tools/Verify-PuttSession.ps1).
public enum SessionExportVerifier {
    public struct Report: Equatable, Sendable {
        public var errors: [String] = []
        public var warnings: [String] = []
        public var clipsChecked = 0
        public var framesChecked = 0
        public var ok: Bool { errors.isEmpty }
    }

    static func rows(_ csv: String) -> (header: [String], rows: [[String: String]]) {
        let lines = csv.split(separator: "\n", omittingEmptySubsequences: true).map(String.init)
        guard let h = lines.first else { return ([], []) }
        let header = h.components(separatedBy: ",")
        let rows = lines.dropFirst().map { line -> [String: String] in
            let cols = line.components(separatedBy: ",")
            var d: [String: String] = [:]
            for (i, k) in header.enumerated() { d[k] = i < cols.count ? cols[i] : "" }
            return d
        }
        return (header, rows)
    }

    /// - Parameter presentFiles: every path that exists in the export (for missing-file checks).
    public static func verify(files: [String: String], presentFiles: Set<String>) -> Report {
        var r = Report()
        for name in ["manifest.json", "events.csv", "frames.csv", "references.csv", "README.txt"] where files[name] == nil {
            r.errors.append("missing \(name)")
        }
        guard let manifestText = files["manifest.json"],
              let manifest = try? JSONSerialization.jsonObject(with: Data(manifestText.utf8)) as? [String: Any] else {
            r.errors.append("manifest.json unreadable")
            return r
        }
        if (manifest["schemaVersion"] as? Int) != SessionExport.schemaVersion { r.errors.append("unexpected schemaVersion") }
        for f in (manifest["files"] as? [[String: Any]]) ?? [] {
            if let p = f["path"] as? String, p != "manifest.json", !presentFiles.contains(p) { r.errors.append("listed but missing: \(p)") }
        }

        let events = rows(files["events.csv"] ?? "")
        let frames = rows(files["frames.csv"] ?? "")
        let refs = rows(files["references.csv"] ?? "")
        var clipIDs = Set<String>()
        for e in events.rows {
            let id = e["clip_id"] ?? ""
            if id.isEmpty { continue }
            if !clipIDs.insert(id).inserted { r.errors.append("duplicate clip_id \(id)") }
            for seg in (e["segment_files"] ?? "").split(separator: ";") where !presentFiles.contains(String(seg)) {
                r.errors.append("\(id): missing segment \(seg)")
            }
        }
        let attemptIDs = events.rows.compactMap { $0["attempt_id"] }.filter { !$0.isEmpty }
        if Set(attemptIDs).count != attemptIDs.count { r.errors.append("duplicate attempt_id in events.csv") }

        var byClip: [String: [[String: String]]] = [:]
        for f in frames.rows { byClip[f["clip_id"] ?? "", default: []].append(f) }
        for e in events.rows {
            guard let id = e["clip_id"], !id.isEmpty else { continue }
            let fs = byClip[id] ?? []
            r.clipsChecked += 1
            if String(fs.count) != e["frames"] { r.errors.append("\(id): frames.csv has \(fs.count) rows, events says \(e["frames"] ?? "?")") }
            var prev: Double?
            for f in fs {
                r.framesChecked += 1
                guard let pts = Double(f["pts_s"] ?? ""), let v = Double(f["pts_value"] ?? ""),
                      let ts = Double(f["timescale"] ?? ""), ts > 0 else {
                    r.errors.append("\(id): unreadable timestamp at source \(f["source_index"] ?? "?")")
                    continue
                }
                if abs(v / ts - pts) > 1e-5 { r.errors.append("\(id): pts_s ≠ pts_value/timescale at source \(f["source_index"] ?? "?")") }
                if let p = prev, pts <= p { r.errors.append("\(id): timestamps not increasing at source \(f["source_index"] ?? "?")") }
                if let seg = f["segment_file"], !seg.isEmpty, !presentFiles.contains(seg) { r.errors.append("\(id): frame references missing \(seg)") }
                prev = pts
            }
            if let s = Double(e["available_start_s"] ?? ""), let first = fs.first.flatMap({ Double($0["pts_s"] ?? "") }),
               abs(s - first) > 1e-5 { r.errors.append("\(id): available_start_s does not match first frame") }
            if let end = Double(e["available_end_s"] ?? ""), let last = fs.last.flatMap({ Double($0["pts_s"] ?? "") }),
               abs(end - last) > 1e-5 { r.errors.append("\(id): available_end_s does not match last frame") }
            if e["status"] == "saved", e["impact_window_ok"] == "0", e["kind"] != "manual" {
                r.warnings.append("\(id): saved but impact window compromised (gaps \(e["impact_gaps"] ?? "?"))")
            }
        }
        for ref in refs.rows {
            if let cid = ref["clip_id"], !cid.isEmpty, !clipIDs.contains(cid) { r.errors.append("references.csv: unknown clip \(cid)") }
        }
        return r
    }
}
