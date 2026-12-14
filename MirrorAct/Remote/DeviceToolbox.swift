// SPDX-License-Identifier: GPL-3.0-or-later
import AppKit
import CoreMedia

/// Carries out the tools of the remote API (`RemoteToolCatalog`) on the devices MirrorAct
/// mirrors. The server calls it from its own queue; everything here runs on the main thread,
/// where the sessions and their controls live, and waits without blocking it.
///
/// Devices are named by the id of their session (`usb:<capture device>`, `airplay`,
/// `android:<stable id>`); a connected device that is not mirrored has the id its session will
/// get. Positions are converted between the screen space of the API and the 0…1 of
/// `DeviceControl` (`RemoteScreenSpace`). Input returns once the device has carried it out, and
/// the input and the pictures of one device take turns (`RemoteDeviceLane`), so that two callers'
/// gestures do not interleave and a screenshot shows the input before it.
@MainActor
final class DeviceToolbox: RemoteToolbox {
    let host: RemoteDeviceHost
    private var lanes: [String: RemoteDeviceLane] = [:]
    /// host time at which the last input of the API ended, per session id
    private var inputEnds: [String: CMTime] = [:]

    /// How long a tool waits for the control of an iPhone or iPad to start: the agent's launch
    /// through Xcode gives up after two minutes
    var controlStartLimit: TimeInterval = 150
    /// How long open_device waits for the first picture
    var openLimit: TimeInterval = 30
    /// The longest text type_text takes: the agent on an iPhone types 60 characters a second
    static let longestText = 1000
    /// Set by `RemoteAPIController` while the remote API is off. Turning it off cancels the calls
    /// under way a moment later, once the server has closed their connections; until then, and
    /// for any call that is not cancelled, this keeps them from playing more input.
    var isStopped = false

    init(host: RemoteDeviceHost) {
        self.host = host
    }

    /// For the app: its own devices and windows
    convenience init() {
        self.init(host: AppDeviceHost())
    }

    func call(_ name: String, arguments: [String: JSONValue]) async throws -> RemoteToolResult {
        guard let tool = RemoteToolCatalog.tool(named: name) else {
            throw RemoteToolError(.notFound, "There is no tool \(name).")
        }
        do {
            let arguments = try RemoteArguments(arguments, for: tool)
            switch tool.name {
            case RemoteToolCatalog.listDevices.name: return listDevices()
            case RemoteToolCatalog.openDevice.name: return try await openDevice(arguments)
            case RemoteToolCatalog.closeDevice.name: return try await closeDevice(arguments)
            case RemoteToolCatalog.screenshot.name: return try await screenshot(arguments)
            case RemoteToolCatalog.tap.name: return try await tap(arguments)
            case RemoteToolCatalog.swipe.name: return try await swipe(arguments)
            case RemoteToolCatalog.scroll.name: return try await scroll(arguments)
            case RemoteToolCatalog.typeText.name: return try await typeText(arguments)
            case RemoteToolCatalog.pressKey.name: return try await pressKey(arguments)
            case RemoteToolCatalog.pressButton.name: return try await pressButton(arguments)
            case RemoteToolCatalog.readText.name: return try await readText(arguments)
            case RemoteToolCatalog.uiTree.name: return try await uiTree(arguments)
            case RemoteToolCatalog.startRecording.name: return try startRecording(arguments)
            case RemoteToolCatalog.stopRecording.name: return try await stopRecording(arguments)
            default: throw RemoteToolError(.notFound, "There is no tool \(name).")
            }
        } catch let error as RemoteToolError {
            throw error
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            // the server reports other errors without their message; this one is for the caller
            throw RemoteToolError(.failed, error.localizedDescription)
        }
    }

    // MARK: Devices

    /// Connected devices without a mirror window: open_device can open them
    var availableDevices: [RemoteAvailableDevice] {
        let open = Set(host.sessions.map(\.id))
        return host.connectedDevices.filter { !open.contains($0.id) }
    }

    /// What a device id names
    enum Target {
        case session(MirrorSession)
        case available(RemoteAvailableDevice)
    }

    /// The mirrored device a `device` argument names among `sessions`: the session of that id,
    /// or, left out or "current", the one mirrored device (a window whose device is gone does not
    /// count when another one is mirrored); nil for none or several. The mirror windows' indicator
    /// of remote control finds the device of a call the same way.
    static func session(named id: String?, among sessions: [MirrorSession]) -> MirrorSession? {
        guard let id, id != RemoteToolCatalog.currentDevice else {
            if sessions.count == 1 { return sessions[0] }
            let connected = sessions.filter { if case .disconnected = $0.state { false } else { true } }
            return connected.count == 1 ? connected[0] : nil
        }
        return sessions.first { $0.id == id }
    }

    /// The device of the `device` argument; left out or "current": the one mirrored device
    func target(_ id: String?) throws -> Target {
        let sessions = host.sessions
        guard let id, id != RemoteToolCatalog.currentDevice else {
            if let session = Self.session(named: nil, among: sessions) { return .session(session) }
            if sessions.isEmpty {
                let available = availableDevices
                throw RemoteToolError(.notFound, available.isEmpty
                    ? "No device is mirrored or connected."
                    : "No device is mirrored. Open one with open_device: \(available.map(\.id).joined(separator: ", ")).")
            }
            throw RemoteToolError(.invalidArguments,
                                  "Several devices are mirrored (\(sessions.map(\.id).joined(separator: ", "))): name one with device.")
        }
        if let session = sessions.first(where: { $0.id == id }) { return .session(session) }
        let available = availableDevices
        if let device = available.first(where: { $0.id == id }) { return .available(device) }
        let known = sessions.map(\.id) + available.map(\.id)
        var message = "There is no device \(id)."
        if id == "airplay" {
            message += " An iPhone or iPad appears over AirPlay once Screen Mirroring to MirrorAct is started on it."
        }
        message += known.isEmpty ? " No device is connected." : " Devices: \(known.joined(separator: ", "))."
        throw RemoteToolError(.notFound, message)
    }

    /// The mirrored device of the `device` argument
    func session(_ arguments: RemoteArguments) throws -> MirrorSession {
        switch try target(arguments.string("device")) {
        case let .session(session):
            return session
        case let .available(device):
            throw RemoteToolError(.notReady, "\(device.name) (\(device.id)) is not mirrored. Open it with open_device.")
        }
    }

    /// The session must show a picture
    func requireLive(_ session: MirrorSession) throws {
        switch session.state {
        case .live:
            return
        case .connecting:
            throw RemoteToolError(.notReady, "\(session.deviceName) is still connecting. Try again in a moment.")
        case let .disconnected(reason):
            throw RemoteToolError(.notReady, "\(session.deviceName) is disconnected" + (reason.map { ": \($0)" } ?? "."))
        }
    }

    /// The screen space of the session's current video
    func screenSpace(of session: MirrorSession) throws -> RemoteScreenSpace {
        let video = session.sink.size != .zero ? session.sink.size : session.frameSize
        guard video.width > 0, video.height > 0 else {
            throw RemoteToolError(.notReady, "\(session.deviceName) has not sent a picture yet.")
        }
        return RemoteScreenSpace(video: video)
    }

    /// The control of a live device, started if it is off, once it is ready. An iPhone's or
    /// iPad's agent may take a minute to launch; Android is ready while it is connected.
    func readyControl(_ session: MirrorSession) async throws -> DeviceControl {
        try requireLive(session)
        guard let control = session.control else {
            throw RemoteToolError(.notReady, "\(session.deviceName) cannot be controlled right now.")
        }
        switch control.state {
        case .ready: return control
        case .off, .failed:
            // a failure shows in the window, not in an alert (MirrorWindowController)
            session.controlStartedRemotely = true
            control.start()
        case .starting: break
        }
        let deadline = Date().addingTimeInterval(controlStartLimit)
        while true {
            guard session.control === control else {
                throw RemoteToolError(.notReady, "\(session.deviceName) lost its connection.")
            }
            switch control.state {
            case .ready:
                return control
            case let .failed(message):
                throw RemoteToolError(.notReady, "\(session.deviceName) cannot be controlled: \(message)")
            case .off:
                // the automatic start after the window opened failed: say why, as a start of
                // the API's own would
                if let reason = control.quietStartFailure {
                    throw RemoteToolError(.notReady, "\(session.deviceName) cannot be controlled: \(reason)")
                }
                throw RemoteToolError(.notReady, "Control of \(session.deviceName) was turned off.")
            case .starting:
                break
            }
            guard Date() < deadline else {
                throw RemoteToolError(.timeout, "The control of \(session.deviceName) did not start within \(Int(controlStartLimit)) seconds.")
            }
            try await Task.sleep(nanoseconds: 100_000_000)
        }
    }

    /// The lane of a device: its tools take turns
    func lane(_ session: MirrorSession) -> RemoteDeviceLane {
        if let lane = lanes[session.id] { return lane }
        let lane = RemoteDeviceLane()
        lanes[session.id] = lane
        return lane
    }

    /// Runs `work` in the lane of the session once the calls before it are done. By then the
    /// window may have been closed, the device may have gone away, or its control may be another
    /// one than the call fetched before: it checks again (`requireCurrent`) and acts on nothing
    /// that is no longer the session's own.
    func inLane<T>(_ session: MirrorSession, with control: DeviceControl? = nil,
                   _ work: @MainActor () async throws -> T) async throws -> T {
        try await lane(session).run {
            try requireCurrent(session, control: control)
            return try await work()
        }
    }

    /// The API is on, the session's window is still open and shows a picture, and, if given,
    /// `control` is still the session's control and ready
    func requireCurrent(_ session: MirrorSession, control: DeviceControl?) throws {
        guard !isStopped else {
            throw RemoteToolError(.notReady, "Remote control was turned off in MirrorAct.")
        }
        guard host.sessions.contains(where: { $0 === session }) else {
            throw RemoteToolError(.notReady, "The window of \(session.deviceName) was closed.")
        }
        try requireLive(session)
        guard let control else { return }
        guard session.control === control else {
            throw RemoteToolError(.notReady, "\(session.deviceName) lost its connection.")
        }
        switch control.state {
        case .ready:
            return
        case let .failed(message):
            throw RemoteToolError(.notReady, "\(session.deviceName) cannot be controlled: \(message)")
        case .off, .starting:
            throw RemoteToolError(.notReady, "Control of \(session.deviceName) was turned off.")
        }
    }

    /// Plays input and notes when it ended, for the next picture. Plays nothing once the call is
    /// cancelled or the session or its control is no longer the one it was.
    func play(_ input: DeviceInput, on session: MirrorSession, with control: DeviceControl) async throws {
        try Task.checkCancellation()
        try requireCurrent(session, control: control)
        defer { inputEnds[session.id] = MirrorRecorder.now }
        do {
            try await control.perform(input)
        } catch let error as RemoteToolError {
            throw error
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw RemoteToolError(.failed, "The input on \(session.deviceName) failed: \(error.localizedDescription)")
        }
    }

    /// The device's picture once it shows the result of the last input (`RemoteScreen.settledFrame`),
    /// if the call is still wanted and the window still open after the wait
    func settledFrame(of session: MirrorSession) async throws -> CVPixelBuffer {
        let frame = await RemoteScreen.settledFrame(of: session.sink, after: inputEnds[session.id])
        try Task.checkCancellation()
        try requireCurrent(session, control: nil)
        guard let frame else {
            throw RemoteToolError(.notReady, "\(session.deviceName) has not sent a picture yet.")
        }
        return frame
    }

    // MARK: list_devices

    private func listDevices() -> RemoteToolResult {
        var devices: [JSONValue] = []
        var lines: [String] = []
        for session in host.sessions {
            let (json, line) = describe(session)
            devices.append(json)
            lines.append(line)
        }
        for device in availableDevices {
            var json: [String: JSONValue] = [
                "id": .string(device.id), "name": .string(device.name), "platform": .string(device.platform.rawValue),
                "connection": .string(device.connection), "state": "available", "control": "off",
                "screen": nil, "buttons": [],
            ]
            var line = "- \(device.id): \(device.name) (\(device.platform.rawValue), \(device.connection)), available"
            if let blocker = device.blocker {
                json["note"] = .string(blocker)
                line += " – \(blocker)"
            } else {
                line += " – open it with open_device"
            }
            devices.append(.object(json))
            lines.append(line)
        }
        let text = devices.isEmpty
            ? "No device is mirrored or connected. Connect an iPhone or iPad by cable or an Android phone over adb, or start Screen Mirroring to MirrorAct on an iPhone or iPad."
            : "\(devices.count) device\(devices.count == 1 ? "" : "s"):\n" + lines.joined(separator: "\n")
        return .text(text, structured: ["devices": .array(devices)])
    }

    /// A mirrored device as list_devices and open_device describe it
    func describe(_ session: MirrorSession) -> (json: JSONValue, line: String) {
        let platform: RemotePlatform = session.kind == .android ? .android : .ios
        let connection = host.connection(of: session)
        var json: [String: JSONValue] = [
            "id": .string(session.id), "name": .string(session.deviceName), "platform": .string(platform.rawValue),
            "connection": .string(connection), "recording": .bool(session.isRecording),
        ]
        var line = "- \(session.id): \(session.deviceName) (\(platform.rawValue), \(connection))"
        switch session.state {
        case .connecting:
            json["state"] = "connecting"
            line += ", connecting"
        case .live:
            json["state"] = "live"
            line += ", live"
        case let .disconnected(reason):
            json["state"] = "disconnected"
            if let reason { json["stateMessage"] = .string(reason) }
            line += ", disconnected" + (reason.map { " (\($0))" } ?? "")
        }
        let control: String
        switch session.control?.state {
        case nil: control = "none"
        case .ready?: control = "ready"
        case .starting?: control = "starting"
        case .off?:
            control = "off"
            if let reason = session.control?.quietStartFailure { json["controlMessage"] = .string(reason) }
        case let .failed(message)?:
            control = "failed"
            json["controlMessage"] = .string(message)
        }
        json["control"] = .string(control)
        line += ", control \(control)"
        if let space = try? screenSpace(of: session) {
            json["screen"] = ["width": .number(Double(space.width)), "height": .number(Double(space.height)),
                              "orientation": .string(space.orientation)]
            line += ", screen \(space.width)×\(space.height) \(space.orientation)"
        } else {
            json["screen"] = .null
        }
        let buttons = session.control?.buttons.map(\.remoteName) ?? []
        json["buttons"] = .array(buttons.map { .string($0) })
        if !buttons.isEmpty { line += ", buttons \(buttons.joined(separator: ", "))" }
        if session.isRecording { line += ", recording" }
        return (.object(json), line)
    }

    // MARK: open_device / close_device

    private func openDevice(_ arguments: RemoteArguments) async throws -> RemoteToolResult {
        switch try target(arguments.string("device")) {
        case let .session(session):
            switch session.state {
            case .live:
                return opened(session, already: true)
            case .connecting:
                return opened(try await waitUntilLive(id: session.id, name: session.deviceName), already: false)
            case let .disconnected(reason):
                // the device is back while its window still shows that it went away: open it anew
                if let device = host.connectedDevices.first(where: { $0.id == session.id && $0.blocker == nil }) {
                    try await lane(session).run { self.host.close(session) }
                    forget(session.id)
                    return try await open(device)
                }
                let hint = session.kind == .wireless ? " Start Screen Mirroring to MirrorAct on the device itself." : ""
                throw RemoteToolError(.notReady, "\(session.deviceName) is disconnected" + (reason.map { ": \($0)" } ?? ".") + hint)
            }
        case let .available(device):
            return try await open(device)
        }
    }

    private func open(_ device: RemoteAvailableDevice) async throws -> RemoteToolResult {
        if let blocker = device.blocker {
            throw RemoteToolError(.notReady, "\(device.name) cannot be opened: \(blocker).")
        }
        try await host.open(device)
        return opened(try await waitUntilLive(id: device.id, name: device.name), already: false)
    }

    private func opened(_ session: MirrorSession, already: Bool) -> RemoteToolResult {
        let (json, line) = describe(session)
        let first = already ? "\(session.deviceName) is already mirrored." : "\(session.deviceName) is mirrored now."
        return .text("\(first)\n\(line)", structured: json)
    }

    /// Waits for the session of `id` to show its first picture
    private func waitUntilLive(id: String, name: String) async throws -> MirrorSession {
        let deadline = Date().addingTimeInterval(openLimit)
        var appeared = false
        while true {
            if let session = host.sessions.first(where: { $0.id == id }) {
                appeared = true
                switch session.state {
                case .live:
                    if (try? screenSpace(of: session)) != nil { return session }
                case let .disconnected(reason):
                    throw RemoteToolError(.failed, "\(name) could not be opened" + (reason.map { ": \($0)" } ?? "."))
                default:
                    break
                }
            } else if appeared {
                throw RemoteToolError(.failed, "The window of \(name) was closed.")
            }
            guard Date() < deadline else {
                throw RemoteToolError(.timeout, appeared
                    ? "\(name) did not show a picture within \(Int(openLimit)) seconds. Is it unlocked?"
                    : "\(name) could not be opened; MirrorAct may say why on the Mac.")
            }
            try await Task.sleep(nanoseconds: 100_000_000)
        }
    }

    private func closeDevice(_ arguments: RemoteArguments) async throws -> RemoteToolResult {
        switch try target(arguments.string("device")) {
        case let .session(session):
            // input that is under way finishes first
            try await lane(session).run { self.host.close(session) }
            forget(session.id)
            return .text("Closed \(session.deviceName).", structured: ["device": .string(session.id), "closed": true])
        case let .available(device):
            return .text("\(device.name) is not mirrored.", structured: ["device": .string(device.id), "closed": false])
        }
    }

    /// The window of `id` is closed. Its lane stays while calls still wait in it: a new lane
    /// would let a call on the device's next window run beside them.
    private func forget(_ id: String) {
        if lanes[id]?.isIdle == true { lanes[id] = nil }
        inputEnds[id] = nil
    }

    // MARK: Recording

    private func startRecording(_ arguments: RemoteArguments) throws -> RemoteToolResult {
        let session = try session(arguments)
        if session.isRecording {
            let path = session.sink.recorder?.url.path
            return .text("\(session.deviceName) is already being recorded.",
                         structured: ["device": .string(session.id), "recording": true, "path": path.map { .string($0) } ?? .null])
        }
        try requireLive(session)
        guard session.sink.latest != nil else {
            throw RemoteToolError(.notReady, "\(session.deviceName) has not sent a picture yet.")
        }
        session.startRecording()
        guard session.isRecording, let path = session.sink.recorder?.url.path else {
            throw RemoteToolError(.failed, "The recording of \(session.deviceName) could not be started.")
        }
        return .text("Recording \(session.deviceName). stop_recording saves it.",
                     structured: ["device": .string(session.id), "recording": true, "path": .string(path)])
    }

    private func stopRecording(_ arguments: RemoteArguments) async throws -> RemoteToolResult {
        let session = try session(arguments)
        guard session.isRecording else {
            throw RemoteToolError(.notReady, "\(session.deviceName) is not being recorded. Start with start_recording.")
        }
        let result: Result<URL, Error> = await withCheckedContinuation { continuation in
            session.stopRecording { continuation.resume(returning: $0) }
        }
        switch result {
        case let .success(url):
            return .text("Saved the recording of \(session.deviceName): \(url.path)",
                         structured: ["device": .string(session.id), "recording": false, "path": .string(url.path)])
        case let .failure(error):
            throw RemoteToolError(.failed, "The recording of \(session.deviceName) could not be saved: \(error.localizedDescription)")
        }
    }
}

/// The tools of one device take turns: a call waits until the one before it has finished, so
/// that the gestures of two callers do not interleave and a screenshot comes after the input
/// that was sent before it
@MainActor
final class RemoteDeviceLane {
    private var busy = false
    private var waiting: [CheckedContinuation<Void, Never>] = []

    /// No call runs or waits
    var isIdle: Bool { !busy }

    /// Runs `work` once the calls before it are done. A call that was cancelled while it waited
    /// (its client went away, the API was turned off) does nothing and throws `CancellationError`.
    func run<T>(_ work: @MainActor () async throws -> T) async throws -> T {
        if busy {
            await withCheckedContinuation { waiting.append($0) }
        } else {
            busy = true
        }
        // the lane passes straight to the next caller, or is free
        defer {
            if waiting.isEmpty { busy = false } else { waiting.removeFirst().resume() }
        }
        try Task.checkCancellation()
        return try await work()
    }
}

extension DeviceButton {
    /// The name the remote API uses (`RemoteToolCatalog.pressButton`)
    var remoteName: String {
        switch self {
        case .back: "back"
        case .home: "home"
        case .recents: "recents"
        case .notifications: "notifications"
        case .volumeUp: "volumeUp"
        case .volumeDown: "volumeDown"
        case .power: "power"
        case .rotate: "rotate"
        }
    }

    init?(remoteName: String) {
        guard let button = DeviceButton.allCases.first(where: { $0.remoteName == remoteName }) else { return nil }
        self = button
    }
}
