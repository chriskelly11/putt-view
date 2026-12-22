import Foundation

// MARK: - PV-502: runtime diagnostics (formatting only; the app fills the values)

/// ProcessInfo.ThermalState, mirrored so formatting stays testable without UIKit.
public enum ThermalLevel: String, Codable, Sendable {
    case nominal, fair, serious, critical, unknown

    public var isConcerning: Bool { self == .serious || self == .critical }
}

/// What the camera and analysis are actually doing, for the compact HUD and the detail panel.
/// Observations only: nothing here changes capture or counting.
public struct CameraDiagnostics: Equatable, Sendable {
    public var rates = FrameRates()
    public var stride = 1
    /// Mean detector + classifier time per analysed frame, ms.
    public var analysisMs = 0.0
    /// Mean research-recorder time per frame (append + bookkeeping), ms. 0 when not recording.
    public var recorderMs = 0.0
    public var recording = false
    public var cameraDrops = 0
    /// Exposure and ISO the device reports now (nil until known).
    public var exposureSeconds: Double?
    public var iso: Double?
    public var thermal: ThermalLevel = .unknown
    /// Active format as read back from the device.
    public var format = ""
    /// PV-503: the exposure choice, the plan applied for it, and whether applying timed out.
    public var exposureSetting: ExposureSetting = .auto
    public var exposurePlan: ExposurePlan?
    public var exposureTimedOut = false
    /// "settling exposure" / "learning mat" while the detector isn't active yet; empty otherwise.
    public var settling = ""
    /// PV-504: whole-callback timing and drops by reason.
    public var timing = CallbackTiming()
    public var drops = DropCounts()

    public init() {}

    /// Above this share of the frame interval the frame queue has no slack left.
    public static let loadWarning = 0.9

    /// Longer exposures than this smear a putted ball by more than about half a diameter at normal
    /// six-foot speeds (docs/TRACKING-AUDIT.md section 4.8), so they are flagged.
    public static let blurWarningSeconds = 1.0 / 250

    /// "1/1000" for exposures under a second, "0.5 s" otherwise, "–" when unknown.
    public static func exposureText(_ seconds: Double?) -> String {
        guard let s = seconds, s > 0 else { return "–" }
        if s >= 0.5 { return String(format: "%.1f s", s) }
        return "1/\(Int((1 / s).rounded()))"
    }

    private static func fps(_ v: Double) -> String { v > 0 ? String(format: "%.0f", v) : "–" }

    /// One short line for the top bar: delivered fps, analyzed fps, exposure.
    public var hudText: String {
        "\(Self.fps(rates.delivered)) fps · A \(Self.fps(rates.analyzed)) · \(Self.exposureText(exposureSeconds))"
    }

    /// Plain-language problems worth a glance; empty when all is well.
    public var warnings: [String] {
        var w: [String] = []
        if rates.deliveredShort {
            w.append(String(format: "Camera delivers %.0f of %.0f fps", rates.delivered, rates.requested))
        }
        if rates.delivered > 0, !rates.analyzingEveryFrame {
            w.append(String(format: "Analyzing %.0f of %.0f fps (every %d frames)", rates.analyzed, rates.delivered, stride))
        }
        if let p = exposurePlan, p.lowLight {
            w.append(String(format: "Low light for %@: image %.0f%% darker than auto. Add light or pick a slower exposure",
                            p.setting.label, (1 - p.brightnessRatio) * 100))
        }
        if exposureTimedOut {
            w.append("Exposure did not confirm in time; it may not be final")
        }
        if let e = exposureSeconds, e > Self.blurWarningSeconds {
            w.append("Exposure \(Self.exposureText(e)) s: fast putts will blur")
        }
        if timing.load > Self.loadWarning {
            w.append(String(format: "Frame processing uses %.0f%% of each frame interval", timing.load * 100))
        }
        if drops.outOfBuffers > 0 {
            w.append("Camera ran out of buffers \(drops.outOfBuffers)×: frames held too long")
        }
        if thermal.isConcerning {
            w.append("Phone is hot (\(thermal.rawValue)): frame rate may drop")
        }
        return w
    }

    /// The expanded panel, one fact per line.
    public var detailLines: [String] {
        var lines = [
            String(format: "Rates: requested %.0f · delivered %.1f · analyzed %.1f fps · every %d frame(s)",
                   rates.requested, rates.delivered, rates.analyzed, stride),
            "Exposure \(Self.exposureText(exposureSeconds)) s · ISO \(iso.map { String(format: "%.0f", $0) } ?? "–")"
                + " · setting \(exposureSetting.label)" + (settling.isEmpty ? "" : " · \(settling)"),
            String(format: "Processing: analysis %.2f ms/frame · recorder %@", analysisMs,
                   recording ? String(format: "%.2f ms/frame", recorderMs) : "off"),
            String(format: "Callback: %.2f ms mean · %.2f ms max · other %.2f ms · load %.0f%%%@",
                   timing.totalMs, timing.totalMaxMs, timing.overheadMs, timing.load * 100,
                   timing.latencyMs.map { String(format: " · delay %.1f ms", $0) } ?? ""),
            "Dropped by camera: \(drops.total > 0 ? drops.summary : String(cameraDrops))",
            "Thermal: \(thermal.rawValue)"
        ]
        if let p = exposurePlan {
            lines.append("Exposure plan: \(p.summary) (auto was \(Self.exposureText(p.autoSeconds)) at ISO \(Int(p.autoISO.rounded())))")
        }
        if !format.isEmpty { lines.append("Format: \(format)") }
        return lines
    }
}
