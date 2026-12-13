// SPDX-License-Identifier: GPL-3.0-or-later
import AppKit
import CoreVideo
import XCTest
@testable import MirrorAct

/// Presenting (⌃⌘F) must be possible to end without a keyboard shortcut (issue #14)
@MainActor
final class PresentationTests: XCTestCase {
    private var controller: MirrorWindowController!

    override func setUp() async throws {
        let session = MirrorSession(id: "test", kind: .cable, deviceName: "iPhone",
                                    modelIdentifier: "iPhone14,2", muted: true)
        controller = MirrorWindowController(session: session)
        controller.present()
    }

    override func tearDown() async throws {
        if controller.isPresenting { controller.togglePresentation() }
        controller.close()
        controller = nil
        PresentationWindow.controlsHideDelay = 3
    }

    func testExitButtonIsShownWhenPresentationStarts() throws {
        controller.togglePresentation()
        let window = try XCTUnwrap(controller.presentation)
        XCTAssertTrue(isShown(window.exitButton, in: window))
    }

    func testExitButtonEndsPresentation() throws {
        controller.togglePresentation()
        let window = try XCTUnwrap(controller.presentation)
        window.exitButton.performClick(nil)
        XCTAssertFalse(controller.isPresenting)
        XCTAssertFalse(window.isVisible)
        XCTAssertEqual(controller.window?.isVisible, true)
    }

    func testMenuBarStaysReachableWhilePresenting() {
        controller.togglePresentation()
        XCTAssertTrue(NSApp.presentationOptions.contains(.autoHideMenuBar))
        XCTAssertFalse(NSApp.presentationOptions.contains(.hideMenuBar))
        controller.togglePresentation()
        XCTAssertEqual(NSApp.presentationOptions, [])
    }

    func testEscEndsPresentation() throws {
        controller.togglePresentation()
        try XCTUnwrap(controller.presentation).cancelOperation(nil)
        XCTAssertFalse(controller.isPresenting)
    }

    func testContextMenuOffersToExit() throws {
        controller.togglePresentation()
        let menu = controller.contextMenu()
        let item = try XCTUnwrap(menu.items.first { $0.title == String(localized: "Exit Presentation") })
        menu.performActionForItem(at: menu.index(of: item))
        XCTAssertFalse(controller.isPresenting)
    }

    func testExitButtonHidesWhenIdleAndReturnsWhenMouseMoves() throws {
        PresentationWindow.controlsHideDelay = 0.2
        controller.togglePresentation()
        let window = try XCTUnwrap(controller.presentation)
        RunLoop.current.run(until: Date().addingTimeInterval(1))
        XCTAssertFalse(isShown(window.exitButton, in: window))

        let event = try XCTUnwrap(NSEvent.mouseEvent(with: .mouseMoved, location: NSPoint(x: 200, y: 200),
                                                     modifierFlags: [], timestamp: 0,
                                                     windowNumber: window.windowNumber, context: nil,
                                                     eventNumber: 0, clickCount: 0, pressure: 0))
        window.content.mouseMoved(with: event)
        XCTAssertTrue(isShown(window.exitButton, in: window))
    }

    /// several mirror windows: menu and keyboard shortcuts target the presenting one
    func testCommandsTargetThePresentingMirror() {
        let other = MirrorWindowController(session: MirrorSession(id: "other", kind: .cable, deviceName: "iPad",
                                                                  modelIdentifier: "iPad13,16", muted: true))
        defer { other.close() }
        other.present()
        controller.togglePresentation()
        XCTAssertTrue(AppModel.keyMirror(among: [other, controller]) === controller)
    }

    /// Another device takes over the wireless window while it presents. The presentation goes
    /// on, with the window hidden behind it. The window cannot be put where that device's
    /// window was left until the presentation ends: then it is.
    func testAPlaceChosenWhilePresentingIsTakenAfterwards() throws {
        let settings = AppSettings.shared
        let first = "airplay:presentation-\(UUID().uuidString)", second = "airplay:presentation-\(UUID().uuidString)"
        let session = MirrorSession(id: "presentation-\(UUID().uuidString)", kind: .wireless, deviceName: "iPad",
                                    modelIdentifier: "iPad13,16", muted: true)
        session.placementKey = first
        let other = MirrorWindowController(session: session)
        defer {
            if other.isPresenting { other.togglePresentation() }
            other.close()
        }
        other.present()
        let window = try XCTUnwrap(other.window)
        let visible = try XCTUnwrap(window.screen ?? NSScreen.main).visibleFrame

        // where the second device's window was left: smaller, near the top left of the display
        other.setZoom(0.3)
        let corner = CGPoint(x: visible.minX + 80, y: visible.maxY - 60)
        window.setFrameTopLeftPoint(corner)
        let left = window.frame
        settings.rememberWindowPlacement(
            WindowPlacement(zoom: 0.3, topLeft: corner, size: left.size,
                            display: try XCTUnwrap(window.screen ?? NSScreen.main).frame),
            for: second)
        // and the first device's window is somewhere else, at another size
        other.setZoom(0.4)
        window.setFrameTopLeftPoint(CGPoint(x: visible.minX + 300, y: visible.maxY - 200))
        XCTAssertNotEqual(window.frame, left)

        other.togglePresentation()
        XCTAssertTrue(other.isPresenting)
        // the second device connects, as the app hands it the window
        session.placementKey = second
        session.state = .connecting
        session.sink.clear()
        other.present()
        XCTAssertTrue(other.isPresenting)
        XCTAssertFalse(window.isVisible)
        XCTAssertEqual(other.presentation?.isVisible, true)
        // a size command there shows nothing, and does not give that place up
        other.zoomIn()
        other.togglePresentation()
        XCTAssertFalse(other.isPresenting)
        XCTAssertEqual(other.window?.frame, left)
    }

    /// The presentation may end before the device that took the window over has sent a frame.
    /// The window still has the shape of the device before it then: it is put in the new
    /// device's place with that shape, and once more when the frame shows the device's own.
    func testAPlaceChosenWhilePresentingWaitsForTheDevicesFirstFrame() throws {
        let settings = AppSettings.shared
        // the device has its frame and the rail is as high as without Text and Translate, which
        // the places below are chosen for
        let showedFrame = settings.showFrame
        settings.showFrame = true
        addTeardownBlock { @MainActor in AppSettings.shared.showFrame = showedFrame }
        setExperimentalFeatures(false)
        let first = "airplay:presentation-\(UUID().uuidString)", second = "airplay:presentation-\(UUID().uuidString)"
        let session = MirrorSession(id: "presentation-\(UUID().uuidString)", kind: .wireless, deviceName: "iPad",
                                    modelIdentifier: nil, muted: true)
        session.placementKey = first
        let other = MirrorWindowController(session: session)
        defer {
            if other.isPresenting { other.togglePresentation() }
            other.close()
        }
        /// a frame of an iPad, lying or standing
        func push(lying: Bool) throws {
            session.sink.push(try TestFrames.blank(width: lying ? 2360 : 1640, height: lying ? 1640 : 2360,
                                                   format: kCVPixelFormatType_32BGRA))
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        }
        other.present()
        let window = try XCTUnwrap(other.window)
        let screen = try XCTUnwrap(window.screen ?? NSScreen.main)
        let visible = screen.visibleFrame

        // Where the second device's window was left: lying, low on the display, where a standing
        // device of that size reaches below it. At this zoom the lying device is higher than
        // the rail, whatever the rail shows.
        try push(lying: true)
        other.setZoom(0.5)
        let corner = CGPoint(x: visible.minX + 80, y: visible.minY + 480)
        window.setFrameTopLeftPoint(corner)
        let left = window.frame
        XCTAssertGreaterThanOrEqual(left.minY, visible.minY)
        settings.rememberWindowPlacement(
            WindowPlacement(zoom: 0.5, topLeft: corner, size: left.size, display: screen.frame), for: second)
        // the first device stands, somewhere else
        try push(lying: false)
        other.setZoom(0.3)
        window.setFrameTopLeftPoint(CGPoint(x: visible.minX + 300, y: visible.maxY - 100))

        other.togglePresentation()
        XCTAssertTrue(other.isPresenting)
        // the second device connects, as the app hands it the window
        session.placementKey = second
        session.state = .connecting
        session.sink.clear()
        other.present()
        XCTAssertFalse(window.isVisible)
        other.togglePresentation()
        XCTAssertFalse(other.isPresenting)
        // Standing as the device before it, the window is brought into view, at the bottom of
        // the display: of all of it, or of what the Dock leaves, which may still be on its way
        // back.
        XCTAssertEqual(window.frame.minX, corner.x)
        XCTAssertGreaterThanOrEqual(window.frame.minY, screen.frame.minY - 0.5)
        XCTAssertLessThanOrEqual(window.frame.minY, visible.minY + 0.5)
        XCTAssertNotEqual(window.frame, left)

        try push(lying: true)
        XCTAssertEqual(window.frame, left)
    }

    /// A window nobody placed has no place to keep while it presents. A size chosen there is
    /// the window's size afterwards, instead of the window being fitted to the display afresh.
    func testASizeChosenWhilePresentingIsKeptWhereTheWindowWasOnlyToBeFitted() throws {
        let session = MirrorSession(id: "presentation-\(UUID().uuidString)", kind: .wireless, deviceName: "iPad",
                                    modelIdentifier: nil, muted: true)
        let other = MirrorWindowController(session: session)
        defer {
            if other.isPresenting { other.togglePresentation() }
            other.close()
        }
        other.present()
        let window = try XCTUnwrap(other.window)
        let fitted = window.frame

        other.togglePresentation()
        other.zoomOut()
        other.togglePresentation()
        XCTAssertLessThan(window.frame.width, fitted.width - 10)
        XCTAssertEqual(window.frame.minX, fitted.minX)
        XCTAssertEqual(window.frame.maxY, fitted.maxY)
    }

    /// The window is hidden while it presents, and may lie on no display any more when the
    /// presentation ends, its display gone meanwhile. Then it comes back into view, at the
    /// size it had.
    func testAWindowOnNoDisplayComesBackIntoViewAfterPresenting() throws {
        let session = MirrorSession(id: "presentation-\(UUID().uuidString)", kind: .cable, deviceName: "iPad",
                                    modelIdentifier: "iPad13,16", muted: true)
        let other = MirrorWindowController(session: session)
        defer {
            if other.isPresenting { other.togglePresentation() }
            other.close()
        }
        other.present()
        let window = try XCTUnwrap(other.window)
        // a window the user gave a size: it is in its place, with nothing left to settle
        other.setZoom(0.4)
        let sized = window.frame.size

        other.togglePresentation()
        window.setFrameTopLeftPoint(CGPoint(x: 90_300, y: 90_800))
        XCTAssertFalse(NSScreen.screens.contains { $0.frame.intersects(window.frame) })
        other.togglePresentation()
        XCTAssertTrue(NSScreen.screens.contains { $0.frame.contains(window.frame) }, "\(window.frame)")
        XCTAssertEqual(window.frame.size, sized)
    }

    // MARK: Helpers

    /// in the window, not hidden, not transparent and within the screen
    private func isShown(_ view: NSView, in window: NSWindow) -> Bool {
        guard view.window === window, !view.isHiddenOrHasHiddenAncestor,
              let content = window.contentView else { return false }
        var current: NSView? = view
        while let v = current {
            if v.alphaValue < 0.5 { return false }
            current = v.superview
        }
        return content.bounds.contains(view.convert(view.bounds, to: content))
    }
}
