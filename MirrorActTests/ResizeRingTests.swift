// SPDX-License-Identifier: GPL-3.0-or-later
import AppKit
import XCTest
@testable import MirrorAct

/// The strip along the device's outline that resizes the mirror window (`ResizeRing`) and the
/// zones it is made of (`ResizeZone`). Geometry, and the view that asks it: no window.
@MainActor
final class ResizeRingTests: XCTestCase {
    private enum Device: CaseIterable {
        case iPhone, iPad, duo, homeButton

        /// the profile, and the screen in points (portrait)
        var shape: (profile: DeviceProfile, points: CGSize) {
            switch self {
            case .iPhone:
                return (DeviceProfile.resolve(modelIdentifier: "iPhone15,2", screenPixels: nil,
                                              frameSize: CGSize(width: 1179, height: 2556)), CGSize(width: 393, height: 852))
            case .iPad:
                return (DeviceProfile.resolve(modelIdentifier: nil, screenPixels: nil,
                                              frameSize: CGSize(width: 1640, height: 2360)), CGSize(width: 820, height: 1180))
            case .duo:
                // the left corners, at the hinge, are much smaller than the right ones
                return (DeviceProfile.resolve(modelIdentifier: "iPhone19,4", screenPixels: nil,
                                              frameSize: CGSize(width: 1398, height: 2034)), CGSize(width: 466, height: 678))
            case .homeButton:
                return (DeviceProfile.resolve(modelIdentifier: "iPhone12,8", screenPixels: nil,
                                              frameSize: CGSize(width: 750, height: 1334)), CGSize(width: 375, height: 667))
            }
        }
    }

    private func layout(_ device: Device, zoom: CGFloat = 1, landscape: Bool = false, frame: Bool = true) -> FrameLayout {
        let shape = device.shape
        let width = (shape.points.width * zoom).rounded(), height = (shape.points.height * zoom).rounded()
        return FrameLayout(profile: shape.profile,
                           screenSize: landscape ? CGSize(width: height, height: width) : CGSize(width: width, height: height),
                           showFrame: frame)
    }

    /// every device, upright and lying, with and without its frame
    private var layouts: [(name: String, layout: FrameLayout)] {
        Device.allCases.flatMap { device in
            [false, true].flatMap { landscape in
                [true, false].map { frame in
                    ("\(device) \(landscape ? "landscape" : "portrait") \(frame ? "framed" : "frameless")",
                     layout(device, zoom: 0.6, landscape: landscape, frame: frame))
                }
            }
        }
    }

    /// the centers of the four corner arcs with their radii, and the way out of each corner
    private func corners(of layout: FrameLayout) -> [(zone: ResizeZone, center: CGPoint, radius: CGFloat, out: CGVector)] {
        let rect = layout.bodyRect, radii = layout.bodyRadii
        let diagonal = CGFloat(0.5).squareRoot()
        return [
            (.topLeft, CGPoint(x: rect.minX + radii.topLeft, y: rect.minY + radii.topLeft), radii.topLeft,
             CGVector(dx: -diagonal, dy: -diagonal)),
            (.topRight, CGPoint(x: rect.maxX - radii.topRight, y: rect.minY + radii.topRight), radii.topRight,
             CGVector(dx: diagonal, dy: -diagonal)),
            (.bottomRight, CGPoint(x: rect.maxX - radii.bottomRight, y: rect.maxY - radii.bottomRight), radii.bottomRight,
             CGVector(dx: diagonal, dy: diagonal)),
            (.bottomLeft, CGPoint(x: rect.minX + radii.bottomLeft, y: rect.maxY - radii.bottomLeft), radii.bottomLeft,
             CGVector(dx: -diagonal, dy: diagonal)),
        ]
    }

    private func point(_ center: CGPoint, _ direction: CGVector, _ distance: CGFloat) -> CGPoint {
        CGPoint(x: center.x + direction.dx * distance, y: center.y + direction.dy * distance)
    }

    // MARK: The outline

    /// The radii the layout reports are those of the outline it draws, in landscape too: a point
    /// just inside each corner's arc lies in the outline, one just outside does not
    func testTheRadiiAreThoseOfTheOutline() {
        for (name, layout) in layouts {
            for corner in corners(of: layout) {
                let inside = point(corner.center, corner.out, corner.radius - 1)
                let outside = point(corner.center, corner.out, corner.radius + 1)
                XCTAssertTrue(layout.bodyPath.contains(inside), "\(name) \(corner.zone): radius \(corner.radius)")
                XCTAssertFalse(layout.bodyPath.contains(outside), "\(name) \(corner.zone): radius \(corner.radius)")
            }
        }
    }

    /// The hinge of the iPhone Duo is on the left when it stands and at the bottom when it lies
    func testTheSmallCornersOfAHingeTurnWithTheDevice() {
        let standing = layout(.duo).bodyRadii
        XCTAssertEqual(standing.topLeft, standing.bottomLeft)
        XCTAssertEqual(standing.topRight, standing.bottomRight)
        XCTAssertLessThan(standing.topLeft, standing.topRight / 2)

        let lying = layout(.duo, landscape: true).bodyRadii
        XCTAssertEqual(lying.bottomLeft, lying.bottomRight)
        XCTAssertEqual(lying.topLeft, lying.topRight)
        XCTAssertLessThan(lying.bottomLeft, lying.topLeft / 2)
        XCTAssertEqual(lying.topLeft, standing.topRight)
        XCTAssertEqual(lying.bottomLeft, standing.topLeft)
    }

    // MARK: The strip

    /// Every edge and every corner resizes, on every device, with and without a frame. Only the
    /// screen of a device that is being controlled keeps its edges, see below.
    func testEveryEdgeAndCornerResizes() {
        for (name, layout) in layouts {
            for controlling in [false, true] {
                let ring = ResizeRing(layout: layout, controlling: controlling), rect = layout.bodyRect
                let name = "\(name)\(controlling ? ", controlled" : "")"
                if layout.showFrame || !controlling {
                    XCTAssertEqual(ring.zone(at: CGPoint(x: rect.minX + 1.5, y: rect.midY)), .left, name)
                    XCTAssertEqual(ring.zone(at: CGPoint(x: rect.maxX - 1.5, y: rect.midY)), .right, name)
                    XCTAssertEqual(ring.zone(at: CGPoint(x: rect.midX, y: rect.minY + 1.5)), .top, name)
                    XCTAssertEqual(ring.zone(at: CGPoint(x: rect.midX, y: rect.maxY - 1.5)), .bottom, name)
                }
                for corner in corners(of: layout) {
                    // on the diagonal, a point and a half inside the corner (the arc, or the tip)
                    let inside = point(corner.center, corner.out, corner.radius - 1.5)
                    XCTAssertEqual(ring.zone(at: inside), corner.zone, "\(name): radius \(corner.radius)")
                }
            }
        }
    }

    /// The strip runs all the way around: whatever lies just inside the outline resizes
    func testTheStripHasNoGaps() {
        for (name, layout) in layouts {
            // on a bezel also while the device is controlled; on a screen while it is not
            let ring = ResizeRing(layout: layout, controlling: layout.showFrame)
            var x = layout.bodyRect.minX
            while x <= layout.bodyRect.maxX {
                var y = layout.bodyRect.minY
                while y <= layout.bodyRect.maxY {
                    let point = CGPoint(x: x, y: y)
                    if let depth = ring.depth(at: point), depth > 0.2, depth < 1.5 {
                        XCTAssertNotNil(ring.zone(at: point), "\(name): \(point), depth \(depth)")
                    }
                    y += 0.7
                }
                x += 0.7
            }
        }
    }

    /// Outside the outline the window is transparent: nothing resizes there, also not in the
    /// square a rounded corner is cut from
    func testNothingResizesOutsideTheOutline() {
        for (name, layout) in layouts {
            let ring = ResizeRing(layout: layout, controlling: false), rect = layout.bodyRect
            XCTAssertNil(ring.zone(at: CGPoint(x: rect.minX - 1, y: rect.midY)), name)
            XCTAssertNil(ring.zone(at: CGPoint(x: rect.midX, y: rect.maxY + 1)), name)
            for corner in corners(of: layout) where corner.radius > 4 {
                let cutOff = point(corner.center, corner.out, corner.radius + 1.5)
                XCTAssertTrue(rect.contains(cutOff), name)
                XCTAssertNil(ring.zone(at: cutOff), "\(name) \(corner.zone)")
            }
        }
    }

    /// With a frame the strip lies on the bezel: no point of the screen resizes, so every click
    /// there still reaches the device
    func testTheStripLeavesTheScreenOfAFramedDeviceAlone() {
        for (name, layout) in layouts where layout.showFrame {
            for controlling in [false, true] {
                let ring = ResizeRing(layout: layout, controlling: controlling)
                var x = layout.screenRect.minX
                while x <= layout.screenRect.maxX {
                    var y = layout.screenRect.minY
                    while y <= layout.screenRect.maxY {
                        let point = CGPoint(x: x, y: y)
                        if layout.screenPath.contains(point) {
                            XCTAssertNil(ring.zone(at: point), "\(name): \(point)")
                        }
                        y += 1.3
                    }
                    x += 1.3
                }
            }
        }
    }

    /// The strip is narrow: the middle of the device and the inner part of a wide bezel are not
    /// part of it, they move the window
    func testTheStripIsNarrow() {
        let framed = layout(.iPad), ring = ResizeRing(layout: framed, controlling: false)
        let body = framed.bodyRect, bezel = framed.screenRect.minX - body.minX
        XCTAssertGreaterThan(bezel, 30)
        XCTAssertEqual(ring.zone(at: CGPoint(x: body.minX + ResizeRing.edgeDepth - 1, y: body.midY)), .left)
        XCTAssertNil(ring.zone(at: CGPoint(x: body.minX + ResizeRing.edgeDepth + 1, y: body.midY)))
        XCTAssertNil(ring.zone(at: CGPoint(x: body.minX + bezel - 2, y: body.midY)))
        XCTAssertNil(ring.zone(at: CGPoint(x: body.midX, y: body.midY)))

        let frameless = layout(.iPad, frame: false), edge = ResizeRing(layout: frameless, controlling: false)
        XCTAssertEqual(edge.zone(at: CGPoint(x: ResizeRing.edgeDepth - 1, y: frameless.bodyRect.midY)), .left)
        XCTAssertNil(edge.zone(at: CGPoint(x: ResizeRing.edgeDepth + 1, y: frameless.bodyRect.midY)))
        XCTAssertNil(edge.zone(at: CGPoint(x: frameless.bodyRect.midX, y: frameless.bodyRect.midY)))
    }

    /// Without a frame the strip lies on the screen. While clicks there go to the device, the
    /// edges of the screen are the device's: its own gestures begin there (back, Home, the
    /// notifications). The corners still resize, with less of the screen than otherwise.
    func testTheEdgesOfAControlledScreenBelongToTheDevice() {
        for device in Device.allCases {
            for landscape in [false, true] {
                let frameless = layout(device, zoom: 0.6, landscape: landscape, frame: false), rect = frameless.bodyRect
                let watching = ResizeRing(layout: frameless, controlling: false)
                let controlling = ResizeRing(layout: frameless, controlling: true)
                let name = "\(device) \(landscape ? "landscape" : "portrait")"
                // along every edge, from the very edge inwards
                for depth in [CGFloat(0.5), 1.5, 3, 5, 7] {
                    for along in [CGFloat(0.3), 0.5, 0.7] {
                        let edges = [CGPoint(x: rect.minX + depth, y: rect.minY + along * rect.height),
                                     CGPoint(x: rect.maxX - depth, y: rect.minY + along * rect.height),
                                     CGPoint(x: rect.minX + along * rect.width, y: rect.minY + depth),
                                     CGPoint(x: rect.minX + along * rect.width, y: rect.maxY - depth)]
                        for point in edges {
                            XCTAssertNotNil(watching.zone(at: point), "\(name): \(point)")
                            XCTAssertNil(controlling.zone(at: point), "\(name): \(point)")
                        }
                    }
                }
                for corner in corners(of: frameless) {
                    // from the corner inwards along its diagonal
                    var within = 0, beyond = 0
                    for step in stride(from: CGFloat(0.5), through: 14, by: 0.5) {
                        let inwards = point(corner.center, corner.out, corner.radius - step)
                        guard let depth = watching.depth(at: inwards) else { continue }
                        if depth < ResizeRing.cornerDepthOnControlledScreen - 0.1 {
                            XCTAssertEqual(controlling.zone(at: inwards), corner.zone, "\(name), depth \(depth)")
                            within += 1
                        } else if depth > ResizeRing.cornerDepthOnControlledScreen + 0.1, depth < ResizeRing.cornerDepth - 0.1 {
                            XCTAssertNil(controlling.zone(at: inwards), "\(name) \(corner.zone), depth \(depth)")
                            XCTAssertEqual(watching.zone(at: inwards), corner.zone, "\(name), depth \(depth)")
                            beyond += 1
                        }
                    }
                    XCTAssertGreaterThan(within, 2, "\(name) \(corner.zone)")
                    XCTAssertGreaterThan(beyond, 2, "\(name) \(corner.zone)")
                }
            }
        }
    }

    /// While the device is controlled, a drag on the screen is a swipe and the bezel is where the
    /// window is moved: the strip takes at most the outer half of it
    func testOnAControlledDeviceHalfTheBezelStillMovesTheWindow() {
        let small = layout(.iPhone, zoom: 0.5), body = small.bodyRect
        let bezel = small.screenRect.minX - body.minX
        XCTAssertLessThan(bezel, ResizeRing.edgeDepth * 2)
        let watching = ResizeRing(layout: small, controlling: false)
        let controlling = ResizeRing(layout: small, controlling: true)
        let outerHalf = CGPoint(x: body.minX + bezel * 0.4, y: body.midY)
        let innerHalf = CGPoint(x: body.minX + bezel * 0.6, y: body.midY)
        XCTAssertEqual(watching.zone(at: outerHalf), .left)
        XCTAssertEqual(watching.zone(at: innerHalf), .left)
        XCTAssertEqual(controlling.zone(at: outerHalf), .left)
        XCTAssertNil(controlling.zone(at: innerHalf))
    }

    /// A corner without a radius still reaches a little way along its two edges, and on a small
    /// device the corners leave room for the edges between them
    func testCornersReachAlongTheEdges() {
        let square = ResizeRing(outline: CGRect(x: 0, y: 0, width: 300, height: 200),
                                radii: CornerRadii(topLeft: 0, topRight: 0, bottomRight: 0, bottomLeft: 0),
                                edgeDepth: 6, cornerDepth: 10)
        XCTAssertEqual(square.zone(at: CGPoint(x: 2, y: 2)), .topLeft)
        XCTAssertEqual(square.zone(at: CGPoint(x: ResizeRing.minCornerReach - 1, y: 2)), .topLeft)
        XCTAssertEqual(square.zone(at: CGPoint(x: ResizeRing.minCornerReach + 1, y: 2)), .top)
        XCTAssertEqual(square.zone(at: CGPoint(x: 298, y: ResizeRing.minCornerReach - 1)), .topRight)
        XCTAssertEqual(square.zone(at: CGPoint(x: 298, y: ResizeRing.minCornerReach + 1)), .right)
        // deeper around a corner than along an edge
        XCTAssertEqual(square.zone(at: CGPoint(x: 8, y: 8)), .topLeft)
        XCTAssertNil(square.zone(at: CGPoint(x: 100, y: 8)))

        let tiny = ResizeRing(outline: CGRect(x: 0, y: 0, width: 30, height: 60),
                              radii: CornerRadii(topLeft: 14, topRight: 14, bottomRight: 14, bottomLeft: 14),
                              edgeDepth: 4, cornerDepth: 4)
        XCTAssertEqual(tiny.zone(at: CGPoint(x: 15, y: 1)), .top)
        XCTAssertEqual(tiny.zone(at: CGPoint(x: 1, y: 30)), .left)
    }

    // MARK: Zones

    /// The corner that stays put is the opposite one; for an edge it is the opposite corner at
    /// the top or on the left
    func testTheOppositeCornerStaysPut() {
        let expected: [ResizeZone: CGPoint] = [
            .right: CGPoint(x: 0, y: 0), .bottom: CGPoint(x: 0, y: 0), .bottomRight: CGPoint(x: 0, y: 0),
            .left: CGPoint(x: 1, y: 0), .bottomLeft: CGPoint(x: 1, y: 0),
            .top: CGPoint(x: 0, y: 1), .topRight: CGPoint(x: 0, y: 1),
            .topLeft: CGPoint(x: 1, y: 1),
        ]
        XCTAssertEqual(expected.count, ResizeZone.allCases.count)
        for zone in ResizeZone.allCases {
            XCTAssertEqual(zone.anchor, expected[zone], "\(zone)")
        }
    }

    /// An edge follows the mouse across it and ignores the way along it; a corner follows on the
    /// axis that makes the device larger
    func testTheZoomFollowsTheMouse() {
        let unit = CGSize(width: 200, height: 400)
        XCTAssertEqual(ResizeZone.right.zoom(from: 1, delta: CGSize(width: 100, height: 300), unit: unit), 1.5)
        XCTAssertEqual(ResizeZone.left.zoom(from: 1, delta: CGSize(width: -100, height: 300), unit: unit), 1.5)
        XCTAssertEqual(ResizeZone.left.zoom(from: 1, delta: CGSize(width: 50, height: 0), unit: unit), 0.75)
        XCTAssertEqual(ResizeZone.bottom.zoom(from: 1, delta: CGSize(width: 300, height: 100), unit: unit), 1.25)
        XCTAssertEqual(ResizeZone.top.zoom(from: 1, delta: CGSize(width: 300, height: -100), unit: unit), 1.25)
        XCTAssertEqual(ResizeZone.bottomRight.zoom(from: 1, delta: CGSize(width: 100, height: 100), unit: unit), 1.5)
        XCTAssertEqual(ResizeZone.bottomRight.zoom(from: 1, delta: CGSize(width: 20, height: 100), unit: unit), 1.25)
        XCTAssertEqual(ResizeZone.topLeft.zoom(from: 1, delta: CGSize(width: -20, height: -100), unit: unit), 1.25)
        XCTAssertEqual(ResizeZone.topRight.zoom(from: 2, delta: CGSize(width: -100, height: 200), unit: unit), 1.5)
        for zone in ResizeZone.allCases {
            XCTAssertEqual(zone.zoom(from: 0.7, delta: .zero, unit: unit), 0.7, "\(zone)")
        }
    }

    // MARK: The view

    /// a press at `point` of `view`, which is in no window: its root's coordinates are the window's
    private func mouseDown(at point: CGPoint, in view: NSView) throws -> NSEvent {
        try XCTUnwrap(NSEvent.mouseEvent(with: .leftMouseDown, location: view.convert(point, to: nil), modifierFlags: [],
                                         timestamp: 0, windowNumber: 0, context: nil, eventNumber: 0, clickCount: 1,
                                         pressure: 1))
    }

    private func makeView(_ layout: FrameLayout) -> (view: DeviceFrameView, container: NSView) {
        let view = DeviceFrameView(frame: CGRect(origin: .zero, size: layout.totalSize))
        view.layoutModel = layout
        let container = NSView(frame: view.frame)
        container.addSubview(view)
        view.layoutSubtreeIfNeeded()
        return (view, container)
    }

    /// The view resizes only while something takes the drags, and not in the presentation
    func testTheViewResizesOnlyWhereTheWindowHasItsShape() {
        let layout = layout(.iPad)
        let (view, _) = makeView(layout)
        let edge = CGPoint(x: layout.bodyRect.minX + 2, y: layout.bodyRect.midY)
        XCTAssertNil(view.resizeZone(at: edge))
        view.onResizeDrag = { _, _, _ in }
        XCTAssertEqual(view.resizeZone(at: edge), .left)
        XCTAssertNil(view.resizeZone(at: CGPoint(x: layout.bodyRect.midX, y: layout.bodyRect.midY)))
        view.allowsResize = false
        XCTAssertNil(view.resizeZone(at: edge))
    }

    /// Without a frame the strip lies on the video: a click there is the frame view's own, one
    /// further in is the video's as before
    func testAClickOnTheStripBelongsToTheFrameView() throws {
        let layout = layout(.iPad, frame: false)
        let (view, container) = makeView(layout)
        view.onResizeDrag = { _, _, _ in }
        let edge = CGPoint(x: 2, y: layout.bodyRect.midY)
        // away from the placeholder's text, which lies across the middle of the screen
        let inside = CGPoint(x: layout.bodyRect.midX, y: layout.bodyRect.minY + layout.bodyRect.height / 4)
        XCTAssertTrue(container.hitTest(view.convert(edge, to: container)) === view)
        let inner = try XCTUnwrap(container.hitTest(view.convert(inside, to: container)))
        XCTAssertTrue(inner === view.videoView, "\(inner)")
        // on the edge of an inactive window the first click resizes, like on the edge of any window
        XCTAssertTrue(view.acceptsFirstMouse(for: try mouseDown(at: edge, in: view)))
        XCTAssertFalse(view.acceptsFirstMouse(for: try mouseDown(at: inside, in: view)))

        // a controlled screen keeps its edges: the click there is the device's
        view.onTouch = { _, _ in }
        XCTAssertNil(view.resizeZone(at: edge))
        XCTAssertTrue(container.hitTest(view.convert(edge, to: container)) === view.videoView)
        XCTAssertTrue(view.acceptsFirstMouse(for: try mouseDown(at: edge, in: view)), "a tap, also on an inactive window")
        view.onTouch = nil
        XCTAssertEqual(view.resizeZone(at: edge), .left)
        XCTAssertTrue(container.hitTest(view.convert(edge, to: container)) === view)
    }
}
