import Foundation

/// Smoothing for logged tracks. Output is an estimate, always stored next to the raw points.
public enum TrackFit {
    public struct Result: Equatable, Sendable {
        /// Fitted centers at the times of the displaced raw points (address point excluded).
        public var points: [TrackPoint]
        /// RMS raw-to-fit distance over the fitted span, in ball diameters. Nil when not fitted.
        public var rmsDiameters: Double?
    }

    /// Per-axis least squares in time: quadratic (constant deceleration) with ≥ 3 moving points,
    /// linear with 2. The fit uses the moving part only: points after the ball came to rest
    /// (within `restDiameters` of the final position) are left out of the fit and get the mean
    /// observed rest position, so a stopped ball does not bend the curve back.
    public static func quadratic(_ track: [TrackPoint], diameter: Double, restDiameters: Double) -> Result {
        let pts = Array(track.dropFirst())
        guard pts.count >= 2, diameter > 0 else { return Result(points: [], rmsDiameters: nil) }
        let final = pts[pts.count - 1].center
        // Index of the first point of the final rest run (keep it in the fit as the stopping point).
        var restStart = pts.count - 1
        while restStart > 0, pts[restStart - 1].center.distance(to: final) / diameter <= restDiameters {
            restStart -= 1
        }
        let moving = Array(pts[0...restStart])
        let t0 = pts[0].time
        let ts = moving.map { $0.time - t0 }
        let degree = moving.count >= 3 ? 2 : (moving.count == 2 ? 1 : 0)
        guard degree > 0,
              let cx = polyfit(ts, moving.map(\.center.x), degree: degree),
              let cy = polyfit(ts, moving.map(\.center.y), degree: degree) else {
            return Result(points: [], rmsDiameters: nil)
        }
        func eval(_ c: [Double], _ t: Double) -> Double { c.enumerated().reduce(0) { $0 + $1.element * pow(t, Double($1.offset)) } }
        let rest = pts.dropFirst(restStart + 1)
        let restMean = rest.isEmpty ? Vec2.zero
            : rest.map(\.center).reduce(Vec2.zero, +) / Double(rest.count)
        var out: [TrackPoint] = []
        var sq = 0.0
        for (i, p) in pts.enumerated() {
            let f = i <= restStart ? Vec2(eval(cx, p.time - t0), eval(cy, p.time - t0)) : restMean
            out.append(TrackPoint(time: p.time, center: f, diameter: p.diameter))
            if i <= restStart { sq += p.center.distance(to: f) * p.center.distance(to: f) }
        }
        return Result(points: out, rmsDiameters: (sq / Double(moving.count)).squareRoot() / diameter)
    }

    /// Least-squares polynomial coefficients (lowest order first), or nil if singular.
    static func polyfit(_ x: [Double], _ y: [Double], degree: Int) -> [Double]? {
        let n = degree + 1
        guard x.count >= n else { return nil }
        var a = [[Double]](repeating: [Double](repeating: 0, count: n + 1), count: n)
        for (xi, yi) in zip(x, y) {
            var pw = [Double](repeating: 1, count: 2 * n)
            for k in 1..<(2 * n) { pw[k] = pw[k - 1] * xi }
            for r in 0..<n {
                for c in 0..<n { a[r][c] += pw[r + c] }
                a[r][n] += pw[r] * yi
            }
        }
        // Gaussian elimination with partial pivoting.
        for col in 0..<n {
            guard let piv = (col..<n).max(by: { abs(a[$0][col]) < abs(a[$1][col]) }), abs(a[piv][col]) > 1e-12 else { return nil }
            a.swapAt(col, piv)
            for r in 0..<n where r != col {
                let f = a[r][col] / a[col][col]
                if f != 0 { for c in col...n { a[r][c] -= f * a[col][c] } }
            }
        }
        return (0..<n).map { a[$0][n] / a[$0][$0] }
    }
}

/// Aim helpers. Directions are unit vectors; angles in degrees.
public enum Aim {
    /// Confirmed putts needed before the app offers to set the aim from them.
    public static let minimumPutts = 3

    /// Signed angle from `a` to `b` (atan2 of cross and dot). In screen points (y down) a positive
    /// angle is clockwise on the screen.
    public static func signedDegrees(from a: Vec2, to b: Vec2) -> Double {
        atan2(a.x * b.y - a.y * b.x, a.dot(b)) * 180 / Double.pi
    }

    public static func rotate(_ v: Vec2, degrees: Double) -> Vec2 {
        let r = degrees * Double.pi / 180
        return Vec2(v.x * cos(r) - v.y * sin(r), v.x * sin(r) + v.y * cos(r))
    }

    /// Median direction: the median signed angle around the mean direction. Robust to one wild putt.
    /// Nil with no usable directions, or when they cancel out (no consistent direction).
    public static func medianDirection(_ directions: [Vec2]) -> Vec2? {
        let units = directions.compactMap(\.normalized)
        guard !units.isEmpty else { return nil }
        let sum = units.reduce(Vec2.zero, +)
        guard sum.length > 0.25 * Double(units.count), let mean = sum.normalized else { return nil }
        let angles = units.map { signedDegrees(from: mean, to: $0) }
        return rotate(mean, degrees: median(angles)).normalized
    }

    /// Nearest screen axis for a direction in screen points (y down), and the signed deviation from
    /// it (positive = clockwise on screen).
    public static func nearestScreenAxis(_ v: Vec2) -> (name: String, degrees: Double)? {
        guard let u = v.normalized else { return nil }
        let axes: [(String, Vec2)] = [("up", Vec2(0, -1)), ("right", Vec2(1, 0)), ("down", Vec2(0, 1)), ("left", Vec2(-1, 0))]
        let best = axes.max { $0.1.dot(u) < $1.1.dot(u) }!
        return (best.0, signedDegrees(from: best.1, to: u))
    }
}
