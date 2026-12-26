import Foundation

/// v0.7 shot metrics: launch speed and start direction per putt, plus the session pixel scale.
/// Everything here is an ESTIMATE from camera observations, not physically validated, until it is
/// compared against an independent reference (tape, printed ruler, launch monitor).
public enum Golf {
    /// Regulation minimum ball diameter.
    public static let ballDiameterMM = 42.67
    public static let mmPerInch = 25.4
    /// 1 m/s in mph.
    public static let mphPerMetrePerSecond = 2.236936
}

/// Session pixel scale from the ball at rest. Each settled address contributes its averaged
/// diameter; the session uses the median, so one bad measurement (shadow, putter nearby, blur)
/// cannot change it much. Field data 2026-12-25: per-putt address diameters ranged 49–93 px with
/// a fixed camera, which made per-putt speed swing ±17%.
public struct BallScale: Codable, Equatable, Sendable {
    public private(set) var samples: [Double] = []
    public static let maxSamples = 300

    public init() {}

    public mutating func add(diameterPx d: Double) {
        guard d.isFinite, d > 0 else { return }
        samples.append(d)
        if samples.count > Self.maxSamples { samples.removeFirst(samples.count - Self.maxSamples) }
    }

    public mutating func reset() { samples = [] }

    public var medianDiameterPx: Double? { Stats.median(samples) }

    /// Millimetres per buffer pixel from the ball's known size. Nil until a ball has settled.
    public var mmPerPixel: Double? { medianDiameterPx.map { Golf.ballDiameterMM / $0 } }
}

/// A known length tapped on screen (testing only), e.g. the 6 ft and 5.5 ft marks of a mat:
/// an independent pixel scale to check the ball scale against, and a reference line direction.
public struct RulerCalibration: Codable, Equatable, Sendable {
    /// Endpoints in buffer pixels.
    public var a: Vec2
    public var b: Vec2
    public var lengthMM: Double

    public init(a: Vec2, b: Vec2, lengthMM: Double) {
        self.a = a
        self.b = b
        self.lengthMM = lengthMM
    }

    public var pixels: Double { a.distance(to: b) }
    public var isValid: Bool { pixels > 1 && lengthMM > 0 }
    public var mmPerPixel: Double? { isValid ? lengthMM / pixels : nil }
    /// Unit direction a → b in buffer pixels.
    public var direction: Vec2? { isValid ? (b - a) / pixels : nil }

    /// Ball scale vs ruler scale, as a percentage (+ = the ball scale reads larger distances).
    public func percentDifference(ballMMPerPixel: Double) -> Double? {
        guard let r = mmPerPixel, r > 0 else { return nil }
        return (ballMMPerPixel / r - 1) * 100
    }
}

/// Launch speed and direction of one decided putt, from its follow-through observations.
public struct ShotMetrics: Codable, Equatable, Sendable {
    public var attemptID: Int
    public var outcome: AttemptOutcome
    /// Least-squares speed over the launch window, buffer pixels per second. An estimate.
    public var speedPxPerSecond: Double
    /// Unit direction of that fitted velocity, buffer pixels.
    public var direction: Vec2
    /// Displaced observations used for the fit, and the time they span (seconds).
    public var pointsUsed: Int
    public var spanSeconds: Double
    /// Address → last observed point, buffer pixels (how far the camera saw it go).
    public var rollSeenPx: Double
    /// Address diameter of this putt, pixels (kept for checking the session scale).
    public var addressDiameterPx: Double

    /// Launch window after the first displaced observation. Skid dominates here; this is the
    /// speed off the face as seen by the camera, not a rolling speed.
    public static let window = 0.1
    public static let minPoints = 3

    public func speedMetresPerSecond(mmPerPixel: Double) -> Double { speedPxPerSecond * mmPerPixel / 1000 }
    public func speedMPH(mmPerPixel: Double) -> Double {
        speedMetresPerSecond(mmPerPixel: mmPerPixel) * Golf.mphPerMetrePerSecond
    }
    public func rollSeenInches(mmPerPixel: Double) -> Double { rollSeenPx * mmPerPixel / Golf.mmPerInch }

    /// Nil when fewer than `minPoints` displaced observations exist or they span no time.
    public static func measure(_ f: FollowThroughRecord) -> ShotMetrics? {
        let moving = Array(f.raw.dropFirst())
        guard let first = moving.first, let address = f.raw.first else { return nil }
        var pts = moving.filter { $0.time - first.time <= window + 1e-9 }
        if pts.count < minPoints { pts = Array(moving.prefix(5)) }
        guard pts.count >= minPoints else { return nil }
        let t0 = pts[0].time
        let ts = pts.map { $0.time - t0 }
        guard let span = ts.last, span > 0,
              let vx = Stats.slope(ts, pts.map(\.center.x)),
              let vy = Stats.slope(ts, pts.map(\.center.y)) else { return nil }
        let v = Vec2(vx, vy)
        let speed = v.length
        guard speed > 0 else { return nil }
        let last = moving.last ?? first
        return ShotMetrics(attemptID: f.attemptID, outcome: f.outcome, speedPxPerSecond: speed,
                           direction: v / speed, pointsUsed: pts.count, spanSeconds: span,
                           rollSeenPx: last.center.distance(to: address.center),
                           addressDiameterPx: f.addressDiameter)
    }

    /// Signed angle of `direction` from a reference line, degrees. The reference is flipped if it
    /// points backwards (a line has no direction). In screen points (y down) positive = clockwise =
    /// right for someone looking along the roll.
    public static func degrees(_ direction: Vec2, fromLine line: Vec2) -> Double {
        let ref = line.dot(direction) < 0 ? line * -1 : line
        return Aim.signedDegrees(from: ref, to: direction)
    }

    public static let csvHeader =
        "attempt_id,outcome,speed_px_s,dir_x,dir_y,points,span_s,roll_seen_px,address_diameter_px," +
        "session_ball_diameter_px,speed_mph_ball_scale,speed_mph_ruler_scale,start_deg_vs_aim,start_deg_vs_ruler_line"

    /// One shots.csv row. Angles are measured on screen (positive = right looking along the roll);
    /// empty when that reference was not set.
    public func csvRow(ballMMPerPixel: Double?, ruler: RulerCalibration?, degreesVsAim: Double?,
                       degreesVsRuler: Double?) -> String {
        func n(_ v: Double?, _ p: Int = 3) -> String { v.map { String(format: "%.\(p)f", $0) } ?? "" }
        return [String(attemptID), outcome.rawValue, n(speedPxPerSecond, 1), n(direction.x, 4), n(direction.y, 4),
                String(pointsUsed), n(spanSeconds, 4), n(rollSeenPx, 1), n(addressDiameterPx, 2),
                n(ballMMPerPixel.map { Golf.ballDiameterMM / $0 }, 2),
                n(ballMMPerPixel.map { speedMPH(mmPerPixel: $0) }, 2),
                n(ruler?.mmPerPixel.map { speedMPH(mmPerPixel: $0) }, 2),
                n(degreesVsAim, 2), n(degreesVsRuler, 2)].joined(separator: ",")
    }
}

/// Mean and spread for the table header.
public struct SpeedSummary: Equatable, Sendable {
    public var count: Int
    public var mean: Double
    public var standardDeviation: Double

    public init?(_ values: [Double]) {
        guard !values.isEmpty else { return nil }
        let m = values.reduce(0, +) / Double(values.count)
        let v = values.map { ($0 - m) * ($0 - m) }.reduce(0, +) / Double(max(1, values.count - 1))
        count = values.count
        mean = m
        standardDeviation = values.count > 1 ? v.squareRoot() : 0
    }
}

enum Stats {
    static func median(_ v: [Double]) -> Double? {
        guard !v.isEmpty else { return nil }
        let s = v.sorted()
        let m = s.count / 2
        return s.count % 2 == 1 ? s[m] : (s[m - 1] + s[m]) / 2
    }

    /// Least-squares slope of y against x. Nil when x has no spread.
    static func slope(_ x: [Double], _ y: [Double]) -> Double? {
        guard x.count == y.count, x.count >= 2 else { return nil }
        let n = Double(x.count)
        let mx = x.reduce(0, +) / n
        let my = y.reduce(0, +) / n
        var sxy = 0.0, sxx = 0.0
        for i in x.indices {
            sxy += (x[i] - mx) * (y[i] - my)
            sxx += (x[i] - mx) * (x[i] - mx)
        }
        return sxx > 0 ? sxy / sxx : nil
    }
}
