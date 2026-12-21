import Foundation

public struct LayoutInsets: Equatable, Codable, Sendable {
    public var top: Double
    public var left: Double
    public var bottom: Double
    public var right: Double

    public init(top: Double = 0, left: Double = 0, bottom: Double = 0, right: Double = 0) {
        self.top = top
        self.left = left
        self.bottom = bottom
        self.right = right
    }
}

/// Where the camera-first overlay puts things, as plain geometry so it can be unit-tested.
///
/// Portrait: compact status bar on the top edge, control bar on the bottom edge.
/// Landscape: status column on the leading side, controls on the trailing side.
/// The protected area (placement square plus one ball radius) is kept clear: it is clamped into
/// `squareRegion`, and the drawer and toast go in whichever free band is larger. If no band is
/// tall enough the drawer is presented as a sheet instead of covering the square.
public struct OverlayLayout: Equatable, Sendable {
    public struct Input: Equatable, Sendable {
        public var viewSize: Vec2
        public var safeInsets: LayoutInsets
        /// Placement square plus ball-radius padding, in view points.
        public var protectedRect: Rect
        /// Bar thickness (height in portrait, width in landscape). Grows with text size.
        public var barThickness: Double
        public var drawerOpen: Bool
        public var drawerPreferred: Double
        public var toastHeight: Double
        public var margin: Double

        public init(viewSize: Vec2, safeInsets: LayoutInsets, protectedRect: Rect, barThickness: Double = 64,
                    drawerOpen: Bool = false, drawerPreferred: Double = 220, toastHeight: Double = 36,
                    margin: Double = 8) {
            self.viewSize = viewSize
            self.safeInsets = safeInsets
            self.protectedRect = protectedRect
            self.barThickness = barThickness
            self.drawerOpen = drawerOpen
            self.drawerPreferred = drawerPreferred
            self.toastHeight = toastHeight
            self.margin = margin
        }
    }

    public var isLandscape: Bool
    public var statusBar: Rect
    public var controlBar: Rect
    /// Where the protected area may sit without touching any default control.
    public var squareRegion: Rect
    /// The protected area after clamping into `squareRegion`.
    public var protectedRect: Rect
    /// nil when closed or when presented as a sheet.
    public var drawer: Rect?
    public var drawerAsSheet: Bool
    /// nil when no band has room; the toast text then goes in the status bar.
    public var toast: Rect?

    public static let minimumDrawer = 96.0

    public init(_ input: Input) {
        let w = input.viewSize.x, h = input.viewSize.y
        let s = input.safeInsets
        let m = input.margin
        let bar = input.barThickness
        isLandscape = w > h

        if isLandscape {
            statusBar = Rect(x: s.left, y: s.top, width: bar, height: h - s.top - s.bottom)
            controlBar = Rect(x: w - s.right - bar, y: s.top, width: bar, height: h - s.top - s.bottom)
            squareRegion = Rect(x: statusBar.maxX + m, y: s.top + m,
                                width: controlBar.minX - statusBar.maxX - 2 * m, height: h - s.top - s.bottom - 2 * m)
        } else {
            statusBar = Rect(x: s.left, y: s.top, width: w - s.left - s.right, height: bar)
            controlBar = Rect(x: s.left, y: h - s.bottom - bar, width: w - s.left - s.right, height: bar)
            squareRegion = Rect(x: s.left + m, y: statusBar.maxY + m,
                                width: w - s.left - s.right - 2 * m, height: controlBar.minY - statusBar.maxY - 2 * m)
        }
        protectedRect = OverlayLayout.clamp(input.protectedRect, into: squareRegion)

        // Free bands either side of the protected area, along the long axis of the region.
        let p = protectedRect
        let bandA: Rect, bandB: Rect
        if isLandscape {
            bandA = Rect(x: squareRegion.minX, y: squareRegion.minY, width: p.minX - squareRegion.minX - m, height: squareRegion.height)
            bandB = Rect(x: p.maxX + m, y: squareRegion.minY, width: squareRegion.maxX - p.maxX - m, height: squareRegion.height)
        } else {
            bandA = Rect(x: squareRegion.minX, y: squareRegion.minY, width: squareRegion.width, height: p.minY - squareRegion.minY - m)
            bandB = Rect(x: squareRegion.minX, y: p.maxY + m, width: squareRegion.width, height: squareRegion.maxY - p.maxY - m)
        }
        let extentA = isLandscape ? bandA.width : bandA.height
        let extentB = isLandscape ? bandB.width : bandB.height
        let big = extentA >= extentB ? bandA : bandB
        let bigExtent = max(extentA, extentB)
        let small = extentA >= extentB ? bandB : bandA
        let smallExtent = min(extentA, extentB)

        drawer = nil
        drawerAsSheet = false
        if input.drawerOpen {
            if bigExtent >= OverlayLayout.minimumDrawer {
                let e = min(input.drawerPreferred, bigExtent)
                if isLandscape {
                    let x = big.minX == squareRegion.minX ? big.minX : big.maxX - e
                    drawer = Rect(x: x, y: big.minY, width: e, height: big.height)
                } else {
                    let y = big.minY == squareRegion.minY ? big.minY : big.maxY - e
                    drawer = Rect(x: big.minX, y: y, width: big.width, height: e)
                }
            } else {
                drawerAsSheet = true
            }
        }

        // Toast: the band without the drawer if it fits, else the remaining part of the big band.
        toast = nil
        let th = input.toastHeight
        if isLandscape {
            if smallExtent >= th + m, drawer != nil || smallExtent >= bigExtent {
                toast = Rect(x: small.minX, y: small.minY, width: small.width, height: min(small.height, th))
            } else if let d = drawer, bigExtent - d.width >= th + m {
                toast = Rect(x: d.minX == big.minX ? d.maxX + m : big.minX, y: big.minY, width: th, height: big.height)
            } else if drawer == nil, bigExtent >= th {
                toast = Rect(x: big.minX, y: big.minY, width: big.width, height: min(big.height, th))
            }
        } else {
            if drawer != nil, smallExtent >= th {
                toast = Rect(x: small.minX, y: small.minY == squareRegion.minY ? small.minY : small.maxY - th,
                             width: small.width, height: th)
            } else if let d = drawer, bigExtent - d.height >= th + m {
                let y = d.minY == big.minY ? d.maxY + m : d.minY - m - th
                toast = Rect(x: big.minX, y: y, width: big.width, height: th)
            } else if drawer == nil, bigExtent >= th {
                let y = big.minY == squareRegion.minY ? big.minY : big.maxY - th
                toast = Rect(x: big.minX, y: y, width: big.width, height: th)
            }
        }
    }

    /// Moves `r` inside `region` without resizing it. Only if it cannot fit is it shrunk, about its center.
    public static func clamp(_ r: Rect, into region: Rect) -> Rect {
        var out = r
        if out.width > region.width || out.height > region.height {
            let k = min(region.width / max(out.width, 1e-9), region.height / max(out.height, 1e-9))
            out = Rect(center: out.center, width: out.width * k, height: out.height * k)
        }
        out.x = min(max(out.x, region.minX), region.maxX - out.width)
        out.y = min(max(out.y, region.minY), region.maxY - out.height)
        return out
    }

    /// Every default element that must not overlap the protected area.
    public var defaultElements: [Rect] {
        [statusBar, controlBar] + [drawer, toast].compactMap { $0 }
    }
}
