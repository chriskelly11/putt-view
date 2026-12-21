import PuttCore
import SwiftUI

/// The placement square, the followed ball, its track and the target arrow.
/// Drag inside the square to move it; drag the yellow corner handle to resize it. The square is
/// kept clear of the bars (moved, not shrunk). Everything is placed with the view model's single
/// buffer ↔ preview conversion, the same one that sets the detector's ROI.
struct ZoneOverlay: View {
    @ObservedObject var viewModel: CounterViewModel
    @State private var dragStart: CGRect?

    var body: some View {
        let r = viewModel.zoneRect
        let color = viewModel.status.color
        let pad = viewModel.ballRadius
        ZStack {
            Rectangle()
                .stroke(color, lineWidth: 3)
                .background(Color.white.opacity(0.04))
                .frame(width: r.width, height: r.height)
                .contentShape(Rectangle())
                .gesture(
                    DragGesture()
                        .onChanged { g in
                            if dragStart == nil { dragStart = viewModel.zoneRect }
                            guard let s = dragStart else { return }
                            viewModel.zoneRect = s.offsetBy(dx: g.translation.width, dy: g.translation.height)
                            viewModel.clampZone()
                        }
                        .onEnded { _ in
                            dragStart = nil
                            viewModel.pushZone()
                        }
                )
                .position(x: r.midX, y: r.midY)
                .accessibilityLabel("Placement square")

            // Persistent path of the last decided putt: start dot, line, end arrow. Kept until the
            // next ball arms; fades out over 5 s if none does. Never cleared at confirmation.
            if viewModel.pathPoints.count >= 2 {
                let pts = viewModel.pathPoints
                let pathColor: Color = viewModel.pathOutcome == .needsReview ? .orange : .cyan
                ZStack {
                    Path { p in p.addLines(pts) }
                        .stroke(pathColor, style: StrokeStyle(lineWidth: 3, lineCap: .round, lineJoin: .round))
                    Circle().fill(pathColor).frame(width: 10, height: 10).position(pts[0])
                    endArrow(pts).stroke(pathColor, style: StrokeStyle(lineWidth: 3, lineCap: .round, lineJoin: .round))
                }
                .opacity(viewModel.pathOpacity)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }

            // Live track of the attempt being decided (Tracking).
            if viewModel.trackPoints.count >= 2 {
                Path { p in p.addLines(viewModel.trackPoints) }
                    .stroke(Color.mint, style: StrokeStyle(lineWidth: 2, dash: [4, 3]))
                    .allowsHitTesting(false)
            }

            if let ball = viewModel.ballRect {
                Circle()
                    .stroke(Color.cyan, lineWidth: 3)
                    .frame(width: max(ball.width, ball.height) + 8, height: max(ball.width, ball.height) + 8)
                    .position(x: ball.midX, y: ball.midY)
                    .allowsHitTesting(false)
            }

            if let v = viewModel.aimViewVector {
                aimArrow(from: r, direction: CGVector(dx: v.x, dy: v.y), pad: pad)
                    .stroke(Color.green.opacity(0.9), style: StrokeStyle(lineWidth: 3, lineCap: .round, lineJoin: .round))
                    .allowsHitTesting(false)
            }

            Circle()
                .fill(Color.yellow)
                .frame(width: 30, height: 30)
                .frame(width: 44, height: 44)
                .contentShape(Circle())
                .gesture(
                    DragGesture()
                        .onChanged { g in
                            if dragStart == nil { dragStart = viewModel.zoneRect }
                            guard let s = dragStart else { return }
                            viewModel.zoneRect = CGRect(x: s.minX, y: s.minY,
                                                        width: max(40, s.width + g.translation.width),
                                                        height: max(40, s.height + g.translation.height))
                            viewModel.clampZone()
                        }
                        .onEnded { _ in
                            dragStart = nil
                            viewModel.pushZone()
                        }
                )
                .position(x: r.maxX + pad * 0.7, y: r.maxY + pad * 0.7)
                .accessibilityLabel("Resize placement square")
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// Arrow head at the last point, along the last stretch of the path.
    private func endArrow(_ pts: [CGPoint]) -> Path {
        var p = Path()
        guard let end = pts.last else { return p }
        // Direction over the last ~20 points of travel (robust to jitter once the ball stops).
        let from = pts.last { hypot($0.x - end.x, $0.y - end.y) > 20 } ?? pts[0]
        let dx = end.x - from.x, dy = end.y - from.y
        let len = max(hypot(dx, dy), 1e-6)
        let d = CGVector(dx: dx / len, dy: dy / len)
        let n = CGVector(dx: -d.dy, dy: d.dx)
        p.move(to: CGPoint(x: end.x - d.dx * 12 + n.dx * 8, y: end.y - d.dy * 12 + n.dy * 8))
        p.addLine(to: end)
        p.addLine(to: CGPoint(x: end.x - d.dx * 12 - n.dx * 8, y: end.y - d.dy * 12 - n.dy * 8))
        return p
    }

    /// Arrow starting just outside the protected area, pointing along the target direction.
    private func aimArrow(from r: CGRect, direction d: CGVector, pad: CGFloat) -> Path {
        let c = CGPoint(x: r.midX, y: r.midY)
        let reach = max(r.width, r.height) / 2 + pad + 6
        let start = CGPoint(x: c.x + d.dx * reach, y: c.y + d.dy * reach)
        let end = CGPoint(x: start.x + d.dx * 48, y: start.y + d.dy * 48)
        let n = CGVector(dx: -d.dy, dy: d.dx)
        var p = Path()
        p.move(to: start)
        p.addLine(to: end)
        p.move(to: CGPoint(x: end.x - d.dx * 12 + n.dx * 9, y: end.y - d.dy * 12 + n.dy * 9))
        p.addLine(to: end)
        p.addLine(to: CGPoint(x: end.x - d.dx * 12 - n.dx * 9, y: end.y - d.dy * 12 - n.dy * 9))
        return p
    }
}
