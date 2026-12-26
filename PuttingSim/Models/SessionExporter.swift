import Foundation
import PuttCore

/// Builds the one-ZIP session export (PV-038) off the main thread: text files from PuttCore's
/// SessionExport, original segment files (hard-linked, not re-encoded), manifest written last.
enum SessionExporter {
    enum ExportError: LocalizedError {
        case zipFailed(String)
        var errorDescription: String? {
            switch self { case .zipFailed(let s): return "ZIP failed: \(s)" }
        }
    }

    static func export(sessionDir: URL?, session: PuttSession, meta: SessionMeta, decisions: [DecisionRecord],
                       followThroughs: [FollowThroughRecord] = [], shotsCSV: String? = nil,
                       completion: @escaping (Result<URL, Error>) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async {
            do {
                let url = try build(sessionDir: sessionDir, session: session, meta: meta, decisions: decisions,
                                    followThroughs: followThroughs, shotsCSV: shotsCSV)
                DispatchQueue.main.async { completion(.success(url)) }
            } catch {
                DispatchQueue.main.async { completion(.failure(error)) }
            }
        }
    }

    private static func build(sessionDir: URL?, session: PuttSession, meta: SessionMeta,
                              decisions: [DecisionRecord], followThroughs: [FollowThroughRecord],
                              shotsCSV: String?) throws -> URL {
        let fm = FileManager.default
        let stamp: String = {
            let f = DateFormatter()
            f.dateFormat = "yyyyMMdd-HHmmss"
            return f.string(from: session.start)
        }()
        let name = "PuttSession-\(stamp)"
        let staging = fm.temporaryDirectory.appendingPathComponent(name, isDirectory: true)
        try? fm.removeItem(at: staging)       // a previous interrupted export
        try fm.createDirectory(at: staging.appendingPathComponent("segments"), withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: staging) }

        let stored = sessionDir.map { ResearchRecorder.loadClips(sessionDir: $0) } ?? []
        var segments: [Int: SegmentInfo] = [:]
        for s in stored { for seg in s.segments { segments[seg.id] = seg } }
        var frames: [String: [FrameRecord]] = [:]
        for s in stored { frames[s.clip.id] = s.frames }

        // Segment files: hard link (instant, no copy) or copy across volumes.
        var inventory: [String: Int64] = [:]
        if let dir = sessionDir {
            for seg in segments.values {
                let src = dir.appendingPathComponent("segments").appendingPathComponent(seg.fileName)
                let dst = staging.appendingPathComponent("segments").appendingPathComponent(seg.fileName)
                guard fm.fileExists(atPath: src.path) else { continue }   // verifier will report it missing
                if (try? fm.linkItem(at: src, to: dst)) == nil { try fm.copyItem(at: src, to: dst) }
                let bytes = (try? fm.attributesOfItem(atPath: dst.path)[.size] as? NSNumber)?.int64Value ?? 0
                inventory["segments/\(seg.fileName)"] = bytes
            }
        }

        // Reclassifications (intended block changes after the session), originals untouched.
        let reclass = (["attempt_id,new_block,wall_time"] + session.reclassifications.map {
            "\($0.attemptID),\($0.block.replacingOccurrences(of: ",", with: ";")),\(String(format: "%.3f", $0.wallTime))"
        }).joined(separator: "\n") + "\n"
        try reclass.write(to: staging.appendingPathComponent("reclassifications.csv"), atomically: true, encoding: .utf8)
        inventory["reclassifications.csv"] = Int64(reclass.utf8.count)

        // v0.7 putt table: launch speed and direction estimates (both scales, both angles).
        if let shots = shotsCSV {
            try shots.write(to: staging.appendingPathComponent("shots.csv"), atomically: true, encoding: .utf8)
            inventory["shots.csv"] = Int64(shots.utf8.count)
        }

        let attempts = session.attempts.map(\.record)
        var files = SessionExport.files(meta: meta, clips: stored.map(\.clip), clipFrames: frames,
                                        segments: Array(segments.values).sorted { $0.id < $1.id },
                                        attempts: attempts, ledger: session.ledger, decisions: decisions,
                                        extraInventory: inventory, followThroughs: followThroughs)
        // Manifest last, so an interrupted export is detectable (no manifest = incomplete).
        let manifest = files.removeValue(forKey: "manifest.json") ?? "{}"
        for (file, text) in files {
            try text.write(to: staging.appendingPathComponent(file), atomically: true, encoding: .utf8)
        }
        try manifest.write(to: staging.appendingPathComponent("manifest.json"), atomically: true, encoding: .utf8)

        // ZIP with the system's own archiver (NSFileCoordinator .forUploading).
        var zipError: NSError?
        var result: URL?
        var copyError: Error?
        let exports = fm.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("exports", isDirectory: true)
        try fm.createDirectory(at: exports, withIntermediateDirectories: true)
        let dest = exports.appendingPathComponent("\(name).zip")
        NSFileCoordinator().coordinate(readingItemAt: staging, options: .forUploading, error: &zipError) { zipURL in
            do {
                let tmp = exports.appendingPathComponent("\(name).zip.partial")
                try? fm.removeItem(at: tmp)
                try fm.copyItem(at: zipURL, to: tmp)
                try? fm.removeItem(at: dest)
                try fm.moveItem(at: tmp, to: dest)
                result = dest
            } catch {
                copyError = error
            }
        }
        if let e = zipError { throw ExportError.zipFailed(e.localizedDescription) }
        if let e = copyError { throw e }
        guard let url = result else { throw ExportError.zipFailed("no archive produced") }
        return url
    }
}
