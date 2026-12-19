import Accelerate
import CoreGraphics
import Foundation

enum DetectorState: String {
    case learning = "Learning mat…"
    case empty = "Place a ball in the box"
    case settling = "Ball seen…"
    case ready = "Ready, putt!"
    case confirming = "Ball left…"
    case counted = "Counted"
    case cameraMoving = "Hold the phone still"
}

enum DetectorEvent {
    case none
    case ballReady
    case putt
    case lockCamera
    case unlockCamera
}

/// A ball candidate, in normalized buffer coordinates (0-1, native landscape orientation,
/// origin top-left), the same space as AVCaptureVideoPreviewLayer's metadata-output rects.
struct BlobInfo {
    var rect: CGRect
    var areaFraction: Double
    var fill: Double
    var aspect: Double
}

struct DetectorStats {
    var state: DetectorState = .learning
    var fps: Double = 0
    var background: Int = 0
    var threshold: Int = 0
    var blob: BlobInfo?
    var brightRegions: Int = 0
    var sceneChange: Double = 0
    var lastTrajectory: String = "–"
}

/// Finds a golf ball in the start box and runs the putt-counting state machine.
///
/// Per frame (all on the camera's frame queue):
/// 1. Resample the box from the camera's brightness (Y) plane to a small grid (vImage scale).
/// 2. Background brightness = median of the box (vImage histogram).
/// 3. Candidate pixels = much brighter than the background AND brighter than the learned
///    empty-mat image, so painted lines and dots on the mat are ignored.
/// 4. Remove specks with a 3x3 morphological open (vImage min, then max).
/// 5. Group candidate pixels into connected regions; keep one that is ball-sized and round
///    (fill ratio of its bounding box, width-to-height ratio).
///
/// Counting: ball at rest 0.5 s -> Ready. Ball gone 0.1 s -> Confirming. Still gone after
/// 0.5 s more -> one putt. If the ball reappears during confirmation (putter briefly covered it),
/// go back to Ready without counting. Counting pauses while the phone moves (CoreMotion), and the
/// mat is relearned if the view changed.
final class BallDetector {
    // MARK: Tunables

    /// How much brighter than the mat (0-255) a pixel must be to be a ball candidate.
    var brightnessDelta: Int = 50
    /// How much brighter than the learned empty-mat image a pixel must be.
    var diffDelta: Float = 30
    var minAreaFraction = 0.008
    var maxAreaFraction = 0.55
    var minFill = 0.5
    var aspectRange: ClosedRange<Double> = 0.6...1.67

    // MARK: Public state

    private(set) var state: DetectorState = .learning
    private(set) var blob: BlobInfo?
    private(set) var background = 0
    private(set) var threshold = 0
    private(set) var brightRegions = 0
    private(set) var sceneChange = 0.0
    /// The ball's rect when it was last at rest in the box (normalized buffer coords).
    private(set) var readyBallRect: CGRect?

    // MARK: Grid buffers

    private let maxGridSide = 80
    private var gw = 0
    private var gh = 0
    private var zone: CGRect = .zero
    private var cur: [UInt8] = []
    private var mask: [UInt8] = []
    private var tmp: [UInt8] = []
    private var labels: [Int32] = []
    private var baseline: [Float] = []
    private var accum: [Float] = []
    private var hist = [vImagePixelCount](repeating: 0, count: 256)
    private var stack: [Int] = []

    // Whole-frame brightness samples, to notice when the camera's view changed.
    private let globalW = 32
    private let globalH = 18
    private var global: [UInt8] = []
    private var sceneRef: [UInt8]?

    // MARK: State machine bookkeeping

    private var needsRelearn = true
    private var learnFrames = 0
    private var stateSince: Double = 0
    private var ballSince: Double?
    private var ballStartCenter: CGPoint = .zero
    private var missingSince: Double?
    private var bigChangeSince: Double?
    private var expectedArea: Double?

    private struct Region {
        var area = 0
        var minX = Int.max
        var minY = Int.max
        var maxX = -1
        var maxY = -1
    }

    func requestRelearn() { needsRelearn = true }

    // MARK: - Per frame

    func process(luma: UnsafePointer<UInt8>, width: Int, height: Int, bytesPerRow: Int,
                 zone newZone: CGRect, time t: Double, secondsSinceBigMotion: Double) -> DetectorEvent {
        sampleGlobal(luma: luma, width: width, height: height, bytesPerRow: bytesPerRow)
        sceneChange = sceneRef.map { change(global, $0) } ?? 0

        // 1. Phone being moved: freeze everything.
        if secondsSinceBigMotion < 1.0 {
            if state != .cameraMoving { enter(.cameraMoving, at: t) }
            blob = nil
            return .none
        }
        if state == .cameraMoving {
            if sceneRef == nil || sceneChange > 0.25 { return beginLearning(at: t) }
            enter(.empty, at: t) // camera settled back to the same view
        }

        // 2. Big lasting change without phone motion (lights changed, mount bumped): relearn.
        if state != .learning, sceneChange > 0.6 {
            if bigChangeSince == nil { bigChangeSince = t }
            if let since = bigChangeSince, t - since > 2 {
                bigChangeSince = nil
                return beginLearning(at: t)
            }
        } else {
            bigChangeSince = nil
        }

        // 3. Box geometry.
        let x0 = max(0, Int(newZone.minX * CGFloat(width)))
        let x1 = min(width, Int(newZone.maxX * CGFloat(width)))
        let y0 = max(0, Int(newZone.minY * CGFloat(height)))
        let y1 = min(height, Int(newZone.maxY * CGFloat(height)))
        let zw = x1 - x0
        let zh = y1 - y0
        guard zw >= 8, zh >= 8 else { blob = nil; return .none }

        if newZone != zone { configureGrid(zoneWidth: zw, zoneHeight: zh); zone = newZone; needsRelearn = true }
        if needsRelearn {
            needsRelearn = false
            return beginLearning(at: t)
        }

        // 4. Image analysis.
        sampleZone(luma: luma, x0: x0, y0: y0, zw: zw, zh: zh, bytesPerRow: bytesPerRow)
        computeBackground()

        if state == .learning { return learnStep(at: t) }

        buildMask(useBaseline: true)
        openMask()
        let regions = findRegions()
        let best = bestBall(in: regions)
        blob = best.map { blobInfo(for: $0) }

        // 5. Counting state machine.
        switch state {
        case .empty, .settling:
            updateBaseline(rate: 0.03)
            if sceneChange < 0.1 { sceneRef = global } // follow slow lighting drift
            if let b = blob {
                let c = CGPoint(x: b.rect.midX, y: b.rect.midY)
                if ballSince == nil || distanceInZone(c, ballStartCenter) > 0.15 {
                    ballSince = t
                    ballStartCenter = c
                }
                state = .settling
                if let since = ballSince, t - since >= 0.5 {
                    expectedArea = expectedArea.map { $0 * 0.7 + b.areaFraction * 0.3 } ?? b.areaFraction
                    readyBallRect = b.rect
                    enter(.ready, at: t)
                    return .ballReady
                }
            } else {
                ballSince = nil
                state = .empty
            }

        case .ready:
            if blob != nil {
                missingSince = nil
            } else {
                if missingSince == nil { missingSince = t }
                if let since = missingSince, t - since >= 0.1 { enter(.confirming, at: t) }
            }

        case .confirming:
            if let b = blob, let r = readyBallRect,
               distanceInZone(CGPoint(x: b.rect.midX, y: b.rect.midY), CGPoint(x: r.midX, y: r.midY)) < 0.2 {
                enter(.ready, at: t) // putter or hand covered it briefly; ball never left
            } else if t - stateSince >= 0.5 {
                enter(.counted, at: t)
                return .putt
            }

        case .counted:
            if t - stateSince > 0.7 { enter(.empty, at: t) }

        case .learning, .cameraMoving:
            break
        }
        return .none
    }

    /// Copies of the current box image and candidate mask, for debug snapshots.
    func debugImages() -> (zone: [UInt8], mask: [UInt8], width: Int, height: Int) {
        (cur, mask, gw, gh)
    }

    // MARK: - Learning

    private func beginLearning(at t: Double) -> DetectorEvent {
        enter(.learning, at: t)
        learnFrames = 0
        baseline = []
        accum = [Float](repeating: 0, count: gw * gh)
        readyBallRect = nil
        blob = nil
        return .unlockCamera
    }

    /// First 12 frames: let auto-exposure settle. Next 20: average the empty box,
    /// replacing any ball-like region with the background level so a ball sitting in the
    /// box while learning doesn't become part of "empty".
    private func learnStep(at t: Double) -> DetectorEvent {
        learnFrames += 1
        blob = nil
        guard learnFrames > 12, accum.count == cur.count else { return .none }

        buildMask(useBaseline: false)
        openMask()
        let regions = findRegions()
        var ballIDs = Set<Int32>()
        for (i, r) in regions.enumerated() where isBallLike(r) { ballIDs.insert(Int32(i + 1)) }

        let bg = Float(background)
        for k in 0..<cur.count {
            accum[k] += ballIDs.contains(labels[k]) ? bg : Float(cur[k])
        }

        if learnFrames >= 32 {
            baseline = accum.map { $0 / 20 }
            sceneRef = global
            enter(.empty, at: t)
            return .lockCamera
        }
        return .none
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
        hist = counts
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
        return (Double(r.area) / Double(cur.count), Double(r.area) / (bw * bh), bw / bh)
    }

    private func isBallLike(_ r: Region) -> Bool {
        guard r.area >= 9 else { return false }
        let m = measures(r)
        guard m.areaFraction >= minAreaFraction, m.areaFraction <= maxAreaFraction,
              m.fill >= minFill, aspectRange.contains(m.aspect) else { return false }
        if let e = expectedArea {
            return m.areaFraction >= e * 0.4 && m.areaFraction <= e * 2.5
        }
        return true
    }

    private func bestBall(in regions: [Region]) -> Region? {
        regions.filter(isBallLike).max { $0.area < $1.area }
    }

    private func blobInfo(for r: Region) -> BlobInfo {
        let m = measures(r)
        let gx = CGFloat(r.minX) / CGFloat(gw)
        let gy = CGFloat(r.minY) / CGFloat(gh)
        let gW = CGFloat(r.maxX - r.minX + 1) / CGFloat(gw)
        let gH = CGFloat(r.maxY - r.minY + 1) / CGFloat(gh)
        let rect = CGRect(x: zone.minX + gx * zone.width, y: zone.minY + gy * zone.height,
                          width: gW * zone.width, height: gH * zone.height)
        return BlobInfo(rect: rect, areaFraction: m.areaFraction, fill: m.fill, aspect: m.aspect)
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

    // MARK: - Helpers

    private func enter(_ s: DetectorState, at t: Double) {
        state = s
        stateSince = t
        ballSince = nil
        missingSince = nil
    }

    /// Distance between two normalized-buffer points, in units of the box's larger side.
    private func distanceInZone(_ a: CGPoint, _ b: CGPoint) -> Double {
        let side = max(zone.width, zone.height)
        guard side > 0 else { return 0 }
        return Double(hypot(a.x - b.x, a.y - b.y) / side)
    }
}
