// SPDX-License-Identifier: GPL-3.0-or-later
import AppKit
import Combine

/// Menu bar mode (issue #46): MirrorAct lives in the menu bar and leaves the Dock. While one of
/// its windows is open it shows its Dock icon and its menu bar as usual, so that ⌘-Tab and the
/// Device menu with its shortcuts keep working for the mirror windows; once only the menu bar
/// icon is left, it leaves the Dock again. With the setting off nothing changes.
@MainActor
final class MenuBarMode {
    static let shared = MenuBarMode()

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
    nonisolated static func showsInDock(menuBarMode: Bool, windows: [WindowState]) -> Bool {
        guard menuBarMode else { return true }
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
        settings.$menuBarMode.dropFirst()
            // @Published announces a change before it is made: read the setting afterwards
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.update() }
            .store(in: &cancellables)
        // Windows come and go without telling the app: a window that closes is still on the
        // screen when it says so, and one that comes up changes its occlusion state. Each of
        // these is looked at once the run loop has moved on.
        let names: [Notification.Name] = [
            NSWindow.didBecomeKeyNotification, NSWindow.didBecomeMainNotification,
            NSWindow.willCloseNotification, NSWindow.didChangeOcclusionStateNotification,
            NSWindow.didMiniaturizeNotification, NSWindow.didDeminiaturizeNotification,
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
        guard settings.menuBarMode, NSApp.activationPolicy() != .regular else { return }
        NSApp.setActivationPolicy(.regular)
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
        let windows = NSApp.windows.map { Self.state(of: $0, menuBarPanel: menuBarPanel) }
        let policy: NSApplication.ActivationPolicy = Self.showsInDock(menuBarMode: settings.menuBarMode, windows: windows)
            ? .regular : .accessory
        guard NSApp.activationPolicy() != policy else { return }
        NSApp.setActivationPolicy(policy)
    }
}
