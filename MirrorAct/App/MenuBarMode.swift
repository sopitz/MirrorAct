// SPDX-License-Identifier: GPL-3.0-or-later
import AppKit
import Combine

/// Menu bar mode (issue #46): MirrorAct lives in the menu bar and leaves the Dock. With the
/// option for the Dock icon it shows its Dock icon and its menu bar as usual while one of its
/// windows is open, so that ⌘-Tab and the Device menu with its shortcuts keep working for the
/// mirror windows; once only the menu bar icon is left, it leaves the Dock again. With the
/// setting off nothing changes.
@MainActor
final class MenuBarMode: ObservableObject {
    static let shared = MenuBarMode()

    /// macOS 27 lets an app change between Dock app and menu bar app only once while it runs:
    /// once it has left the Dock, it cannot come back until it quits. True after macOS refused
    /// such a switch; the app then stays as it is.
    @Published private(set) var switchRefused = false

    /// What decides about a window whether it keeps the Dock icon
    struct WindowState: Equatable {
        /// on the screen, also on another desktop
        var visible: Bool
        var minimized: Bool
        /// the start window, Settings, the editor, an alert or an open panel
        var titled: Bool
        /// a mirror window or its presentation, both without a title bar
        var mirror: Bool
        /// the panel of the menu bar icon
        var menuBar: Bool
    }

    /// Whether the app shows its Dock icon and its menu bar
    nonisolated static func showsInDock(menuBarMode: Bool, dockIcon: Bool, windows: [WindowState]) -> Bool {
        guard menuBarMode else { return true }
        guard dockIcon else { return false }
        return windows.contains { window in
            (window.visible || window.minimized) && !window.menuBar && (window.titled || window.mirror)
        }
    }

    static func state(of window: NSWindow, menuBarPanel: NSWindow?) -> WindowState {
        WindowState(visible: window.isVisible, minimized: window.isMiniaturized,
                    titled: window.styleMask.contains(.titled),
                    mirror: window is MirrorWindow || window is MirrorPanel || window is PresentationWindow,
                    menuBar: window === menuBarPanel)
    }

    /// The panel the menu bar icon opens; `MenuBarView` reports it once it is in it
    weak var menuBarPanel: NSWindow?

    private let settings = AppSettings.shared
    private var cancellables: Set<AnyCancellable> = []
    private var updateScheduled = false

    /// Takes the Dock icon away at launch already, and follows the setting and the windows from
    /// then on
    func start() {
        update()
        settings.$menuBarMode.dropFirst().map { _ in () }
            .merge(with: settings.$menuBarDockIcon.dropFirst().map { _ in () })
            // @Published announces a change before it is made: read the settings afterwards
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.update() }
            .store(in: &cancellables)
        // Windows come and go without telling the app: a window that closes is still on the
        // screen when it says so, one that comes up changes its occlusion state, and an alert or
        // open panel that goes away gives up being key. Each of these is looked at once the run
        // loop has moved on.
        let names: [Notification.Name] = [
            NSWindow.didBecomeKeyNotification, NSWindow.didBecomeMainNotification,
            NSWindow.didResignKeyNotification, NSWindow.willCloseNotification,
            NSWindow.didChangeOcclusionStateNotification,
            NSWindow.didMiniaturizeNotification, NSWindow.didDeminiaturizeNotification,
            NSApplication.didUnhideNotification, NSApplication.didResignActiveNotification,
        ]
        for name in names {
            NotificationCenter.default.publisher(for: name)
                .sink { [weak self] _ in self?.scheduleUpdate() }
                .store(in: &cancellables)
        }
    }

    /// Before the app shows a window of its own: the Dock icon and the menu bar are there by the
    /// time the window comes to the front, which then also brings the app's menus with it
    func windowWillOpen() {
        guard settings.menuBarMode, settings.menuBarDockIcon, NSApp.activationPolicy() != .regular else { return }
        apply(.regular)
        // a window that does not come after all (an open panel cancelled) gives the icon back
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in self?.update() }
    }

    private func scheduleUpdate() {
        guard !updateScheduled else { return }
        updateScheduled = true
        DispatchQueue.main.async { [weak self] in
            self?.updateScheduled = false
            self?.update()
        }
    }

    private func update() {
        // ⌘H orders the windows out without closing them: they still count, and the Dock icon
        // stays to bring them back with
        guard !NSApp.isHidden else { return }
        let windows = NSApp.windows.map { Self.state(of: $0, menuBarPanel: menuBarPanel) }
        let dock = Self.showsInDock(menuBarMode: settings.menuBarMode, dockIcon: settings.menuBarDockIcon,
                                    windows: windows)
        apply(dock ? .regular : .accessory)
    }

    private func apply(_ policy: NSApplication.ActivationPolicy) {
        let current = NSApp.activationPolicy()
        guard !switchRefused, current != policy else { return }
        if !NSApp.setActivationPolicy(policy) {
            // AppKit keeps the refused policy as its own, while the system still has the old one
            NSApp.setActivationPolicy(current)
            switchRefused = true
            Log.info("Menu bar mode: macOS refused the switch to \(policy == .regular ? "Dock app" : "menu bar app"); it stays as it is until MirrorAct quits")
        }
    }
}
