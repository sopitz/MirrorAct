// SPDX-License-Identifier: GPL-3.0-or-later
import AppKit
import Combine
import SwiftUI

/// Borderless, transparent window shaped like the device
final class MirrorWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}

/// The mirror window as a panel that does not activate the app. Only such a panel is shown in
/// another app's full-screen Space: measured on macOS 26.5, a window or an activating panel stays
/// away at every level, with or without a Dock icon, while a panel of this kind shows at the
/// floating level.
final class MirrorPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }

    /// a panel with a close button closes on Esc; the mirror window never did
    override func cancelOperation(_ sender: Any?) {}
}

/// Mirror window: just the device, with a tool rail to its right that appears when the mouse
/// hovers over it. Every function is also available via right-click and keyboard shortcuts.
@MainActor
final class MirrorWindowController: NSWindowController, NSWindowDelegate {
    static let railGap: CGFloat = 10
    /// how small and how large the device gets; 1 = point for point
    static let zoomRange: ClosedRange<CGFloat> = 0.25...3

    let session: MirrorSession
    private let chrome = MirrorChrome()
    private let container = ContainerView()
    private let frameView = DeviceFrameView(frame: .zero)
    private var railView: NSHostingView<MirrorToolRail>!
    private var hudView: PassthroughHostingView<MirrorHUD>!
    private var settings: AppSettings { .shared }
    private var cancellables: Set<AnyCancellable> = []
    private var zoom: CGFloat = 1
    private var placed = false
    /// the device the window was placed for (`MirrorSession.placementKey`)
    private var placementKey: String?
    /// The window is not in its place yet: the place was chosen before the device's shape was
    /// known (its first frame was still to come), or it could not be taken while the window
    /// presented, which leaves the hidden window where it is. It is chosen again with that
    /// frame, or when the presentation ends. A place the user gives the window ends the wait
    /// (`userChangedPlacement`).
    private var placePending = false
    /// The window is where the user put it: its size and place are kept for the next time
    /// (`WindowPlacement`), and so is what becomes of them while the device is mirrored (it is
    /// turned, the rail gets higher). True from when the user changes the window, or when it was
    /// put back where it was left without having to be moved or made smaller. Not for a window
    /// nobody touched, which is fitted and centered afresh every time, and not once the app or
    /// the system had to put the window somewhere else (a display that is gone, another device
    /// in the wireless window): what was kept then stays as it is until the user changes the
    /// window again.
    private var remembersPlacement = false
    /// The last change was a frame the window got from outside (`frameChangedFromOutside`), not
    /// kept yet; and whether the window was still to be put in its place before that frame.
    private var movedFromOutside = false
    private var pendingBeforeMove = false
    private var placementSave: DispatchWorkItem?
    /// When the displays last changed (`systemUptime`). The system moves windows then, and for
    /// this long after it a frame from outside counts as the system's doing, not the user's.
    private var displaysChanged: TimeInterval?
    var displayChangeSpan: TimeInterval = 2
    /// The frames of the displays, and what they were when the app last looked. The notification
    /// about the displays also comes when only the Dock or the menu bar changed, and no window
    /// is moved for that.
    var displayFrames: () -> [CGRect] = { NSScreen.screens.map(\.frame) }
    private var knownDisplays: [CGRect] = []
    /// set while the app itself gives the window a frame, and the frame it gave it last: any
    /// other frame is the user's doing, or the system's
    private var settingFrame = false
    private var appliedFrame: NSRect?
    /// the size the window had when the device was last matched with it: the one the app gave
    /// it, or one from the system that the device was fitted to
    private var matchedSize: CGSize?
    /// a drag of the device's outline: the zoom it began at, and where on the screen the corner
    /// of the device is that stays put
    private var resizeStart: (zoom: CGFloat, corner: CGPoint)?
    /// a resize by the system (an edge of the window): the size it began at, how much higher
    /// the window was than the device then (the rail can be the higher one), and the sides of
    /// the window the drag has moved so far
    private var liveResize: (start: CGSize, slack: CGFloat, width: Bool, height: Bool)?
    private(set) var presentation: PresentationWindow?
    var isPresenting: Bool { presentation != nil }
    private var hideTask: Task<Void, Never>?
    private(set) var actions: MirrorActions!
    /// Shows an alert and waits for the answer; the tests take it instead
    var presentAlert: (NSAlert) -> Void = { _ = $0.runModal() }

    init(session: MirrorSession) {
        self.session = session
        let settings = AppSettings.shared
        let window = Self.makeWindow(everywhere: settings.alwaysOnTop && settings.onTopEverywhere,
                                     frame: NSRect(x: 0, y: 0, width: 480, height: 900), title: session.deviceName)
        super.init(window: window)
        window.delegate = self

        actions = MirrorActions(
            close: { [weak self] in self?.close() },
            present: { [weak self] in self?.togglePresentation() },
            zoomIn: { [weak self] in self?.zoomIn() },
            zoomOut: { [weak self] in self?.zoomOut() },
            actualSize: { [weak self] in self?.actualSize() },
            lifeSize: { [weak self] in self?.lifeSize() },
            pixelPerfect: { [weak self] in self?.pixelPerfect() },
            fitToScreen: { [weak self] in self?.fitToScreen() },
            saveScreenshot: { [weak self] in self?.session.saveScreenshot(withFrame: AppSettings.shared.showFrame) },
            copyScreenshot: { [weak self] in self?.session.copyScreenshot(withFrame: AppSettings.shared.showFrame) },
            screenshotFile: { [weak self] in self?.session.screenshotFileForDragging(withFrame: AppSettings.shared.showFrame) },
            toggleRecording: { [weak self] in self?.session.toggleRecording() },
            disconnect: { AppModel.shared.disconnectWireless() },
            toggleControl: { [weak self] in self?.toggleControl() },
            press: { [weak self] button in
                self?.userActsOnControl()
                self?.session.control?.press(button)
            },
            copyText: { [weak self] in self?.session.copyText() },
            toggleTranslation: { [weak self] in self?.session.toggleTranslation() })

        railView = NSHostingView(rootView: MirrorToolRail(session: session, chrome: chrome, actions: actions))
        hudView = PassthroughHostingView(rootView: MirrorHUD(session: session))
        container.addSubview(frameView)
        container.addSubview(hudView)
        container.addSubview(railView)
        container.onLayout = { [weak self] in self?.layoutSubviews() }
        container.onHover = { [weak self] inside in self?.setHovering(inside) }
        window.contentView = container

        frameView.onResizeDrag = { [weak self] phase, zone, delta in self?.resizeDrag(phase, zone, delta) }
        frameView.onMagnify = { [weak self] amount in self?.setZoom((self?.zoom ?? 1) * (1 + amount)) }
        frameView.onDragOut = { [weak self] event in self?.dragScreenshot(with: event) }
        frameView.menuProvider = { [weak self] in self?.contextMenu() }
        frameView.bezelColor = settings.style.bezelColor
        session.sink.attach(frameView.videoView.displayLayer)

        session.$frameSize.removeDuplicates().dropFirst().sink { [weak self] _ in
            DispatchQueue.main.async { self?.frameSizeChanged() }
        }.store(in: &cancellables)
        // A device's first frame: its shape is known now, also when it is the shape of the
        // device that had the window before it, which changes no frame size.
        session.$state.removeDuplicates().filter { $0 == .live }.sink { [weak self] _ in
            DispatchQueue.main.async { self?.settle() }
        }.store(in: &cancellables)
        session.$profile.removeDuplicates().dropFirst().sink { [weak self] _ in
            DispatchQueue.main.async { self?.applyLayout() }
        }.store(in: &cancellables)
        session.$state.sink { [weak self] state in
            DispatchQueue.main.async { self?.updatePlaceholder(state) }
        }.store(in: &cancellables)
        session.$deviceName.sink { [weak self] name in self?.window?.title = name }.store(in: &cancellables)
        // the rail's control part changes the rail's height, and the window is never lower than the
        // rail (the first value is the one the window is made with)
        session.$controlState.removeDuplicates().dropFirst().sink { [weak self] _ in
            DispatchQueue.main.async { self?.applyLayout() }
        }.store(in: &cancellables)
        session.$controlState.removeDuplicates().sink { [weak self] state in
            DispatchQueue.main.async { self?.controlStateChanged(state) }
        }.store(in: &cancellables)
        // "Latest" comes with the first saved file and makes the rail higher
        session.$lastExport.dropFirst().sink { [weak self] _ in
            DispatchQueue.main.async { self?.applyLayout() }
        }.store(in: &cancellables)
        settings.$showFrame.dropFirst().sink { [weak self] _ in
            DispatchQueue.main.async { self?.applyLayout() }
        }.store(in: &cancellables)
        // the rail gains or loses Text and Translate, and the window is never lower than the rail
        settings.$experimentalFeatures.removeDuplicates().dropFirst().sink { [weak self] _ in
            DispatchQueue.main.async { self?.applyLayout() }
        }.store(in: &cancellables)
        settings.$style.map(\.bezelColor).removeDuplicates().sink { [weak self] color in
            self?.frameView.bezelColor = color
        }.store(in: &cancellables)
        settings.$style.dropFirst().sink { [weak self] _ in
            DispatchQueue.main.async { self?.refreshPresentationBackground() }
        }.store(in: &cancellables)
        settings.$alwaysOnTop.combineLatest(settings.$onTopEverywhere).sink { [weak self] onTop, everywhere in
            self?.keepOnTop(onTop, everywhere: onTop && everywhere)
        }.store(in: &cancellables)
        chrome.$styleOpen.dropFirst().sink { [weak self] open in
            if !open { self?.scheduleHide() }
        }.store(in: &cancellables)
        // quitting closes no window: what the last half second changed is kept here
        NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification).sink { [weak self] _ in
            self?.savePlacement()
        }.store(in: &cancellables)
        knownDisplays = displayFrames()
        NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)
            .sink { [weak self] _ in self?.displaysDidChange() }.store(in: &cancellables)
    }

    required init?(coder: NSCoder) { fatalError() }

    // MARK: Keep on top

    /// A window for the desktop it is on, or a panel that also shows on every desktop and in
    /// other apps' full-screen Spaces
    private static func makeWindow(everywhere: Bool, frame: NSRect, title: String) -> NSWindow {
        let style: NSWindow.StyleMask = [.borderless, .closable, .miniaturizable, .resizable]
        let window: NSWindow
        if everywhere {
            window = MirrorPanel(contentRect: frame, styleMask: style.union(.nonactivatingPanel),
                                 backing: .buffered, defer: false)
            // a panel hides while its app is inactive, which is when this one is needed
            window.hidesOnDeactivate = false
            window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .participatesInCycle]
        } else {
            window = MirrorWindow(contentRect: frame, styleMask: style, backing: .buffered, defer: false)
            window.collectionBehavior = [.managed, .participatesInCycle, .fullScreenNone]
        }
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = true
        window.isMovableByWindowBackground = false
        window.isReleasedWhenClosed = false
        window.title = title
        return window
    }

    private func keepOnTop(_ onTop: Bool, everywhere: Bool) {
        if (window is MirrorPanel) != everywhere { replaceWindow(everywhere: everywhere) }
        window?.level = onTop ? .floating : .normal
    }

    /// Whether a panel activates the app is settled when it is created: build the other kind of
    /// window and hand it the content, the place and the keyboard
    private func replaceWindow(everywhere: Bool) {
        guard let old = window else { return }
        chrome.styleOpen = false   // the style popover hangs on the old window
        let new = Self.makeWindow(everywhere: everywhere, frame: old.frame, title: old.title)
        let wasVisible = old.isVisible, wasKey = old.isKeyWindow
        old.delegate = nil
        old.contentView = NSView()
        new.contentView = container
        window = new
        new.delegate = self
        if wasVisible {
            if wasKey { new.makeKeyAndOrderFront(nil) } else { new.orderFrontRegardless() }
            if frameView.acceptsFirstResponder { new.makeFirstResponder(frameView) }
        }
        old.orderOut(nil)
        new.invalidateShadow()
    }

    /// Shows the window. `activating` false (the remote API opened the device): the window
    /// comes to the front without MirrorAct taking the keyboard from the app the user works in.
    func present(activating: Bool = true) {
        placeIfNeeded()
        if let presentation {
            // The window stays hidden while it presents, and is shown again, in its place, when
            // the presentation ends: what comes to the front until then is the presentation.
            guard activating else {
                presentation.orderFrontRegardless()
                return
            }
            presentation.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }
        MenuBarMode.shared.windowWillOpen()
        guard activating else {
            if frameView.acceptsFirstResponder { window?.makeFirstResponder(frameView) }
            window?.orderFrontRegardless()
            return
        }
        window?.makeKeyAndOrderFront(nil)
        if frameView.acceptsFirstResponder { window?.makeFirstResponder(frameView) }
        NSApp.activate(ignoringOtherApps: true)
    }

    func windowWillClose(_ notification: Notification) {
        if presentation != nil { exitPresentation(reshow: false) }
        // Where the window is left. What follows is not kept: the rail changes once more as the
        // control stops. A window that is shown again is placed again.
        savePlacement()
        placed = false
        chrome.styleOpen = false
        session.control?.stop()
        session.translator.stop()
        session.stopRecording()
        session.sink.attach(nil)
        session.onClose?()
        AppModel.shared.windowClosed(self)
    }

    func showStylePanel() {
        chrome.hovering = true
        chrome.styleOpen = true
    }

    // MARK: Show/hide tools

    private func setHovering(_ inside: Bool) {
        hideTask?.cancel()
        if inside {
            chrome.hovering = true
        } else {
            scheduleHide()
        }
    }

    /// delayed so the rail doesn't flicker when moving from the device to the rail
    private func scheduleHide() {
        hideTask?.cancel()
        hideTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 700_000_000)
            guard !Task.isCancelled, let self else { return }
            if self.chrome.styleOpen || self.container.mouseInside { return }
            self.chrome.hovering = false
        }
    }

    // MARK: Context menu

    func contextMenu() -> NSMenu {
        let menu = NSMenu()
        let a = actions!
        menu.addItem(ActionMenuItem(session.isRecording ? String(localized: "Stop Recording") : String(localized: "Start Recording"), key: "r", a.toggleRecording))
        menu.addItem(ActionMenuItem(String(localized: "Save Screenshot to Desktop"), key: "s", a.saveScreenshot))
        menu.addItem(ActionMenuItem(String(localized: "Copy Screenshot"), a.copyScreenshot))
        menu.addItem(.separator())
        let textItems = Self.textMenuItems(gate: settings.featureGate, translating: session.isTranslating, actions: a)
        if !textItems.isEmpty {
            textItems.forEach(menu.addItem)
            menu.addItem(.separator())
        }
        if let control = session.control {
            if session.isControlReady {
                for button in control.buttons {
                    let item = ActionMenuItem(button.title) { a.press(button) }
                    let glyph = control.glyph(for: button)
                    item.image = NSImage(systemSymbolName: glyph.rotation == 0 ? glyph.symbol : button.symbol,
                                         accessibilityDescription: nil)
                    menu.addItem(item)
                }
            }
            if control.startsOnDemand {
                let item = ActionMenuItem(String(localized: "Control Device"), state: session.controlState == .ready
                                          || session.controlState == .starting, a.toggleControl)
                item.keyEquivalent = "c"
                item.keyEquivalentModifierMask = [.command, .option]
                menu.addItem(item)
            }
            menu.addItem(.separator())
        }
        // only while the remote API runs (Settings → Remote, experimental)
        if settings.remoteAPIActive {
            menu.addItem(ActionMenuItem(String(localized: "Stop Remote Control")) { [weak self] in
                self?.stopRemoteControl()
            })
            menu.addItem(.separator())
        }
        menu.addItem(ActionMenuItem(String(localized: "Sound"), state: !session.muted) { [weak self] in
            guard let self else { return }
            self.session.muted.toggle()
            self.settings.playAudio = !self.session.muted
        })
        menu.addItem(ActionMenuItem(String(localized: "Keep on Top"), key: "t", state: settings.alwaysOnTop) { [weak self] in
            self?.settings.alwaysOnTop.toggle()
        })
        let everywhere = ActionMenuItem(String(localized: "Also Above Full-Screen Apps"), state: settings.onTopEverywhere,
                                        enabled: settings.alwaysOnTop) { [weak self] in
            self?.settings.onTopEverywhere.toggle()
        }
        everywhere.indentationLevel = 1
        menu.addItem(everywhere)
        menu.addItem(ActionMenuItem(presentation == nil ? String(localized: "Present")
                                                        : String(localized: "Exit Presentation"), a.present))
        menu.addItem(.separator())

        let size = NSMenu()
        size.addItem(ActionMenuItem(String(localized: "Life-Size"), key: "1", a.lifeSize))
        size.addItem(ActionMenuItem(String(localized: "Pixel-Perfect"), key: "2", a.pixelPerfect))
        size.addItem(ActionMenuItem(String(localized: "Point-Perfect"), key: "0", a.actualSize))
        size.addItem(ActionMenuItem(String(localized: "Fit to Screen"), key: "9", a.fitToScreen))
        size.addItem(.separator())
        size.addItem(ActionMenuItem(String(localized: "Larger"), key: "+", a.zoomIn))
        size.addItem(ActionMenuItem(String(localized: "Smaller"), key: "-", a.zoomOut))
        menu.addItem(ActionMenuItem.submenu(String(localized: "Size"), size))

        menu.addItem(ActionMenuItem(String(localized: "Device Frame"), state: settings.showFrame) { [weak self] in
            self?.settings.showFrame.toggle()
        })
        let colors = NSMenu()
        for color in BezelColor.allCases {
            let item = ActionMenuItem(color.title, state: settings.style.bezelColor == color) { [weak self] in
                self?.settings.style.bezelColor = color
            }
            item.image = StyleControls.swatch(color.swatch)
            colors.addItem(item)
        }
        menu.addItem(ActionMenuItem.submenu(String(localized: "Frame Color"), colors))
        menu.addItem(ActionMenuItem(String(localized: "Style …")) { [weak self] in self?.showStylePanel() })
        if let editable = session.lastEditable {
            menu.addItem(ActionMenuItem(String(localized: "Edit Last File …")) { AppModel.shared.openEditor(urls: [editable]) })
        }
        menu.addItem(.separator())
        if session.kind == .wireless {
            menu.addItem(ActionMenuItem(String(localized: "Disconnect Device"), a.disconnect))
        }
        menu.addItem(ActionMenuItem(String(localized: "Close Window"), key: "w", a.close))
        return menu
    }

    /// "Stop Remote Control" (Device menu and context menu): turns the remote API off, for every
    /// device, and says in the window how to turn it on again
    func stopRemoteControl() {
        RemoteAPIController.shared.stopRemoteControl()
        session.showToast(String(localized: "Remote control is off – Settings → Remote turns it on again"), seconds: 4)
    }

    /// The context menu's items for the text on the screen, those the setting "Experimental
    /// features" allows (`FeatureGate`): none while it is off
    static func textMenuItems(gate: FeatureGate, translating: Bool, actions a: MirrorActions) -> [NSMenuItem] {
        gate.menuItems.map { item in
            switch item {
            case .copyText:
                let copyText = ActionMenuItem(String(localized: "Copy Text on Screen"), key: "t", a.copyText)
                copyText.keyEquivalentModifierMask = [.command, .option]
                return copyText
            case .translate:
                let translate = ActionMenuItem(String(localized: "Translate Text on Screen"), key: "t",
                                               state: translating, a.toggleTranslation)
                translate.keyEquivalentModifierMask = [.command, .shift]
                return translate
            }
        }
    }

    // MARK: Size

    private func layout(for zoom: CGFloat) -> FrameLayout {
        let screen = session.screenPointSize
        return FrameLayout(profile: session.profile,
                           screenSize: CGSize(width: (screen.width * zoom).rounded(),
                                              height: (screen.height * zoom).rounded()),
                           showFrame: settings.showFrame)
    }

    private var railSize: CGSize {
        let fitting = railView.fittingSize
        return CGSize(width: MirrorToolRail.width, height: max(fitting.height, 100))
    }

    private func contentSize(for layout: FrameLayout) -> CGSize {
        CGSize(width: (layout.totalSize.width + Self.railGap + MirrorToolRail.width).rounded(.up),
               height: max(layout.totalSize.height, railSize.height).rounded(.up))
    }

    private func fittingZoom(maxZoom: CGFloat) -> CGFloat {
        let visible = (window?.screen ?? NSScreen.main)?.visibleFrame.size ?? CGSize(width: 1440, height: 900)
        let unit = layout(for: 1).totalSize
        let availableHeight = visible.height * 0.92
        let availableWidth = visible.width * 0.92 - Self.railGap - MirrorToolRail.width
        let fit = min(availableHeight / max(1, unit.height), availableWidth / max(1, unit.width))
        return max(Self.zoomRange.lowerBound, min(maxZoom, fit))
    }

    private static func clamped(_ zoom: CGFloat) -> CGFloat {
        max(zoomRange.lowerBound, min(zoomRange.upperBound, zoom))
    }

    func setZoom(_ value: CGFloat) {
        zoom = Self.clamped(value)
        userChangedPlacement()
        applyLayout()
    }

    func zoomIn() { setZoom(zoom * 1.15) }
    func zoomOut() { setZoom(zoom / 1.15) }
    func actualSize() { setZoom(1) }
    func fitToScreen() { setZoom(fittingZoom(maxZoom: 3)) }

    /// 1 device pixel = 1 display pixel
    func pixelPerfect() {
        let backing = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
        let points = session.screenPointSize
        let pixelWidth = session.frameSize == .zero
            ? (session.profile.nativePixelWidth ?? min(points.width, points.height) * 3)
            : min(session.frameSize.width, session.frameSize.height)
        setZoom(pixelWidth / backing / max(1, min(points.width, points.height)))
    }

    /// as large as the real device (based on the display's pixel density)
    func lifeSize() {
        guard let screen = window?.screen ?? NSScreen.main,
              let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber
        else { return }
        let millimeters = CGDisplayScreenSize(CGDirectDisplayID(number.uint32Value))
        guard millimeters.width > 0, let deviceMM = session.profile.physicalWidthMM else {
            NSSound.beep()
            session.showToast(String(localized: "Life-size: size of the display or device unknown"))
            return
        }
        let pointsPerMM = screen.frame.width / millimeters.width
        let points = session.screenPointSize
        setZoom(deviceMM * pointsPerMM / max(1, min(points.width, points.height)))
    }

    /// A drag of the device's outline, at an edge or a corner (`ResizeZone`). `delta` is the way
    /// the mouse went since the drag began, y down. The device keeps its shape, and the corner
    /// opposite the dragged one stays where it is on the screen.
    func resizeDrag(_ phase: NSEvent.Phase, _ zone: ResizeZone, _ delta: CGSize) {
        guard presentation == nil, let window else { return }
        if phase == .began {
            guard let body = frameView.layoutModel?.bodyRect else { return }
            let anchor = zone.anchor, device = frameView.frame
            resizeStart = (zoom, CGPoint(x: window.frame.minX + device.minX + body.minX + anchor.x * body.width,
                                         y: window.frame.maxY - device.minY - body.minY - anchor.y * body.height))
            return
        }
        guard let start = resizeStart else { return }
        if phase == .ended { resizeStart = nil }
        let next = Self.clamped(zone.zoom(from: start.zoom, delta: delta, unit: layout(for: 1).bodyRect.size))
        // a click on the outline, or a drag past the smallest or the largest size: nothing changes,
        // and the window is not one the user resized
        guard next != zoom else { return }
        zoom = next
        userChangedPlacement()
        applyLayout(holding: .deviceCorner(zone.anchor, at: start.corner))
    }

    func windowWillStartLiveResize(_ notification: Notification) {
        let size = window?.frame.size ?? .zero
        liveResize = (size, max(0, size.height - layout(for: zoom).totalSize.height), false, false)
    }

    func windowDidEndLiveResize(_ notification: Notification) {
        liveResize = nil
    }

    /// The system resizes the window, and the device keeps its shape.
    ///
    /// An edge of the window itself that is dragged: the window follows the side that is dragged,
    /// and with both the one that makes the device larger, as a drag of the device's own corner
    /// does.
    ///
    /// A size given all at once (a window manager, a tile) says what the window has to fit in:
    /// it gets the largest device that fits, whichever of its sides differ from now. A manager
    /// that moves the window from one half of the display to the other asks for the same area
    /// again, and a window that is as high as that area already must not grow out of it for
    /// being asked to be as wide.
    func windowWillResize(_ sender: NSWindow, to frameSize: NSSize) -> NSSize {
        guard presentation == nil, !settingFrame else { return frameSize }
        let current = sender.frame.size
        var width = abs(frameSize.width - current.width) > 0.5
        var height = abs(frameSize.height - current.height) > 0.5
        var fit = zooms(for: frameSize)
        let proposed: CGFloat
        if let live = liveResize {
            // The side that is not dragged comes back as it was when the drag began, or as it is
            // now: neither says it was dragged. A side that was dragged stays one, also when the
            // mouse is back where it began.
            width = live.width || (width && abs(frameSize.width - live.start.width) > 0.5)
            height = live.height || (height && abs(frameSize.height - live.start.height) > 0.5)
            liveResize = (live.start, live.slack, width, height)
            // A window as high as its rail is higher than a low device. The dragged edge moves
            // the device's edge by as much as the mouse went, from where the device is, instead
            // of making the device as high as the window at the first step.
            fit.byHeight = (frameSize.height - live.slack) / max(1, layout(for: 1).totalSize.height)
            guard width || height else { return current }
            proposed = width && height ? max(fit.byWidth, fit.byHeight) : width ? fit.byWidth : fit.byHeight
        } else {
            guard width || height else { return current }
            proposed = min(fit.byWidth, fit.byHeight)
        }
        let next = Self.clamped(proposed)
        guard next != zoom else { return contentSize(for: layout(for: zoom)) }
        let size = contentSize(for: layout(for: next))
        // The largest device that fits in a size given all at once can be the one there is. Its
        // size is rounded to whole points, so a point more or less on a side is no change.
        if liveResize == nil, abs(size.width - current.width) < 1.5, abs(size.height - current.height) < 1.5 {
            return current
        }
        zoom = next
        userChangedPlacement()
        return size
    }

    /// The zoom at which the window is as wide as `size`, and the one at which it is as high
    private func zooms(for size: CGSize) -> (byWidth: CGFloat, byHeight: CGFloat) {
        let unit = layout(for: 1).totalSize
        return ((size.width - Self.railGap - MirrorToolRail.width) / max(1, unit.width),
                size.height / max(1, unit.height))
    }

    func windowDidResize(_ notification: Notification) {
        if !settingFrame, presentation == nil, let window, window.frame.size != matchedSize {
            // Resized by the system. Either it asked `windowWillResize` for the size, or it gave
            // the window one without asking (a window manager, a display that went away): then
            // the device is the largest that fits in it. Only a size the window did not have
            // says so: what a window of this zoom looks like may just have changed (a setting,
            // a higher rail), with the window still to follow.
            let size = window.frame.size, asked = contentSize(for: layout(for: zoom))
            matchedSize = size
            if abs(size.width - asked.width) > 1 || abs(size.height - asked.height) > 1 {
                let fit = zooms(for: size)
                zoom = Self.clamped(min(fit.byWidth, fit.byHeight))
            }
            showZoom(in: layout(for: zoom))
        }
        container.needsLayout = true
        frameChangedFromOutside()
    }

    func windowDidMove(_ notification: Notification) {
        frameChangedFromOutside()
    }

    /// What stays where it is when the window gets another size
    private enum Hold {
        /// the window's top left corner
        case windowCorner
        /// the window's top left corner, put at this point of the screen
        case windowCornerAt(CGPoint)
        /// a corner of the device (a unit point, y down), at this point of the screen
        case deviceCorner(CGPoint, at: CGPoint)
    }

    /// where the device lies in a window of this height: centered, like the rail beside it
    private static func deviceTop(in height: CGFloat, deviceHeight: CGFloat) -> CGFloat {
        ((height - deviceHeight) / 2).rounded()
    }

    /// The device as it is drawn at the current zoom, and which way it can still be resized
    private func showZoom(in model: FrameLayout) {
        frameView.layoutModel = model
        frameView.resizeDirections = zoom <= Self.zoomRange.lowerBound ? .outward
            : zoom >= Self.zoomRange.upperBound ? .inward : .all
    }

    private func applyLayout(holding hold: Hold = .windowCorner) {
        if presentation != nil {
            layoutPresentation()
            return
        }
        guard let window else { return }
        let model = layout(for: zoom)
        showZoom(in: model)
        // The rail may just have changed, with a setting or the session. Its hosting view takes
        // that on when it is laid out; until then its fitting size is the one from before, also
        // in this layout, which may be the answer to that very change. The view is marked here:
        // macOS 26 marks it when the change is made, macOS 15 a pass of the run loop later.
        railView.needsLayout = true
        railView.layoutSubtreeIfNeeded()
        let size = contentSize(for: model)
        var topLeft = CGPoint(x: window.frame.minX, y: window.frame.maxY)
        switch hold {
        case .windowCorner:
            break
        case let .windowCornerAt(point):
            topLeft = point
        case let .deviceCorner(corner, at: point):
            let body = model.bodyRect
            let deviceTop = Self.deviceTop(in: size.height, deviceHeight: model.totalSize.height)
            topLeft = CGPoint(x: (point.x - body.minX - corner.x * body.width).rounded(),
                              y: (point.y + deviceTop + body.minY + corner.y * body.height).rounded())
        }
        let frame = NSRect(x: topLeft.x, y: topLeft.y - size.height, width: size.width, height: size.height)
        setFrame { window.setFrame(frame, display: true, animate: false) }
        container.needsLayout = true
        container.layoutSubtreeIfNeeded()
        window.invalidateShadow()
        schedulePlacementSave()
    }

    /// Gives the window a frame that is the app's own doing, not the user's
    private func setFrame(_ change: () -> Void) {
        settingFrame = true
        change()
        settingFrame = false
        appliedFrame = window?.frame
        matchedSize = window?.frame.size
    }

    // MARK: Place

    /// The first time the window is shown, and when another device takes over the wireless
    /// window: where that device's window was left
    func placeIfNeeded() {
        let key = session.placementKey
        if !placed {
            // before the first frame the device has the shape of a placeholder
            place(settling: session.state != .live)
            placed = true
        } else if key != placementKey {
            // What was changed until now belongs to the device before this one, whose shape the
            // window still has.
            savePlacement()
            if settings.windowPlacement(for: key) != nil {
                place(settling: session.state != .live)
            } else {
                // Without a place of its own the new device stays where the window is, and
                // nothing is kept for it until the user changes the window again. Only a window
                // that was still to be fitted to its device, for want of a place, is fitted to
                // this one instead.
                remembersPlacement = false
                if keptPlacement != nil { placePending = false }
            }
        }
        placementKey = key
    }

    /// where the window of the device it was placed for was left, if that is kept
    private var keptPlacement: WindowPlacement? {
        placementKey.flatMap { settings.windowPlacement(for: $0) }
    }

    /// the displays there are now, the main one first
    private static func displays() -> [WindowPlacement.Display] {
        NSScreen.screens.map { WindowPlacement.Display(frame: $0.frame, visibleFrame: $0.visibleFrame) }
    }

    /// whether any of the window lies on a display
    private var isOnADisplay: Bool {
        guard let window else { return true }
        return WindowPlacement.display(under: window.frame, of: Self.displays()) != nil
    }

    /// Brings a window that lies on no display any more onto one, at the size it has. Hidden
    /// while it presented, it was not moved when its display went away. Where the app puts it
    /// is not what is kept for the device (see `remembersPlacement`).
    private func bringIntoView() {
        guard let window else { return }
        let lost = WindowPlacement(zoom: zoom, topLeft: CGPoint(x: window.frame.minX, y: window.frame.maxY),
                                   size: contentSize(for: layout(for: zoom)), display: .zero)
        let spot = lost.resolved(on: Self.displays(), overhang: 0, minZoom: Self.zoomRange.lowerBound) {
            contentSize(for: layout(for: $0))
        }
        zoom = spot.zoom
        remembersPlacement = false
        applyLayout(holding: .windowCornerAt(spot.topLeft))
    }

    /// Puts the window where the device's window was left, or else fits it to the display and
    /// centers it. `settling`: the device's shape is not known yet, see `placePending`. While
    /// the window presents, this only notes that its place is still to be taken.
    private func place(settling: Bool) {
        guard let window else { return }
        guard presentation == nil else {
            // hidden while it presents, the window is put there when the presentation ends
            placePending = true
            return
        }
        placePending = settling
        guard let saved = settings.windowPlacement(for: session.placementKey) else {
            remembersPlacement = false
            zoom = fittingZoom(maxZoom: 1)
            applyLayout()
            setFrame { window.center() }
            return
        }
        // the device in use most recently stays first in the list
        settings.rememberWindowPlacement(saved, for: session.placementKey)
        let spot = saved.resolved(on: Self.displays(), overhang: Self.railGap + MirrorToolRail.width,
                                  minZoom: Self.zoomRange.lowerBound) { contentSize(for: layout(for: $0)) }
        zoom = spot.zoom
        // brought into view or made smaller, it is not where the user left it
        remembersPlacement = spot.zoom == saved.zoom && spot.topLeft == saved.topLeft
        applyLayout(holding: .windowCornerAt(spot.topLeft))
    }

    /// The device's picture has another shape: its first frame came, or the device was turned
    private func frameSizeChanged() {
        if !settle() { applyLayout() }
    }

    /// Puts the window in its place once the device's shape is known, if it was waiting for
    /// that: with the device's first frame, not with a frame size that is still the one of the
    /// device before it and reaches the window late. Not while it presents: then it is put
    /// there when the presentation ends.
    @discardableResult
    private func settle() -> Bool {
        guard placePending, placed, presentation == nil, session.state == .live else { return false }
        place(settling: false)
        return true
    }

    /// The user gave the window another size or another place: that is what it keeps
    private func userChangedPlacement() {
        remembersPlacement = true
        movedFromOutside = false
        // While it presents, a size command shows nothing of the window: the place where the
        // device's window was left, still to be taken when the presentation ends, is not given
        // up for it. A window that was only to be fitted to its device has no such place.
        if presentation == nil || keptPlacement == nil { placePending = false }
    }

    /// The window has another frame than the app gave it: the user moved it, or the system did
    private func frameChangedFromOutside() {
        guard !settingFrame, placed, let window, window.frame != appliedFrame else { return }
        appliedFrame = window.frame
        // The system moves the windows of a display that went away, and nobody else moves a
        // window that is hidden while it presents: not where the user left it.
        let now = ProcessInfo.processInfo.systemUptime
        if presentation != nil || displaysChanged.map({ now - $0 < displayChangeSpan }) == true {
            remembersPlacement = false
            return
        }
        // a move may come in more than one step: what counts is the wait before the first
        let pending = movedFromOutside ? pendingBeforeMove : placePending
        userChangedPlacement()
        movedFromOutside = true
        pendingBeforeMove = pending
        schedulePlacementSave()
    }

    /// A display was added or removed, or has another size. The window may have been moved for
    /// that just before the app hears of it: that move is not the user's either.
    private func displaysDidChange() {
        let displays = displayFrames()
        guard displays != knownDisplays else { return }
        knownDisplays = displays
        displaysChanged = ProcessInfo.processInfo.systemUptime
        guard movedFromOutside else { return }
        movedFromOutside = false
        remembersPlacement = false
        // nor did that move settle where the window goes once its device's shape is known,
        // which it may be by now
        placePending = pendingBeforeMove
        placementSave?.cancel()
        placementSave = nil
        settle()
    }

    /// A drag changes the frame many times a second: what is kept is where it comes to rest
    private func schedulePlacementSave() {
        placementSave?.cancel()
        guard keepsPlacement else { return }
        let save = DispatchWorkItem { [weak self] in self?.savePlacement() }
        placementSave = save
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: save)
    }

    /// Whether the window's frame is one to keep. Not while it is not in its place yet: until
    /// then it has the shape of a placeholder or of the device before it, or still the whole
    /// frame of that device, and keeping that would lose what was left for this one.
    private var keepsPlacement: Bool { placed && remembersPlacement && !placePending }

    /// Keeps the window's size and place for the next time this device is mirrored
    func savePlacement() {
        placementSave?.cancel()
        placementSave = nil
        movedFromOutside = false
        guard keepsPlacement, let window, let key = placementKey else { return }
        let frame = window.frame
        // The display most of the window lies on. A window that lies on none is kept as that,
        // and brought into view the next time.
        let display = WindowPlacement.display(under: frame, of: Self.displays())?.frame ?? .zero
        settings.rememberWindowPlacement(
            WindowPlacement(zoom: zoom, topLeft: CGPoint(x: frame.minX, y: frame.maxY), size: frame.size,
                            display: display),
            for: key)
    }

    private func layoutSubviews() {
        guard presentation == nil else { return }
        let bounds = container.bounds
        let device = frameView.layoutModel?.totalSize ?? .zero
        frameView.frame = CGRect(x: 0, y: Self.deviceTop(in: bounds.height, deviceHeight: device.height),
                                 width: device.width, height: device.height)
        let rail = railSize
        railView.frame = CGRect(x: device.width + Self.railGap, y: ((bounds.height - rail.height) / 2).rounded(),
                                width: rail.width, height: rail.height)
        if let screen = frameView.layoutModel?.screenRect {
            let rect = screen.offsetBy(dx: frameView.frame.minX, dy: frameView.frame.minY)
            // room for the badge of remote control and a notice of a few lines
            hudView.frame = CGRect(x: rect.minX, y: rect.maxY - 130, width: rect.width, height: 130)
        }
        container.refreshTrackingArea()
        DispatchQueue.main.async { [weak self] in self?.window?.invalidateShadow() }
    }

    // MARK: Presentation

    func togglePresentation() {
        presentation == nil ? enterPresentation() : exitPresentation(reshow: true)
    }

    private func enterPresentation() {
        guard let screen = window?.screen ?? NSScreen.main else { return }
        chrome.styleOpen = false
        let presentation = PresentationWindow(screen: screen)
        presentation.onExit = { [weak self] in self?.exitPresentation(reshow: true) }
        self.presentation = presentation
        frameView.allowsResize = false
        frameView.removeFromSuperview()
        presentation.embed(frameView)
        presentation.content.frame = CGRect(origin: .zero, size: screen.frame.size)
        presentation.content.setBackground(style: settings.style, scale: screen.backingScaleFactor)
        window?.orderOut(nil)
        presentation.makeKeyAndOrderFront(nil)
        if frameView.acceptsFirstResponder { presentation.makeFirstResponder(frameView) }
        // menu bar appears when the mouse moves to the top edge
        NSApp.presentationOptions = [.hideDock, .autoHideMenuBar]
        NSCursor.setHiddenUntilMouseMoves(true)
        layoutPresentation()
    }

    private func exitPresentation(reshow: Bool) {
        guard let presentation else { return }
        self.presentation = nil
        frameView.allowsResize = true
        frameView.layer?.shadowOpacity = 0
        frameView.removeFromSuperview()
        container.addSubview(frameView, positioned: .below, relativeTo: hudView)
        presentation.orderOut(nil)
        NSApp.presentationOptions = []
        if placed, placePending {
            // The window's place is still to be taken: it could not be while it presented, or
            // the device's first frame is still to come. With that frame it is taken once more.
            place(settling: session.state != .live)
        } else if placed, !isOnADisplay {
            bringIntoView()
        } else {
            applyLayout()
        }
        if reshow {
            window?.makeKeyAndOrderFront(nil)
            if frameView.acceptsFirstResponder { window?.makeFirstResponder(frameView) }
        }
    }

    private func layoutPresentation() {
        guard let presentation else { return }
        let bounds = presentation.content.bounds
        let unit = layout(for: 1).totalSize
        let fit = min(bounds.height * 0.9 / max(1, unit.height), bounds.width * 0.9 / max(1, unit.width))
        let model = layout(for: fit)
        frameView.layoutModel = model
        frameView.frame = CGRect(x: ((bounds.width - model.totalSize.width) / 2).rounded(),
                                 y: ((bounds.height - model.totalSize.height) / 2).rounded(),
                                 width: model.totalSize.width, height: model.totalSize.height)
        applyPresentationShadow()
    }

    private func applyPresentationShadow() {
        guard let layer = frameView.layer else { return }
        let on = settings.style.shadow
        layer.shadowColor = NSColor.black.cgColor
        layer.shadowOpacity = on ? 0.45 : 0
        layer.shadowRadius = on ? 30 : 0
        layer.shadowOffset = CGSize(width: 0, height: -12)
        // fixed outline: otherwise Core Animation recomputes the shadow on every video frame
        layer.shadowPath = on ? frameView.layoutModel?.silhouettePath : nil
    }

    private func refreshPresentationBackground() {
        guard let presentation else { return }
        presentation.content.setBackground(style: settings.style,
                                           scale: presentation.screen?.backingScaleFactor ?? 2)
        applyPresentationShadow()
    }

    // MARK: Control

    /// Turn control on/off (iPhone: start the agent on the device)
    func toggleControl() {
        guard let control = session.control else {
            NSSound.beep()
            return
        }
        // from now on it is the user's control: a failure is shown as an alert again
        userActsOnControl()
        switch session.controlState {
        case .ready, .starting: control.stop()
        default: control.start()
        }
    }

    /// The user works with the device in the window: from now on a failure of its control is
    /// theirs, shown as an alert again (`MirrorSession.controlStartedRemotely`), also when the
    /// remote API started the control
    func userActsOnControl() {
        session.controlStartedRemotely = false
    }

    private func controlStateChanged(_ state: ControlState?) {
        let ready = state == .ready
        frameView.onTouch = ready ? { [weak self] phase, point in
            guard let self, let target = self.devicePoint(point) else { return }
            self.userActsOnControl()
            self.session.control?.touch(phase, at: target)
        } : nil
        frameView.onScroll = ready ? { [weak self] event, point in
            guard let self, let target = self.devicePoint(point) else { return }
            self.userActsOnControl()
            self.session.control?.scroll(at: target, dx: event.scrollingDeltaX, dy: event.scrollingDeltaY,
                                         precise: event.hasPreciseScrollingDeltas)
        } : nil
        frameView.onMiddleClick = ready ? { [weak self] in
            self?.userActsOnControl()
            self?.session.control?.press(.home)
        } : nil
        frameView.onKey = ready ? { [weak self] event in
            guard let self else { return false }
            if self.presentation != nil, event.keyCode == 53 {   // Esc ends the presentation
                if event.type == .keyDown { self.exitPresentation(reshow: true) }
                return true
            }
            let taken = self.session.control?.key(event) ?? false
            if taken { self.userActsOnControl() }
            return taken
        } : nil
        frameView.onPaste = ready ? { [weak self] in
            guard let text = NSPasteboard.general.string(forType: .string) else {
                NSSound.beep()
                return
            }
            self?.userActsOnControl()
            self?.session.control?.paste(text)
        } : nil
        if ready, let window = presentation ?? window, window.isKeyWindow {
            window.makeFirstResponder(frameView)
        }
        if case let .failed(message) = state {
            if session.controlStartedRemotely {
                // The remote API started it: a modal alert would hold the main thread, and with it
                // every call of the API, until someone at the Mac answers it. The caller gets the
                // message as the tool's error; the window says it for a while, without taking the
                // keyboard from the user's app.
                Log.error("\(session.deviceName) can't be controlled (started by the remote API): \(message)")
                let line = message.split(whereSeparator: \.isNewline).joined(separator: " ")
                session.showToast(String(localized: "\(session.deviceName) can’t be controlled: \(line)"), seconds: 8)
                return
            }
            // the alert is an ordinary window: above another app's full screen it would wait
            // unseen on a desktop, so the app comes to the front with it
            if window is MirrorPanel { NSApp.activate(ignoringOtherApps: true) }
            let alert = NSAlert()
            alert.messageText = String(localized: "\(session.deviceName) can’t be controlled")
            alert.informativeText = message
            presentAlert(alert)
        }
    }

    /// Point in the device image → screen coordinates 0…1 (the video fills the screen, "aspect fill")
    private func devicePoint(_ point: CGPoint) -> CGPoint? {
        guard let screen = frameView.layoutModel?.screenRect, screen.width > 0, screen.height > 0 else { return nil }
        let video = session.frameSize == .zero ? screen.size : session.frameSize
        let scale = max(screen.width / video.width, screen.height / video.height)
        let shown = CGSize(width: video.width * scale, height: video.height * scale)
        let x = (point.x - screen.midX + shown.width / 2) / shown.width
        let y = (point.y - screen.midY + shown.height / 2) / shown.height
        return CGPoint(x: min(max(x, 0), 1), y: min(max(y, 0), 1))
    }

    // MARK: Drag & Drop

    private func dragScreenshot(with event: NSEvent) {
        guard let url = session.screenshotFileForDragging(withFrame: settings.showFrame),
              let image = NSImage(contentsOf: url) else {
            NSSound.beep()
            return
        }
        let item = NSDraggingItem(pasteboardWriter: url as NSURL)
        let size = frameView.bounds.size
        let fitted = NSSize(width: size.width * 0.5,
                            height: size.width * 0.5 * image.size.height / max(1, image.size.width))
        let origin = frameView.convert(event.locationInWindow, from: nil)
        item.setDraggingFrame(NSRect(x: origin.x - fitted.width / 2, y: origin.y - fitted.height / 2,
                                     width: fitted.width, height: fitted.height), contents: image)
        frameView.beginDraggingSession(with: [item], event: event, source: frameView)
    }

    private func updatePlaceholder(_ state: MirrorSession.State) {
        switch state {
        case .live:
            frameView.placeholder.isHidden = true
        case .connecting:
            frameView.placeholder.isHidden = false
            frameView.placeholder.stringValue = session.kind == .wireless
                ? String(localized: "Waiting for video …")
                : String(localized: "Connecting …\nUnlock the device if needed")
        case let .disconnected(reason):
            frameView.placeholder.isHidden = false
            frameView.placeholder.stringValue = reason ?? String(localized: "Disconnected")
        }
    }
}

/// Window content (flipped, transparent); reports whether the mouse is over it
private final class ContainerView: NSView {
    var onLayout: (() -> Void)?
    var onHover: ((Bool) -> Void)?
    private var trackingArea: NSTrackingArea?
    private(set) var mouseInside = false

    override var isFlipped: Bool { true }

    override func layout() {
        super.layout()
        onLayout?()
    }

    func refreshTrackingArea() {
        if let trackingArea { removeTrackingArea(trackingArea) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        mouseInside = true
        onHover?(true)
    }

    override func mouseExited(with event: NSEvent) {
        mouseInside = false
        onHover?(false)
    }
}

/// Menu item with a closure
final class ActionMenuItem: NSMenuItem, NSMenuItemValidation {
    private let handler: () -> Void
    private let available: Bool

    init(_ title: String, key: String = "", state on: Bool? = nil, enabled: Bool = true,
         _ handler: @escaping () -> Void) {
        self.handler = handler
        available = enabled
        super.init(title: title, action: #selector(run), keyEquivalent: key)
        target = self
        if let on { state = on ? .on : .off }
    }

    required init(coder: NSCoder) { fatalError() }

    @objc private func run() { handler() }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool { available }

    static func submenu(_ title: String, _ menu: NSMenu) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.submenu = menu
        return item
    }
}
