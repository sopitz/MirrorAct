// SPDX-License-Identifier: GPL-3.0-or-later
import AppKit
import CoreVideo
import XCTest
@testable import MirrorAct

/// The mirror window opens at the size and in the place where the user left the window of the
/// same device. What is kept is what the user did to the window, nothing the app or the system
/// did. Nothing here shows a window: the windows are placed as `present()` places them, but
/// never ordered front.
@MainActor
final class MirrorWindowPlacementTests: XCTestCase {
    private var settings: AppSettings { .shared }
    private var showedFrame = true
    private let rail = MirrorWindowController.railGap + MirrorToolRail.width
    /// how wide an iPad lying is at zoom 1, with its frame: 1180 points of screen and the bezels
    private let iPadWidth: CGFloat = 1180 + 2 * 0.045 * 820

    override func setUp() async throws {
        showedFrame = settings.showFrame
        settings.showFrame = true
        // the rail is as high as without Text and Translate: a lying device is as high as its
        // rail, or nearly
        setExperimentalFeatures(false)
    }

    override func tearDown() async throws {
        settings.showFrame = showedFrame
    }

    /// lets the window's sinks run (they hop to the main queue once)
    private func turn(_ seconds: TimeInterval = 0.2) {
        RunLoop.current.run(until: Date().addingTimeInterval(seconds))
    }

    /// a device of its own for every test, so that no test finds the place another one left
    private func deviceID() -> String { "placement-\(UUID().uuidString)" }

    /// an iPad by cable, as the app opens it: no frame yet, so it has a placeholder's shape
    private func makeIPad(_ id: String) -> MirrorSession {
        MirrorSession(id: id, kind: .cable, deviceName: "iPad", modelIdentifier: nil, muted: true)
    }

    private func push(_ session: MirrorSession, landscape: Bool = true) throws {
        session.sink.push(try TestFrames.blank(width: landscape ? 2360 : 1640, height: landscape ? 1640 : 2360,
                                               format: kCVPixelFormatType_32BGRA))
        turn()
    }

    private var mainDisplay: NSScreen {
        get throws { try XCTUnwrap(NSScreen.screens.first) }
    }

    /// a place on the main display with room for a small window below and to the right
    private var spot: CGPoint {
        get throws {
            let visible = try mainDisplay.visibleFrame
            return CGPoint(x: visible.minX + 120, y: visible.maxY - 80)
        }
    }

    /// where a window of this size is when it is centered on its display
    private func centered(_ size: CGSize) -> NSRect {
        let probe = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: .borderless,
                             backing: .buffered, defer: true)
        probe.center()
        return probe.frame
    }

    /// what the app does when another device connects to the wireless window (`AppModel`): the
    /// session is that device's from now on, and waits for its first frame
    private func takeOver(_ controller: MirrorWindowController, by key: String) {
        let session = controller.session
        session.placementKey = key
        session.state = .connecting
        session.sink.clear()
        controller.placeIfNeeded()
    }

    private func makeWirelessSession(_ key: String) -> MirrorSession {
        let session = MirrorSession(id: deviceID(), kind: .wireless, deviceName: "iPad", modelIdentifier: nil,
                                    muted: true)
        session.placementKey = key
        return session
    }

    /// what the user does: another size, another place
    private func leave(_ controller: MirrorWindowController, at point: CGPoint, zoom: CGFloat) throws -> NSRect {
        let window = try XCTUnwrap(controller.window)
        controller.setZoom(zoom)
        window.setFrameTopLeftPoint(point)
        turn()
        return window.frame
    }

    // MARK: Opening

    /// A window nobody ever moved or resized is fitted to the display and centered, once more
    /// when the first frame shows the device's real shape, and nothing is kept for it
    func testAWindowNobodyTouchedIsFittedAndCenteredEveryTime() throws {
        let session = makeIPad(deviceID())
        let controller = MirrorWindowController(session: session)
        defer { controller.close() }
        let window = try XCTUnwrap(controller.window)
        controller.placeIfNeeded()
        let placeholder = window.frame
        try push(session)

        // an iPad lying is far wider than the placeholder: placed anew, not just grown to the right
        XCTAssertGreaterThan(window.frame.width, placeholder.width + 100)
        let visible = try XCTUnwrap(window.screen ?? NSScreen.main).visibleFrame
        XCTAssertLessThanOrEqual(window.frame.width, visible.width * 0.92 + 1)
        XCTAssertLessThanOrEqual(window.frame.height, visible.height * 0.92 + 1)
        let centered = NSWindow(contentRect: NSRect(origin: .zero, size: window.frame.size), styleMask: .borderless,
                                backing: .buffered, defer: true)
        centered.center()
        XCTAssertEqual(window.frame, centered.frame)

        controller.savePlacement()
        turn(0.7)
        XCTAssertNil(settings.windowPlacement(for: session.placementKey))
        XCTAssertFalse(window.isVisible)
    }

    /// A click on the device's outline, to bring the window to the front for one, changes
    /// nothing. The window is not one the user resized: it is still fitted when the first frame
    /// comes, and nothing is kept for it.
    func testAClickOnTheOutlineKeepsNothing() throws {
        let session = makeIPad(deviceID())
        let controller = MirrorWindowController(session: session)
        defer { controller.close() }
        let window = try XCTUnwrap(controller.window)
        controller.placeIfNeeded()
        let placeholder = window.frame
        controller.resizeDrag(.began, .right, .zero)
        controller.resizeDrag(.ended, .right, .zero)
        XCTAssertEqual(window.frame, placeholder)

        try push(session)
        XCTAssertGreaterThan(window.frame.width, placeholder.width + 100)
        XCTAssertEqual(window.frame, centered(window.frame.size), "fitted and centered for the device's shape")
        let fitted = window.frame
        controller.resizeDrag(.began, .bottomRight, .zero)
        controller.resizeDrag(.changed, .bottomRight, .zero)
        controller.resizeDrag(.ended, .bottomRight, .zero)
        XCTAssertEqual(window.frame, fitted)
        turn(0.7)
        controller.savePlacement()
        XCTAssertNil(settings.windowPlacement(for: session.placementKey))
        XCTAssertFalse(window.isVisible)
    }

    /// The window opens where the user left it, at the size they gave it. Before the first frame
    /// it stands there with the placeholder's shape; with the frame it is exactly as it was.
    func testTheWindowOpensWhereItWasLeft() throws {
        let id = deviceID()
        let first = MirrorWindowController(session: makeIPad(id))
        first.placeIfNeeded()
        try push(first.session)
        let left = try leave(first, at: try spot, zoom: 0.4)
        let screen = try XCTUnwrap(first.window?.screen ?? NSScreen.main)
        first.close()

        let saved = try XCTUnwrap(settings.windowPlacement(for: id))
        XCTAssertEqual(saved.zoom, 0.4, accuracy: 0.0001)
        XCTAssertEqual(saved.frame, left)
        XCTAssertEqual(saved.display, screen.frame)

        let second = MirrorWindowController(session: makeIPad(id))
        defer { second.close() }
        let window = try XCTUnwrap(second.window)
        second.placeIfNeeded()
        XCTAssertEqual(window.frame.minX, left.minX, accuracy: 0.5)
        XCTAssertEqual(window.frame.maxY, left.maxY, accuracy: 0.5)
        XCTAssertNotEqual(window.frame.size, left.size, "still the placeholder")
        try push(second.session)
        XCTAssertEqual(window.frame, left)
        XCTAssertFalse(window.isVisible)
    }

    /// A window left with a part of it outside the display opens there again. Until the first
    /// frame it has the shape of a placeholder; that is not what is kept, however long the frame
    /// takes (a locked device), and also not when the window is closed before it came.
    func testThePlaceIsNotLostWhileTheDeviceIsStillConnecting() throws {
        let id = deviceID()
        let visible = try mainDisplay.visibleFrame
        let first = MirrorWindowController(session: makeIPad(id))
        first.placeIfNeeded()
        try push(first.session)
        // a third of the window hangs over the right edge of the display
        let left = try leave(first, at: CGPoint(x: visible.maxX - 380, y: visible.maxY - 80), zoom: 0.4)
        XCTAssertGreaterThan(left.maxX - rail, visible.maxX, "the device itself reaches over the edge")
        first.close()
        let saved = try XCTUnwrap(settings.windowPlacement(for: id))
        XCTAssertEqual(saved.frame, left)

        // connecting, and closed again before a frame came
        let second = MirrorWindowController(session: makeIPad(id))
        second.placeIfNeeded()
        turn(0.8)
        XCTAssertEqual(settings.windowPlacement(for: id), saved)
        second.close()
        XCTAssertEqual(settings.windowPlacement(for: id), saved)

        // the next time the frame comes, late
        let third = MirrorWindowController(session: makeIPad(id))
        defer { third.close() }
        let window = try XCTUnwrap(third.window)
        third.placeIfNeeded()
        turn(0.8)
        XCTAssertEqual(settings.windowPlacement(for: id), saved)
        try push(third.session)
        XCTAssertEqual(window.frame, left)
        turn(0.8)
        XCTAssertEqual(settings.windowPlacement(for: id), saved)
        XCTAssertFalse(window.isVisible)
    }

    /// A window opened when the device's shape is already known is placed for that shape at once,
    /// and a turn of the device afterwards keeps the window's corner like any other turn
    func testAWindowOpenedWithAKnownShapeIsPlacedOnce() throws {
        let session = makeIPad(deviceID())
        let controller = MirrorWindowController(session: session)
        defer { controller.close() }
        let window = try XCTUnwrap(controller.window)
        try push(session)
        controller.placeIfNeeded()
        let lying = window.frame
        let visible = try XCTUnwrap(window.screen ?? NSScreen.main).visibleFrame
        XCTAssertLessThanOrEqual(lying.width, visible.width * 0.92 + 1)
        XCTAssertGreaterThan(lying.width, lying.height)

        try push(session, landscape: false)
        XCTAssertEqual(window.frame.minX, lying.minX)
        XCTAssertEqual(window.frame.maxY, lying.maxY)
        XCTAssertGreaterThan(window.frame.height, window.frame.width - rail)
        XCTAssertFalse(window.isVisible)
    }

    /// Moving the window alone is enough for it to be kept
    func testAMovedWindowIsRemembered() throws {
        let session = makeIPad(deviceID())
        let controller = MirrorWindowController(session: session)
        defer { controller.close() }
        let window = try XCTUnwrap(controller.window)
        controller.placeIfNeeded()
        try push(session)
        let size = window.frame.size

        window.setFrameTopLeftPoint(try spot)
        turn()
        controller.savePlacement()
        let saved = try XCTUnwrap(settings.windowPlacement(for: session.placementKey))
        XCTAssertEqual(saved.topLeft, try spot)
        XCTAssertEqual(saved.size, size)
        XCTAssertFalse(window.isVisible)
    }

    /// What the user does to the window before the first frame counts: the frame does not put
    /// the window back in the middle of the display
    func testAWindowMovedBeforeTheFirstFrameStaysWhereItWasPut() throws {
        let session = makeIPad(deviceID())
        let controller = MirrorWindowController(session: session)
        defer { controller.close() }
        let window = try XCTUnwrap(controller.window)
        controller.placeIfNeeded()
        _ = try leave(controller, at: try spot, zoom: 0.3)
        try push(session)
        XCTAssertEqual(window.frame.minX, try spot.x, accuracy: 0.5)
        XCTAssertEqual(window.frame.maxY, try spot.y, accuracy: 0.5)
        // an iPad lying at 0.3 of its size, not fitted to the display
        XCTAssertEqual(window.frame.width - rail, iPadWidth * 0.3, accuracy: 2)
        XCTAssertFalse(window.isVisible)
    }

    /// The device is turned while it is mirrored: the window keeps its corner and its zoom, and
    /// that is what is kept for the next time
    func testTurningTheDeviceKeepsTheCornerAndTheZoom() throws {
        let session = makeIPad(deviceID())
        let controller = MirrorWindowController(session: session)
        defer { controller.close() }
        let window = try XCTUnwrap(controller.window)
        controller.placeIfNeeded()
        try push(session)
        let lying = try leave(controller, at: try spot, zoom: 0.4)

        try push(session, landscape: false)
        XCTAssertEqual(window.frame.minX, lying.minX)
        XCTAssertEqual(window.frame.maxY, lying.maxY)
        XCTAssertGreaterThan(window.frame.height, lying.height + 50)
        controller.savePlacement()
        let saved = try XCTUnwrap(settings.windowPlacement(for: session.placementKey))
        XCTAssertEqual(saved.zoom, 0.4, accuracy: 0.0001)
        XCTAssertEqual(saved.frame, window.frame)
        XCTAssertFalse(window.isVisible)
    }

    /// The display the window was on is gone: the window comes to a display that is there,
    /// whole, instead of opening out of sight
    func testAWindowLeftOnADisplayThatIsGoneOpensInView() throws {
        let id = deviceID()
        let gone = CGRect(x: 90_000, y: 90_000, width: 1920, height: 1080)
        settings.rememberWindowPlacement(WindowPlacement(zoom: 0.4, topLeft: CGPoint(x: 90_300, y: 90_800),
                                                         size: CGSize(width: 580, height: 360), display: gone),
                                         for: id)
        let session = makeIPad(id)
        let controller = MirrorWindowController(session: session)
        defer { controller.close() }
        let window = try XCTUnwrap(controller.window)
        controller.placeIfNeeded()
        let visible = try mainDisplay.visibleFrame
        XCTAssertTrue(visible.contains(window.frame), "placeholder \(window.frame) in \(visible)")
        try push(session)
        XCTAssertTrue(visible.contains(window.frame), "\(window.frame) in \(visible)")
        // at the size it was left at
        XCTAssertEqual(window.frame.width - rail, iPadWidth * 0.4, accuracy: 2)

        // Where it was left is still what is kept: the window opens there again when that
        // display is back. Only the user gives it another place.
        turn(0.7)
        controller.savePlacement()
        XCTAssertEqual(settings.windowPlacement(for: id)?.display, gone)
        XCTAssertEqual(settings.windowPlacement(for: id)?.topLeft, CGPoint(x: 90_300, y: 90_800))
        let moved = try leave(controller, at: try spot, zoom: 0.4)
        controller.savePlacement()
        XCTAssertEqual(settings.windowPlacement(for: id)?.frame, moved)
        XCTAssertEqual(settings.windowPlacement(for: id)?.display, try mainDisplay.frame)
        XCTAssertFalse(window.isVisible)
    }

    /// A window that came to lie outside every display is not kept as one that lies on a display:
    /// the next time it opens in view, with its first frame too, instead of out of sight for good.
    func testAWindowLeftOutsideEveryDisplayOpensInView() throws {
        let id = deviceID()
        let before = MirrorWindowController(session: makeIPad(id))
        before.placeIfNeeded()
        try push(before.session)
        let lost = try leave(before, at: CGPoint(x: 90_300, y: 90_800), zoom: 0.4)
        XCTAssertEqual(lost.minX, 90_300)
        before.close()
        XCTAssertEqual(settings.windowPlacement(for: id)?.frame, lost)

        let session = makeIPad(id)
        let controller = MirrorWindowController(session: session)
        defer { controller.close() }
        let window = try XCTUnwrap(controller.window)
        controller.placeIfNeeded()
        let visible = try mainDisplay.visibleFrame
        XCTAssertTrue(visible.contains(window.frame), "placeholder \(window.frame) in \(visible)")
        try push(session)
        XCTAssertTrue(visible.contains(window.frame), "\(window.frame) in \(visible)")
        // at the size it was left at
        XCTAssertEqual(window.frame.width - rail, iPadWidth * 0.4, accuracy: 2)
        XCTAssertFalse(window.isVisible)
    }

    /// When a display comes or goes, the system moves the windows that were on it. That is not
    /// where the user left the window: what was kept stays as it is, whether the app hears of
    /// the displays before the window is moved or just after.
    func testAWindowTheSystemMovedWithTheDisplaysKeepsItsPlace() throws {
        let session = makeIPad(deviceID())
        let controller = MirrorWindowController(session: session)
        defer { controller.close() }
        controller.displayChangeSpan = 0.3
        let window = try XCTUnwrap(controller.window)
        controller.placeIfNeeded()
        try push(session)
        let left = try leave(controller, at: try spot, zoom: 0.4)
        controller.savePlacement()
        let saved = try XCTUnwrap(settings.windowPlacement(for: session.placementKey))
        XCTAssertEqual(saved.frame, left)
        let real = controller.displayFrames()
        let second = CGRect(x: 90_000, y: 0, width: 1920, height: 1080)
        /// the app hears that the displays changed: a second one is there, or gone again
        func displaysChange(second there: Bool) {
            controller.displayFrames = { there ? real + [second] : real }
            NotificationCenter.default.post(name: NSApplication.didChangeScreenParametersNotification, object: NSApp)
        }

        // the displays change, then the window is moved
        displaysChange(second: true)
        window.setFrameTopLeftPoint(CGPoint(x: left.minX + 300, y: left.maxY - 150))
        turn(0.7)
        controller.savePlacement()
        XCTAssertEqual(settings.windowPlacement(for: session.placementKey), saved)

        // the window is moved, then the app hears that the displays changed
        window.setFrameTopLeftPoint(CGPoint(x: left.minX + 200, y: left.maxY - 100))
        displaysChange(second: false)
        turn(0.7)
        controller.savePlacement()
        XCTAssertEqual(settings.windowPlacement(for: session.placementKey), saved)

        // a turn of the device where the system put the window does not replace the place either
        try push(session, landscape: false)
        turn(0.7)
        controller.savePlacement()
        XCTAssertEqual(settings.windowPlacement(for: session.placementKey), saved)

        // The same notification comes when only the Dock or the menu bar changed. No window is
        // moved for that: what the user does right then is theirs.
        displaysChange(second: false)
        let own = try leave(controller, at: CGPoint(x: left.minX + 40, y: left.maxY - 30), zoom: 0.4)
        turn(0.7)
        XCTAssertEqual(settings.windowPlacement(for: session.placementKey)?.frame, own)
        XCTAssertFalse(window.isVisible)
    }

    /// The system may move a window for the displays while its device has still to send its
    /// first frame. The window is put where the device's own was left all the same, whether the
    /// app hears of the displays before the window is moved or just after, in one step or in
    /// two, and also when the first frame comes in between.
    func testAWindowTheSystemMovedBeforeItsFirstFrameIsPutInItsPlaceAllTheSame() throws {
        let id = deviceID()
        let before = MirrorWindowController(session: makeIPad(id))
        before.placeIfNeeded()
        try push(before.session)
        let left = try leave(before, at: try spot, zoom: 0.4)
        before.close()
        let saved = try XCTUnwrap(settings.windowPlacement(for: id))
        XCTAssertEqual(saved.frame, left)

        let orders = ["the displays, then the move", "the move, then the displays",
                      "the move in two steps, then the displays", "the move, the first frame, then the displays"]
        for order in orders {
            let session = makeIPad(id)
            let controller = MirrorWindowController(session: session)
            defer { controller.close() }
            controller.displayChangeSpan = 0.3
            let window = try XCTUnwrap(controller.window)
            controller.placeIfNeeded()
            let real = controller.displayFrames()
            controller.displayFrames = { real + [CGRect(x: 90_000, y: 0, width: 1920, height: 1080)] }
            /// the app hears that the displays changed
            func displaysChange() {
                NotificationCenter.default.post(name: NSApplication.didChangeScreenParametersNotification, object: NSApp)
            }
            let moved = CGPoint(x: left.minX + 300, y: left.maxY - 150)
            if order == orders[0] { displaysChange() }
            if order == orders[2] { window.setFrameTopLeftPoint(CGPoint(x: moved.x - 40, y: moved.y + 20)) }
            window.setFrameTopLeftPoint(moved)
            XCTAssertEqual(CGPoint(x: window.frame.minX, y: window.frame.maxY), moved, order)
            if order == orders[1] || order == orders[2] { displaysChange() }
            if order != orders[3] {
                turn(0.7)
                XCTAssertEqual(settings.windowPlacement(for: id), saved, order)
            }

            if order == orders[3] {
                // The frame finds a window the user moved, as far as the app knows. No longer a
                // wait than the frame takes: the app hears of the displays before the move is kept.
                session.sink.push(try TestFrames.blank(width: 2360, height: 1640, format: kCVPixelFormatType_32BGRA))
                let limit = Date().addingTimeInterval(2)
                while session.state != .live, Date() < limit { turn(0.01) }
                turn(0.01)
                XCTAssertEqual(CGPoint(x: window.frame.minX, y: window.frame.maxY), moved, order)
                XCTAssertEqual(window.frame.size, left.size, order)
                displaysChange()
            } else {
                try push(session)
            }
            XCTAssertEqual(window.frame, left, order)
            turn(0.7)
            XCTAssertEqual(settings.windowPlacement(for: id), saved, order)
            XCTAssertFalse(window.isVisible)
        }
    }

    /// What the window is left as when it closes is what is kept. A layout after that, as the
    /// session winds down, changes nothing.
    func testWhatFollowsTheClosingIsNotKept() throws {
        let session = makeIPad(deviceID())
        let controller = MirrorWindowController(session: session)
        controller.placeIfNeeded()
        try push(session)
        let left = try leave(controller, at: try spot, zoom: 0.4)
        controller.close()
        XCTAssertEqual(settings.windowPlacement(for: session.placementKey)?.frame, left)
        try push(session, landscape: false)
        turn(0.7)
        XCTAssertEqual(settings.windowPlacement(for: session.placementKey)?.frame, left)
    }

    /// One window serves every device that connects wirelessly. Each device finds the window
    /// where its own was left, and what is changed while it is mirrored is kept for it alone.
    func testEachWirelessDeviceHasItsOwnPlace() throws {
        let iPad = "airplay:\(deviceID())", iPhone = "airplay:\(deviceID())"
        let session = MirrorSession(id: deviceID(), kind: .wireless, deviceName: "iPad", modelIdentifier: nil,
                                    muted: true)
        XCTAssertEqual(session.placementKey, session.id)
        session.placementKey = iPad
        let controller = MirrorWindowController(session: session)
        defer { controller.close() }
        let window = try XCTUnwrap(controller.window)
        controller.placeIfNeeded()
        try push(session)
        let visible = try mainDisplay.visibleFrame
        let forIPad = try leave(controller, at: CGPoint(x: visible.minX + 60, y: visible.maxY - 40), zoom: 0.4)

        // the iPhone connects for the first time: the window stays where it is, also when the
        // iPhone's first frame gives it another shape, and nothing is kept for the iPhone
        takeOver(controller, by: iPhone)
        XCTAssertEqual(window.frame, forIPad)
        XCTAssertEqual(settings.windowPlacement(for: iPad)?.frame, forIPad)
        try push(session, landscape: false)
        XCTAssertEqual(window.frame.minX, forIPad.minX)
        XCTAssertEqual(window.frame.maxY, forIPad.maxY)
        XCTAssertNotEqual(window.frame.size, forIPad.size)
        turn(0.7)
        controller.savePlacement()
        XCTAssertNil(settings.windowPlacement(for: iPhone))
        XCTAssertEqual(settings.windowPlacement(for: iPad)?.frame, forIPad)
        try push(session)
        let forIPhone = try leave(controller, at: CGPoint(x: visible.minX + 200, y: visible.maxY - 120), zoom: 0.3)
        XCTAssertNotEqual(forIPhone, forIPad)

        // the iPad again: back to its own place and size, before its first frame and with it
        takeOver(controller, by: iPad)
        XCTAssertEqual(window.frame, forIPad)
        XCTAssertEqual(settings.windowPlacement(for: iPhone)?.frame, forIPhone)
        XCTAssertEqual(settings.windowPlacement(for: iPad)?.frame, forIPad)
        try push(session)
        XCTAssertEqual(window.frame, forIPad)

        // and the iPhone again
        takeOver(controller, by: iPhone)
        XCTAssertEqual(window.frame, forIPhone)
        try push(session)
        XCTAssertEqual(window.frame, forIPhone)
        XCTAssertFalse(window.isVisible)
    }

    /// The next device in the wireless window may have the shape of the one before it. Its first
    /// frame then changes no frame size, and the window is in its place from that frame on all
    /// the same: a turn of the device keeps the window's corner, as it does for every window,
    /// and what becomes of the window is kept.
    func testADeviceWithTheShapeOfTheOneBeforeItIsInItsPlaceWithItsFirstFrame() throws {
        let one = "airplay:\(deviceID())", other = "airplay:\(deviceID())"
        let session = makeWirelessSession(one)
        let controller = MirrorWindowController(session: session)
        defer { controller.close() }
        let window = try XCTUnwrap(controller.window)
        controller.placeIfNeeded()
        try push(session)
        let visible = try mainDisplay.visibleFrame
        // Low on the display: lying the device is in view, standing it reaches below the display.
        // At this zoom the lying device is higher than the rail, whatever the rail shows.
        let forOne = try leave(controller, at: CGPoint(x: visible.minX + 60, y: visible.minY + 480), zoom: 0.5)
        XCTAssertGreaterThanOrEqual(forOne.minY, visible.minY)

        takeOver(controller, by: other)
        try push(session)
        _ = try leave(controller, at: try spot, zoom: 0.3)

        takeOver(controller, by: one)
        XCTAssertEqual(window.frame, forOne)
        try push(session)
        XCTAssertEqual(window.frame, forOne)

        try push(session, landscape: false)
        XCTAssertEqual(window.frame.minX, forOne.minX)
        XCTAssertEqual(window.frame.maxY, forOne.maxY)
        XCTAssertLessThan(window.frame.minY, visible.minY, "nobody brought it into view")
        turn(0.7)
        XCTAssertEqual(settings.windowPlacement(for: one)?.frame, window.frame)
        XCTAssertFalse(window.isVisible)
    }

    /// The next device may also have another shape than the one before it, which the window
    /// still has until the device's first frame. The window is put where the device's own was
    /// left with that frame, exactly, and not where a window of the other shape had to go.
    func testADeviceWithAnotherShapeIsInItsPlaceWithItsFirstFrame() throws {
        let lying = "airplay:\(deviceID())", standing = "airplay:\(deviceID())"
        let session = makeWirelessSession(lying)
        let controller = MirrorWindowController(session: session)
        defer { controller.close() }
        let window = try XCTUnwrap(controller.window)
        controller.placeIfNeeded()
        try push(session)
        let visible = try mainDisplay.visibleFrame
        // Low on the display: lying the device is in view, standing it reaches below the display.
        // At this zoom the lying device is higher than the rail, whatever the rail shows.
        let left = try leave(controller, at: CGPoint(x: visible.minX + 60, y: visible.minY + 480), zoom: 0.5)
        XCTAssertGreaterThanOrEqual(left.minY, visible.minY)

        takeOver(controller, by: standing)
        try push(session, landscape: false)
        _ = try leave(controller, at: try spot, zoom: 0.3)

        // the first device again: standing as the one before it, the window is brought into view
        takeOver(controller, by: lying)
        XCTAssertEqual(window.frame.minX, left.minX)
        XCTAssertEqual(window.frame.minY, visible.minY, accuracy: 0.5)
        XCTAssertNotEqual(window.frame, left)
        // nothing of that is kept
        turn(0.7)
        controller.savePlacement()
        XCTAssertEqual(settings.windowPlacement(for: lying)?.frame, left)

        // and with its first frame it is where it was left
        try push(session)
        XCTAssertEqual(window.frame, left)
        turn(0.7)
        XCTAssertEqual(settings.windowPlacement(for: lying)?.frame, left)
        XCTAssertFalse(window.isVisible)
    }

    /// The last frame size of the device before may reach the window after the next device took
    /// it over. That is not the next device's first frame: the window goes on waiting for it,
    /// and nothing is kept of what it looks like until then.
    func testALateFrameSizeOfTheDeviceBeforeDoesNotSettleTheWindow() throws {
        let lying = "airplay:\(deviceID())", standing = "airplay:\(deviceID())"
        let session = makeWirelessSession(lying)
        let controller = MirrorWindowController(session: session)
        defer { controller.close() }
        let window = try XCTUnwrap(controller.window)
        controller.placeIfNeeded()
        try push(session)
        let visible = try mainDisplay.visibleFrame
        let left = try leave(controller, at: CGPoint(x: visible.minX + 60, y: visible.minY + 480), zoom: 0.5)

        takeOver(controller, by: standing)
        try push(session, landscape: false)
        _ = try leave(controller, at: try spot, zoom: 0.3)

        // the standing device sends one more frame, of another size, just as it loses the window
        session.sink.push(try TestFrames.blank(width: 1620, height: 2160, format: kCVPixelFormatType_32BGRA))
        takeOver(controller, by: lying)
        turn()
        XCTAssertNotEqual(session.state, .live)
        XCTAssertNotEqual(window.frame, left)
        turn(0.7)
        controller.savePlacement()
        XCTAssertEqual(settings.windowPlacement(for: lying)?.frame, left)

        try push(session)
        XCTAssertEqual(window.frame, left)
        turn(0.7)
        XCTAssertEqual(settings.windowPlacement(for: lying)?.frame, left)
        XCTAssertFalse(window.isVisible)
    }

    /// A window that was still to be fitted to its device, for want of a place and of a first
    /// frame, is fitted to the device that takes it over instead, if that has no place either.
    func testADeviceTakingOverAWindowStillToBeFittedIsFittedToIt() throws {
        let session = makeWirelessSession("airplay:\(deviceID())")
        let controller = MirrorWindowController(session: session)
        defer { controller.close() }
        let window = try XCTUnwrap(controller.window)
        controller.placeIfNeeded()
        let placeholder = window.frame

        takeOver(controller, by: "airplay:\(deviceID())")
        XCTAssertEqual(window.frame, placeholder)
        try push(session)
        XCTAssertGreaterThan(window.frame.width, placeholder.width + 100)
        XCTAssertEqual(window.frame, centered(window.frame.size))
        turn(0.7)
        controller.savePlacement()
        XCTAssertNil(settings.windowPlacement(for: session.placementKey))
        XCTAssertFalse(window.isVisible)
    }

    /// A device without a place of its own stays where the window is, also when it takes the
    /// window over from a device that was still waiting for its first frame.
    func testADeviceWithoutAPlaceStaysWhereTheWindowIs() throws {
        let known = "airplay:\(deviceID())", new = "airplay:\(deviceID())"
        let before = MirrorWindowController(session: makeWirelessSession(known))
        before.placeIfNeeded()
        try push(before.session)
        _ = try leave(before, at: try spot, zoom: 0.4)
        before.close()
        let saved = try XCTUnwrap(settings.windowPlacement(for: known))

        let session = makeWirelessSession(known)
        let controller = MirrorWindowController(session: session)
        defer { controller.close() }
        let window = try XCTUnwrap(controller.window)
        controller.placeIfNeeded()
        let waiting = window.frame
        XCTAssertEqual(CGPoint(x: waiting.minX, y: waiting.maxY), saved.topLeft)

        takeOver(controller, by: new)
        try push(session)
        XCTAssertEqual(CGPoint(x: window.frame.minX, y: window.frame.maxY), saved.topLeft)
        XCTAssertNotEqual(window.frame.size, waiting.size, "the shape of the new device")
        turn(0.7)
        controller.savePlacement()
        XCTAssertNil(settings.windowPlacement(for: new))
        XCTAssertEqual(settings.windowPlacement(for: known), saved)
        XCTAssertFalse(window.isVisible)
    }
}
