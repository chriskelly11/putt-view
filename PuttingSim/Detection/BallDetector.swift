import Accelerate
import CoreGraphics
import Foundation
import PuttCore

enum DetectorPhase: String {
    case learning = "Learning mat"
    case active = "Active"
    case cameraMoving = "Hold still"
}

/// Result of analysing one frame. Observations only: counting happens in PuttCore.
struct DetectorFrame {
    var status: FrameStatus
    /// Ball-like regions in the acquisition ROI, in buffer pixels.
    var candidates: [BallCandidate]
    /// false = learning started: unlock and settle exposure (PV-503). nil = no change.
    /// (The final exposure is applied by CameraController before learning, so true is no longer sent.)
    var cameraLock: Bool?
}

/// Finds ball-like regions in the acquisition ROI (the placement square plus `roiPadding` square
/// widths on every side, so a putted ball can be followed after it leaves the square).
///
/// Per frame (all on the camera's frame queue):
/// 1. Resample the ROI from the camera's brightness (Y) plane to a small grid (vImage scale).
/// 2. Background brightness = median of the grid (vImage histogram).
/// 3. Candidate pixels = much brighter than the background AND brighter than the learned
///    empty-mat image, so painted lines and dots on the mat are ignored.
/// 4. Remove specks with a 3x3 morphological open (vImage min, then max).
/// 5. Group candidate pixels into connected regions; keep every ball-sized, round one.
///
/// The detector also pauses while the phone moves (CoreMotion) and relearns the mat when the
/// view changed. It never decides whether a putt happened.
final class BallDetector {
    // MARK: Tunables

    /// How much brighter than the mat (0-255) a pixel must be to be a ball candidate.
    var brightnessDelta: Int = 50
    /// How much brighter than the learned empty-mat image a pixel must be.
    var diffDelta: Float = 30
    /// Area limits as a fraction of the placement square's area (same meaning as v0.2).
    var minAreaFraction = 0.008
    var maxAreaFraction = 0.55
    var minFill = 0.5
    var aspectRange: ClosedRange<Double> = 0.6...1.67
    /// ROI padding around the square, in square widths/heights per side.
    var roiPadding: CGFloat = 2.0

    // MARK: Public state

    private(set) var phase: DetectorPhase = .learning
    private(set) var background = 0
    private(set) var threshold = 0
    private(set) var brightRegions = 0
    private(set) var sceneChange = 0.0
    /// The acquisition ROI, normalized buffer coordinates.
    private(set) var roi: CGRect = .zero

    // MARK: Grid buffers

    private let maxGridSide = 160
    private var gw = 0
    private var gh = 0
    private var zone: CGRect = .zero
    /// ROI in buffer pixels.
    private var roiPx = (x: 0, y: 0, w: 0, h: 0)
    private var squareCells = 1.0
    private var cur: [UInt8] = []
    private var mask: [UInt8] = []
    private var tmp: [UInt8] = []
    private var labels: [Int32] = []
    private var baseline: [Float] = []
    private var accum: [Float] = []
    private var stack: [Int] = []

    // Whole-frame brightness samples, to notice when the camera's view changed.
    private let globalW = 32
    private let globalH = 18
    private var global: [UInt8] = []
    private var sceneRef: [UInt8]?

    private var needsRelearn = true
    /// PV-503: learning waits for the camera's final exposure, then averages ≥20 frames and ≥0.3 s.
    private var learning = LearningWindow()
    private var bigChangeSince: Double?
    /// Ball diameter at the last address, in grid cells, to reject much bigger/smaller regions.
    private var expectedDiameterCells: Double?

    private struct Region {
        var area = 0
        /// Brightness-weighted sums over the region's cells (weight = brightness above the
        /// threshold, at least 1), for a sub-cell center (v0.6: the bounding-box midpoint moved in
        /// whole-cell steps of ~4 px, which made the path line zigzag).
        var sumW = 0.0
        var sumWX = 0.0
        var sumWY = 0.0
        var minX = Int.max
        var minY = Int.max
        var maxX = -1
        var maxY = -1
    }

    func requestRelearn() { needsRelearn = true }

    /// The camera's final exposure is on frames from `t` on (PV-503); learning may start.
    func cameraReady(at t: Double) { learning.cameraReady(at: t) }

    /// Called when the classifier arms on a ball (diameter in buffer pixels).
    func setExpectedBallDiameter(_ px: Double?) {
        guard let px, roiPx.w > 0, gw > 0 else { expectedDiameterCells = nil; return }
        expectedDiameterCells = px * Double(gw) / Double(roiPx.w)
    }

    // MARK: - Per frame

    /// - Parameters:
    ///   - square: placement square, normalized buffer coordinates.
    ///   - allowBaselineUpdate: true while no ball is armed, so the empty-mat image follows slow drift.
    func process(luma: UnsafePointer<UInt8>, width: Int, height: Int, bytesPerRow: Int,
                 square newZone: CGRect, time t: Double, secondsSinceBigMotion: Double,
                 allowBaselineUpdate: Bool) -> DetectorFrame {
        sampleGlobal(luma: luma, width: width, height: height, bytesPerRow: bytesPerRow)
        sceneChange = sceneRef.map { change(global, $0) } ?? 0

        // 1. Phone being moved: freeze everything.
        if secondsSinceBigMotion < 1.0 {
            phase = .cameraMoving
            return DetectorFrame(status: .cameraMoving, candidates: [], cameraLock: nil)
        }
        if phase == .cameraMoving {
            if sceneRef == nil || sceneChange > 0.25 { return beginLearning() }
            phase = .active // camera settled back to the same view
        }

        // 2. Big lasting change without phone motion (lights changed, mount bumped): relearn.
        if phase != .learning, sceneChange > 0.6 {
            if bigChangeSince == nil { bigChangeSince = t }
            if let since = bigChangeSince, t - since > 2 {
                bigChangeSince = nil
                return beginLearning()
            }
        } else {
            bigChangeSince = nil
        }

        // 3. ROI geometry: the square plus padding, clamped to the frame.
        if newZone != zone || gw == 0 {
            zone = newZone
            let padded = newZone.insetBy(dx: -newZone.width * roiPadding, dy: -newZone.height * roiPadding)
                .intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
            roi = padded
            let x0 = max(0, Int(padded.minX * CGFloat(width)))
            let x1 = min(width, Int(padded.maxX * CGFloat(width)))
            let y0 = max(0, Int(padded.minY * CGFloat(height)))
            let y1 = min(height, Int(padded.maxY * CGFloat(height)))
            roiPx = (x0, y0, x1 - x0, y1 - y0)
            guard roiPx.w >= 8, roiPx.h >= 8 else { gw = 0; return DetectorFrame(status: .unavailable, candidates: [], cameraLock: nil) }
            configureGrid(zoneWidth: roiPx.w, zoneHeight: roiPx.h)
            let sqW = Double(newZone.width * CGFloat(width)) * Double(gw) / Double(roiPx.w)
            let sqH = Double(newZone.height * CGFloat(height)) * Double(gh) / Double(roiPx.h)
            squareCells = max(1, sqW * sqH)
            expectedDiameterCells = nil
            needsRelearn = true
        }
        guard gw > 0 else { return DetectorFrame(status: .unavailable, candidates: [], cameraLock: nil) }
        if needsRelearn {
            needsRelearn = false
            return beginLearning()
        }

        // 4. Image analysis.
        sampleZone(luma: luma, x0: roiPx.x, y0: roiPx.y, zw: roiPx.w, zh: roiPx.h, bytesPerRow: bytesPerRow)
        computeBackground()

        if phase == .learning { return learnStep(at: t) }

        buildMask(useBaseline: true)
        openMask()
        let regions = findRegions()
        let balls = regions.filter(isBallLike).map(candidate(for:))

        if allowBaselineUpdate {
            updateBaseline(rate: 0.03)
            if sceneChange < 0.1 { sceneRef = global } // follow slow lighting drift
        }
        return DetectorFrame(status: .ok, candidates: balls, cameraLock: nil)
    }

    /// Copies of the current ROI image and candidate mask, for debug snapshots.
    func debugImages() -> (zone: [UInt8], mask: [UInt8], width: Int, height: Int) {
        (cur, mask, gw, gh)
    }

    // MARK: - Learning

    /// Starts learning and asks the camera to settle exposure (cameraLock false = unlock and settle).
    private func beginLearning() -> DetectorFrame {
        phase = .learning
        learning.reset()
        baseline = []
        accum = [Float](repeating: 0, count: gw * gh)
        return DetectorFrame(status: .unavailable, candidates: [], cameraLock: false)
    }

    /// Waits until the camera reports its final exposure (time-based settling in CameraController),
    /// then averages the empty ROI over at least 20 frames and 0.3 s, replacing any ball-like region
    /// with the background level so a ball sitting in the square while learning doesn't become part
    /// of "empty". The averaging itself is unchanged from v0.3.
    private func learnStep(at t: Double) -> DetectorFrame {
        guard accum.count == cur.count, learning.accept(t) else {
            return DetectorFrame(status: .unavailable, candidates: [], cameraLock: nil)
        }

        buildMask(useBaseline: false)
        openMask()
        let regions = findRegions()
        var ballIDs = Set<Int32>()
        for (i, r) in regions.enumerated() where isBallLike(r) { ballIDs.insert(Int32(i + 1)) }

        let bg = Float(background)
        for k in 0..<cur.count {
            accum[k] += ballIDs.contains(labels[k]) ? bg : Float(cur[k])
        }

        if learning.isComplete(at: t) {
            let n = Float(max(1, learning.frames))
            baseline = accum.map { $0 / n }
            sceneRef = global
            phase = .active
            return DetectorFrame(status: .unavailable, candidates: [], cameraLock: nil)
        }
        return DetectorFrame(status: .unavailable, candidates: [], cameraLock: nil)
    }

    private func updateBaseline(rate: Float) {
        guard baseline.count == cur.count else { return }
        for k in 0..<cur.count where mask[k] == 0 {
            baseline[k] = baseline[k] * (1 - rate) + Float(cur[k]) * rate
        }
    }
    // MARK: - Image steps (Accelerate / vImage)

    private func configureGrid(zoneWidth: Int, zoneHeight: Int) {
        let scale = Double(maxGridSide) / Double(max(zoneWidth, zoneHeight))
        gw = max(8, Int((Double(zoneWidth) * scale).rounded()))
        gh = max(8, Int((Double(zoneHeight) * scale).rounded()))
        let n = gw * gh
        cur = [UInt8](repeating: 0, count: n)
        mask = [UInt8](repeating: 0, count: n)
        tmp = [UInt8](repeating: 0, count: n)
        labels = [Int32](repeating: 0, count: n)
        stack.reserveCapacity(n)
    }

    private func sampleZone(luma: UnsafePointer<UInt8>, x0: Int, y0: Int, zw: Int, zh: Int, bytesPerRow: Int) {
        var src = vImage_Buffer(data: UnsafeMutableRawPointer(mutating: luma + y0 * bytesPerRow + x0),
                                height: vImagePixelCount(zh), width: vImagePixelCount(zw),
                                rowBytes: bytesPerRow)
        let w = gw, h = gh
        cur.withUnsafeMutableBytes { raw in
            var dst = vImage_Buffer(data: raw.baseAddress, height: vImagePixelCount(h),
                                    width: vImagePixelCount(w), rowBytes: w)
            _ = vImageScale_Planar8(&src, &dst, nil, vImage_Flags(kvImageNoFlags))
        }
    }

    private func computeBackground() {
        let w = gw, h = gh
        var counts = [vImagePixelCount](repeating: 0, count: 256)
        cur.withUnsafeMutableBytes { raw in
            var buf = vImage_Buffer(data: raw.baseAddress, height: vImagePixelCount(h),
                                    width: vImagePixelCount(w), rowBytes: w)
            counts.withUnsafeMutableBufferPointer { hp in
                _ = vImageHistogramCalculation_Planar8(&buf, hp.baseAddress!, vImage_Flags(kvImageNoFlags))
            }
        }
        let half = vImagePixelCount(cur.count / 2)
        var total: vImagePixelCount = 0
        var median = 0
        for v in 0..<256 {
            total += counts[v]
            if total >= half { median = v; break }
        }
        background = median
        threshold = min(250, median + brightnessDelta)
    }

    private func buildMask(useBaseline: Bool) {
        let th = UInt8(threshold)
        let useBase = useBaseline && baseline.count == cur.count
        for k in 0..<cur.count {
            let v = cur[k]
            var on = v > th
            if on && useBase { on = Float(v) - baseline[k] > diffDelta }
            mask[k] = on ? 255 : 0
        }
    }

    /// 3x3 morphological open: erode (min) then dilate (max). Removes isolated bright specks.
    private func openMask() {
        let w = gw, h = gh
        mask.withUnsafeMutableBytes { m in
            tmp.withUnsafeMutableBytes { tp in
                var a = vImage_Buffer(data: m.baseAddress, height: vImagePixelCount(h),
                                      width: vImagePixelCount(w), rowBytes: w)
                var b = vImage_Buffer(data: tp.baseAddress, height: vImagePixelCount(h),
                                      width: vImagePixelCount(w), rowBytes: w)
                _ = vImageMin_Planar8(&a, &b, nil, 0, 0, 3, 3, vImage_Flags(kvImageNoFlags))
                _ = vImageMax_Planar8(&b, &a, nil, 0, 0, 3, 3, vImage_Flags(kvImageNoFlags))
            }
        }
    }

    // MARK: - Regions

    /// 4-connected component labelling. labels[k] = region index + 1, or 0.
    private func findRegions() -> [Region] {
        let n = cur.count
        for k in 0..<n { labels[k] = 0 }
        var regions: [Region] = []
        for start in 0..<n where mask[start] != 0 && labels[start] == 0 {
            let id = Int32(regions.count + 1)
            var r = Region()
            labels[start] = id
            stack.removeAll(keepingCapacity: true)
            stack.append(start)
            while let p = stack.popLast() {
                let x = p % gw
                let y = p / gw
                r.area += 1
                let w = Double(max(1, Int(cur[p]) - threshold))
                r.sumW += w
                r.sumWX += w * Double(x)
                r.sumWY += w * Double(y)
                r.minX = min(r.minX, x); r.maxX = max(r.maxX, x)
                r.minY = min(r.minY, y); r.maxY = max(r.maxY, y)
                if x > 0 { visit(p - 1, id) }
                if x < gw - 1 { visit(p + 1, id) }
                if y > 0 { visit(p - gw, id) }
                if y < gh - 1 { visit(p + gw, id) }
            }
            regions.append(r)
        }
        brightRegions = regions.count
        return regions
    }

    private func visit(_ q: Int, _ id: Int32) {
        if mask[q] != 0 && labels[q] == 0 {
            labels[q] = id
            stack.append(q)
        }
    }

    private func measures(_ r: Region) -> (areaFraction: Double, fill: Double, aspect: Double) {
        let bw = Double(r.maxX - r.minX + 1)
        let bh = Double(r.maxY - r.minY + 1)
        return (Double(r.area) / squareCells, Double(r.area) / (bw * bh), bw / bh)
    }

    private func isBallLike(_ r: Region) -> Bool {
        guard r.area >= 9 else { return false }
        let m = measures(r)
        guard m.areaFraction >= minAreaFraction, m.areaFraction <= maxAreaFraction,
              m.fill >= minFill, aspectRange.contains(m.aspect) else { return false }
        if let e = expectedDiameterCells {
            let d = Double(r.maxX - r.minX + 1 + r.maxY - r.minY + 1) / 2
            return d >= e * 0.6 && d <= e * 1.6
        }
        return true
    }

    /// Region → candidate in buffer pixels.
    /// Center: brightness-weighted centroid of the region's cells (sub-cell, so it moves smoothly
    /// instead of in whole-cell steps). Diameter: the diameter of a disc with the region's area,
    /// which changes in much finer steps than the bounding box (fill and aspect still use the box).
    private func candidate(for r: Region) -> BallCandidate {
        let m = measures(r)
        let cellW = Double(roiPx.w) / Double(gw)
        let cellH = Double(roiPx.h) / Double(gh)
        let mx = r.sumW > 0 ? r.sumWX / r.sumW : Double(r.minX + r.maxX) / 2
        let my = r.sumW > 0 ? r.sumWY / r.sumW : Double(r.minY + r.maxY) / 2
        let cx = Double(roiPx.x) + (mx + 0.5) * cellW
        let cy = Double(roiPx.y) + (my + 0.5) * cellH
        let areaPx = Double(r.area) * cellW * cellH
        let diameter = 2 * (areaPx / Double.pi).squareRoot()
        return BallCandidate(center: Vec2(cx, cy), diameter: diameter, fill: m.fill, aspect: m.aspect)
    }

    // MARK: - Whole-frame change

    private func sampleGlobal(luma: UnsafePointer<UInt8>, width: Int, height: Int, bytesPerRow: Int) {
        if global.count != globalW * globalH { global = [UInt8](repeating: 0, count: globalW * globalH) }
        for j in 0..<globalH {
            let y = (2 * j + 1) * height / (2 * globalH)
            for i in 0..<globalW {
                let x = (2 * i + 1) * width / (2 * globalW)
                global[j * globalW + i] = luma[y * bytesPerRow + x]
            }
        }
    }

    private func change(_ a: [UInt8], _ b: [UInt8]) -> Double {
        guard a.count == b.count, !a.isEmpty else { return 0 }
        var changed = 0
        for k in 0..<a.count where abs(Int(a[k]) - Int(b[k])) > 25 { changed += 1 }
        return Double(changed) / Double(a.count)
    }
}
