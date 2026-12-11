// SPDX-License-Identifier: GPL-3.0-or-later
import AppKit
import SwiftUI

/// The panel of the menu bar icon in menu bar mode (`MenuBarMode`, issue #46): what the start
/// window shows, as a list, and the way to the app's windows
struct MenuBarView: View {
    static let width: CGFloat = 320
    static let rowHeight: CGFloat = 46
    /// rows shown before the list scrolls
    static let visibleRows = 6

    @ObservedObject private var model = AppModel.shared
    @ObservedObject private var usb = AppModel.shared.usb
    @ObservedObject private var android = AppModel.shared.android
    @ObservedObject private var settings = AppSettings.shared
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettings
    /// closes the panel: it would otherwise stay open over the window a row brings up
    @Environment(\.dismiss) private var dismiss

    /// fixed content for the picture in the README, otherwise the real devices
    struct Preview {
        var cards: [DeviceCard.Model]
        var status: String
        var pin: String
    }
    var preview: Preview?

    var body: some View {
        let cards = preview?.cards ?? DeviceList.cards(model: model, settings: settings)
        VStack(alignment: .leading, spacing: 0) {
            header
                .padding(.horizontal, 14)
                .padding(.top, 14)
                .padding(.bottom, 8)
            if !cards.isEmpty {
                deviceList(cards)
                    .padding(.horizontal, 6)
                separator
            }
            MenuBarWirelessSection(receiverName: settings.receiverName, pin: preview?.pin ?? settings.pin,
                                   usesPin: settings.peerToPeer, state: preview == nil ? model.receiverState : .ready) {
                model.restartReceiver()
            }
            .padding(.horizontal, 14)
            separator
            actions
                .padding(.horizontal, 6)
                .padding(.bottom, 6)
        }
        .frame(width: Self.width)
        .background { if preview == nil { MenuBarPanelReporter() } }
    }

    private var header: some View {
        HStack(spacing: 10) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .frame(width: 32, height: 32)
            VStack(alignment: .leading, spacing: 1) {
                Text("MirrorAct")
                    .font(.system(size: 14, weight: .bold, design: .rounded))
                Text(preview?.status ?? DeviceList.statusLine(model: model))
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
    }

    private var separator: some View {
        Divider()
            .padding(.horizontal, 14)
            .padding(.vertical, 6)
    }

    @ViewBuilder
    private func deviceList(_ cards: [DeviceCard.Model]) -> some View {
        let rows = VStack(spacing: 0) {
            ForEach(cards) { card in
                MenuBarDeviceRow(model: card, action: action(for: card))
            }
        }
        if cards.count > Self.visibleRows {
            // half a row more than fits says that the list goes on
            ScrollView { rows }
                .frame(height: (CGFloat(Self.visibleRows) + 0.5) * Self.rowHeight)
        } else {
            rows
        }
    }

    private var actions: some View {
        VStack(spacing: 0) {
            MenuBarActionRow("Connect a Device …", systemImage: "plus.circle") { showGuide(.apple) }
            MenuBarActionRow("Edit Screenshot or Video …", systemImage: "wand.and.stars") {
                dismiss()
                // the open panel runs modally: let the click end first
                DispatchQueue.main.async { model.openEditorPanel() }
            }
            MenuBarActionRow("Open Start Window", systemImage: "macwindow") { openStartWindow() }
            MenuBarActionRow("Settings …", systemImage: "gearshape") {
                MenuBarMode.shared.windowWillOpen()
                openSettings()
                NSApp.activate(ignoringOtherApps: true)
                dismiss()
            }
            Divider()
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
            MenuBarActionRow("Quit MirrorAct", systemImage: "power") { NSApp.terminate(nil) }
        }
    }

    // MARK: Actions

    /// What clicking a device does: mirror it or show its window; the guide for a device that is
    /// not connected; nothing for a wireless one, which the iPhone connects itself
    private func action(for card: DeviceCard.Model) -> (() -> Void)? {
        guard preview == nil else { return {} }
        if let device = card.androidDevice {
            return { bringForward { model.openAndroidDevice(device) } }
        }
        if let device = card.cableDevice {
            return { bringForward { model.openCableDevice(device) } }
        }
        switch card.transport {
        case .wireless:
            return card.state == .mirroring ? { bringForward { model.showWirelessMirror() } } : nil
        case .android:
            return { showGuide(.android) }
        case .cable:
            return { showGuide(.apple) }
        }
    }

    /// Opening a device can end in an alert (USB debugging not allowed, no camera access) that
    /// runs modally: the app comes to the front first, so the alert is not left behind the app
    /// that was in front, and the click ends before the alert runs
    private func bringForward(_ open: @escaping () -> Void) {
        MenuBarMode.shared.windowWillOpen()
        NSApp.activate(ignoringOtherApps: true)
        dismiss()
        DispatchQueue.main.async(execute: open)
    }

    private func showGuide(_ platform: ConnectGuide.Platform) {
        model.guideRequest = platform
        openStartWindow()
    }

    private func openStartWindow() {
        MenuBarMode.shared.windowWillOpen()
        openWindow(id: MirrorActApp.launcherID)
        NSApp.activate(ignoringOtherApps: true)
        dismiss()
    }
}

// MARK: - Rows

struct MenuBarDeviceRow: View {
    let model: DeviceCard.Model
    let action: (() -> Void)?
    @State private var hovering = false

    var body: some View {
        Button { action?() } label: {
            HStack(spacing: 10) {
                DeviceThumbnail(modelIdentifier: model.modelIdentifier, seed: model.name,
                                dimmed: model.state == .offline)
                    .frame(width: 30, height: 38)
                VStack(alignment: .leading, spacing: 2) {
                    Text(model.name)
                        .font(.system(size: 13, weight: .semibold))
                        .lineLimit(1)
                    HStack(spacing: 4) {
                        Image(systemName: model.symbol)
                            .font(.system(size: 9, weight: .bold))
                        Text(model.status)
                            .lineLimit(1)
                    }
                    .font(.system(size: 11))
                    .foregroundStyle(model.statusColor)
                }
                Spacer(minLength: 4)
                if hovering, action != nil, model.state != .offline {
                    Text(model.state == .mirroring ? String(localized: "Show") : String(localized: "Mirror"))
                        .font(.system(size: 11, weight: .semibold))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 3)
                        .background(Capsule().fill(Color.accentColor))
                        .foregroundStyle(.white)
                }
            }
            .padding(.horizontal, 8)
            .frame(height: MenuBarView.rowHeight)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Color.primary.opacity(hovering && action != nil ? 0.08 : 0)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
    }
}

struct MenuBarActionRow: View {
    private let title: LocalizedStringKey
    private let systemImage: String
    private let action: () -> Void
    @State private var hovering = false

    init(_ title: LocalizedStringKey, systemImage: String, action: @escaping () -> Void) {
        self.title = title
        self.systemImage = systemImage
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: systemImage)
                    .font(.system(size: 12))
                    .frame(width: 18)
                    .foregroundStyle(.secondary)
                Text(title)
                    .font(.system(size: 13))
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 8)
            .frame(height: 26)
            .background(RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(Color.primary.opacity(hovering ? 0.08 : 0)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
    }
}

// MARK: - Wireless

struct MenuBarWirelessSection: View {
    let receiverName: String
    let pin: String
    let usesPin: Bool
    let state: AppModel.ReceiverState
    let restart: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: "wifi")
                    .font(.system(size: 11, weight: .semibold))
                Text("Wireless")
                    .font(.system(size: 12, weight: .semibold))
                Circle()
                    .fill(state == .ready ? Color.green : Color.red)
                    .frame(width: 7, height: 7)
                Spacer()
            }
            if state == .ready {
                HStack(alignment: .bottom, spacing: 8) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Choose in Control Center:")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                        Text("“\(receiverName)”")
                            .font(.system(size: 13, weight: .semibold))
                            .lineLimit(1)
                            .minimumScaleFactor(0.7)
                    }
                    Spacer(minLength: 0)
                    if usesPin {
                        VStack(alignment: .trailing, spacing: 1) {
                            Text("CODE")
                                .font(.system(size: 9, weight: .semibold))
                                .foregroundStyle(.secondary)
                            Text(pin.map(String.init).joined(separator: " "))
                                .font(.system(size: 20, weight: .semibold, design: .monospaced))
                        }
                    }
                }
            } else {
                HStack {
                    Text(state == .stopped ? String(localized: "Wireless receiver off") : String(localized: "Receiver failed – see the log"))
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 8)
                    Button("Restart", action: restart)
                        .controlSize(.small)
                }
            }
        }
    }
}

/// Tells `MenuBarMode` which window is the menu bar's panel: it keeps no Dock icon
private struct MenuBarPanelReporter: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { Reporter() }
    func updateNSView(_ nsView: NSView, context: Context) {}

    private final class Reporter: NSView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let window { MenuBarMode.shared.menuBarPanel = window }
        }
    }
}
