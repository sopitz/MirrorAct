// SPDX-License-Identifier: GPL-3.0-or-later
import AppKit
import AVFoundation
import Combine
import UniformTypeIdentifiers

/// Central coordinator: devices, AirPlay receiver, mirror windows
@MainActor
final class AppModel: ObservableObject {
    static let shared = AppModel()

    enum ReceiverState: Equatable {
        case stopped
        case ready
        case failed(Int32)
    }

    let settings = AppSettings.shared
    let usb = USBDeviceMonitor()
    let receiver = AirPlayReceiver()
    let android = AndroidDeviceMonitor()

    @Published private(set) var receiverState: ReceiverState = .stopped
    @Published private(set) var activeWirelessClient: AirPlayReceiver.Client?
    @Published var pinRequested = false
    /// The connect guide the menu bar asked for; the start window shows it and clears this
    @Published var guideRequest: ConnectGuide.Platform?

    private var controllers: [String: MirrorWindowController] = [:] {
        didSet {
            openSessionIDs = Set(controllers.keys)
            observeKeyMirror()
        }
    }
    @Published private(set) var openSessionIDs: Set<String> = []
    /// whether the mirror the Device menu acts on translates, for the check mark in the menu bar
    @Published private(set) var keyMirrorIsTranslating = false
    private var keyMirrorChanges: AnyCancellable?
    private var captures: [String: USBCaptureSession] = [:]
    private weak var wirelessSession: MirrorSession?
    private var cancellables: Set<AnyCancellable> = []

    var keyMirror: MirrorWindowController? { Self.keyMirror(among: Array(controllers.values)) }

    /// the presenting mirror window, otherwise the active one, otherwise any
    static func keyMirror(among controllers: [MirrorWindowController]) -> MirrorWindowController? {
        controllers.first { $0.isPresenting } ?? controllers.first { $0.window?.isKeyWindow == true }
            ?? controllers.first
    }

    /// The menu bar shows the state of the key mirror: it changes with the key window and with
    /// the translating of any open session.
    private func observeKeyMirror() {
        let translating = controllers.values.map { $0.session.$isTranslating.map { _ in () } }
        keyMirrorChanges = Publishers.MergeMany(translating)
            .merge(with: NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification).map { _ in () })
            // @Published announces a change before it is made: read the state afterwards
            .receive(on: DispatchQueue.main)
            .sink { [weak self] in self?.updateKeyMirrorIsTranslating() }
        updateKeyMirrorIsTranslating()
    }

    private func updateKeyMirrorIsTranslating() {
        let translating = keyMirror?.session.isTranslating ?? false
        if translating != keyMirrorIsTranslating { keyMirrorIsTranslating = translating }
    }

    func isMirroring(cableDevice id: String) -> Bool { openSessionIDs.contains("usb:\(id)") }

    func start() {
        usb.start()
        usb.$devices.sink { [weak self] devices in
            guard let self else { return }
            for device in devices {
                self.settings.remember(.init(key: device.id, transport: .cable, name: device.name,
                                             modelIdentifier: self.settings.modelIdentifier(forDeviceNamed: device.name),
                                             lastSeen: Date()))
            }
        }.store(in: &cancellables)

        receiver.audio.recordTap = { [weak receiver] sample in receiver?.sink?.recordAudio(sample) }
        receiver.onClient = { [weak self] client in self?.wirelessClientConnected(client) }
        receiver.onConnectionLost = { [weak self] in self?.wirelessDisconnected() }
        receiver.onConnectionCount = { [weak self] count in
            if count == 0, self?.wirelessSession?.state == .live { self?.wirelessDisconnected() }
        }
        receiver.onPin = { [weak self] _ in
            self?.pinRequested = true
            self?.wirelessSession?.state = .disconnected(String(localized: "Enter this code on the iPhone: \(AppSettings.shared.pin)"))
        }
        receiver.onSourceSize = { [weak self] size in
            if size.width > 0, size.height > 0 { self?.wirelessSession?.sourcePixelSize = size }
        }
        restartReceiver()
        startAndroid()
    }

    // MARK: Wireless (AirPlay)

    func restartReceiver() {
        let config = AirPlayReceiver.Config(
            name: settings.receiverName.isEmpty ? "MirrorAct" : settings.receiverName,
            deviceID: settings.receiverDeviceID,
            keyfile: settings.supportDirectory.appendingPathComponent("airplay.pem").path,
            streamHeight: settings.streamHeight,
            maxFPS: settings.maxFPS,
            hevc: settings.hevc,
            peerToPeer: settings.peerToPeer,
            pin: settings.pinNumber)
        let result = receiver.start(config)
        receiverState = result == 0 ? .ready : .failed(result)
    }

    func disconnectWireless() {
        receiver.disconnect()
    }

    /// Brings the window of the wireless mirroring to the front, if there is one
    func showWirelessMirror() {
        guard let id = wirelessSession?.id else { return }
        controllers[id]?.present()
    }

    private func wirelessClientConnected(_ client: AirPlayReceiver.Client) {
        settings.remember(.init(key: client.deviceID, transport: .wireless, name: client.name,
                                modelIdentifier: client.model, lastSeen: Date()))
        activeWirelessClient = client
        pinRequested = false

        if let session = wirelessSession, let controller = controllers[session.id] {
            session.placementKey = Self.wirelessPlacementKey(client)
            session.deviceName = client.name
            session.modelIdentifier = client.model
            session.state = .connecting
            session.sink.clear()
            receiver.sink = session.sink
            controller.present()
            return
        }

        let session = MirrorSession(id: "airplay", kind: .wireless, deviceName: client.name,
                                    modelIdentifier: client.model, muted: !settings.playAudio)
        session.placementKey = Self.wirelessPlacementKey(client)
        session.audioSampleRate = AACAudioPlayer.Format.airPlay.sampleRate
        session.onMuteChange = { [weak self] muted in self?.receiver.audio.muted = muted }
        session.onClose = { [weak self, weak session] in
            // closing ends the connection: don't keep the agent running on the iPhone
            session?.control?.end()
            guard let self else { return }
            self.receiver.sink = nil
            self.receiver.disconnect()
            self.activeWirelessClient = nil
        }
        receiver.audio.muted = session.muted
        receiver.sink = session.sink
        wirelessSession = session
        session.control = IOSControl(session: session)
        let controller = MirrorWindowController(session: session)
        controllers[session.id] = controller
        controller.present()
    }

    /// One window serves every device that connects wirelessly; each has its own size and place
    private static func wirelessPlacementKey(_ client: AirPlayReceiver.Client) -> String {
        "airplay:\(client.deviceID)"
    }

    private func wirelessDisconnected() {
        activeWirelessClient = nil
        // frames still in the decoder would mark the window live again; a new connection reattaches it
        receiver.sink = nil
        guard let session = wirelessSession else { return }
        session.stopRecording()
        // nothing is connected anymore: turn control off and stop the agent on the iPhone
        session.control?.end()
        if case .disconnected = session.state { return }
        session.state = .disconnected(String(localized: "Disconnected – choose “\(settings.receiverName)” on the iPhone again"))
        session.sink.clear()
    }

    // MARK: Cable (USB)

    /// `activating` false: opened by the remote API, which must not take the keyboard from the
    /// user's app or stop in a dialog on the Mac (it checks the camera and microphone access
    /// itself). `completion`, for the remote API: once the window is open, or why it is not.
    func openCableDevice(_ device: USBDeviceMonitor.Device, activating: Bool = true,
                         completion: ((Result<Void, Error>) -> Void)? = nil) {
        let key = "usb:\(device.id)"
        if let controller = controllers[key] {
            controller.present(activating: activating)
            completion?(.success(()))
            return
        }
        Task {
            guard await USBCaptureSession.requestAccess() else {
                if activating { showCameraAccessAlert() }
                completion?(.failure(RemoteToolError(.notReady, "MirrorAct has no camera access.")))
                return
            }
            startCapture(device, key: key, activating: activating, completion: completion)
        }
    }

    private func startCapture(_ device: USBDeviceMonitor.Device, key: String, activating: Bool,
                              completion: ((Result<Void, Error>) -> Void)?) {
        guard let captureDevice = usb.captureDevice(for: device.id) else {
            if activating { NSSound.beep() }
            completion?(.failure(RemoteToolError(.notFound, "\(device.name) is no longer connected.")))
            return
        }
        let session = MirrorSession(id: key, kind: .cable, deviceName: device.name,
                                    modelIdentifier: settings.modelIdentifier(forDeviceNamed: device.name),
                                    muted: !settings.playAudio)
        let capture = USBCaptureSession()
        capture.muted = session.muted
        let sink = session.sink
        session.audioSampleRate = USBCaptureSession.audioSampleRate
        capture.onFrame = { buffer, time in sink.push(buffer, time: time) }
        capture.onAudio = { sample in sink.recordAudio(sample) }
        capture.onStop = { [weak session] reason in
            session?.stopRecording()
            session?.state = .disconnected(reason ?? String(localized: "Cable disconnected"))
        }
        session.onMuteChange = { [weak capture] muted in capture?.muted = muted }
        session.onClose = { [weak self] in
            capture.stop()
            self?.captures[key] = nil
        }
        do {
            try capture.start(device: captureDevice)
        } catch {
            completion?(.failure(error))
            guard activating else {
                Log.error("\(device.name) can't be opened: \(error.localizedDescription)")
                return
            }
            let alert = NSAlert()
            alert.messageText = String(localized: "\(device.name) can’t be opened")
            alert.informativeText = error.localizedDescription
            alert.runModal()
            return
        }
        captures[key] = capture
        session.control = IOSControl(session: session)
        let controller = MirrorWindowController(session: session)
        controllers[key] = controller
        controller.present(activating: activating)
        completion?(.success(()))

        if session.modelIdentifier == nil {
            Task.detached {
                guard let identifier = DeviceInfoLookup.productType(forDeviceNamed: device.name) else { return }
                await MainActor.run {
                    session.modelIdentifier = identifier
                    AppSettings.shared.remember(.init(key: device.id, transport: .cable, name: device.name,
                                                      modelIdentifier: identifier, lastSeen: Date()))
                }
            }
        }
    }

    private func showCameraAccessAlert() {
        let alert = NSAlert()
        alert.messageText = String(localized: "Camera access required")
        alert.informativeText = String(localized: "macOS provides the screen of an iPhone connected by cable like a camera. Please allow MirrorAct under Privacy & Security → Camera.")
        alert.addButton(withTitle: String(localized: "Open Settings"))
        alert.addButton(withTitle: String(localized: "Cancel"))
        if alert.runModal() == .alertFirstButtonReturn,
           let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Camera") {
            NSWorkspace.shared.open(url)
        }
    }

    // MARK: Android (adb + scrcpy server)

    private var androidClients: [String: ScrcpyClient] = [:]
    private var androidAudio: [String: AACAudioPlayer] = [:]
    private var rememberedAndroid: Set<String> = []

    /// the id of the device's window and session (the remote API names devices by it too)
    static func androidKey(_ device: AndroidDeviceMonitor.Device) -> String { "android:\(device.stableID)" }

    func isMirroring(androidDevice device: AndroidDeviceMonitor.Device) -> Bool {
        openSessionIDs.contains(Self.androidKey(device))
    }

    private func startAndroid() {
        android.start()
        android.$devices.sink { [weak self] devices in
            DispatchQueue.main.async { self?.androidDevicesChanged(devices) }
        }.store(in: &cancellables)
    }

    func stopAndroid() {
        android.stop()
        androidClients.values.forEach { $0.stop() }
        androidClients = [:]
    }

    private func androidDevicesChanged(_ devices: [AndroidDeviceMonitor.Device]) {
        for device in devices where device.state == .ready {
            guard let info = device.info else { continue }
            if rememberedAndroid.insert(device.serial).inserted {
                settings.remember(.init(key: device.stableID, transport: .android, name: info.displayName,
                                        modelIdentifier: "android", lastSeen: Date()))
            }
            // Window still open, device back (cable plugged in again): keep mirroring
            let key = Self.androidKey(device)
            if let controller = controllers[key], androidClients[key] == nil {
                connectAndroid(device, session: controller.session)
            }
        }
        rememberedAndroid.formIntersection(devices.map(\.serial))
    }

    /// `activating` false: opened by the remote API (see `openCableDevice`)
    func openAndroidDevice(_ device: AndroidDeviceMonitor.Device, activating: Bool = true) {
        switch device.state {
        case .ready:
            break
        case .unauthorized:
            guard activating else { return }
            let alert = NSAlert()
            alert.messageText = String(localized: "Allow USB debugging on \(device.name)")
            alert.informativeText = String(localized: "Unlock the phone and tap “Allow” in the dialog “Allow USB debugging?”. If no dialog appears, unplug the cable and connect it again.")
            alert.runModal()
            return
        case .offline:
            if activating { NSSound.beep() }
            return
        }
        guard device.info != nil else {
            // Read the details (name, screen) first, otherwise the window's identifier changes
            Task {
                var loaded = device
                loaded.info = try? await Task.detached { try AndroidDeviceInfo.read(serial: device.serial) }.value
                if loaded.info == nil { loaded.info = AndroidDeviceInfo(model: device.model) }
                openAndroidDevice(loaded, activating: activating)
            }
            return
        }
        let key = Self.androidKey(device)
        if let controller = controllers[key] {
            controller.present(activating: activating)
            return
        }
        let session = MirrorSession(id: key, kind: .android, deviceName: device.name, modelIdentifier: "android",
                                    muted: !settings.playAudio)
        let audio = AACAudioPlayer(format: .android)
        audio.muted = session.muted
        audio.recordTap = { [weak sink = session.sink] sample in sink?.recordAudio(sample) }
        session.audioSampleRate = audio.sampleRate
        session.onMuteChange = { muted in audio.muted = muted }
        androidAudio[key] = audio
        session.onClose = { [weak self] in
            self?.androidClients[key]?.stop()
            self?.androidClients[key] = nil
            self?.androidAudio[key]?.stop()
            self?.androidAudio[key] = nil
        }
        let controller = MirrorWindowController(session: session)
        controllers[key] = controller
        connectAndroid(device, session: session)
        controller.present(activating: activating)
    }

    private func connectAndroid(_ device: AndroidDeviceMonitor.Device, session: MirrorSession) {
        let key = session.id
        var options = ScrcpyClient.Options()
        options.maxFPS = settings.maxFPS
        options.videoBitRate = device.isWireless ? 8_000_000 : 16_000_000
        let client = ScrcpyClient(serial: device.serial, options: options)
        let sink = session.sink
        client.onFrame = { buffer in sink.push(buffer) }
        if let audio = androidAudio[key] {
            client.onAudioConfig = { cookie in audio.setCookie(cookie) }
            client.onAudioPacket = { packet in audio.play(packet) }
        }
        client.onClipboard = { text in
            DispatchQueue.main.async {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(text, forType: .string)
            }
        }
        client.onStop = { [weak self, weak session, weak client] reason in
            guard let self, let session, let client, self.androidClients[key] === client else { return }
            self.androidClients[key] = nil
            self.androidAudio[key]?.stop()
            session.stopRecording()
            session.control = nil
            // Cable unplugged, Wi-Fi still there (or vice versa): continue over the other connection
            let other = self.android.devices.first(where: {
                $0.state == .ready && $0.serial != device.serial && $0.info != nil && Self.androidKey($0) == key
            })
            // Translate goes on again by itself only when the app moves the window right now;
            // a device that is back later mirrors on without it
            session.streamWillEnd(handingOver: Self.movesToAnotherConnection(
                otherConnection: other != nil, wifiSwitchStarted: self.wifiSwitches[key], now: Date()))
            session.state = .disconnected(reason ?? String(localized: "Disconnected – connect the phone again"))
            if let other {
                self.connectAndroid(other, session: session)
            }
        }
        if let info = device.info {
            session.deviceName = info.displayName
            session.profileOverride = info.profile
        }
        session.state = .connecting
        session.sink.clear()
        session.control = AndroidControl(client: client, info: device.info)
        androidClients[key] = client
        client.start()
    }

    /// when "Switch to Wi-Fi" started, per window key
    private var wifiSwitches: [String: Date] = [:]
    /// How long after "Switch to Wi-Fi" started a stream that stops was stopped by it: the
    /// switch restarts adb on the phone, which ends the stream over the cable before the one
    /// over Wi-Fi can start. It covers the timeouts of the commands that come first.
    static let wifiSwitchWindow: TimeInterval = 30

    /// Whether the app moves the window of a stopped Android stream to another connection by
    /// itself: the other connection is there, or Switch to Wi-Fi just ended the stream
    static func movesToAnotherConnection(otherConnection: Bool, wifiSwitchStarted: Date?, now: Date) -> Bool {
        if otherConnection { return true }
        guard let started = wifiSwitchStarted else { return false }
        let elapsed = now.timeIntervalSince(started)
        return elapsed >= 0 && elapsed < wifiSwitchWindow
    }

    /// switch a cable-connected Android device to Wi-Fi; an open window reconnects
    func switchAndroidToWiFi(_ device: AndroidDeviceMonitor.Device) {
        let name = device.name
        let key = Self.androidKey(device)
        wifiSwitches[key] = Date()
        Task {
            do {
                try await Task.detached { try AndroidWireless.switchToWiFi(serial: device.serial) }.value
                controllers[key]?.session
                    .showToast(String(localized: "Connected via Wi-Fi – you can unplug the cable"))
            } catch {
                wifiSwitches[key] = nil
                let alert = NSAlert()
                alert.messageText = String(localized: "\(name) can’t be switched to Wi-Fi")
                alert.informativeText = error.localizedDescription
                alert.runModal()
            }
        }
    }

    /// "Mirror iPhone or iPad …"
    func mirrorFirstAvailable() {
        if let device = usb.devices.first(where: { !isMirroring(cableDevice: $0.id) }) ?? usb.devices.first {
            openCableDevice(device)
            return
        }
        if let device = android.devices.first(where: { $0.state == .ready && !isMirroring(androidDevice: $0) }) {
            openAndroidDevice(device)
            return
        }
        let alert = NSAlert()
        alert.messageText = String(localized: "No device connected by cable")
        alert.informativeText = String(localized: "Cable: connect and unlock the iPhone, then choose this again.\n\nWireless: on the iPhone, open Control Center → Screen Mirroring → “\(settings.receiverName)”. Code: \(settings.pin)")
        alert.runModal()
    }

    // MARK: Windows

    func windowClosed(_ controller: MirrorWindowController) {
        controllers.removeValue(forKey: controller.session.id)
    }

    // MARK: Remote API

    /// The sessions of the open mirror windows, ordered by id (`DeviceToolbox`)
    var openSessions: [MirrorSession] {
        controllers.values.map(\.session).sorted { $0.id < $1.id }
    }

    /// Closes the mirror window of `session` the way its close button does; false if it is
    /// closed already. Another window of the same device, opened since, stays open.
    @discardableResult
    func closeMirror(_ session: MirrorSession) -> Bool {
        guard let controller = controllers[session.id], controller.session === session else { return false }
        controller.close()
        return true
    }

    /// The adb serial a mirrored Android device streams over right now (cable or Wi-Fi)
    func androidSerial(forSession id: String) -> String? {
        androidClients[id]?.serial
    }

    // MARK: Edit / frame

    private var editors: [UUID: EditorWindowController] = [:]

    /// “Edit …”: one image, two images (Duo) or a video in the editor; more images are framed directly
    func openEditorPanel() {
        // also from the menu bar, where another app is in front
        MenuBarMode.shared.windowWillOpen()
        NSApp.activate(ignoringOtherApps: true)
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.png, .jpeg, .heic, .movie]
        panel.allowsMultipleSelection = true
        panel.message = String(localized: "Choose screenshots (one, or two for a duo) or a screen recording")
        panel.prompt = String(localized: "Edit")
        guard panel.runModal() == .OK else { return }
        openEditor(urls: panel.urls)
    }

    func openEditor(urls: [URL]) {
        let images = urls.filter { UTType(filenameExtension: $0.pathExtension)?.conforms(to: .image) == true }
        if images.count > 2 {
            let outputs = FrameRenderer.frameScreenshotFiles(images, showFrame: settings.showFrame)
            outputs.isEmpty ? NSSound.beep() : NSWorkspace.shared.activateFileViewerSelecting(outputs)
            return
        }
        let videos = urls.filter { UTType(filenameExtension: $0.pathExtension)?.conforms(to: .movie) == true }
        let groups: [[URL]] = videos.isEmpty ? [images] : videos.map { [$0] }
        for group in groups where !group.isEmpty {
            guard let document = EditorDocument(urls: group) else {
                NSSound.beep()
                continue
            }
            let controller = EditorWindowController(document: document)
            controller.onClose = { [weak self] in self?.editors[document.id] = nil }
            editors[document.id] = controller
            controller.showWindow(nil)
            NSApp.activate(ignoringOtherApps: true)
        }
    }

    /// old menu item: frame everything without the editor
    func frameScreenshots() { openEditorPanel() }
}

/// Devices known to Xcode, via `xcrun devicectl` (if Xcode is installed)
enum DeviceInfoLookup {
    struct Device {
        let name: String
        let productType: String?
        let udid: String?
        let developerModeEnabled: Bool
    }

    /// Model identifier of a cable-connected device
    static func productType(forDeviceNamed name: String) -> String? {
        devices().first { $0.name == name }?.productType
    }

    /// Device locked? (`devicectl device info lockState`, takes a few seconds; unknown = no)
    static func isLocked(udid: String) -> Bool {
        run(["device", "info", "lockState", "--device", udid])?["passcodeRequired"] as? Bool == true
    }

    static func devices() -> [Device] {
        guard let devices = run(["list", "devices"])?["devices"] as? [[String: Any]] else { return [] }
        return devices.compactMap { device in
            let properties = device["deviceProperties"] as? [String: Any]
            let hardware = device["hardwareProperties"] as? [String: Any]
            guard let name = properties?["name"] as? String else { return nil }
            return Device(name: name, productType: hardware?["productType"] as? String,
                          udid: hardware?["udid"] as? String,
                          developerModeEnabled: properties?["developerModeStatus"] as? String == "enabled")
        }
    }

    /// `xcrun devicectl <arguments>` → "result" of the JSON output
    private static func run(_ arguments: [String]) -> [String: Any]? {
        let output = FileManager.default.temporaryDirectory.appendingPathComponent("mirroract-devices-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: output) }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/xcrun")
        process.arguments = ["devicectl"] + arguments + ["--quiet", "--json-output", output.path]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return nil }
        let deadline = Date().addingTimeInterval(15)
        while process.isRunning, Date() < deadline { Thread.sleep(forTimeInterval: 0.1) }
        if process.isRunning { process.terminate(); return nil }

        guard let data = try? Data(contentsOf: output),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        return json["result"] as? [String: Any]
    }
}
