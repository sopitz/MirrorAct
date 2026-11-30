// SPDX-License-Identifier: GPL-3.0-or-later
import AppKit
import SwiftUI

/// Actions of the mirror window (tool rail, style panel, context menu)
struct MirrorActions {
    var close: () -> Void
    var present: () -> Void
    var zoomIn: () -> Void
    var zoomOut: () -> Void
    var actualSize: () -> Void
    var lifeSize: () -> Void
    var pixelPerfect: () -> Void
    var fitToScreen: () -> Void
    var saveScreenshot: () -> Void
    var copyScreenshot: () -> Void
    var screenshotFile: () -> URL?
    var toggleRecording: () -> Void
    var disconnect: () -> Void
    /// Control on/off and device buttons (only for controllable devices)
    var toggleControl: () -> Void = {}
    var press: (DeviceButton) -> Void = { _ in }
    /// Copy the text on the screen; translate it in place on/off
    var copyText: () -> Void = {}
    var toggleTranslation: () -> Void = {}
}

/// Visibility of the tools
@MainActor
final class MirrorChrome: ObservableObject {
    @Published var hovering = false
    @Published var styleOpen = false
}

/// Vertical tool rail to the right of the device; appears when the mouse is over the window
struct MirrorToolRail: View {
    static let width: CGFloat = 66

    @ObservedObject var session: MirrorSession
    @ObservedObject var chrome: MirrorChrome
    @ObservedObject var settings = AppSettings.shared
    let actions: MirrorActions

    private var visible: Bool { chrome.hovering || chrome.styleOpen || settings.alwaysShowTools }

    var body: some View {
        VStack(spacing: 2) {
            RailButton(symbol: "xmark", title: String(localized: "Close"), small: true, action: actions.close)
                .padding(.bottom, 4)
                .railItem(visible)
            controlButtons
            recordButton
            RailButton(symbol: "camera.fill", title: String(localized: "Photo"),
                       help: String(localized: "Click: screenshot to the Desktop · ⌥-click: copy · Drag: straight into an app"),
                       action: {
                           NSEvent.modifierFlags.contains(.option) ? actions.copyScreenshot() : actions.saveScreenshot()
                       })
                .onDrag { screenshotProvider() }
                .railItem(visible)
            // only with the setting "Experimental features" (`FeatureGate`)
            if settings.featureGate.railItems.contains(.copyText) {
                RailButton(symbol: "text.viewfinder", title: String(localized: "Text"),
                           help: String(localized: "Copy the text on the screen (⌥⌘T)"), action: actions.copyText)
                    .railItem(visible)
            }
            if settings.featureGate.railItems.contains(.translate) {
                RailButton(symbol: "character.bubble", title: String(localized: "Translate"),
                           help: String(localized: "Translate the text on the screen in place (⇧⌘T) – language under Settings"),
                           active: session.isTranslating, action: actions.toggleTranslation)
                    .railItem(visible)
            }
            RailButton(symbol: session.muted ? "speaker.slash.fill" : "speaker.wave.2.fill",
                       title: session.muted ? String(localized: "Muted") : String(localized: "Sound")) {
                session.muted.toggle()
                settings.playAudio = !session.muted
            }
            .railItem(visible)
            RailButton(symbol: settings.alwaysOnTop ? "pin.fill" : "pin", title: String(localized: "On Top"),
                       help: String(localized: "Keep on top (⌘T)"), active: settings.alwaysOnTop) {
                settings.alwaysOnTop.toggle()
            }
            .railItem(visible)
            RailButton(symbol: "arrow.up.left.and.arrow.down.right", title: String(localized: "Full Screen"),
                       help: String(localized: "Present full screen (⌃⌘F, Esc to exit)"), action: actions.present)
                .railItem(visible)
            RailButton(symbol: "paintpalette.fill", title: String(localized: "Style"), active: chrome.styleOpen) {
                chrome.styleOpen.toggle()
            }
            .popover(isPresented: $chrome.styleOpen, arrowEdge: .trailing) {
                // The rail's dark color scheme also reaches the popover's content; make the popover
                // itself dark too, otherwise light mode shows light text on a light panel
                StylePanel(session: session, actions: actions)
                    .preferredColorScheme(.dark)
            }
            .railItem(visible)
            if let url = session.lastExport {
                lastFileButton(url)
                    .padding(.top, 4)
                    .railItem(visible)
            }
        }
        .padding(.vertical, 8)
        .frame(width: Self.width)
        .background(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .fill(.regularMaterial)
                .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.12), lineWidth: 0.5))
                .shadow(color: .black.opacity(0.25), radius: 8, y: 3)
                .opacity(visible ? 1 : 0)
        )
        .background(WindowDragArea().allowsHitTesting(visible))
        .animation(.easeOut(duration: 0.18), value: visible)
        .environment(\.colorScheme, .dark)
    }

    /// Device buttons (Back, Home, Apps) or the switch that turns on control
    @ViewBuilder private var controlButtons: some View {
        if let control = session.control, let state = session.controlState {
            if state == .ready {
                HStack(spacing: 0) {
                    ForEach(control.buttons.prefix(3)) { button in
                        NavButton(glyph: control.glyph(for: button), title: button.title) { actions.press(button) }
                    }
                }
                .padding(.bottom, 4)
                .railItem(visible)
            } else if state == .starting {
                VStack(spacing: 3) {
                    ProgressView().controlSize(.small).frame(height: 20)
                    Text("Starting …").font(.system(size: 9.5, weight: .medium))
                }
                .frame(width: 54, height: 48)
                .help(String(localized: "Starting control on the device …"))
                .railItem(visible)
            } else {
                RailButton(symbol: "hand.tap", title: String(localized: "Control"),
                           help: String(localized: "Control the device with mouse and keyboard (⌥⌘C)"),
                           action: actions.toggleControl)
                    .railItem(visible)
            }
        }
    }

    /// stays visible while recording
    private var recordButton: some View {
        Group {
            if let start = session.recordingStartedAt {
                TimelineView(.periodic(from: start, by: 1)) { context in
                    RailButton(symbol: "stop.circle.fill", title: Self.elapsed(from: start, to: context.date),
                               help: String(localized: "Stop recording (⌘R)"), tint: .red, action: actions.toggleRecording)
                }
                .background(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .fill(.regularMaterial)
                        .opacity(visible ? 0 : 1)
                )
            } else {
                RailButton(symbol: "record.circle", title: String(localized: "Record"), help: String(localized: "Record video (⌘R)"),
                           action: actions.toggleRecording)
                    .railItem(visible)
            }
        }
    }

    private func lastFileButton(_ url: URL) -> some View {
        RailButton(symbol: url.pathExtension == "mov" ? "film" : "photo", title: String(localized: "Latest"),
                   help: String(localized: "\(url.lastPathComponent) – drag to share, click to edit"), tint: .accentColor) {
            if let editable = session.lastEditable {
                AppModel.shared.openEditor(urls: [editable])
            } else {
                NSWorkspace.shared.activateFileViewerSelecting([url])
            }
        }
        .onDrag { NSItemProvider(contentsOf: url) ?? NSItemProvider() }
        .contextMenu {
            if let editable = session.lastEditable {
                Button("Edit …") { AppModel.shared.openEditor(urls: [editable]) }
            }
            Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
        }
    }

    private func screenshotProvider() -> NSItemProvider {
        guard let url = actions.screenshotFile() else { return NSItemProvider() }
        return NSItemProvider(contentsOf: url) ?? NSItemProvider()
    }

    static func elapsed(from start: Date, to now: Date) -> String {
        let seconds = max(0, Int(now.timeIntervalSince(start)))
        return seconds >= 3600
            ? String(format: "%d:%02d:%02d", seconds / 3600, seconds / 60 % 60, seconds % 60)
            : String(format: "%02d:%02d", seconds / 60, seconds % 60)
    }
}

extension View {
    /// Show/hide a tool; not clickable while hidden
    func railItem(_ visible: Bool) -> some View {
        opacity(visible ? 1 : 0).allowsHitTesting(visible)
    }
}

/// small device button (three side by side in the tool rail)
private struct NavButton: View {
    let glyph: DeviceButton.Glyph
    let title: String
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: glyph.symbol)
                .font(.system(size: 11, weight: .semibold))
                .rotationEffect(.degrees(glyph.rotation))
                .frame(width: 18, height: 26)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(Color.white.opacity(hovering ? 0.14 : 0))
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(title)
    }
}

/// Button with a symbol and a short label
struct RailButton: View {
    let symbol: String
    let title: String
    var help: String?
    var small = false
    var active = false
    var tint: Color?
    let action: () -> Void
    @State private var hovering = false

    init(symbol: String, title: String, help: String? = nil, small: Bool = false, active: Bool = false,
         tint: Color? = nil, action: @escaping () -> Void) {
        self.symbol = symbol
        self.title = title
        self.help = help
        self.small = small
        self.active = active
        self.tint = tint
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            VStack(spacing: 3) {
                Image(systemName: symbol)
                    .font(.system(size: small ? 11 : 17, weight: .medium))
                    .frame(height: small ? 14 : 20)
                if !small {
                    Text(title)
                        .font(.system(size: 9.5, weight: .medium))
                        .monospacedDigit()
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                }
            }
            .foregroundStyle(tint ?? (active ? Color.accentColor : Color.primary))
            .frame(width: small ? 26 : 54, height: small ? 26 : 48)
            .background(
                RoundedRectangle(cornerRadius: small ? 13 : 12, style: .continuous)
                    .fill(Color.white.opacity(hovering ? 0.14 : (active ? 0.08 : 0)))
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(help ?? title)
    }
}

/// Style panel: everything about the look, one click away
struct StylePanel: View {
    @ObservedObject var session: MirrorSession
    @ObservedObject var settings = AppSettings.shared
    let actions: MirrorActions
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            header
            group(String(localized: "Size")) {
                HStack(spacing: 6) {
                    tile(String(localized: "Life-\nsize"), symbol: "ruler", action: actions.lifeSize)
                    tile(String(localized: "Pixel-\nperfect"), symbol: "square.grid.3x3", action: actions.pixelPerfect)
                    tile(String(localized: "Point-\nperfect"), symbol: "iphone", action: actions.actualSize)
                    tile(String(localized: "Fit to\nscreen"), symbol: "arrow.up.and.down", action: actions.fitToScreen)
                }
            }
            group(String(localized: "Device")) {
                Picker("", selection: $settings.showFrame) {
                    Text("With frame").tag(true)
                    Text("Screen only").tag(false)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                HStack(spacing: 8) {
                    ForEach(BezelColor.allCases) { color in
                        Button { settings.style.bezelColor = color } label: {
                            Circle()
                                .fill(Color(nsColor: color.swatch))
                                .frame(width: 22, height: 22)
                                .overlay(Circle().strokeBorder(Color.black.opacity(0.25), lineWidth: 0.5))
                                .padding(2)
                                .overlay(Circle().strokeBorder(Color.accentColor,
                                                               lineWidth: settings.style.bezelColor == color ? 2 : 0))
                        }
                        .buttonStyle(.plain)
                        .help(color.title)
                    }
                }
                .opacity(settings.showFrame ? 1 : 0.35)
                .disabled(!settings.showFrame)
            }
            group(String(localized: "Background for photos, videos and full screen")) {
                LazyVGrid(columns: Array(repeating: GridItem(.fixed(38), spacing: 6), count: 6), spacing: 6) {
                    backgroundTile(selected: settings.style.background == .transparent, help: String(localized: "Transparent")) {
                        Checkerboard()
                    } action: { setBackground(.transparent) }
                    ForEach(GradientPreset.allCases) { preset in
                        backgroundTile(selected: settings.style.background == .gradient && settings.style.gradient == preset,
                                       help: preset.title) {
                            LinearGradient(colors: [Color(nsColor: preset.colors.0.nsColor), Color(nsColor: preset.colors.1.nsColor)],
                                           startPoint: .topLeading, endPoint: .bottomTrailing)
                        } action: {
                            settings.style.gradient = preset
                            setBackground(.gradient)
                        }
                    }
                    backgroundTile(selected: settings.style.background == .color, help: String(localized: "Color")) {
                        Color(nsColor: settings.style.color.nsColor)
                    } action: { setBackground(.color) }
                    backgroundTile(selected: settings.style.background == .image, help: String(localized: "Custom image")) {
                        Image(systemName: "photo").font(.system(size: 14)).foregroundStyle(.secondary)
                    } action: { setBackground(.image) }
                }
                if settings.style.background == .color {
                    ColorPicker("Color", selection: Binding(
                        get: { Color(nsColor: settings.style.color.nsColor) },
                        set: { settings.style.color = RGBA(NSColor($0)) }), supportsOpacity: false)
                }
                HStack {
                    Text("Padding").frame(width: 62, alignment: .leading)
                    Slider(value: $settings.style.padding, in: 0...0.5)
                }
                HStack {
                    Toggle("Shadow", isOn: $settings.style.shadow)
                    Spacer()
                    Text("Aspect ratio")
                    Picker("Aspect ratio", selection: $settings.style.aspect) {
                        ForEach(CanvasAspect.allCases) { Text($0.title).tag($0) }
                    }
                    .labelsHidden()
                    .fixedSize()
                }
            }
            Divider()
            HStack {
                Toggle("Always show tools", isOn: $settings.alwaysShowTools)
                    .toggleStyle(.checkbox)
                Spacer()
                Button("All Settings …") {
                    AppSettings.shared.defaults.set("design", forKey: "settingsTab")
                    openSettings()
                }
                .buttonStyle(.link)
            }
            .font(.system(size: 11))
        }
        .padding(16)
        .frame(width: 320)
    }

    private var header: some View {
        HStack(spacing: 10) {
            Image(systemName: session.profile.family == .iPad ? "ipad" : session.profile.family == .android ? "smartphone" : "iphone")
                .font(.system(size: 24, weight: .light))
            VStack(alignment: .leading, spacing: 1) {
                Text(session.deviceName).font(.system(size: 13, weight: .semibold))
                HStack(spacing: 4) {
                    Image(systemName: session.kind == .wireless ? "wifi" : "cable.connector")
                        .font(.system(size: 9, weight: .semibold))
                    Text(session.subtitle)
                }
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
            }
            Spacer()
            if session.kind == .wireless {
                Button("Disconnect", action: actions.disconnect)
                    .controlSize(.small)
            }
        }
    }

    private func group<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(title.uppercased())
                .font(.system(size: 9.5, weight: .semibold))
                .foregroundStyle(.secondary)
            content()
        }
    }

    private func tile(_ title: String, symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 4) {
                Image(systemName: symbol).font(.system(size: 15))
                Text(title)
                    .font(.system(size: 9.5))
                    .multilineTextAlignment(.center)
                    .lineLimit(2)
            }
            .frame(maxWidth: .infinity, minHeight: 54)
            .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Color.primary.opacity(0.07)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func backgroundTile<Content: View>(selected: Bool, help: String, @ViewBuilder content: () -> Content,
                                               action: @escaping () -> Void) -> some View {
        Button(action: action) {
            content()
                .frame(width: 38, height: 38)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(selected ? Color.accentColor : Color.primary.opacity(0.15), lineWidth: selected ? 2 : 0.5))
        }
        .buttonStyle(.plain)
        .help(help)
    }

    /// when switching away from "Transparent", preset padding and shadow
    private func setBackground(_ kind: BackgroundKind) {
        var style = settings.style
        if style.background == .transparent, kind != .transparent, style.padding == 0 {
            style.padding = 0.12
            style.shadow = true
        }
        if kind == .image, style.imagePath == nil {
            let panel = NSOpenPanel()
            panel.allowedContentTypes = [.image]
            panel.message = String(localized: "Choose background image")
            guard panel.runModal() == .OK, let url = panel.url else { return }
            let target = AppSettings.shared.supportDirectory
                .appendingPathComponent("Hintergrund-\(UUID().uuidString.prefix(8)).\(url.pathExtension)")
            style.imagePath = (try? FileManager.default.copyItem(at: url, to: target)) != nil ? target.path : url.path
        }
        style.background = kind
        settings.style = style
    }
}

/// short notices at the bottom of the device ("saved" …), and above them, while a program acts
/// on the device through the remote API, a small badge that says so; lets clicks through
struct MirrorHUD: View {
    @ObservedObject var session: MirrorSession

    var body: some View {
        VStack(spacing: 6) {
            Spacer()
            if session.isRemotelyControlled {
                Label {
                    Text("Remote control")
                } icon: {
                    Image(systemName: "dot.radiowaves.left.and.right")
                        .foregroundStyle(Color.accentColor)
                }
                .font(.system(size: 10.5, weight: .semibold))
                .padding(.horizontal, 9)
                .padding(.vertical, 4)
                .background(Capsule().fill(.regularMaterial))
                .environment(\.colorScheme, .dark)
                .transition(.opacity)
            }
            if let toast = session.toast {
                Text(toast)
                    .font(.system(size: 12, weight: .medium))
                    .multilineTextAlignment(.center)
                    .lineLimit(4)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    // a capsule on one line; a notice of several lines keeps its corners round
                    .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(.regularMaterial))
                    .environment(\.colorScheme, .dark)
                    .padding(.horizontal, 10)
                    .transition(.opacity.combined(with: .move(edge: .bottom)))
            }
        }
        .padding(.bottom, 14)
        .frame(maxWidth: .infinity)
        .animation(.easeOut(duration: 0.2), value: session.toast)
        .animation(.easeOut(duration: 0.2), value: session.isRemotelyControlled)
    }
}

/// NSHostingView that doesn't intercept clicks
final class PassthroughHostingView<Content: View>: NSHostingView<Content> {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// Area for dragging the borderless window
struct WindowDragArea: NSViewRepresentable {
    final class DragView: NSView {
        override func mouseDown(with event: NSEvent) { window?.performDrag(with: event) }
    }

    func makeNSView(context: Context) -> NSView { DragView() }
    func updateNSView(_ nsView: NSView, context: Context) {}
}
