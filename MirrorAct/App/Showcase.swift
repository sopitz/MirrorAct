// SPDX-License-Identifier: GPL-3.0-or-later
#if DEBUG
import AppKit
import SwiftUI

/// Images for the README from the app's real views (debug builds only).
/// The app draws its own windows into images; the iPhone image comes from the running
/// mirroring (otherwise a test image). Settings → Remote is drawn with a made-up token.
///   MirrorAct --showcase <folder>             without a device, with a test image
///   running app: DistributedNotification "io.github.sopitz.MirrorAct.showcase", userInfo["dir"]
@MainActor
enum Showcase {
    static let notification = Notification.Name("io.github.sopitz.MirrorAct.showcase")
    /// Pixels per point of the pictures: that of the pictures in docs/, whatever the displays are
    nonisolated static let defaultScale: CGFloat = 2

    static func install() {
        DistributedNotificationCenter.default().addObserver(forName: notification, object: nil, queue: .main) { note in
            let dir = (note.userInfo?["dir"] as? String) ?? NSTemporaryDirectory() + "MirrorAct-Showcase"
            MainActor.assumeIsolated { export(to: URL(fileURLWithPath: dir)) }
        }
    }

    /// session: session whose image is used (default: the frontmost mirror window)
    /// scale: pixels per point of every picture, independent of the displays attached
    static func export(to dir: URL, session chosen: MirrorSession? = nil, scale: CGFloat = defaultScale) {
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let live = chosen ?? AppModel.shared.keyMirror?.session
        let screen = live?.sink.latest.flatMap(FrameRenderer.cgImage(from:))
            ?? RenderTest.testScreen(size: CGSize(width: 1170, height: 2532))!
        let model = live?.modelIdentifier ?? "iPhone14,2"
        let profile = live?.profile ?? DeviceProfile.forModelIdentifier(model)!

        let session = MirrorSession(id: "showcase", kind: live?.kind ?? .cable,
                                    deviceName: live?.kind == .android ? "Phone" : "iPhone",
                                    modelIdentifier: model, muted: false)
        session.state = .live
        // The rail shows Translate lit while the mirrored session translates: its picture holds
        // the translations. Like the user's own rail, it shows Text and Translate only with the
        // setting "Experimental features" on.
        session.showTranslating(live?.isTranslating ?? false)
        // Show the tool rail's device buttons; afterwards control belongs to the real session again
        let liveControl = live?.control
        session.control = liveControl
        defer {
            if let liveControl {
                session.control = nil
                live?.control = liveControl
            }
        }

        write(mirror(screen: screen, profile: profile, session: session, scale: scale), dir, "mirror.png")
        write(startWindow(scale: scale), dir, "start-window.png")
        write(menuBar(scale: scale), dir, "menu-bar.png")
        if let editor = editor(screen: screen, model: model, scale: scale) { write(editor, dir, "editor.png") }
        write(framed(screen: screen, profile: profile), dir, "framed.png")
        write(remoteSettings(scale: scale), dir, "remote-settings.png")
        Log.info("Showcase: \(dir.path) (live frame: \(live?.sink.latest != nil))")
    }

    // MARK: Shots

    /// Mirror window with tool rail and open style panel on a desktop
    private static func mirror(screen: CGImage, profile: DeviceProfile, session: MirrorSession,
                               scale: CGFloat) -> CGImage? {
        let canvas = CGSize(width: 1400, height: 900)
        let device = deviceImage(screen: screen, profile: profile, height: 780, scale: scale)
        let chrome = MirrorChrome()
        chrome.hovering = true
        let actions = MirrorActions(close: {}, present: {}, zoomIn: {}, zoomOut: {}, actualSize: {}, lifeSize: {},
                                    pixelPerfect: {}, fitToScreen: {}, saveScreenshot: {}, copyScreenshot: {},
                                    screenshotFile: { nil }, toggleRecording: {}, disconnect: {})
        let rail = snapshot(MirrorToolRail(session: session, chrome: chrome, actions: actions).padding(12), scale: scale)
        let panel = snapshot(StylePanel(session: session, actions: actions)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(.regularMaterial))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color.white.opacity(0.12), lineWidth: 0.5))
            .padding(12), scale: scale)

        return compose(canvas, scale: scale) { ctx in
            wallpaper(ctx, canvas)
            guard let device, let rail, let panel else { return }
            let d = size(of: device, scale), r = size(of: rail, scale), p = size(of: panel, scale)
            let width = d.width + 10 + r.width - 24 + 14 + p.width - 24
            let x = (canvas.width - width) / 2
            let deviceRect = CGRect(x: x, y: (canvas.height - d.height) / 2, width: d.width, height: d.height)
            draw(device, in: deviceRect, ctx, shadow: true, scale: scale)
            let railRect = CGRect(x: deviceRect.maxX + 10 - 12, y: deviceRect.midY - r.height / 2, width: r.width, height: r.height)
            draw(rail, in: railRect, ctx, shadow: false, scale: scale)
            let panelRect = CGRect(x: railRect.maxX - 12 + 14 - 12, y: deviceRect.midY - p.height / 2 + 20,
                                   width: p.width, height: p.height)
            draw(panel, in: panelRect, ctx, shadow: true, scale: scale)
        }
    }

    /// The sample devices of the start window and the menu bar
    private static var sampleCards: [DeviceCard.Model] {
        [
            .init(id: "1", name: "iPhone 13 Pro", modelIdentifier: "iPhone14,2", status: String(localized: "Ready via cable"),
                  state: .ready, transport: .cable, cableDevice: nil),
            .init(id: "2", name: "iPhone 16 Pro", modelIdentifier: "iPhone17,1", status: String(localized: "Mirroring wirelessly"),
                  state: .mirroring, transport: .wireless, cableDevice: nil),
            .init(id: "3", name: "iPad Air", modelIdentifier: "iPad13,16", status: String(localized: "Cable not connected"),
                  state: .offline, transport: .cable, cableDevice: nil),
        ]
    }
    private static let sampleStatus = String(localized: "1 device via cable · mirroring wirelessly")
    private static let samplePin = "4826"

    /// Start window with sample devices
    private static func startWindow(scale: CGFloat) -> CGImage? {
        let preview = LauncherView.Preview(cards: sampleCards, status: sampleStatus, pin: samplePin)
        let size = CGSize(width: 760, height: 520)
        guard let content = snapshot(LauncherView(preview: preview), size: size, scale: scale) else { return nil }
        return windowShot(content, size: size, title: nil, canvas: CGSize(width: 960, height: 700), scale: scale)
    }

    /// Menu bar mode: the panel of the menu bar icon with the sample devices, under the menu bar
    private static func menuBar(scale: CGFloat) -> CGImage? {
        let preview = MenuBarView.Preview(cards: sampleCards, status: sampleStatus, pin: samplePin)
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        guard let panel = snapshot(MenuBarView(preview: preview)
            .background(shape.fill(.regularMaterial))
            .overlay(shape.strokeBorder(Color.white.opacity(0.12), lineWidth: 0.5))
            .clipShape(shape), scale: scale),
            let icon = snapshot(Image(systemName: "iphone").font(.system(size: 14)).foregroundStyle(.white)
                .frame(width: 30, height: 22)
                .background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill(Color.white.opacity(0.22))),
                                scale: scale) else { return nil }
        let canvas = CGSize(width: 800, height: 520)
        let barHeight: CGFloat = 28
        let p = size(of: panel, scale), i = size(of: icon, scale)
        // the panel hangs from the icon, its left edge a little left of the icon's
        let panelRect = CGRect(x: (canvas.width - p.width) / 2, y: barHeight + 6, width: p.width, height: p.height)
        let iconRect = CGRect(x: panelRect.minX + 8, y: (barHeight - i.height) / 2, width: i.width, height: i.height)
        return compose(canvas, scale: scale) { ctx in
            wallpaper(ctx, canvas)
            ctx.setFillColor(CGColor(gray: 0, alpha: 0.28))
            ctx.fill(CGRect(x: 0, y: 0, width: canvas.width, height: barHeight))
            draw(icon, in: iconRect, ctx, shadow: false, scale: scale)
            draw(panel, in: panelRect, ctx, shadow: true, scale: scale)
        }
    }

    /// Editor with a screenshot on a gradient
    private static func editor(screen: CGImage, model: String, scale: CGFloat) -> CGImage? {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("iPhone Screenshot.png")
        guard FrameRenderer.writePNG(screen, to: file), let document = EditorDocument(urls: [file]) else { return nil }
        document.modelSelection = model
        document.showFrame = true
        document.style = FrameStyle(bezelColor: .naturalTitanium, background: .gradient, gradient: .evening,
                                    padding: 0.14, shadow: true, aspect: .landscape16x9)
        document.refresh()
        let size = CGSize(width: 1120, height: 700)
        guard let content = snapshot(EditorView(document: document), size: size, scale: scale) else { return nil }
        return windowShot(content, size: size, title: String(localized: "Edit – \(document.title)"),
                          canvas: CGSize(width: 1320, height: 900), scale: scale)
    }

    /// A made-up token for the picture of Settings → Remote, never a real one (the page shows it
    /// masked anyway)
    static let exampleToken = RemoteToken.prefix + "EXAMPLE-only-for-the-README-picture-0000000"

    /// Settings → Remote with the API on for this Mac, port 8790 and the made-up token, in a
    /// window titled like the tab, on a canvas 800 points (1600 pixels at 2x) wide. Neither the
    /// settings nor the keychain are read or changed.
    private static func remoteSettings(scale: CGFloat) -> CGImage? {
        let port = AppSettings.defaultRemoteAPIPort
        let preview = RemoteSettingsView.Preview(port: port, network: false, state: .listening(port: UInt16(port)),
                                                 token: exampleToken)
        let view = RemoteSettingsView(preview: preview)
            .frame(width: SettingsView.width)
            .fixedSize(horizontal: false, vertical: true)
        guard let content = snapshot(view, scale: scale) else { return nil }
        let page = size(of: content, scale)
        return windowShot(content, size: page, title: String(localized: "Remote"),
                          canvas: CGSize(width: 800, height: page.height + 28 + 160), scale: scale)
    }

    /// Result: screenshot with frame, gradient and shadow (16:9)
    private static func framed(screen: CGImage, profile: DeviceProfile) -> CGImage? {
        FrameRenderer.render(screen: screen, profile: profile, showFrame: true,
                             style: FrameStyle(bezelColor: .naturalTitanium, background: .gradient, gradient: .ocean,
                                               padding: 0.16, shadow: true, aspect: .landscape16x9))
    }

    // MARK: Building blocks

    /// Device in its frame at the requested height (points), rendered at `scale` pixels per point
    private static func deviceImage(screen: CGImage, profile: DeviceProfile, height: CGFloat, scale: CGFloat) -> CGImage? {
        let source = CGSize(width: screen.width, height: screen.height)
        let unit = FrameLayout(profile: profile, screenSize: source, showFrame: true).totalSize
        let factor = height * scale / unit.height
        let target = CGSize(width: (source.width * factor).rounded(), height: (source.height * factor).rounded())
        let resized = EditorDocument.downscaled(screen, maxSide: max(target.width, target.height))
        return FrameRenderer.render(screen: resized, profile: profile, showFrame: true,
                                    style: FrameStyle(bezelColor: AppSettings.shared.style.bezelColor))
    }

    /// Draws a real SwiftUI view, native controls included, at `scale` pixels per point
    static func snapshot<V: View>(_ view: V, size: CGSize? = nil, scale: CGFloat) -> CGImage? {
        capture(NSHostingView(rootView: view.environment(\.colorScheme, .dark)), size: size, scale: scale)
    }

    /// Draws a view in an invisible window at `scale` pixels per point (its fitting size when
    /// `size` is nil), laid out and drawn as on a display of that scale, whatever the displays
    /// attached are. NSView.cacheDisplay asks AppKit views to draw into the bitmap at its own
    /// scale, but takes what SwiftUI drew (text, symbols, shapes) from its layers, whose scale
    /// is the window's backingScaleFactor: with a window on a 1x display a 2x bitmap alone gets
    /// a blurred enlargement of them.
    static func capture(_ view: NSView, size: CGSize? = nil, scale: CGFloat) -> CGImage? {
        let window = FixedScaleWindow(scale: scale, contentRect: CGRect(origin: .zero, size: size ?? view.fittingSize))
        window.isOpaque = false
        window.backgroundColor = .clear
        window.appearance = NSAppearance(named: .darkAqua)
        window.contentView = view
        // measured in the window, where SwiftUI rounds to the pixels of `scale`
        if size == nil { window.setContentSize(view.fittingSize) }
        window.setFrameOrigin(NSPoint(x: -20000, y: -20000))
        window.orderFrontRegardless()
        defer { window.orderOut(nil) }
        RunLoop.current.run(until: Date().addingTimeInterval(0.6))
        view.layoutSubtreeIfNeeded()

        let bounds = view.bounds
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int((bounds.width * scale).rounded(.up)),
                                         pixelsHigh: Int((bounds.height * scale).rounded(.up)), bitsPerSample: 8,
                                         samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                         bytesPerRow: 0, bitsPerPixel: 0) else { return nil }
        rep.size = bounds.size
        view.cacheDisplay(in: bounds, to: rep)
        return rep.cgImage
    }

    /// SwiftUI takes the scale it lays out at and draws its layers at from the window's
    /// backingScaleFactor, which this window reports as `scale` instead of its screen's.
    private final class FixedScaleWindow: NSWindow {
        private let scale: CGFloat

        init(scale: CGFloat, contentRect: CGRect) {
            self.scale = scale
            super.init(contentRect: contentRect, styleMask: [.borderless], backing: .buffered, defer: false)
        }

        override var backingScaleFactor: CGFloat { scale }
    }

    /// Window content with corners, title bar and shadow on the desktop
    private static func windowShot(_ content: CGImage, size: CGSize, title: String?, canvas: CGSize,
                                   scale: CGFloat) -> CGImage? {
        let titleHeight: CGFloat = title == nil ? 0 : 28
        let frame = CGRect(x: (canvas.width - size.width) / 2, y: (canvas.height - size.height - titleHeight) / 2,
                           width: size.width, height: size.height + titleHeight)
        return compose(canvas, scale: scale) { ctx in
            wallpaper(ctx, canvas)
            let path = CGPath(roundedRect: frame, cornerWidth: 12, cornerHeight: 12, transform: nil)
            ctx.saveGState()
            ctx.setShadow(offset: CGSize(width: 0, height: -14 * scale), blur: 40 * scale,
                          color: CGColor(gray: 0, alpha: 0.55))
            ctx.addPath(path)
            ctx.setFillColor(CGColor(gray: 0.12, alpha: 1))
            ctx.fillPath()
            ctx.restoreGState()
            ctx.saveGState()
            ctx.addPath(path)
            ctx.clip()
            if let title {
                ctx.setFillColor(CGColor(gray: 0.17, alpha: 1))
                ctx.fill(CGRect(x: frame.minX, y: frame.minY, width: frame.width, height: titleHeight))
                let text = NSAttributedString(string: title, attributes: [
                    .font: NSFont.systemFont(ofSize: 13, weight: .semibold),
                    .foregroundColor: NSColor(white: 0.85, alpha: 1)])
                let bounds = text.size()
                drawText(text, at: CGPoint(x: frame.midX - bounds.width / 2, y: frame.minY + (titleHeight - bounds.height) / 2), ctx)
            }
            draw(content, in: CGRect(x: frame.minX, y: frame.minY + titleHeight, width: size.width, height: size.height), ctx,
                 shadow: false, scale: scale)
            ctx.restoreGState()
            ctx.addPath(path)
            ctx.setStrokeColor(CGColor(gray: 1, alpha: 0.12))
            ctx.setLineWidth(1)
            ctx.strokePath()
            for (i, color) in [CGColor(srgbRed: 1, green: 0.37, blue: 0.34, alpha: 1),
                               CGColor(srgbRed: 1, green: 0.74, blue: 0.18, alpha: 1),
                               CGColor(srgbRed: 0.16, green: 0.79, blue: 0.25, alpha: 1)].enumerated() {
                ctx.setFillColor(color)
                ctx.fillEllipse(in: CGRect(x: frame.minX + 14 + CGFloat(i) * 20, y: frame.minY + 8, width: 12, height: 12))
            }
        }
    }

    private static func wallpaper(_ ctx: CGContext, _ size: CGSize) {
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        let base = CGGradient(colorsSpace: space, colors: [
            CGColor(srgbRed: 0.09, green: 0.32, blue: 0.40, alpha: 1),
            CGColor(srgbRed: 0.20, green: 0.16, blue: 0.38, alpha: 1),
            CGColor(srgbRed: 0.42, green: 0.20, blue: 0.36, alpha: 1)] as CFArray, locations: [0, 0.6, 1])!
        ctx.drawLinearGradient(base, start: .zero, end: CGPoint(x: size.width, y: size.height), options: [])
        let glow = CGGradient(colorsSpace: space, colors: [
            CGColor(srgbRed: 0.35, green: 0.85, blue: 0.80, alpha: 0.35),
            CGColor(srgbRed: 0.35, green: 0.85, blue: 0.80, alpha: 0)] as CFArray, locations: [0, 1])!
        ctx.drawRadialGradient(glow, startCenter: CGPoint(x: size.width * 0.25, y: size.height * 0.2), startRadius: 0,
                               endCenter: CGPoint(x: size.width * 0.25, y: size.height * 0.2), endRadius: size.width * 0.6,
                               options: [])
    }

    /// Drawing surface in points (top left, y down), `scale` pixels per point
    private static func compose(_ size: CGSize, scale: CGFloat, _ draw: (CGContext) -> Void) -> CGImage? {
        let width = Int(size.width * scale), height = Int(size.height * scale)
        guard let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.translateBy(x: 0, y: CGFloat(height))
        ctx.scaleBy(x: scale, y: -scale)
        ctx.interpolationQuality = .high
        draw(ctx)
        return ctx.makeImage()
    }

    private static func size(of image: CGImage, _ scale: CGFloat) -> CGSize {
        CGSize(width: CGFloat(image.width) / scale, height: CGFloat(image.height) / scale)
    }

    private static func draw(_ image: CGImage, in rect: CGRect, _ ctx: CGContext, shadow: Bool, scale: CGFloat) {
        ctx.saveGState()
        if shadow {
            ctx.setShadow(offset: CGSize(width: 0, height: -12 * scale), blur: 36 * scale, color: CGColor(gray: 0, alpha: 0.5))
        }
        ctx.translateBy(x: rect.minX, y: rect.maxY)
        ctx.scaleBy(x: 1, y: -1)
        ctx.draw(image, in: CGRect(origin: .zero, size: rect.size))
        ctx.restoreGState()
    }

    private static func drawText(_ text: NSAttributedString, at point: CGPoint, _ ctx: CGContext) {
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: true)
        text.draw(at: point)
        NSGraphicsContext.restoreGraphicsState()
    }

    private static func write(_ image: CGImage?, _ dir: URL, _ name: String) {
        guard let image else {
            Log.error("Showcase: \(name) failed")
            return
        }
        FrameRenderer.writePNG(image, to: dir.appendingPathComponent(name))
    }
}
#endif
