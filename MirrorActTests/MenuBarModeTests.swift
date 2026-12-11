// SPDX-License-Identifier: GPL-3.0-or-later
import AppKit
import SwiftUI
import XCTest
@testable import MirrorAct

/// Menu bar mode (issue #46): no Dock icon, or with the option only while a window of the app is
/// open, no start window at launch, and the panel of the menu bar icon. The tests change neither the setting nor
/// the app's activation policy: either would put an icon into the menu bar of whoever runs them,
/// or take the test host out of the Dock.
@MainActor
final class MenuBarModeTests: XCTestCase {
    private typealias State = MenuBarMode.WindowState

    private func state(visible: Bool = true, minimized: Bool = false, titled: Bool = false,
                       mirror: Bool = false, menuBar: Bool = false) -> State {
        State(visible: visible, minimized: minimized, titled: titled, mirror: mirror, menuBar: menuBar)
    }

    // MARK: Dock icon

    func testWithTheSettingOffTheAppStaysInTheDock() {
        for dockIcon in [false, true] {
            XCTAssertTrue(MenuBarMode.showsInDock(menuBarMode: false, dockIcon: dockIcon, windows: []))
            XCTAssertTrue(MenuBarMode.showsInDock(menuBarMode: false, dockIcon: dockIcon, windows: [state(menuBar: true)]))
        }
    }

    /// Without the option for the Dock icon the app stays out of the Dock whatever is open
    func testWithoutTheDockIconOptionNoWindowBringsTheIconBack() {
        XCTAssertFalse(MenuBarMode.showsInDock(menuBarMode: true, dockIcon: false, windows: []))
        XCTAssertFalse(MenuBarMode.showsInDock(menuBarMode: true, dockIcon: false,
                                               windows: [state(titled: true), state(mirror: true),
                                                         state(visible: false, minimized: true, mirror: true)]))
    }

    func testWithoutAWindowTheAppLeavesTheDock() {
        XCTAssertFalse(MenuBarMode.showsInDock(menuBarMode: true, dockIcon: true, windows: []))
        // SwiftUI keeps a closed window of a scene, hidden
        XCTAssertFalse(MenuBarMode.showsInDock(menuBarMode: true, dockIcon: true, windows: [state(visible: false, titled: true)]))
    }

    func testAWindowOfTheAppBringsTheDockIconBack() {
        // the start window, Settings, the editor
        XCTAssertTrue(MenuBarMode.showsInDock(menuBarMode: true, dockIcon: true, windows: [state(titled: true)]))
        // a mirror window has no title bar
        XCTAssertTrue(MenuBarMode.showsInDock(menuBarMode: true, dockIcon: true, windows: [state(mirror: true)]))
        // a minimized window can only be brought back from the Dock
        XCTAssertTrue(MenuBarMode.showsInDock(menuBarMode: true, dockIcon: true,
                                              windows: [state(visible: false, minimized: true, mirror: true)]))
    }

    func testThePanelOfTheMenuBarAndHelperWindowsKeepNoDockIcon() {
        XCTAssertFalse(MenuBarMode.showsInDock(menuBarMode: true, dockIcon: true, windows: [state(titled: true, menuBar: true)]))
        // the window the translation keeps in a corner of the screen, and the like
        XCTAssertFalse(MenuBarMode.showsInDock(menuBarMode: true, dockIcon: true, windows: [state()]))
        XCTAssertTrue(MenuBarMode.showsInDock(menuBarMode: true, dockIcon: true,
                                              windows: [state(menuBar: true), state(), state(mirror: true)]))
    }

    /// The windows are not shown: what counts is what kind each one is
    func testWindowsAreToldApartByTheirKind() throws {
        let titled = NSWindow(contentRect: .zero, styleMask: [.titled, .closable], backing: .buffered, defer: true)
        let helper = NSWindow(contentRect: .zero, styleMask: [.borderless], backing: .buffered, defer: true)
        let mirror = MirrorWindow(contentRect: .zero, styleMask: [.borderless, .resizable], backing: .buffered, defer: true)
        let panel = MirrorPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                                backing: .buffered, defer: true)
        let presentation = PresentationWindow(screen: try XCTUnwrap(NSScreen.screens.first))
        let menuBarPanel = NSPanel(contentRect: .zero, styleMask: [.titled], backing: .buffered, defer: true)
        for window in [titled, helper, mirror, panel, presentation, menuBarPanel] { window.isReleasedWhenClosed = false }

        func of(_ window: NSWindow) -> State { MenuBarMode.state(of: window, menuBarPanel: menuBarPanel) }
        XCTAssertEqual(of(titled), state(visible: false, titled: true))
        XCTAssertEqual(of(helper), state(visible: false))
        XCTAssertEqual(of(mirror), state(visible: false, mirror: true))
        XCTAssertEqual(of(panel), state(visible: false, mirror: true))
        XCTAssertEqual(of(presentation), state(visible: false, mirror: true))
        XCTAssertEqual(of(menuBarPanel), state(visible: false, titled: true, menuBar: true))
    }

    // MARK: Launch

    func testTheStartWindowOpensAtLaunchOnlyWithoutMenuBarMode() {
        XCTAssertTrue(MirrorActApp.opensStartWindowAtLaunch(testing: false, menuBarMode: false))
        XCTAssertFalse(MirrorActApp.opensStartWindowAtLaunch(testing: false, menuBarMode: true))
        XCTAssertFalse(MirrorActApp.opensStartWindowAtLaunch(testing: true, menuBarMode: false))
    }

    func testTheSettingsAreOffUntilTheyAreTurnedOn() throws {
        let settings = AppSettings.shared
        XCTAssertFalse(settings.menuBarMode)
        XCTAssertEqual(settings.defaults.object(forKey: "menuBarMode") as? Bool, false)
        XCTAssertFalse(settings.menuBarDockIcon)
        XCTAssertEqual(settings.defaults.object(forKey: "menuBarDockIcon") as? Bool, false)
    }

    // MARK: Panel

    private func card(_ index: Int) -> DeviceCard.Model {
        .init(id: "\(index)", name: "iPhone \(index)", modelIdentifier: "iPhone14,2",
              status: "Ready via cable", state: .ready, transport: .cable, cableDevice: nil)
    }

    private func panelSize(devices: Int) -> CGSize {
        let preview = MenuBarView.Preview(cards: (0..<devices).map(card), status: "Status", pin: "1234")
        let view = NSHostingView(rootView: MenuBarView(preview: preview))
        return view.fittingSize
    }

    func testThePanelHasItsWidthWhateverItLists() {
        XCTAssertEqual(panelSize(devices: 0).width, MenuBarView.width, accuracy: 0.5)
        XCTAssertEqual(panelSize(devices: 3).width, MenuBarView.width, accuracy: 0.5)
    }

    /// Each device takes a row; past six the list scrolls, so that the panel stays on a small
    /// screen with all twelve devices the app remembers
    func testALongListScrollsInsteadOfGrowingOffTheScreen() {
        let three = panelSize(devices: 3).height, six = panelSize(devices: 6).height
        XCTAssertEqual(six - three, 3 * MenuBarView.rowHeight, accuracy: 1)
        let twelve = panelSize(devices: 12).height
        XCTAssertEqual(twelve - six, MenuBarView.rowHeight / 2, accuracy: 1)
        // MacBook Air 13": 956 pt high, minus the menu bar with the notch
        XCTAssertLessThan(twelve, 956 - 37)
    }
}
