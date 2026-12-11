// SPDX-License-Identifier: GPL-3.0-or-later
import CoreGraphics

/// A part of the device's outline that resizes the mirror window when it is dragged
enum ResizeZone: CaseIterable {
    case topLeft, top, topRight, left, right, bottomLeft, bottom, bottomRight

    /// 1 if dragging to the right makes the device wider, −1 if dragging to the left does, 0 if
    /// this zone does not follow the mouse sideways
    var horizontal: CGFloat {
        switch self {
        case .topRight, .right, .bottomRight: return 1
        case .topLeft, .left, .bottomLeft: return -1
        case .top, .bottom: return 0
        }
    }

    /// 1 if dragging down makes the device higher, −1 if dragging up does, 0 if this zone does
    /// not follow the mouse up and down
    var vertical: CGFloat {
        switch self {
        case .bottomLeft, .bottom, .bottomRight: return 1
        case .topLeft, .top, .topRight: return -1
        case .left, .right: return 0
        }
    }

    /// The corner of the device that stays where it is during the drag, as a unit point (y down):
    /// the opposite corner, and for an edge the opposite corner at the top or on the left, the
    /// one a window with a fixed aspect ratio keeps as well
    var anchor: CGPoint {
        CGPoint(x: horizontal < 0 ? 1 : 0, y: vertical < 0 ? 1 : 0)
    }

    /// The zoom a drag of this zone leads to. `delta` is the way the mouse went (y down), `start`
    /// the zoom the drag began at, `unit` the device's size at zoom 1. An edge follows the mouse
    /// across it; a corner follows on the axis that makes the device larger.
    func zoom(from start: CGFloat, delta: CGSize, unit: CGSize) -> CGFloat {
        let byWidth = start + horizontal * delta.width / max(1, unit.width)
        let byHeight = start + vertical * delta.height / max(1, unit.height)
        if horizontal == 0 { return byHeight }
        if vertical == 0 { return byWidth }
        return max(byWidth, byHeight)
    }
}

/// The strip along the device's outline that resizes the mirror window: every edge and every
/// corner, as on a window. It follows the rounded corners, and it lies inside the outline only:
/// outside of it the window is transparent and clicks go to what is behind.
/// Coordinates as in `FrameLayout` (origin top left, y down).
struct ResizeRing {
    /// how deep the strip is along an edge and around a corner, where there is room for it
    static let edgeDepth: CGFloat = 8
    static let cornerDepth: CGFloat = 12
    /// around the corners of the screen of a device that is being controlled, where every point
    /// of the strip is one the device no longer gets clicks at
    static let cornerDepthOnControlledScreen: CGFloat = 6
    /// a corner reaches at least this far along its two edges
    static let minCornerReach: CGFloat = 16

    /// the device's outline: the chassis, or the screen when no frame is shown
    let outline: CGRect
    let radii: CornerRadii
    /// how far the strip reaches in from the outline, along the edges and around the corners
    let edgeDepth: CGFloat
    let cornerDepth: CGFloat
    /// what the strip leaves alone even within its reach: the screen of a framed device
    let keepOut: CGPath?

    init(outline: CGRect, radii: CornerRadii, edgeDepth: CGFloat, cornerDepth: CGFloat, keepOut: CGPath? = nil) {
        self.outline = outline
        self.radii = radii
        self.edgeDepth = edgeDepth
        self.cornerDepth = cornerDepth
        self.keepOut = keepOut
    }

    /// The strip for a device drawn as `layout`. With a frame it lies on the bezel and never on
    /// the screen. Without one it is the edge of the screen itself. While clicks there go to the
    /// device (`controlling`), only the corners are left of it: the device's own gestures begin
    /// at the edges of its screen (back, Home, the notifications), and a strip there would take
    /// them.
    init(layout: FrameLayout, controlling: Bool) {
        if layout.showFrame {
            let body = layout.bodyRect, screen = layout.screenRect
            let sides: CGFloat = min(screen.minX - body.minX, body.maxX - screen.maxX)
            let ends: CGFloat = min(screen.minY - body.minY, body.maxY - screen.maxY)
            let bezel: CGFloat = max(0, min(sides, ends))
            // While the device is controlled, the bezel is also where the window is moved (a drag
            // on the screen is a swipe then): half of it stays for that.
            self.init(outline: body, radii: layout.bodyRadii,
                      edgeDepth: min(controlling ? bezel / 2 : bezel, Self.edgeDepth),
                      cornerDepth: min(bezel, Self.cornerDepth), keepOut: layout.screenPath)
        } else {
            self.init(outline: layout.bodyRect, radii: layout.bodyRadii,
                      edgeDepth: controlling ? 0 : Self.edgeDepth,
                      cornerDepth: controlling ? Self.cornerDepthOnControlledScreen : Self.cornerDepth)
        }
    }

    private func cornerRadius(left: Bool, top: Bool) -> CGFloat {
        top ? (left ? radii.topLeft : radii.topRight) : (left ? radii.bottomLeft : radii.bottomRight)
    }

    /// How far inside the outline `point` lies, measured from the nearest part of it; nil outside
    func depth(at point: CGPoint) -> CGFloat? {
        guard outline.contains(point) else { return nil }
        let left = point.x < outline.midX, top = point.y < outline.midY
        let dx = left ? point.x - outline.minX : outline.maxX - point.x
        let dy = top ? point.y - outline.minY : outline.maxY - point.y
        let radius = cornerRadius(left: left, top: top)
        guard dx < radius, dy < radius else { return min(dx, dy) }
        // within the corner's square the outline is an arc around a center `radius` in from both edges
        let depth = radius - hypot(radius - dx, radius - dy)
        return depth >= 0 ? depth : nil
    }

    /// The part of the strip `point` lies in; nil if it lies elsewhere
    func zone(at point: CGPoint) -> ResizeZone? {
        guard let depth = depth(at: point) else { return nil }
        let left = point.x < outline.midX, top = point.y < outline.midY
        let dx = left ? point.x - outline.minX : outline.maxX - point.x
        let dy = top ? point.y - outline.minY : outline.maxY - point.y
        // a corner takes its arc, and a short way along the edges where it has none (or a small
        // one); on a small device it leaves the middle third of each side to the edges
        let reach = min(max(cornerRadius(left: left, top: top), Self.minCornerReach),
                        min(outline.width, outline.height) / 3)
        let zone: ResizeZone
        if dx < reach, dy < reach {
            guard cornerDepth > 0, depth <= cornerDepth else { return nil }
            zone = top ? (left ? .topLeft : .topRight) : (left ? .bottomLeft : .bottomRight)
        } else {
            guard edgeDepth > 0, depth <= edgeDepth else { return nil }
            zone = dx < dy ? (left ? .left : .right) : (top ? .top : .bottom)
        }
        if let keepOut, keepOut.contains(point) { return nil }
        return zone
    }
}
