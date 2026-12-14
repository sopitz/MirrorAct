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

    // MARK: A failed start of the control

    /// A window that takes its alerts instead of showing them, for a session whose control fails
    /// to start with `message`
    private func failingWindow(_ message: String) -> (MirrorWindowController, RemoteFakeControl, () -> [NSAlert]) {
        let session = makeSession()
        let control = RemoteFakeControl(state: .off)
        control.onStart = { [weak control] in control?.state = .failed(message) }
        session.control = control
        let controller = MirrorWindowController(session: session)
        var alerts: [NSAlert] = []
        controller.presentAlert = { alerts.append($0) }
        addTeardownBlock { @MainActor in controller.close() }
        return (controller, control, { alerts })
    }

    /// The window learns of the control's state on the next pass of the main queue
    private func settle() {
        RunLoop.current.run(until: Date().addingTimeInterval(0.2))
    }

    /// A start the remote API asked for fails with a notice in the window, never with an alert,
    /// which would hold every call of the API until someone answers it
    func testAFailedStartOfTheRemoteAPIIsANoticeNotAnAlert() throws {
        let (controller, control, alerts) = failingWindow("The agent is not built yet.\nRun scripts/build-agent.sh.")
        controller.session.controlStartedRemotely = true
        control.start()
        settle()
        XCTAssertEqual(alerts().count, 0)
        // on one line
        let name = "iPhone", line = "The agent is not built yet. Run scripts/build-agent.sh."
        XCTAssertEqual(controller.session.toast, String(localized: "\(name) can’t be controlled: \(line)"))
        XCTAssertFalse(try XCTUnwrap(controller.window).isVisible)
    }

    /// A start by the user ("Control", ⌥⌘C) still says what is missing in an alert, also after the
    /// remote API had started the control before
    func testAFailedStartByTheUserIsStillAnAlert() {
        let (controller, _, alerts) = failingWindow("Unlock the device and try again.")
        controller.session.controlStartedRemotely = true
        controller.toggleControl()
        settle()
        XCTAssertFalse(controller.session.controlStartedRemotely)
        XCTAssertEqual(alerts().map(\.informativeText), ["Unlock the device and try again."])
        XCTAssertNil(controller.session.toast)
    }

    /// The remote API started the control, and then the user worked with the device in the
    /// window: when the control is lost later, the user sees why in an alert, as before
    func testAFailureAfterTheUserUsedTheControlIsAnAlertAgain() {
        let (controller, control, alerts) = failingWindow("unused")
        let session = controller.session
        session.controlStartedRemotely = true
        control.state = .ready
        settle()
        controller.actions.press(.home)
        XCTAssertEqual(control.pressed, [.home])
        XCTAssertFalse(session.controlStartedRemotely)
        control.state = .failed("Control was interrupted: the agent on the device stopped")
        settle()
        XCTAssertEqual(alerts().map(\.informativeText), ["Control was interrupted: the agent on the device stopped"])

        // any input in the window counts
        session.controlStartedRemotely = true
        controller.userActsOnControl()
        XCTAssertFalse(session.controlStartedRemotely)
    }

    /// The toolbox marks the start as its own before it starts the control
    func testTheToolboxMarksTheStartAsRemote() async throws {
        let (controller, control, alerts) = failingWindow("Turn on Developer Mode on the device.")
        let session = controller.session
        session.state = .live
        let host = RemoteFakeHost()
        host.sessions = [session]
        let toolbox = DeviceToolbox(host: host)
        do {
            _ = try await toolbox.call("press_button", arguments: ["button": "home"])
            XCTFail("the control did not start, so the button cannot have been pressed")
        } catch let error as RemoteToolError {
            XCTAssertEqual(error.kind, .notReady)
            XCTAssertTrue(error.message.contains("Turn on Developer Mode on the device."), error.message)
        }
        XCTAssertEqual(control.starts, 1)
        XCTAssertTrue(session.controlStartedRemotely)
        // (a test that awaits lets the main queue run while it sleeps)
        try await Task.sleep(nanoseconds: 200_000_000)
        XCTAssertEqual(alerts().count, 0)
        let name = "iPhone", line = "Turn on Developer Mode on the device."
        XCTAssertEqual(session.toast, String(localized: "\(name) can’t be controlled: \(line)"))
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
