// SPDX-License-Identifier: GPL-3.0-or-later
import AppKit

/// Draws the chassis, holds the video view and the notch/Dynamic Island above it.
final class DeviceFrameView: NSView, NSDraggingSource {
    let videoView = VideoDisplayView(frame: .zero)
    private let cutoutView = CutoutView(frame: .zero)
    let placeholder = NSTextField(labelWithString: "")

    /// Dragging the device's outline resizes the window, at every edge and corner (`ResizeRing`).
    /// `delta` is the way the mouse went since the drag began, y down.
    var onResizeDrag: ((_ phase: NSEvent.Phase, _ zone: ResizeZone, _ delta: CGSize) -> Void)?
    /// off while the device is not in a window of its own shape (the presentation)
    var allowsResize = true
    /// which way the window can still go, for the cursors: both, or one at its smallest or largest
    var resizeDirections: NSCursor.FrameResizeDirection.Set = .all {
        didSet { if resizeDirections != oldValue { window?.invalidateCursorRects(for: self) } }
    }
    /// where the mouse is on the screen (y up)
    var mouseLocation: () -> CGPoint = { NSEvent.mouseLocation }
    /// how far the mouse goes while a button is only clicked: no drag of the outline yet
    static let clickSlack: CGFloat = 2
    var onMagnify: ((CGFloat) -> Void)?
    /// ⌥-drag: drag out a screenshot as a file
    var onDragOut: ((NSEvent) -> Void)?
    /// Right-click
    var menuProvider: (() -> NSMenu?)?

    /// Device control (nil = display only): click/drag, scroll and middle-click on the
    /// screen, keys and paste. Points in this view's coordinates.
    var onTouch: ((TouchPhase, CGPoint) -> Void)?
    var onScroll: ((NSEvent, CGPoint) -> Void)?
    var onMiddleClick: (() -> Void)?
    var onKey: ((NSEvent) -> Bool)?
    var onPaste: (() -> Void)?

    private func isOnScreen(_ point: CGPoint) -> Bool {
        layoutModel?.screenPath.contains(point) == true
    }

    var bezelColor: BezelColor = .graphite {
        didSet { if bezelColor != oldValue { needsDisplay = true } }
    }

    var layoutModel: FrameLayout? {
        didSet {
            needsLayout = true
            needsDisplay = true
            cutoutView.layoutModel = layoutModel
        }
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        addSubview(videoView)
        addSubview(cutoutView)
        placeholder.textColor = NSColor(white: 1, alpha: 0.55)
        placeholder.font = .systemFont(ofSize: 13, weight: .medium)
        placeholder.alignment = .center
        placeholder.maximumNumberOfLines = 3
        placeholder.lineBreakMode = .byWordWrapping
        addSubview(placeholder)
        followMouse()
    }

    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    override var acceptsFirstResponder: Bool { onKey != nil }

    /// a click on the inactive window also reaches the device right away, and one on the
    /// outline resizes right away, as on the edge of a window
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        guard let event else { return false }
        let point = convert(event.locationInWindow, from: nil)
        if resizeZone(at: point) != nil { return true }
        return onTouch != nil && isOnScreen(point)
    }

    /// Without a frame the strip that resizes lies on the video. A click there belongs to this
    /// view, which is then also the one asked whether the click counts on an inactive window.
    override func hitTest(_ point: NSPoint) -> NSView? {
        let hit = super.hitTest(point)
        guard let hit, hit !== self, let superview else { return hit }
        return resizeZone(at: convert(point, from: superview)) != nil ? self : hit
    }

    override func layout() {
        super.layout()
        guard let model = layoutModel else { return }
        videoView.frame = model.screenRect
        if let radius = model.uniformScreenRadius {
            // equal corners: the layer's own corner radius, cheaper for live video than a mask
            videoView.screenPath = nil
            videoView.cornerRadius = radius
        } else {
            var toVideo = CGAffineTransform(translationX: -model.screenRect.minX, y: -model.screenRect.minY)
            videoView.cornerRadius = 0
            videoView.screenPath = model.screenPath.copy(using: &toVideo)
        }
        cutoutView.frame = bounds
        let inset = model.screenRect.insetBy(dx: 24, dy: 0)
        let height: CGFloat = 60
        placeholder.frame = CGRect(x: inset.minX, y: model.screenRect.midY - height / 2,
                                   width: max(10, inset.width), height: height)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let model = layoutModel, let ctx = NSGraphicsContext.current?.cgContext else { return }
        model.drawChassis(in: ctx, color: bezelColor)
    }

    // MARK: Resizing

    /// The part of the device's outline at `point` that resizes the window; nil elsewhere
    func resizeZone(at point: CGPoint) -> ResizeZone? {
        guard allowsResize, onResizeDrag != nil, let model = layoutModel else { return nil }
        return ResizeRing(layout: model, controlling: onTouch != nil).zone(at: point)
    }

    /// The part of the outline a press at `point` drags. None with ⌘ held: a ⌘-drag moves the
    /// window from anywhere on the device.
    func resizeZone(for event: NSEvent, at point: CGPoint) -> ResizeZone? {
        event.modifierFlags.contains(.command) ? nil : resizeZone(at: point)
    }

    private func cursor(for zone: ResizeZone) -> NSCursor {
        let position: NSCursor.FrameResizePosition
        switch zone {
        case .topLeft: position = .topLeft
        case .top: position = .top
        case .topRight: position = .topRight
        case .left: position = .left
        case .right: position = .right
        case .bottomLeft: position = .bottomLeft
        case .bottom: position = .bottom
        case .bottomRight: position = .bottomRight
        }
        return .frameResize(position: position, directions: resizeDirections)
    }

    /// the part of the outline whose cursor shows; nil while the cursor is not one of this view's
    private(set) var cursorZone: ResizeZone?
    /// set while the outline is dragged: the cursor is the dragged part's wherever the mouse is
    private var dragsOutline = false
    private var mouseArea: NSTrackingArea?

    /// Follows the mouse within the device, from scratch.
    ///
    /// The strip that resizes follows the rounded corners, which cursor rectangles cannot: the
    /// cursor is set as the mouse moves. The area is always active, so a window that is not the
    /// key one gets the moves as well. While another app is in front the system keeps that app's
    /// cursor, whatever is set here: the arrow stays an arrow there, and the first click on the
    /// outline resizes all the same.
    private func followMouse() {
        if let mouseArea { removeTrackingArea(mouseArea) }
        let area = NSTrackingArea(rect: .zero,
                                  options: [.mouseMoved, .mouseEnteredAndExited, .cursorUpdate, .activeAlways,
                                            .inVisibleRect],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        mouseArea = area
    }

    /// where the mouse is by now, in this view's coordinates
    private var mouseNow: CGPoint? {
        guard let window else { return nil }
        return convert(window.convertPoint(fromScreen: mouseLocation()), from: nil)
    }

    private func updateCursor(at point: CGPoint) {
        let zone = resizeZone(at: point)
        if let zone {
            cursor(for: zone).set()
        } else if cursorZone != nil {
            NSCursor.arrow.set()
        }
        guard zone != cursorZone else { return }
        cursorZone = zone
        // the cursor rectangle follows (`resetCursorRects`)
        window?.invalidateCursorRects(for: self)
    }

    /// AppKit sets the arrow again whenever it rebuilds the window's cursor rectangles: when the
    /// window becomes the key one, when something in it changes. While the mouse is on the outline
    /// this view is one such rectangle, with the cursor of that part, so the rebuild sets the
    /// same cursor. The outline under a mouse at rest is looked up again on the way.
    override func resetCursorRects() {
        super.resetCursorRects()
        if !dragsOutline, let mouseNow { cursorZone = resizeZone(at: mouseNow) }
        if let cursorZone { addCursorRect(visibleRect, cursor: cursor(for: cursorZone)) }
    }

    override func mouseMoved(with event: NSEvent) {
        updateCursor(at: convert(event.locationInWindow, from: nil))
    }

    // The mouse entering or leaving can be old news: what piles up while the outline is dragged,
    // the window changing under the mouse, is handled after the drag, and the latest first. The
    // cursor goes by where the mouse is now.
    override func mouseEntered(with event: NSEvent) {
        if let mouseNow { updateCursor(at: mouseNow) }
    }

    override func mouseExited(with event: NSEvent) {
        if let mouseNow { updateCursor(at: mouseNow) }
    }

    override func cursorUpdate(with event: NSEvent) {
        let point = mouseNow ?? convert(event.locationInWindow, from: nil)
        if resizeZone(at: point) != nil || cursorZone != nil {
            updateCursor(at: point)
        } else {
            super.cursorUpdate(with: event)
        }
    }

    /// Follows the mouse until it is released; where the outline goes is up to `onResizeDrag`
    private func trackResize(of zone: ResizeZone, from press: NSEvent) {
        guard let onResizeDrag, let window else { return }
        // The global place of the mouse: the window moves under it while an edge at the top or
        // on the left is dragged, so a place within the window would follow the window. The way
        // counts from where the button went down, not from where the mouse is by now: a press
        // on an inactive window arrives late, and the mouse has gone on meanwhile.
        let start = window.convertPoint(toScreen: press.locationInWindow)
        // AppKit would set the arrow again each time the window changes under the mouse
        window.disableCursorRects()
        defer { window.enableCursorRects() }
        cursor(for: zone).set()
        cursorZone = zone
        dragsOutline = true
        onResizeDrag(.began, zone, .zero)
        // A click is no drag, also when the hand moves the mouse a point while it presses: the
        // window would count as resized by the user from then on.
        var dragging = false
        while let next = window.nextEvent(matching: [.leftMouseDragged, .leftMouseUp]) {
            let now = mouseLocation()
            // the screen's y runs up
            var delta = CGSize(width: now.x - start.x, height: start.y - now.y)
            dragging = dragging || hypot(delta.width, delta.height) > Self.clickSlack
            if !dragging { delta = .zero }
            if next.type == .leftMouseUp {
                onResizeDrag(.ended, zone, delta)
                break
            }
            onResizeDrag(.changed, zone, delta)
            cursor(for: zone).set()
        }
        dragsOutline = false
        // AppKit goes by the entering and leaving it has handled, and after a drag that is old
        // news (see `mouseEntered`). Measured on macOS 27.2: no move reached this view any more
        // until the mouse had left the device and come back. A new area starts from where the
        // mouse is.
        followMouse()
        if let mouseNow { updateCursor(at: mouseNow) }
    }

    // MARK: Mouse

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        if event.modifierFlags.contains(.option), let onDragOut {
            onDragOut(event)
            return
        }
        if let zone = resizeZone(for: event, at: point) {
            trackResize(of: zone, from: event)
            return
        }
        if let onTouch, !event.modifierFlags.contains(.command), isOnScreen(point) {
            // touch: track until release (⌘-drag moves the window)
            window?.makeFirstResponder(self)
            onTouch(.began, point)
            while let next = window?.nextEvent(matching: [.leftMouseDragged, .leftMouseUp]) {
                let location = convert(next.locationInWindow, from: nil)
                if next.type == .leftMouseUp {
                    onTouch(.ended, location)
                    break
                }
                onTouch(.moved, location)
            }
            return
        }
        window?.performDrag(with: event)
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        menuProvider?()
    }

    override func magnify(with event: NSEvent) {
        onMagnify?(event.magnification)
    }

    override func scrollWheel(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        guard let onScroll, isOnScreen(point) else {
            super.scrollWheel(with: event)
            return
        }
        onScroll(event, point)
    }

    override func otherMouseDown(with event: NSEvent) {
        guard event.buttonNumber == 2, let onMiddleClick, isOnScreen(convert(event.locationInWindow, from: nil)) else {
            super.otherMouseDown(with: event)
            return
        }
        onMiddleClick()
    }

    override func keyDown(with event: NSEvent) {
        if onKey?(event) != true { super.keyDown(with: event) }
    }

    override func keyUp(with event: NSEvent) {
        if onKey?(event) != true { super.keyUp(with: event) }
    }

    /// ⌘V: paste the Mac's clipboard on the device (only if it can be controlled)
    @objc func paste(_ sender: Any?) {
        onPaste?()
    }

    override func responds(to selector: Selector!) -> Bool {
        if selector == #selector(paste(_:)) { return onPaste != nil }
        return super.responds(to: selector)
    }

    func draggingSession(_ session: NSDraggingSession,
                         sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        .copy
    }
}

/// Notch / Dynamic Island above the video
private final class CutoutView: NSView {
    var layoutModel: FrameLayout? { didSet { needsDisplay = true } }

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        guard let model = layoutModel, let ctx = NSGraphicsContext.current?.cgContext else { return }
        model.drawCutout(in: ctx)
    }
}
