import SwiftUI

/// The start box and the detected-ball marker.
/// Drag inside the box to move it; drag the yellow corner to resize it.
/// The cyan circle shows where the detector thinks the ball is. If it doesn't sit on the
/// real ball, the detector is looking in the wrong place.
struct ZoneOverlay: View {
    @ObservedObject var viewModel: CounterViewModel
    @State private var dragStart: CGRect?

    var body: some View {
        let r = viewModel.zoneRect
        ZStack {
            Rectangle()
                .stroke(color(for: viewModel.stats.state), lineWidth: 3)
                .background(Color.white.opacity(0.04))
                .frame(width: r.width, height: r.height)
                .contentShape(Rectangle())
                .gesture(
                    DragGesture()
                        .onChanged { g in
                            if dragStart == nil { dragStart = viewModel.zoneRect }
                            guard let s = dragStart else { return }
                            viewModel.zoneRect = s.offsetBy(dx: g.translation.width, dy: g.translation.height)
                        }
                        .onEnded { _ in
                            dragStart = nil
                            viewModel.pushZone()
                        }
                )
                .position(x: r.midX, y: r.midY)

            if let ball = viewModel.ballRect {
                Circle()
                    .stroke(Color.cyan, lineWidth: 3)
                    .frame(width: max(ball.width, ball.height) + 8, height: max(ball.width, ball.height) + 8)
                    .position(x: ball.midX, y: ball.midY)
                    .allowsHitTesting(false)
            }

            Circle()
                .fill(Color.yellow)
                .frame(width: 30, height: 30)
                .contentShape(Circle())
                .gesture(
                    DragGesture()
                        .onChanged { g in
                            if dragStart == nil { dragStart = viewModel.zoneRect }
                            guard let s = dragStart else { return }
                            viewModel.zoneRect = CGRect(x: s.minX, y: s.minY,
                                                        width: max(40, s.width + g.translation.width),
                                                        height: max(40, s.height + g.translation.height))
                        }
                        .onEnded { _ in
                            dragStart = nil
                            viewModel.pushZone()
                        }
                )
                .position(x: r.maxX, y: r.maxY)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

func color(for state: DetectorState) -> Color {
    switch state {
    case .learning: return .orange
    case .empty: return .white
    case .settling: return .yellow
    case .ready: return .green
    case .confirming: return .mint
    case .counted: return .blue
    case .cameraMoving: return .red
    }
}
