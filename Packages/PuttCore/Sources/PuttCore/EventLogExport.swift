import Foundation

extension AttemptRecord {
    public static let csvHeader =
        "attempt_id,outcome,reason,estimated_onset_s,first_motion_s,decision_s,decision_latency_s," +
        "forward_diam,path_diam,straightness,observations,confidence,address_x_px,address_y_px," +
        "address_diameter_px,address_noise_diam,jitter_diam,launch_dx,launch_dy,off_aim_deg"

    public var csvRow: String {
        func f(_ v: Double, _ p: Int = 6) -> String { String(format: "%.\(p)f", v) }
        return [String(id), outcome.rawValue, reason.rawValue, f(estimatedOnset),
                firstMotionTime.map { f($0) } ?? "", f(decisionTime), f(decisionLatency),
                f(forwardDiameters, 3), f(pathDiameters, 3), f(straightness, 3), String(observations),
                f(confidence, 3), f(address.center.x, 2), f(address.center.y, 2), f(address.diameter, 2),
                f(address.noiseDiameters, 4), f(address.jitterDiameters, 3),
                launchDirection.map { f($0.x, 4) } ?? "", launchDirection.map { f($0.y, 4) } ?? "",
                offAimDegrees.map { f($0, 1) } ?? ""].joined(separator: ",")
    }
}

/// The compact recent-event log (PV-031 step 6): available before any video exists.
/// Pure: returns file name → contents; the app writes them.
public enum EventLogExport {
    public static let schemaVersion = 1

    public static func files(decisions: [DecisionRecord], attempts: [AttemptRecord], ledger: CountLedger,
                             config: ClassifierConfig, mode: CountingMode, target: Vec2?,
                             appVersion: String, notes: [String: String] = [:],
                             followThroughs: [FollowThroughRecord] = []) -> [String: String] {
        var meta: [String: Any] = [
            "schemaVersion": schemaVersion,
            "appVersion": appVersion,
            "countingMode": mode.rawValue,
            "timeUnits": "seconds, capture presentation clock (CMSampleBuffer PTS)",
            "distanceUnits": "ball diameters at address; positions in camera-buffer pixels (native orientation)",
            "count": ledger.count,
            "autoCount": ledger.autoCount,
            "manualAdds": ledger.manualAdds,
            "manualRemoves": ledger.manualRemoves,
            "dataKind": "observed decisions from the device; not physically validated"
        ]
        if let t = target { meta["targetDirectionBuffer"] = [t.x, t.y] } else { meta["targetDirectionBuffer"] = "any" }
        if let cfgData = try? JSONEncoder().encode(config),
           let cfg = try? JSONSerialization.jsonObject(with: cfgData) {
            meta["classifierConfig"] = cfg
        }
        for (k, v) in notes { meta[k] = v }
        let metaJSON = (try? JSONSerialization.data(withJSONObject: meta, options: [.prettyPrinted, .sortedKeys]))
            .flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
        return [
            "decisions.csv": ([DecisionRecord.csvHeader] + decisions.map(\.csvRow)).joined(separator: "\n") + "\n",
            "attempts.csv": ([AttemptRecord.csvHeader] + attempts.map(\.csvRow)).joined(separator: "\n") + "\n",
            "ledger.csv": ledger.csv(),
            "tracks.csv": SessionExport.tracksCSV(followThroughs),
            "meta.json": metaJSON + "\n"
        ]
    }
}
