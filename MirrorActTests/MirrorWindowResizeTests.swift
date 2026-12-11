// SPDX-License-Identifier: GPL-3.0-or-later
import AppKit
import CoreVideo
import XCTest
@testable import MirrorAct

/// Resizing the mirror window: by dragging the device's outline at any edge or corner, and when
/// the system resizes the window. The device keeps its shape either way. Nothing here shows a
/// window: the windows are never ordered front, and the drags are handed to the controller as
/// the view would hand them over.
@MainActor
final class MirrorWindowResizeTests: XCTestCase {
    private var settings: AppSettings { .shared }
    private var showedFrame = true
    private let rail = MirrorWindowController.railGap + MirrorToolRail.width

    override func setUp() async throws {
        showedFrame = settings.showFrame
        settings.showFrame = true
        // the rail is as high as without Text and Translate: some of these windows are as high
        // as their rail
        setExperimentalFeatures(false)
    }

    override func tearDown() async throws {
        settings.showFrame = showedFrame
    }

    /// lets the window's sinks run (they hop to the main queue once)
    private func turn(_ seconds: TimeInterval = 0.2) {
        RunLoop.current.run(until: Date().addingTimeInterval(seconds))
    }

    /// An iPad lying, mirrored by cable for the first time (no model identifier), at half size
    private func makeIPadWindow() throws -> (controller: MirrorWindowController, window: NSWindow) {
        let session = MirrorSession(id: "resize-\(UUID().uuidString)", kind: .cable, deviceName: "iPad",
                                    modelIdentifier: nil, muted: true)
        let controller = MirrorWindowController(session: session)
        let window = try XCTUnwrap(controller.window)
        session.sink.push(try TestFrames.blank(width: 2360, height: 1640, format: kCVPixelFormatType_32BGRA))
        turn()
        controller.setZoom(0.5)
        XCTAssertFalse(window.isVisible)
        return (controller, window)
    }

    private func frameView(in window: NSWindow) throws -> DeviceFrameView {
        try XCTUnwrap(window.contentView?.subviews.lazy.compactMap { $0 as? DeviceFrameView }.first)
    }

    /// the device's chassis on the screen (y up)
    private func body(in window: NSWindow) throws -> CGRect {
        let view = try frameView(in: window)
        let body = try XCTUnwrap(view.layoutModel).bodyRect
        return CGRect(x: window.frame.minX + view.frame.minX + body.minX,
                      y: window.frame.maxY - view.frame.minY - body.maxY,
                      width: body.width, height: body.height)
    }

    /// a corner of `rect` (y up) by its unit point (y down), as `ResizeZone.anchor` names it
    private func corner(_ unit: CGPoint, of rect: CGRect) -> CGPoint {
        CGPoint(x: rect.minX + unit.x * rect.width, y: rect.maxY - unit.y * rect.height)
    }

    // MARK: Dragging the outline

    /// Every edge and corner resizes. The device keeps its shape, the dragged side follows the
    /// mouse, and the corner opposite stays where it is on the screen.
    func testDraggingAnyEdgeOrCornerResizesAroundTheOppositeCorner() throws {
        let (controller, window) = try makeIPadWindow()
        defer { controller.close() }
        for zone in ResizeZone.allCases {
            controller.setZoom(0.5)
            window.setFrameTopLeftPoint(CGPoint(x: 400, y: 900))
            let before = try body(in: window)
            // 80 to the side and 50 up or down, away from the device. An edge is also dragged
            // along itself, which changes nothing.
            let delta = CGSize(width: zone.horizontal == 0 ? 37 : zone.horizontal * 80,
                               height: zone.vertical == 0 ? -29 : zone.vertical * 50)
            controller.resizeDrag(.began, zone, .zero)
            XCTAssertEqual(try body(in: window), before, "\(zone)")
            controller.resizeDrag(.changed, zone, delta)
            let after = try body(in: window)

            let fixed = corner(zone.anchor, of: before), still = corner(zone.anchor, of: after)
            XCTAssertEqual(still.x, fixed.x, accuracy: 1, "\(zone)")
            XCTAssertEqual(still.y, fixed.y, accuracy: 1, "\(zone)")
            XCTAssertEqual(after.width / after.height, before.width / before.height, accuracy: 0.01, "\(zone)")
            switch zone {
            case .top, .bottom:
                XCTAssertEqual(after.height, before.height + 50, accuracy: 1.5, "\(zone)")
            case .left, .right:
                XCTAssertEqual(after.width, before.width + 80, accuracy: 1.5, "\(zone)")
            default:
                // a corner follows the side that makes the device larger: here the width
                XCTAssertEqual(after.width, before.width + 80, accuracy: 1.5, "\(zone)")
                XCTAssertGreaterThan(after.height, before.height + 50, "\(zone)")
            }

            // the window is as wide as the device and the rail, as before
            XCTAssertEqual(window.frame.width, try frameView(in: window).frame.width + rail, accuracy: 1, "\(zone)")
            controller.resizeDrag(.ended, zone, delta)
            XCTAssertEqual(try body(in: window), after, "\(zone)")
        }
        XCTAssertFalse(window.isVisible)
    }

    /// Dragging towards the device makes it smaller, around the same corner
    func testDraggingInwardMakesTheDeviceSmaller() throws {
        let (controller, window) = try makeIPadWindow()
        defer { controller.close() }
        let before = try body(in: window)
        controller.resizeDrag(.began, .left, .zero)
        controller.resizeDrag(.changed, .left, CGSize(width: 120, height: 0))
        controller.resizeDrag(.ended, .left, CGSize(width: 120, height: 0))
        let after = try body(in: window)
        XCTAssertEqual(after.width, before.width - 120, accuracy: 1.5)
        XCTAssertEqual(after.maxX, before.maxX, accuracy: 1)
        XCTAssertEqual(after.maxY, before.maxY, accuracy: 1)
        XCTAssertEqual(after.width / after.height, before.width / before.height, accuracy: 0.01)
    }

    /// A device lower than the tool rail lies centered in a window as high as the rail. The
    /// corner that stays is the device's, not the window's.
    func testADeviceLowerThanTheRailIsHeldByItsOwnCorner() throws {
        let session = MirrorSession(id: "resize-\(UUID().uuidString)", kind: .cable, deviceName: "iPhone",
                                    modelIdentifier: "iPhone14,2", muted: true)
        let controller = MirrorWindowController(session: session)
        defer { controller.close() }
        let window = try XCTUnwrap(controller.window)
        for zone in [ResizeZone.bottomRight, .topLeft, .top, .left] {
            controller.setZoom(0.25)
            window.setFrameTopLeftPoint(CGPoint(x: 400, y: 900))
            let before = try body(in: window)
            XCTAssertLessThan(before.height, window.frame.height - 5, "the device is lower than the rail")
            controller.resizeDrag(.began, zone, .zero)
            controller.resizeDrag(.ended, zone, CGSize(width: zone.horizontal * 30, height: zone.vertical * 30))
            let after = try body(in: window)
            XCTAssertGreaterThan(after.height, before.height + 20, "\(zone)")
            let fixed = corner(zone.anchor, of: before), still = corner(zone.anchor, of: after)
            XCTAssertEqual(still.x, fixed.x, accuracy: 1, "\(zone)")
            XCTAssertEqual(still.y, fixed.y, accuracy: 1, "\(zone)")
        }
        XCTAssertFalse(window.isVisible)
    }

    /// The device gets no smaller than a quarter and no larger than three times its size, and
    /// the cursors show which way is left
    func testTheDragStopsAtTheSmallestAndTheLargestSize() throws {
        let (controller, window) = try makeIPadWindow()
        defer { controller.close() }
        let view = try frameView(in: window)
        let half = try body(in: window)
        XCTAssertEqual(view.resizeDirections, .all)

        controller.resizeDrag(.began, .right, .zero)
        controller.resizeDrag(.changed, .right, CGSize(width: -5000, height: 0))
        let smallest = try body(in: window)
        XCTAssertEqual(smallest.width, half.width / 2, accuracy: 2)
        XCTAssertEqual(smallest.minX, half.minX, accuracy: 1)
        XCTAssertEqual(smallest.maxY, half.maxY, accuracy: 1)
        XCTAssertEqual(view.resizeDirections, .outward)

        controller.resizeDrag(.changed, .right, CGSize(width: 50_000, height: 0))
        let largest = try body(in: window)
        XCTAssertEqual(largest.width, half.width * 6, accuracy: 6)
        XCTAssertEqual(largest.minX, half.minX, accuracy: 1)
        XCTAssertEqual(view.resizeDirections, .inward)

        controller.resizeDrag(.ended, .right, .zero)
        XCTAssertEqual(try body(in: window).width, half.width, accuracy: 1.5)
        XCTAssertEqual(view.resizeDirections, .all)
    }

    // MARK: The mouse

    private func mouseEvent(_ type: NSEvent.EventType, at point: CGPoint, in window: NSWindow,
                            flags: NSEvent.ModifierFlags = []) throws -> NSEvent {
        try XCTUnwrap(NSEvent.mouseEvent(with: type, location: point, modifierFlags: flags,
                                         timestamp: ProcessInfo.processInfo.systemUptime,
                                         windowNumber: window.windowNumber, context: nil, eventNumber: 0,
                                         clickCount: 1, pressure: 1))
    }

    /// A press on the device's outline at `point` (the frame view's coordinates), after which the
    /// mouse goes the way of `steps` over the screen (y up) and is released. The events wait in
    /// the app's queue, where the view's tracking finds them; the real mouse is left alone.
    private func drag(from point: CGPoint, by steps: [CGSize], in window: NSWindow) throws {
        let view = try frameView(in: window)
        let inWindow = view.convert(point, to: nil)
        XCTAssertTrue(window.contentView?.hitTest(inWindow) === view, "the press belongs to the frame view")
        // anywhere else the press would move the window, which waits for the real mouse
        _ = try XCTUnwrap(view.resizeZone(at: point), "\(point) is not on the outline")
        // the way counts from where the press was on the screen
        let start = window.convertPoint(toScreen: inWindow)
        var places = steps.isEmpty ? [start] : steps.map { CGPoint(x: start.x + $0.width, y: start.y + $0.height) }
        // the release is where the last step ended
        view.mouseLocation = { places.count > 1 ? places.removeFirst() : places[0] }
        defer { view.mouseLocation = { NSEvent.mouseLocation } }
        for _ in steps {
            NSApp.postEvent(try mouseEvent(.leftMouseDragged, at: inWindow, in: window), atStart: false)
        }
        NSApp.postEvent(try mouseEvent(.leftMouseUp, at: inWindow, in: window), atStart: false)
        view.mouseDown(with: try mouseEvent(.leftMouseDown, at: inWindow, in: window))
    }

    /// The whole way of a drag, from the press on the outline to the release: the edge follows
    /// the mouse over the screen, to the right and to the left, up and down
    func testAMouseDragOnTheOutlineResizesTheWindow() throws {
        let (controller, window) = try makeIPadWindow()
        defer { controller.close() }
        window.setFrameTopLeftPoint(CGPoint(x: 400, y: 900))
        let model = try XCTUnwrap(try frameView(in: window).layoutModel).bodyRect
        let start = try body(in: window)

        // the right edge, 60 to the right (and a little up, which an edge ignores)
        try drag(from: CGPoint(x: model.maxX - 2, y: model.midY),
                 by: [CGSize(width: 25, height: 4), CGSize(width: 60, height: 9)], in: window)
        let wider = try body(in: window)
        XCTAssertEqual(wider.width, start.width + 60, accuracy: 1.5)
        XCTAssertEqual(wider.minX, start.minX, accuracy: 1)
        XCTAssertEqual(wider.maxY, start.maxY, accuracy: 1)

        // the top edge, 40 up: higher, and the bottom stays
        let grown = try XCTUnwrap(try frameView(in: window).layoutModel).bodyRect
        try drag(from: CGPoint(x: grown.midX, y: grown.minY + 2), by: [CGSize(width: 0, height: 40)], in: window)
        let higher = try body(in: window)
        XCTAssertEqual(higher.height, wider.height + 40, accuracy: 1.5)
        XCTAssertEqual(higher.minY, wider.minY, accuracy: 1)
        XCTAssertEqual(higher.minX, wider.minX, accuracy: 1)

        // the bottom left corner, 80 to the right and 80 up: smaller, and the top right stays
        let large = try XCTUnwrap(try frameView(in: window).layoutModel)
        let radius = large.bodyRadii.bottomLeft, inset = radius - (radius - 2) * CGFloat(0.5).squareRoot()
        try drag(from: CGPoint(x: large.bodyRect.minX + inset, y: large.bodyRect.maxY - inset),
                 by: [CGSize(width: 80, height: 80)], in: window)
        let smaller = try body(in: window)
        XCTAssertEqual(smaller.width, higher.width - 80, accuracy: 1.5)
        XCTAssertEqual(smaller.maxX, higher.maxX, accuracy: 1)
        XCTAssertEqual(smaller.maxY, higher.maxY, accuracy: 1)
        XCTAssertEqual(smaller.width / smaller.height, start.width / start.height, accuracy: 0.01)
        XCTAssertFalse(window.isVisible)
    }

    /// The first click on an inactive window reaches the view late, and the mouse has gone on by
    /// then. The edge still goes as far as the mouse went since the button was pressed.
    func testADragCountsFromWhereTheButtonWentDown() throws {
        let (controller, window) = try makeIPadWindow()
        defer { controller.close() }
        window.setFrameTopLeftPoint(CGPoint(x: 400, y: 900))
        let view = try frameView(in: window)
        let model = try XCTUnwrap(view.layoutModel).bodyRect
        let start = try body(in: window)
        let press = view.convert(CGPoint(x: model.maxX - 2, y: model.midY), to: nil)
        let pressed = window.convertPoint(toScreen: press)
        // the mouse is 50 further already when the press is handled, and stays there
        view.mouseLocation = { CGPoint(x: pressed.x + 50, y: pressed.y) }
        defer { view.mouseLocation = { NSEvent.mouseLocation } }
        NSApp.postEvent(try mouseEvent(.leftMouseDragged, at: press, in: window), atStart: false)
        NSApp.postEvent(try mouseEvent(.leftMouseUp, at: press, in: window), atStart: false)
        view.mouseDown(with: try mouseEvent(.leftMouseDown, at: press, in: window))
        let wider = try body(in: window)
        XCTAssertEqual(wider.width, start.width + 50, accuracy: 1.5)
        XCTAssertEqual(wider.minX, start.minX, accuracy: 1)
        XCTAssertEqual(wider.maxY, start.maxY, accuracy: 1)
        XCTAssertFalse(window.isVisible)
    }

    /// A drag tells the window where it began, every place the mouse went, and where it ended:
    /// the way since the press, to the right and down
    func testADragReportsEveryStep() throws {
        let (controller, window) = try makeIPadWindow()
        defer { controller.close() }
        let view = try frameView(in: window)
        let model = try XCTUnwrap(view.layoutModel)
        let before = window.frame
        var steps: [(phase: NSEvent.Phase, zone: ResizeZone, delta: CGSize)] = []
        view.onResizeDrag = { steps.append(($0, $1, $2)) }
        try drag(from: CGPoint(x: model.bodyRect.minX + 2, y: model.bodyRect.midY),
                 by: [CGSize(width: -10, height: 5), CGSize(width: -30, height: -8)], in: window)
        XCTAssertEqual(steps.map(\.phase), [.began, .changed, .changed, .ended])
        XCTAssertEqual(steps.map(\.zone), [.left, .left, .left, .left])
        XCTAssertEqual(steps.map(\.delta), [.zero, CGSize(width: -10, height: -5), CGSize(width: -30, height: 8),
                                            CGSize(width: -30, height: 8)])
        XCTAssertEqual(window.frame, before, "nobody took the steps")

        // further in than the strip, the bezel moves the window as before
        XCTAssertNil(view.resizeZone(at: CGPoint(x: model.bodyRect.minX + ResizeRing.edgeDepth + 4, y: model.bodyRect.midY)))
        XCTAssertFalse(window.isVisible)
    }

    /// A click on the outline resizes nothing, also when the hand moves the mouse a point while
    /// it presses. Once the mouse has gone further it is a drag, from where it was pressed.
    func testAClickOnTheOutlineIsNoDrag() throws {
        let (controller, window) = try makeIPadWindow()
        defer { controller.close() }
        window.setFrameTopLeftPoint(CGPoint(x: 400, y: 900))
        let view = try frameView(in: window)
        let model = try XCTUnwrap(view.layoutModel).bodyRect
        let edge = CGPoint(x: model.maxX - 2, y: model.midY)
        let before = window.frame, start = try body(in: window)

        try drag(from: edge, by: [], in: window)
        XCTAssertEqual(window.frame, before)
        try drag(from: edge, by: [CGSize(width: 1, height: -1)], in: window)
        XCTAssertEqual(window.frame, before)
        XCTAssertLessThan(hypot(1, 1), DeviceFrameView.clickSlack)

        var steps: [CGSize] = []
        let resize = view.onResizeDrag
        view.onResizeDrag = { phase, zone, delta in
            steps.append(delta)
            resize?(phase, zone, delta)
        }
        try drag(from: edge, by: [CGSize(width: 1, height: 1), CGSize(width: 30, height: 0), CGSize(width: 1, height: 0)],
                 in: window)
        // pressed, a point of the click, the drag, back to a point from the press, released there
        XCTAssertEqual(steps, [.zero, .zero, CGSize(width: 30, height: 0), CGSize(width: 1, height: 0),
                               CGSize(width: 1, height: 0)])
        XCTAssertEqual(try body(in: window).width, start.width + 1, accuracy: 1.5)
        XCTAssertFalse(window.isVisible)
    }

    /// what a cursor looks like: two cursors made for the same purpose are not the same object
    private func looks(_ cursor: NSCursor) -> String { "\(cursor.image.size) \(cursor.hotSpot)" }

    /// the mouse entering or leaving the device, as AppKit reports it
    private func crossing(_ type: NSEvent.EventType, at point: CGPoint, in window: NSWindow) throws -> NSEvent {
        try XCTUnwrap(NSEvent.enterExitEvent(with: type, location: point, modifierFlags: [],
                                             timestamp: ProcessInfo.processInfo.systemUptime,
                                             windowNumber: window.windowNumber, context: nil, eventNumber: 0,
                                             trackingNumber: 0, userData: nil))
    }

    /// Over the outline the cursor is the resize cursor of that part, and over the rest of the
    /// device the arrow again
    func testTheCursorFollowsTheOutline() throws {
        let (controller, window) = try makeIPadWindow()
        defer {
            controller.close()
            NSCursor.arrow.set()
        }
        let view = try frameView(in: window)
        let model = try XCTUnwrap(view.layoutModel).bodyRect
        func move(to point: CGPoint) throws {
            view.mouseMoved(with: try mouseEvent(.mouseMoved, at: view.convert(point, to: nil), in: window))
        }

        try move(to: CGPoint(x: model.maxX - 2, y: model.midY))
        XCTAssertEqual(looks(.current), looks(.frameResize(position: .right, directions: .all)))
        try move(to: CGPoint(x: model.midX, y: model.minY + 2))
        XCTAssertEqual(looks(.current), looks(.frameResize(position: .top, directions: .all)))
        try move(to: CGPoint(x: model.midX, y: model.midY))
        XCTAssertEqual(looks(.current), looks(.arrow))
        XCTAssertNotEqual(looks(.arrow), looks(.frameResize(position: .right, directions: .all)))
        XCTAssertFalse(window.isVisible)
    }

    /// The mouse entering or leaving can be old news: what piles up during a drag is handled
    /// after it. The cursor goes by where the mouse is now, not by where such an event was.
    func testTheCursorGoesByWhereTheMouseIsNow() throws {
        let (controller, window) = try makeIPadWindow()
        let view = try frameView(in: window)
        defer {
            view.mouseLocation = { NSEvent.mouseLocation }
            controller.close()
            NSCursor.arrow.set()
        }
        let model = try XCTUnwrap(view.layoutModel).bodyRect
        let edge = CGPoint(x: model.maxX - 2, y: model.midY), middle = CGPoint(x: model.midX, y: model.midY)
        func rest(at point: CGPoint) {
            let onScreen = window.convertPoint(toScreen: view.convert(point, to: nil))
            view.mouseLocation = { onScreen }
        }

        // the mouse rests on the right edge; that it left the device in the middle is old news
        rest(at: edge)
        view.mouseExited(with: try crossing(.mouseExited, at: view.convert(middle, to: nil), in: window))
        XCTAssertEqual(looks(.current), looks(.frameResize(position: .right, directions: .all)))
        // and so is that it came in at the edge, with the mouse in the middle by now
        rest(at: middle)
        view.mouseEntered(with: try crossing(.mouseEntered, at: view.convert(edge, to: nil), in: window))
        XCTAssertEqual(looks(.current), looks(.arrow))
        XCTAssertFalse(window.isVisible)
    }

    /// AppKit rebuilds the cursor rectangles each time the window changes under the mouse. During
    /// a drag the cursor stays that of the dragged part, wherever the mouse is; once the drag is
    /// over and the mouse is off the outline, it is none of the outline's any more.
    func testTheCursorOfADragLastsAsLongAsTheDrag() throws {
        let (controller, window) = try makeIPadWindow()
        defer {
            controller.close()
            NSCursor.arrow.set()
        }
        window.setFrameTopLeftPoint(CGPoint(x: 400, y: 900))
        let view = try frameView(in: window)
        let model = try XCTUnwrap(view.layoutModel).bodyRect
        let forward = view.onResizeDrag
        var during: [ResizeZone?] = []
        view.onResizeDrag = { phase, zone, delta in
            forward?(phase, zone, delta)
            guard phase == .changed else { return }
            window.resetCursorRects()
            during.append(view.cursorZone)
        }
        // far to the left of the device: the window stops at its smallest size, the mouse goes on
        try drag(from: CGPoint(x: model.maxX - 2, y: model.midY),
                 by: [CGSize(width: -100, height: 0), CGSize(width: -3000, height: 0), CGSize(width: -3000, height: 0)],
                 in: window)
        XCTAssertEqual(during, [.right, .right, .right])
        XCTAssertLessThan(try body(in: window).width, model.width - 100)
        XCTAssertNil(view.cursorZone)
        XCTAssertFalse(window.isVisible)
    }

    /// With the mouse still on the outline when the drag ends, the cursor stays that part's
    func testTheCursorStaysAfterADragThatEndsOnTheOutline() throws {
        let (controller, window) = try makeIPadWindow()
        defer {
            controller.close()
            NSCursor.arrow.set()
        }
        window.setFrameTopLeftPoint(CGPoint(x: 400, y: 900))
        let view = try frameView(in: window)
        let model = try XCTUnwrap(view.layoutModel).bodyRect
        try drag(from: CGPoint(x: model.maxX - 2, y: model.midY), by: [CGSize(width: 40, height: 0)], in: window)
        XCTAssertEqual(try body(in: window).width, model.width + 40, accuracy: 1.5)
        XCTAssertEqual(view.cursorZone, .right)
        XCTAssertFalse(window.isVisible)
    }

    /// After a drag the mouse is followed anew: what AppKit noted about the mouse while the
    /// window changed under it does not count any more
    func testTheMouseIsFollowedAnewAfterADrag() throws {
        let (controller, window) = try makeIPadWindow()
        defer { controller.close() }
        window.setFrameTopLeftPoint(CGPoint(x: 400, y: 900))
        let view = try frameView(in: window)
        let model = try XCTUnwrap(view.layoutModel).bodyRect
        let before = view.trackingAreas
        XCTAssertEqual(before.count, 1)
        try drag(from: CGPoint(x: model.maxX - 2, y: model.midY), by: [CGSize(width: 40, height: 0)], in: window)
        let after = view.trackingAreas
        XCTAssertEqual(after.count, 1)
        XCTAssertFalse(after.first === before.first)
        XCTAssertEqual(after.first?.options, before.first?.options)
        XCTAssertFalse(window.isVisible)
    }

    /// ⌘-drag moves the window from anywhere on the device, its outline included
    func testWithCommandHeldTheOutlineDoesNotResize() throws {
        let (controller, window) = try makeIPadWindow()
        defer { controller.close() }
        let view = try frameView(in: window)
        let model = try XCTUnwrap(view.layoutModel).bodyRect
        let edge = CGPoint(x: model.minX + 2, y: model.midY), inWindow = view.convert(edge, to: nil)
        XCTAssertEqual(view.resizeZone(for: try mouseEvent(.leftMouseDown, at: inWindow, in: window), at: edge), .left)
        XCTAssertNil(view.resizeZone(for: try mouseEvent(.leftMouseDown, at: inWindow, in: window, flags: .command),
                                     at: edge))
        XCTAssertFalse(window.isVisible)
    }

    // MARK: Resized by the system

    /// A size the system gives all at once (a window manager, a tile) says what the window has to
    /// fit in: it gets the largest device that fits, whichever of its sides differ from now
    func testASizeGivenAllAtOnceGetsTheLargestDeviceThatFits() throws {
        let (controller, window) = try makeIPadWindow()
        defer { controller.close() }
        // large enough that the device stays higher than the rail in all of this
        controller.setZoom(0.8)
        let base = window.frame.size, ratio = (base.width - rail) / base.height

        func answer(to proposal: CGSize) -> CGSize {
            controller.setZoom(0.8)
            return controller.windowWillResize(window, to: proposal)
        }

        // more room on one side alone is no room for a larger device
        XCTAssertEqual(answer(to: CGSize(width: base.width + 200, height: base.height)), base)
        XCTAssertEqual(answer(to: CGSize(width: base.width, height: base.height + 200)), base)

        // less room on one side is less room
        let narrower = answer(to: CGSize(width: base.width - 200, height: base.height))
        XCTAssertEqual(narrower.width, base.width - 200, accuracy: 1.5)
        XCTAssertEqual((narrower.width - rail) / narrower.height, ratio, accuracy: 0.01)

        let lower = answer(to: CGSize(width: base.width, height: base.height - 100))
        XCTAssertEqual(lower.height, base.height - 100, accuracy: 1.5)
        XCTAssertEqual((lower.width - rail) / lower.height, ratio, accuracy: 0.01)

        // more room on both sides, as a tile gives it: as wide as the tile here, and lower
        let tile = CGSize(width: base.width + 200, height: base.height + 600)
        let fitted = answer(to: tile)
        XCTAssertEqual(fitted.width, tile.width, accuracy: 1.5)
        XCTAssertLessThan(fitted.height, tile.height)
        XCTAssertEqual((fitted.width - rail) / fitted.height, ratio, accuracy: 0.01)

        // more on one side and less on the other: the lesser one counts
        let slab = answer(to: CGSize(width: base.width + 400, height: base.height - 100))
        XCTAssertEqual(slab.height, base.height - 100, accuracy: 1.5)
        XCTAssertEqual((slab.width - rail) / slab.height, ratio, accuracy: 0.01)

        XCTAssertEqual(answer(to: base), base)
        XCTAssertFalse(window.isVisible)
    }

    /// A window manager that moves the window from one half of the display to the other asks for
    /// the same area again. The window was fitted into it and is as high as the area, or as
    /// wide: asked again it stays as it is, and does not grow out of the area on the side where
    /// there was room left.
    func testAskedAgainForTheAreaItWasFittedIntoTheWindowStaysAsItIs() throws {
        let half = CGSize(width: 1504, height: 1662)
        for (name, width, height) in [("upright", 1640, 2360), ("lying", 2360, 1640)] {
            let session = MirrorSession(id: "resize-\(UUID().uuidString)", kind: .cable, deviceName: "iPad",
                                        modelIdentifier: nil, muted: true)
            let controller = MirrorWindowController(session: session)
            defer { controller.close() }
            let window = try XCTUnwrap(controller.window)
            session.sink.push(try TestFrames.blank(width: width, height: height, format: kCVPixelFormatType_32BGRA))
            turn()
            controller.setZoom(0.5)

            /// what the window answers, taken on as its size, as the system does
            func ask(for size: CGSize) -> CGSize {
                let answer = controller.windowWillResize(window, to: size)
                window.setFrame(NSRect(x: window.frame.minX, y: window.frame.maxY - answer.height,
                                       width: answer.width, height: answer.height), display: false)
                return window.frame.size
            }

            let fitted = ask(for: half)
            XCTAssertLessThan(fitted.width, half.width + 1.5, name)
            XCTAssertLessThan(fitted.height, half.height + 1.5, name)
            XCTAssertTrue(abs(fitted.width - half.width) < 1.5 || abs(fitted.height - half.height) < 1.5,
                          "\(name): \(fitted) reaches a side of \(half)")
            XCTAssertTrue(half.width - fitted.width > 100 || half.height - fitted.height > 100,
                          "\(name): \(fitted) leaves room on the other side of \(half)")

            XCTAssertEqual(ask(for: half), fitted, name)
            // and with the side it reached given to the point
            XCTAssertEqual(ask(for: CGSize(width: half.width, height: fitted.height)), fitted, name)
            XCTAssertEqual(ask(for: CGSize(width: fitted.width, height: half.height)), fitted, name)
            XCTAssertFalse(window.isVisible)
        }
    }

    /// While an edge of the window is dragged, the side that is not dragged comes back as it was
    /// when the drag began, or as it is now. Neither moves the window: only the dragged side does.
    func testADragOfAWindowEdgeFollowsThatEdgeOnly() throws {
        let (controller, window) = try makeIPadWindow()
        defer { controller.close() }
        let base = window.frame.size
        let started = Notification(name: NSWindow.willStartLiveResizeNotification, object: window)
        let ended = Notification(name: NSWindow.didEndLiveResizeNotification, object: window)

        /// what the window answers, taken on as its size, as the system does
        func drag(to proposal: CGSize) -> CGSize {
            let size = controller.windowWillResize(window, to: proposal)
            window.setFrame(NSRect(x: window.frame.minX, y: window.frame.maxY - size.height,
                                   width: size.width, height: size.height), display: false)
            return window.frame.size
        }

        // the right edge, to the left: the height comes back as at the start
        controller.windowWillStartLiveResize(started)
        var size = drag(to: CGSize(width: base.width - 100, height: base.height))
        XCTAssertEqual(size.width, base.width - 100, accuracy: 1.5)
        XCTAssertLessThan(size.height, base.height - 20)
        size = drag(to: CGSize(width: base.width - 150, height: base.height))
        XCTAssertEqual(size.width, base.width - 150, accuracy: 1.5)
        // or as it is now
        size = drag(to: CGSize(width: base.width - 200, height: size.height))
        XCTAssertEqual(size.width, base.width - 200, accuracy: 1.5)
        // and back to where the drag began
        size = drag(to: CGSize(width: base.width, height: size.height))
        XCTAssertEqual(size.width, base.width, accuracy: 1.5)
        XCTAssertEqual(size.height, base.height, accuracy: 1.5)
        controller.windowDidEndLiveResize(ended)

        // a corner: both sides are dragged, and the one that makes the device larger leads
        controller.windowWillStartLiveResize(started)
        size = drag(to: CGSize(width: base.width + 10, height: base.height + 300))
        XCTAssertEqual(size.height, base.height + 300, accuracy: 1.5)
        XCTAssertGreaterThan(size.width, base.width + 300)
        size = drag(to: CGSize(width: base.width - 250, height: base.height - 20))
        XCTAssertEqual(size.height, base.height - 20, accuracy: 1.5)
        controller.windowDidEndLiveResize(ended)
        XCTAssertFalse(window.isVisible)
    }

    /// A device lower than the tool rail leaves the window higher than itself. An edge of the
    /// window that is dragged up or down then moves the device's edge by as much as the mouse
    /// went, from the first step on, and the other way makes the device smaller.
    func testADragOfAWindowEdgeBesideALowDeviceGoesStepByStep() throws {
        let session = MirrorSession(id: "resize-\(UUID().uuidString)", kind: .cable, deviceName: "iPhone",
                                    modelIdentifier: "iPhone14,2", muted: true)
        let controller = MirrorWindowController(session: session)
        defer { controller.close() }
        let window = try XCTUnwrap(controller.window)
        session.sink.push(try TestFrames.blank(width: 2532, height: 1170, format: kCVPixelFormatType_32BGRA))
        turn()
        controller.setZoom(0.4)
        let view = try frameView(in: window)
        func deviceHeight() throws -> CGFloat { try XCTUnwrap(view.layoutModel).totalSize.height }
        let base = window.frame.size, low = try deviceHeight()
        XCTAssertLessThan(low, base.height - 20, "the device is lower than the rail")
        let started = Notification(name: NSWindow.willStartLiveResizeNotification, object: window)
        let ended = Notification(name: NSWindow.didEndLiveResizeNotification, object: window)

        /// what the window answers, taken on as its size, as the system does
        func drag(to proposal: CGSize) -> CGSize {
            let size = controller.windowWillResize(window, to: proposal)
            window.setFrame(NSRect(x: window.frame.minX, y: window.frame.maxY - size.height,
                                   width: size.width, height: size.height), display: false)
            return window.frame.size
        }

        controller.windowWillStartLiveResize(started)
        // the bottom edge, 6 down: the device is 6 higher, not as high as the window
        var size = drag(to: CGSize(width: base.width, height: base.height + 6))
        XCTAssertEqual(try deviceHeight(), low + 6, accuracy: 1.5)
        XCTAssertEqual(size.height, base.height, accuracy: 1.5, "the rail is still the higher one")
        XCTAssertGreaterThan(size.width, base.width + 5)
        // 10 up from where the drag began: smaller than it was
        size = drag(to: CGSize(width: base.width, height: base.height - 10))
        XCTAssertEqual(try deviceHeight(), low - 10, accuracy: 1.5)
        XCTAssertLessThan(size.width, base.width - 10)
        // far down: the device is higher than the rail now, and the window is as high as it
        size = drag(to: CGSize(width: base.width, height: base.height + 200))
        XCTAssertEqual(try deviceHeight(), low + 200, accuracy: 1.5)
        XCTAssertEqual(size.height, try deviceHeight(), accuracy: 1.5)
        controller.windowDidEndLiveResize(ended)

        // Asked all at once instead of dragged, the window has to fit in what is asked. A height
        // the rail alone gives the window says nothing about the device, and with more height
        // alone the device is as wide as it may be already.
        controller.setZoom(0.4)
        let again = window.frame.size
        XCTAssertEqual(again.height, base.height, accuracy: 1.5)
        XCTAssertEqual(controller.windowWillResize(window, to: CGSize(width: again.width, height: again.height - 8)),
                       again)
        XCTAssertEqual(try deviceHeight(), low, accuracy: 0.5)
        XCTAssertEqual(controller.windowWillResize(window, to: CGSize(width: again.width, height: again.height + 100)),
                       again)
        // more room in width as well: the device grows into it, beside a rail that is still higher
        let wide = controller.windowWillResize(window, to: CGSize(width: again.width + 30, height: again.height + 100))
        XCTAssertEqual(wide.width, again.width + 30, accuracy: 1.5)
        XCTAssertEqual(wide.height, again.height, accuracy: 1.5)
        window.setFrame(NSRect(x: window.frame.minX, y: window.frame.maxY - wide.height,
                               width: wide.width, height: wide.height), display: false)
        XCTAssertGreaterThan(try deviceHeight(), low + 8)
        XCTAssertLessThan(try deviceHeight(), again.height - 1)
        XCTAssertFalse(window.isVisible)
    }

    /// Only a size the window did not have is one the device is fitted to. Hiding the device's
    /// frame makes the window smaller around a screen of the same size, a moment later: a
    /// notice about the window's size in between, with the size as it was, fits nothing.
    func testANoticeOfTheSizeTheWindowHadFitsNothing() throws {
        let (controller, window) = try makeIPadWindow()
        defer { controller.close() }
        let view = try frameView(in: window)
        let framed = window.frame.size, screen = try XCTUnwrap(view.layoutModel).screenRect.size
        let notice = Notification(name: NSWindow.didResizeNotification, object: window)
        controller.windowDidResize(notice)
        XCTAssertEqual(try XCTUnwrap(view.layoutModel).screenRect.size, screen)

        settings.showFrame = false
        XCTAssertEqual(window.frame.size, framed, "the window follows with the next turn of the run loop")
        controller.windowDidResize(notice)
        turn()
        XCTAssertEqual(try XCTUnwrap(view.layoutModel).screenRect.size, screen)
        XCTAssertLessThan(window.frame.width, framed.width - 4)
        XCTAssertFalse(window.isVisible)
    }

    /// The device is drawn at the size the window got from the system
    func testTheDeviceFollowsAWindowResizedByTheSystem() throws {
        let (controller, window) = try makeIPadWindow()
        defer { controller.close() }
        let view = try frameView(in: window)
        let before = try XCTUnwrap(view.layoutModel).totalSize
        // more room on both sides, and the width is the lesser of it
        let size = controller.windowWillResize(window, to: CGSize(width: window.frame.width + 200,
                                                                    height: window.frame.height + 400))
        window.setFrame(NSRect(origin: window.frame.origin, size: size), display: false)
        let after = try XCTUnwrap(view.layoutModel).totalSize
        XCTAssertEqual(after.width, before.width + 200, accuracy: 1)
        XCTAssertEqual(after.width + rail, window.frame.width, accuracy: 1)
        window.contentView?.layoutSubtreeIfNeeded()
        XCTAssertEqual(view.frame.size.width, after.width, accuracy: 0.5)
        XCTAssertEqual(view.frame.size.height, after.height, accuracy: 0.5)
        XCTAssertFalse(window.isVisible)
    }

    /// A size the window was given without being asked (a window manager, a display that went
    /// away): the device keeps its shape and is the largest that fits in that size
    func testTheDeviceFitsASizeTheWindowWasNotAskedAbout() throws {
        let (controller, window) = try makeIPadWindow()
        defer { controller.close() }
        controller.setZoom(0.8)
        let view = try frameView(in: window)
        let before = try XCTUnwrap(view.layoutModel).totalSize, base = window.frame
        let ratio = before.width / before.height

        func given(_ size: CGSize) throws -> CGSize {
            window.setFrame(NSRect(x: base.minX, y: base.maxY - size.height, width: size.width, height: size.height),
                            display: false)
            XCTAssertEqual(window.frame.size, size, "nobody changed the size")
            let device = try XCTUnwrap(view.layoutModel).totalSize
            XCTAssertEqual(device.width / device.height, ratio, accuracy: 0.01)
            window.contentView?.layoutSubtreeIfNeeded()
            XCTAssertEqual(view.frame.size.width, device.width, accuracy: 0.5)
            XCTAssertTrue(try XCTUnwrap(window.contentView).bounds.insetBy(dx: -1, dy: -1).contains(view.frame),
                          "\(view.frame) in \(size)")
            return device
        }

        // half as wide: the width is what limits the device
        let narrow = try given(CGSize(width: (base.width / 2).rounded(), height: base.height))
        XCTAssertEqual(narrow.width + rail, window.frame.width, accuracy: 1.5)
        // far wider, a little lower: now the height is
        let low = try given(CGSize(width: base.width * 2, height: base.height - 60))
        XCTAssertEqual(low.height, base.height - 60, accuracy: 1.5)
        // and back
        let back = try given(base.size)
        XCTAssertEqual(back.width, before.width, accuracy: 1.5)
        XCTAssertFalse(window.isVisible)
    }
}
