// SPDX-License-Identifier: GPL-3.0-or-later
import AppKit
import Combine
import SwiftUI
import XCTest
@testable import MirrorAct

/// What the mirror window shows of the remote API: the badge while a program acts on the device,
/// and "Stop Remote Control" in the context menu and the Device menu while the API runs. Nothing
/// here shows a window: the mirror windows are never ordered front, and the API is never started
/// (the app's controller is not activated in the test host).
@MainActor
final class RemoteControlIndicatorTests: XCTestCase {
    private var settings: AppSettings { .shared }

    private func makeSession() -> MirrorSession {
        MirrorSession(id: "usb:indicator", kind: .cable, deviceName: "iPhone", modelIdentifier: "iPhone14,2",
                      muted: true)
    }

    /// Turns the remote API on or off in the tests' settings, for this test
    private func setRemoteAPI(_ on: Bool) {
        let before = settings.remoteAPIEnabled
        setExperimentalFeatures(true)
        settings.remoteAPIEnabled = on
        addTeardownBlock { @MainActor in AppSettings.shared.remoteAPIEnabled = before }
    }

    // MARK: The session

    func testACallIsShownForItsTimeAndEndsWithTheAPI() {
        let session = makeSession()
        var pending: [(TimeInterval, @MainActor () -> Void)] = []
        session.schedule = { seconds, action in
            pending.append((seconds, action))
            return AnyCancellable {}
        }
        XCTAssertFalse(session.isRemotelyControlled)
        session.noteRemoteControl(for: 10)
        XCTAssertTrue(session.isRemotelyControlled)
        XCTAssertEqual(pending.map(\.0), [10])
        // the time is up
        pending.removeFirst().1()
        XCTAssertFalse(session.isRemotelyControlled)

        session.noteRemoteControl(for: 10)
        session.endRemoteControl()
        XCTAssertFalse(session.isRemotelyControlled)
    }

    // MARK: The badge

    /// The notices at the bottom of the device gain a line while a program acts on it
    func testTheBadgeShowsWhileTheDeviceIsControlledRemotely() {
        let session = makeSession()
        func height() -> CGFloat {
            let host = NSHostingView(rootView: MirrorHUD(session: session).frame(width: 390))
            host.layoutSubtreeIfNeeded()
            return host.fittingSize.height
        }
        let without = height()
        session.noteRemoteControl(for: 10)
        let with = height()
        XCTAssertGreaterThan(with - without, 12, "without \(without), with \(with)")
        session.endRemoteControl()
        XCTAssertEqual(height(), without, accuracy: 0.5)
    }

    // MARK: The context menu

    private func stopItem(in menu: NSMenu) -> NSMenuItem? {
        menu.items.first { $0.title == String(localized: "Stop Remote Control") }
    }

    func testTheContextMenuOffersToStopOnlyWhileTheAPIRuns() throws {
        let session = makeSession()
        let controller = MirrorWindowController(session: session)
        defer { controller.close() }
        setRemoteAPI(false)
        XCTAssertNil(stopItem(in: controller.contextMenu()))
        // turned on, but without "Experimental features" it does not run
        settings.remoteAPIEnabled = true
        settings.experimentalFeatures = false
        XCTAssertNil(stopItem(in: controller.contextMenu()))

        settings.experimentalFeatures = true
        let menu = controller.contextMenu()
        let item = try XCTUnwrap(stopItem(in: menu))
        menu.performActionForItem(at: menu.index(of: item))
        XCTAssertFalse(settings.remoteAPIEnabled)
        XCTAssertFalse(settings.remoteAPIActive)
        XCTAssertEqual(session.toast, String(localized: "Remote control is off – Settings → Remote turns it on again"))
        XCTAssertFalse(try XCTUnwrap(controller.window).isVisible)
    }

    // MARK: The Device menu

    /// The items of the menu bar named "Stop Remote Control", once SwiftUI has brought its menus
    /// up to date, as it does when a menu opens
    private func waitForStopItems(count: Int) -> [NSMenuItem] {
        func items(in menu: NSMenu?) -> [NSMenuItem] {
            (menu?.items ?? []).flatMap { item -> [NSMenuItem] in
                (item.title == String(localized: "Stop Remote Control") ? [item] : []) + items(in: item.submenu)
            }
        }
        func update() -> [NSMenuItem] {
            for item in NSApp.mainMenu?.items ?? [] {
                guard let menu = item.submenu else { continue }
                menu.delegate?.menuNeedsUpdate?(menu)
                menu.update()
            }
            return items(in: NSApp.mainMenu)
        }
        let deadline = Date().addingTimeInterval(5)
        var found = update()
        while found.count != count, Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.05))
            found = update()
        }
        return found
    }

    func testTheDeviceMenuOffersToStopOnlyWhileTheAPIRuns() throws {
        try XCTSkipIf(NSApp.mainMenu == nil, "the test host has no menu bar")
        setRemoteAPI(false)
        XCTAssertEqual(waitForStopItems(count: 0).count, 0)
        settings.remoteAPIEnabled = true
        XCTAssertEqual(waitForStopItems(count: 1).count, 1)
        settings.experimentalFeatures = false
        XCTAssertEqual(waitForStopItems(count: 0).count, 0)
    }
}
