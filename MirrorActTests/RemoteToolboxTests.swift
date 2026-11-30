// SPDX-License-Identifier: GPL-3.0-or-later
import AppKit
import CoreVideo
import ImageIO
import XCTest
@testable import MirrorAct

/// Stands in for a device's control: notes what it gets and when, like the mirror window's
/// mouse and keyboard would send it. It does not implement `perform`, so the toolbox's input
/// goes through `DeviceControl.replay`, the path of Android.
@MainActor
final class RemoteFakeControl: @preconcurrency DeviceControl {
    struct Touch: Equatable {
        var phase: TouchPhase
        var point: CGPoint
        /// seconds since the first touch this control got
        var time: TimeInterval
    }

    let buttons: [DeviceButton]
    var state: ControlState = .ready {
        didSet { if state != oldValue { onStateChange?(state) } }
    }
    var onStateChange: ((ControlState) -> Void)?
    var quietStartFailure: String?
    /// what start() leads to, for the tests of starting control
    var onStart: (() -> Void)?
    var takesKeys = true

    private(set) var touches: [Touch] = []
    private(set) var keyCodes: [UInt16] = []
    private(set) var pasted: [String] = []
    private(set) var pressed: [DeviceButton] = []
    private(set) var starts = 0
    private var origin: ContinuousClock.Instant?

    /// like an iPhone's control (no back, no rotate)
    nonisolated static let phoneButtons: [DeviceButton] = [.home, .recents, .notifications, .volumeUp, .volumeDown, .power]

    nonisolated init(buttons: [DeviceButton] = RemoteFakeControl.phoneButtons, state: ControlState = .ready) {
        self.buttons = buttons
        self.state = state
    }

    func start() {
        starts += 1
        state = .starting
        onStart?()
    }

    func stop() { state = .off }

    func touch(_ phase: TouchPhase, at point: CGPoint) {
        let now = ContinuousClock.now
        let origin = self.origin ?? now
        self.origin = origin
        touches.append(Touch(phase: phase, point: point, time: Double((now - origin).components.attoseconds) / 1e18
                             + Double((now - origin).components.seconds)))
    }

    func scroll(at point: CGPoint, dx: CGFloat, dy: CGFloat, precise: Bool) {}

    func key(_ event: NSEvent) -> Bool {
        if event.type == .keyDown { keyCodes.append(event.keyCode) }
        return takesKeys
    }

    func press(_ button: DeviceButton) { pressed.append(button) }
    func paste(_ text: String) { pasted.append(text) }
}

/// Stands in for the app: sessions and connected devices of the test's own
@MainActor
final class RemoteFakeHost: RemoteDeviceHost {
    var sessions: [MirrorSession] = []
    var connectedDevices: [RemoteAvailableDevice] = []
    private(set) var opened: [String] = []
    private(set) var closed: [String] = []
    /// what opening leads to (a session that goes live, …)
    var onOpen: ((RemoteAvailableDevice) -> Void)?
    var openError: RemoteToolError?
    /// how long opening takes before it fails with `openError` (the capture does not start)
    var openDelay: TimeInterval = 0

    func connection(of session: MirrorSession) -> String {
        switch session.kind {
        case .cable: "cable"
        case .wireless: "airplay"
        case .android: "usb"
        }
    }

    func open(_ device: RemoteAvailableDevice) async throws {
        if openDelay > 0 { try await Task.sleep(nanoseconds: UInt64(openDelay * 1_000_000_000)) }
        if let openError { throw openError }
        opened.append(device.id)
        onOpen?(device)
    }

    func close(_ session: MirrorSession) {
        closed.append(session.id)
        sessions.removeAll { $0 === session }
    }

    func androidDevice(of session: MirrorSession) -> (serial: String, info: AndroidDeviceInfo?)? { nil }
}

/// The device toolbox of the remote API with stand-ins for the app and the devices: which
/// device an id names, which arguments are taken, what the control gets and when, and what the
/// pictures and the lists hold. Nothing here opens a window or touches a real device.
@MainActor
final class RemoteToolboxTests: XCTestCase {
    private var host: RemoteFakeHost!
    private var toolbox: DeviceToolbox!

    override func setUp() async throws {
        host = RemoteFakeHost()
        toolbox = DeviceToolbox(host: host)
    }

    /// A live session with a gray frame of `width` × `height` (600 × 1200 fits the limits of the
    /// screen space, so its pixels are the screen space's)
    @discardableResult
    private func addSession(id: String = "usb:phone", kind: MirrorSession.Kind = .cable, width: Int = 600,
                            height: Int = 1200, gray: UInt8 = 128,
                            control: RemoteFakeControl? = RemoteFakeControl()) throws -> MirrorSession {
        let session = MirrorSession(id: id, kind: kind, deviceName: "Phone \(id)", modelIdentifier: "iPhone14,2",
                                    muted: true)
        session.sink.push(try TestFrames.blank(width: width, height: height, format: kCVPixelFormatType_32BGRA, gray: gray))
        session.state = .live
        session.control = control
        host.sessions.append(session)
        return session
    }

    private func control(of session: MirrorSession) -> RemoteFakeControl {
        session.control as! RemoteFakeControl
    }

    /// The error a call throws, or a failure if it throws none or another kind
    private func failure(_ tool: String, _ arguments: [String: JSONValue] = [:],
                         file: StaticString = #filePath, line: UInt = #line) async -> RemoteToolError? {
        do {
            _ = try await toolbox.call(tool, arguments: arguments)
            XCTFail("\(tool) should fail", file: file, line: line)
        } catch let error as RemoteToolError {
            return error
        } catch {
            XCTFail("\(tool) threw \(error)", file: file, line: line)
        }
        return nil
    }

    private func text(_ result: RemoteToolResult) -> String {
        result.content.compactMap { if case let .text(text) = $0 { text } else { nil } }.joined(separator: "\n")
    }

    /// Waits on the main actor, which the toolbox and the fakes need, until `condition` holds
    private func waitUntil(_ what: String, timeout: TimeInterval = 5, _ condition: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() {
            guard Date() < deadline else { throw RemoteTestError.timeout(what) }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
    }

    /// The error a call running in `task` ends with
    private func failure(of task: Task<RemoteToolResult, Error>, file: StaticString = #filePath,
                         line: UInt = #line) async -> Error? {
        do {
            _ = try await task.value
            XCTFail("the call should fail", file: file, line: line)
            return nil
        } catch {
            return error
        }
    }

    /// Starts a tap that holds the device's lane for `duration` and returns once its finger is down
    private func holdTheLane(of session: MirrorSession, for duration: Double = 0.4) async throws -> Task<RemoteToolResult, Error> {
        let fake = control(of: session)
        let before = fake.touches.count
        let device = JSONValue.string(session.id)
        let first = Task { try await toolbox.call("tap", arguments: ["device": device, "x": 10, "y": 10,
                                                                     "duration": .number(duration)]) }
        try await waitUntil("the first finger is down") { fake.touches.count > before }
        return first
    }

    /// Starts a call that waits in the lane behind another one
    private func queue(_ tool: String, _ arguments: [String: JSONValue]) async throws -> Task<RemoteToolResult, Error> {
        let task = Task { try await toolbox.call(tool, arguments: arguments) }
        // it gets as far as the lane
        try await Task.sleep(nanoseconds: 50_000_000)
        return task
    }

    // MARK: Device ids

    func testTheOnlyMirroredDeviceIsTheCurrentOne() async throws {
        try addSession()
        for arguments: [String: JSONValue] in [[:], ["device": "current"], ["device": "usb:phone"], ["device": nil]] {
            _ = try await toolbox.call("tap", arguments: arguments.merging(["x": 10, "y": 10]) { $1 })
        }
        XCTAssertEqual(control(of: host.sessions[0]).touches.filter { $0.phase == .began }.count, 4)
    }

    func testSeveralMirroredDevicesNeedANameAndAreListed() async throws {
        try addSession(id: "usb:a")
        try addSession(id: "android:b", kind: .android)
        let error = await failure("tap", ["x": 1, "y": 1])
        XCTAssertEqual(error?.kind, .invalidArguments)
        XCTAssertTrue(error?.message.contains("usb:a") == true && error?.message.contains("android:b") == true, error?.message ?? "")
        _ = try await toolbox.call("tap", arguments: ["device": "android:b", "x": 1, "y": 1])
        XCTAssertEqual(control(of: host.sessions[1]).touches.count, 2)
    }

    /// A window whose device went away does not count while another device is mirrored
    func testADisconnectedWindowDoesNotMakeTheCurrentDeviceAmbiguous() async throws {
        let gone = try addSession(id: "usb:gone")
        gone.state = .disconnected("Cable disconnected")
        try addSession(id: "usb:here")
        _ = try await toolbox.call("tap", arguments: ["x": 1, "y": 1])
        XCTAssertEqual(control(of: host.sessions[1]).touches.count, 2)
        XCTAssertTrue(control(of: gone).touches.isEmpty)
    }

    func testWithoutAMirroredDeviceTheConnectedOnesAreNamed() async throws {
        host.connectedDevices = [RemoteAvailableDevice(id: "usb:cable", name: "iPad", platform: .ios, connection: "cable")]
        let error = await failure("screenshot")
        XCTAssertEqual(error?.kind, .notFound)
        XCTAssertTrue(error?.message.contains("open_device") == true && error?.message.contains("usb:cable") == true,
                      error?.message ?? "")
    }

    func testAnUnknownIdIsNotFoundAndAConnectedOneIsNotReady() async throws {
        try addSession()
        host.connectedDevices = [RemoteAvailableDevice(id: "android:x", name: "Pixel", platform: .android, connection: "usb")]
        let unknown = await failure("screenshot", ["device": "usb:nothing"])
        XCTAssertEqual(unknown?.kind, .notFound)
        XCTAssertTrue(unknown?.message.contains("usb:phone") == true, unknown?.message ?? "")
        let closed = await failure("screenshot", ["device": "android:x"])
        XCTAssertEqual(closed?.kind, .notReady)
        XCTAssertTrue(closed?.message.contains("open_device") == true, closed?.message ?? "")
        let airplay = await failure("screenshot", ["device": "airplay"])
        XCTAssertEqual(airplay?.kind, .notFound)
        XCTAssertTrue(airplay?.message.contains("Screen Mirroring") == true, airplay?.message ?? "")
    }

    func testADeviceThatIsNotLiveIsNotReady() async throws {
        let session = try addSession()
        session.state = .connecting
        let connecting = await failure("screenshot")
        XCTAssertEqual(connecting?.kind, .notReady)
        session.state = .disconnected("Cable disconnected")
        let gone = await failure("tap", ["x": 1, "y": 1])
        XCTAssertEqual(gone?.kind, .notReady)
        XCTAssertTrue(gone?.message.contains("Cable disconnected") == true, gone?.message ?? "")
    }

    // MARK: Arguments

    func testArgumentsAreCheckedAgainstTheSchema() async throws {
        try addSession()
        let cases: [(String, [String: JSONValue], String)] = [
            ("tap", ["x": 1, "y": 1, "force": 3], "force"),
            ("tap", ["x": "10", "y": 1], "x"),
            ("tap", ["x": 1, "y": 1, "duration": 11], "duration"),
            ("tap", ["x": 1, "y": 1, "normalized": "yes"], "normalized"),
            ("scroll", ["direction": "sideways"], "direction"),
            ("scroll", ["direction": "down", "amount": 0.95], "amount"),
            ("swipe", ["fromX": 1, "fromY": 1, "toX": 2], "toY"),
            ("swipe", ["fromX": 1, "fromY": 1, "toX": 2, "toY": 2, "duration": 0.01], "duration"),
            ("press_key", ["key": "return", "count": 2.5], "count"),
            ("press_key", ["key": "return", "count": 101], "count"),
            ("press_key", ["key": "escape"], "key"),
            ("press_button", [:], "button"),
            ("type_text", [:], "text"),
            ("screenshot", ["format": "gif"], "format"),
            ("list_devices", ["device": "usb:phone"], "device"),
            ("tap", [:], "x and y"),
            ("tap", ["x": 5], "x and y"),
            ("tap", ["text": "OK", "x": 1, "y": 1], "either"),
            ("tap", ["text": "  "], "empty"),
        ]
        for (tool, arguments, mention) in cases {
            let error = await failure(tool, arguments)
            XCTAssertEqual(error?.kind, .invalidArguments, "\(tool) \(arguments)")
            XCTAssertTrue(error?.message.contains(mention) == true, "\(tool) \(arguments): \(error?.message ?? "")")
        }
        XCTAssertTrue(control(of: host.sessions[0]).touches.isEmpty)
    }

    func testAnUnknownToolIsNotFound() async throws {
        let error = await failure("shake")
        XCTAssertEqual(error?.kind, .notFound)
    }

    func testPositionsOutsideTheScreenAreRefused() async throws {
        try addSession()
        for (arguments, mention) in [(["x": 601, "y": 10], "x 601"), (["x": 10, "y": -1], "y -1"),
                                     (["x": 0.5, "y": 1.5, "normalized": true], "y 1.5")] as [([String: JSONValue], String)] {
            let error = await failure("tap", arguments)
            XCTAssertEqual(error?.kind, .invalidArguments)
            XCTAssertTrue(error?.message.contains(mention) == true, error?.message ?? "")
        }
        let swipe = await failure("swipe", ["fromX": 1, "fromY": 1, "toX": 700, "toY": 2])
        XCTAssertTrue(swipe?.message.contains("toX 700") == true, swipe?.message ?? "")
        // the edges belong to the screen
        _ = try await toolbox.call("tap", arguments: ["x": 600, "y": 1200])
        XCTAssertEqual(control(of: host.sessions[0]).touches.first?.point, CGPoint(x: 1, y: 1))
    }

    // MARK: Positions and gestures

    func testATapGoesToItsPlaceForTheDurationAsked() async throws {
        let session = try addSession()
        let result = try await toolbox.call("tap", arguments: ["x": 150, "y": 900, "duration": 0.3])
        let touches = control(of: session).touches
        XCTAssertEqual(touches.map(\.phase), [.began, .ended])
        XCTAssertEqual(touches.first?.point, CGPoint(x: 0.25, y: 0.75))
        XCTAssertEqual(touches.last?.point, CGPoint(x: 0.25, y: 0.75))
        XCTAssertEqual(touches.last?.time ?? 0, 0.3, accuracy: 0.1)
        XCTAssertEqual(result.structured?["x"], 150)
        XCTAssertEqual(result.structured?["y"], 900)
        XCTAssertTrue(text(result).hasPrefix("Tapped"))
        let long = try await toolbox.call("tap", arguments: ["x": 0.5, "y": 0.5, "normalized": true, "duration": 0.5])
        XCTAssertTrue(text(long).hasPrefix("Long-pressed"), text(long))
        XCTAssertEqual(control(of: session).touches[2].point, CGPoint(x: 0.5, y: 0.5))
    }

    func testPositionsOfALandscapeScreenAndOfALargeVideo() async throws {
        let wide = try addSession(id: "usb:wide", width: 1200, height: 600)
        _ = try await toolbox.call("tap", arguments: ["device": "usb:wide", "x": 900, "y": 150])
        XCTAssertEqual(control(of: wide).touches.first?.point, CGPoint(x: 0.75, y: 0.25))

        // 1170 × 2532 is scaled down to the screen space: its pixels are the screenshot's
        let large = try addSession(id: "usb:large", width: 1170, height: 2532)
        let space = RemoteToolCatalog.screenSize(forVideo: CGSize(width: 1170, height: 2532))
        _ = try await toolbox.call("tap", arguments: ["device": "usb:large", "x": .number(space.width / 2),
                                                      "y": .number(space.height)])
        let point = try XCTUnwrap(control(of: large).touches.first?.point)
        XCTAssertEqual(point.x, 0.5, accuracy: 0.0001)
        XCTAssertEqual(point.y, 1, accuracy: 0.0001)
        let outside = await failure("tap", ["device": "usb:large", "x": .number(space.width + 1), "y": 1])
        XCTAssertEqual(outside?.kind, .invalidArguments)
    }

    func testASwipeMovesEvenlyFromStartToEndInItsTime() async throws {
        let session = try addSession()
        _ = try await toolbox.call("swipe", arguments: ["fromX": 0, "fromY": 1200, "toX": 600, "toY": 0, "duration": 0.25])
        let touches = control(of: session).touches
        XCTAssertEqual(touches.first?.phase, .began)
        XCTAssertEqual(touches.first?.point, CGPoint(x: 0, y: 1))
        XCTAssertEqual(touches.last?.phase, .ended)
        XCTAssertEqual(touches.last?.point, CGPoint(x: 1, y: 0))
        XCTAssertEqual(touches.last?.time ?? 0, 0.25, accuracy: 0.1)
        let moves = touches.filter { $0.phase == .moved }
        XCTAssertGreaterThanOrEqual(moves.count, 10, "a point about every 1/60 s")
        XCTAssertTrue(zip(moves, moves.dropFirst()).allSatisfy { $0.point.x < $1.point.x && $0.time <= $1.time })
    }

    func testAScrollIsACalmSwipeAgainstItsDirection() async throws {
        let session = try addSession()
        let result = try await toolbox.call("scroll", arguments: ["direction": "down"])
        let touches = control(of: session).touches
        // down shows what is further down: the finger moves up, centred on the middle
        XCTAssertEqual(touches.first?.point, CGPoint(x: 0.5, y: 0.75))
        let lastMove = try XCTUnwrap(touches.last { $0.phase == .moved })
        XCTAssertEqual(lastMove.point.y, 0.25, accuracy: 0.0001)
        XCTAssertEqual(touches.last?.phase, .ended)
        // the finger rests before it lifts, so that the content does not fling on
        XCTAssertGreaterThanOrEqual((touches.last?.time ?? 0) - lastMove.time, RemoteGestures.scrollRest - 0.03)
        XCTAssertEqual(result.structured?["from"], ["x": 300, "y": 900])
        XCTAssertEqual(result.structured?["to"], ["x": 300, "y": 300])
    }

    func testScrollGesturesStayAwayFromTheEdges() {
        let far = RemoteGestures.scroll(.down, amount: 0.9, startX: nil, startY: nil)
        XCTAssertEqual(far.from.y, 1 - RemoteGestures.scrollMargin, accuracy: 0.0001)
        XCTAssertEqual(far.to.y, RemoteGestures.scrollMargin, accuracy: 0.0001)

        let up = RemoteGestures.scroll(.up, amount: 0.5, startX: 0.2, startY: 0.6)
        XCTAssertEqual(up.from, CGPoint(x: 0.2, y: 0.6))
        XCTAssertEqual(up.to.y, 1 - RemoteGestures.scrollMargin, accuracy: 0.0001, "cut off at the margin")

        let right = RemoteGestures.scroll(.right, amount: 0.4, startX: nil, startY: 0.3)
        XCTAssertEqual(right.from.x, 0.7, accuracy: 0.0001)
        XCTAssertEqual(right.to.x, 0.3, accuracy: 0.0001)
        XCTAssertEqual(right.from.y, 0.3)
        let left = RemoteGestures.scroll(.left, amount: 0.4, startX: nil, startY: nil)
        XCTAssertLessThan(left.from.x, left.to.x)
        XCTAssertEqual(left.points.last?.time ?? 0, (left.points.dropLast().last?.time ?? 0) + RemoteGestures.scrollRest,
                       accuracy: 0.0001)
    }

    /// Two callers acting on one device at once: the second gesture starts after the first
    func testGesturesOfTwoCallersDoNotInterleave() async throws {
        let session = try addSession()
        async let first = toolbox.call("tap", arguments: ["x": 10, "y": 10, "duration": 0.2])
        async let second = toolbox.call("swipe", arguments: ["fromX": 100, "fromY": 100, "toX": 200, "toY": 200, "duration": 0.1])
        _ = try await (first, second)
        let phases = control(of: session).touches.map(\.phase).filter { $0 != .moved }
        XCTAssertEqual(phases, [.began, .ended, .began, .ended])
    }

    // MARK: Keys, text and buttons

    func testKeysAndTextReachTheControl() async throws {
        let session = try addSession()
        _ = try await toolbox.call("press_key", arguments: ["key": "backspace", "count": 3])
        _ = try await toolbox.call("press_key", arguments: ["key": "delete"])
        _ = try await toolbox.call("type_text", arguments: ["text": "hello", "submit": true])
        let fake = control(of: session)
        XCTAssertEqual(fake.keyCodes, [51, 51, 51, 117, 36])
        XCTAssertEqual(fake.pasted, ["hello"])

        let long = await failure("type_text", ["text": .string(String(repeating: "a", count: DeviceToolbox.longestText + 1))])
        XCTAssertEqual(long?.kind, .invalidArguments)
        let empty = await failure("type_text", ["text": ""])
        XCTAssertEqual(empty?.kind, .invalidArguments)
        _ = try await toolbox.call("type_text", arguments: ["text": "", "submit": true])
        XCTAssertEqual(fake.keyCodes.last, 36)
    }

    /// Windows line breaks and a lone "\r" are one Return each, as "\n" is, on every device
    func testLineBreaksOfEveryKindAreOneReturn() async throws {
        let session = try addSession()
        let result = try await toolbox.call("type_text", arguments: ["text": "one\r\ntwo\rthree\nfour"])
        XCTAssertEqual(control(of: session).pasted, ["one\ntwo\nthree\nfour"])
        XCTAssertEqual(result.structured?["characters"], 18)
        XCTAssertEqual(DeviceInput.normalizingLineBreaks("a\r\n\r\nb\r\rc\n"), "a\n\nb\n\nc\n")
        XCTAssertEqual(AndroidControl.textSteps(DeviceInput.normalizingLineBreaks("x\r\n\ry")),
                       [.type("x"), .key(66), .key(66), .type("y")])
    }

    /// What the agent of an iPhone types for the keys: delete deletes forwards
    /// (XCUIKeyboardKey.forwardDelete), backspace backwards
    func testTheKeysOfAnIPhone() {
        XCTAssertEqual(DeviceKey.allCases.map(IOSControl.character(for:)), ["\n", "\u{8}", "\u{F728}", "\t"])
    }

    func testInputTheDeviceRefusesFailsWithItsReason() async throws {
        let session = try addSession()
        control(of: session).takesKeys = false
        let error = await failure("press_key", ["key": "tab"])
        XCTAssertEqual(error?.kind, .failed)
        XCTAssertTrue(error?.message.contains("tab") == true, error?.message ?? "")
    }

    func testOnlyTheButtonsOfTheDeviceArePressed() async throws {
        let phone = try addSession()
        _ = try await toolbox.call("press_button", arguments: ["button": "home"])
        XCTAssertEqual(control(of: phone).pressed, [.home])
        let back = await failure("press_button", ["button": "back"])
        XCTAssertEqual(back?.kind, .unsupported)
        XCTAssertTrue(back?.message.contains("left edge") == true, back?.message ?? "")
        XCTAssertTrue(back?.message.contains("home, recents") == true, back?.message ?? "")
        let rotate = await failure("press_button", ["button": "rotate"])
        XCTAssertEqual(rotate?.kind, .unsupported)

        let android = try addSession(id: "android:p", kind: .android,
                                     control: RemoteFakeControl(buttons: [.back, .home, .recents, .rotate]))
        _ = try await toolbox.call("press_button", arguments: ["device": "android:p", "button": "back"])
        _ = try await toolbox.call("press_button", arguments: ["device": "android:p", "button": "rotate"])
        XCTAssertEqual(control(of: android).pressed, [.back, .rotate])
    }

    func testButtonNamesAreTheCatalogs() {
        let names = RemoteToolCatalog.pressButton.inputSchema["properties"]?["button"]?["enum"]?.arrayValue?
            .compactMap(\.stringValue)
        XCTAssertEqual(Set(names ?? []), Set(DeviceButton.allCases.map(\.remoteName)))
        XCTAssertEqual(DeviceButton(remoteName: "volumeUp"), .volumeUp)
        XCTAssertNil(DeviceButton(remoteName: "volumeup"))
    }

    // MARK: Control readiness

    func testControlThatIsOffIsStartedAndAwaited() async throws {
        let fake = RemoteFakeControl(state: .off)
        fake.onStart = { [weak fake] in
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 200_000_000)
                fake?.state = .ready
            }
        }
        try addSession(control: fake)
        _ = try await toolbox.call("tap", arguments: ["x": 1, "y": 1])
        XCTAssertEqual(fake.starts, 1)
        XCTAssertEqual(fake.touches.count, 2)
    }

    func testControlThatFailsToStartIsNotReadyWithItsMessage() async throws {
        let fake = RemoteFakeControl(state: .failed("old"))
        fake.onStart = { [weak fake] in
            Task { @MainActor in fake?.state = .failed("Unlock the device and try again.") }
        }
        try addSession(control: fake)
        let error = await failure("press_button", ["button": "home"])
        XCTAssertEqual(error?.kind, .notReady)
        XCTAssertTrue(error?.message.contains("Unlock the device") == true, error?.message ?? "")
        XCTAssertEqual(fake.starts, 1)
    }

    func testControlThatTakesTooLongTimesOut() async throws {
        try addSession(control: RemoteFakeControl(state: .starting))
        toolbox.controlStartLimit = 0.3
        let error = await failure("tap", ["x": 1, "y": 1])
        XCTAssertEqual(error?.kind, .timeout)
    }

    /// The window started the control by itself when it opened, and that failed: it falls back
    /// to off without a word, but the call that waited for it gets the reason
    func testAFailedAutomaticStartGivesItsReason() async throws {
        let fake = RemoteFakeControl(state: .starting)
        try addSession(control: fake)
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 200_000_000)
            fake.quietStartFailure = "Unlock the device and try again."
            fake.state = .off
        }
        let error = await failure("tap", ["x": 1, "y": 1])
        XCTAssertEqual(error?.kind, .notReady)
        XCTAssertTrue(error?.message.contains("Unlock the device and try again.") == true, error?.message ?? "")
        XCTAssertEqual(fake.starts, 0)
        let devices = try await toolbox.call("list_devices", arguments: [:]).structured?["devices"]?.arrayValue
        XCTAssertEqual(devices?.first?["control"], "off")
        XCTAssertEqual(devices?.first?["controlMessage"], "Unlock the device and try again.")

        // turned off by the user while a call waits: no reason to give
        fake.quietStartFailure = nil
        fake.state = .starting
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 100_000_000)
            fake.state = .off
        }
        let off = await failure("tap", ["x": 1, "y": 1])
        XCTAssertEqual(off?.message, "Control of Phone usb:phone was turned off.")
    }

    func testADeviceWithoutControlIsNotReady() async throws {
        try addSession(control: nil)
        let error = await failure("tap", ["x": 1, "y": 1])
        XCTAssertEqual(error?.kind, .notReady)
        // looking needs no control
        _ = try await toolbox.call("screenshot", arguments: [:])
    }

    // MARK: Calls that wait in the lane

    /// Input waiting behind another call while the window closes, the device goes away or its
    /// control is replaced is not played: the caller learns why
    func testQueuedInputIsNotPlayedWhenItsDeviceChanged() async throws {
        let changes: [(String, (MirrorSession) -> Void)] = [
            ("was closed", { [unowned self] session in self.host.sessions.removeAll { $0 === session } }),
            ("Cable disconnected", { session in session.state = .disconnected("Cable disconnected") }),
            ("lost its connection", { session in session.control = RemoteFakeControl() }),
            ("Unlock", { session in (session.control as? RemoteFakeControl)?.state = .failed("Unlock the device.") }),
        ]
        for (mention, change) in changes {
            host.sessions = []
            let session = try addSession()
            let fake = control(of: session)
            let first = try await holdTheLane(of: session)
            let second = try await queue("type_text", ["text": "hello"])
            let screenshot = try await queue("screenshot", [:])
            change(session)
            _ = try await first.value
            let error = await failure(of: second) as? RemoteToolError
            XCTAssertEqual(error?.kind, .notReady, mention)
            XCTAssertTrue(error?.message.contains(mention) == true, "\(mention): \(error?.message ?? "")")
            XCTAssertEqual(fake.pasted, [], mention)
            XCTAssertEqual(fake.touches.map(\.phase), [.began, .ended], mention)
            if mention != "lost its connection" && mention != "Unlock" {
                // the picture of a window that is gone is no picture of the device
                let refused = await failure(of: screenshot) as? RemoteToolError
                XCTAssertEqual(refused?.kind, .notReady, mention)
            } else {
                _ = try await screenshot.value
            }
        }
    }

    /// A call whose client went away while it waited plays nothing
    func testACallCancelledWhileItWaitsPlaysNothing() async throws {
        let session = try addSession()
        let first = try await holdTheLane(of: session)
        let second = try await queue("swipe", ["fromX": 100, "fromY": 100, "toX": 200, "toY": 200])
        second.cancel()
        _ = try await first.value
        let error = await failure(of: second)
        XCTAssertTrue(error is CancellationError, "\(String(describing: error))")
        XCTAssertEqual(control(of: session).touches.filter { $0.phase == .began }.count, 1)
    }

    /// Turning the API off stops the input that waits, also before the server has cancelled the
    /// calls, and every call after it
    func testNothingIsPlayedOnceTheAPIIsOff() async throws {
        let session = try addSession()
        let fake = control(of: session)
        let first = try await holdTheLane(of: session)
        let second = try await queue("type_text", ["text": "hello", "submit": true])
        toolbox.isStopped = true
        _ = try await first.value
        let error = await failure(of: second) as? RemoteToolError
        XCTAssertEqual(error?.kind, .notReady)
        XCTAssertTrue(error?.message.contains("turned off") == true, error?.message ?? "")
        let later = await failure("press_button", ["button": "home"])
        XCTAssertEqual(later?.kind, .notReady)
        XCTAssertEqual(fake.pasted, [])
        XCTAssertEqual(fake.keyCodes, [])
        XCTAssertEqual(fake.pressed, [])
        XCTAssertEqual(fake.touches.count, 2)
    }

    /// Waiting for the picture after an input ends at once when the call is cancelled, instead
    /// of going on until `settleLimit` without sleeping
    func testWaitingForThePictureEndsWhenTheCallIsCancelled() async throws {
        let session = try addSession(gray: 40)
        let sink = session.sink
        let wait = Task { await RemoteScreen.settledFrame(of: sink, after: MirrorRecorder.now) != nil }
        try await Task.sleep(nanoseconds: 100_000_000)
        let cancelled = Date()
        wait.cancel()
        _ = await wait.value
        XCTAssertLessThan(Date().timeIntervalSince(cancelled), 0.3)

        // and so does a screenshot that waits for it
        _ = try await toolbox.call("tap", arguments: ["x": 1, "y": 1])
        let screenshot = Task { try await toolbox.call("screenshot", arguments: [:]) }
        try await Task.sleep(nanoseconds: 100_000_000)
        let started = Date()
        screenshot.cancel()
        let error = await failure(of: screenshot)
        XCTAssertTrue(error is CancellationError, "\(String(describing: error))")
        XCTAssertLessThan(Date().timeIntervalSince(started), 0.3)
    }

    /// The lane of a closed window stays while a call still waits in it, so that a call on the
    /// device's next window does not run beside the old ones
    func testClosingKeepsTheLaneOfCallsThatStillWait() async throws {
        let session = try addSession()
        let lane = toolbox.lane(session)
        let first = try await holdTheLane(of: session)
        let close = try await queue("close_device", ["device": "usb:phone"])
        let late = try await queue("type_text", ["text": "late"])
        _ = try await first.value
        _ = try await close.value
        XCTAssertEqual(host.closed, ["usb:phone"])
        let error = await failure(of: late) as? RemoteToolError
        XCTAssertTrue(error?.message.contains("was closed") == true, error?.message ?? "")
        XCTAssertTrue(toolbox.lane(session) === lane, "the lane was dropped while a call waited in it")
        XCTAssertTrue(lane.isIdle)
        XCTAssertEqual(control(of: session).pasted, [])

        // without a call waiting, closing drops it
        try addSession()
        let next = toolbox.lane(host.sessions[0])
        _ = try await toolbox.call("close_device", arguments: ["device": "usb:phone"])
        XCTAssertFalse(toolbox.lane(session) === next)
    }

    // MARK: Screenshots

    private func decode(_ result: RemoteToolResult) throws -> (image: CGImage, mimeType: String) {
        guard case let .image(data, mimeType)? = result.content.first,
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            throw XCTSkip("no image in the result")
        }
        return (image, mimeType)
    }

    /// The gray of the middle pixel of a picture
    private func gray(_ image: CGImage) -> UInt8 {
        var pixel = [UInt8](repeating: 0, count: 4)
        let context = CGContext(data: &pixel, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.draw(image, in: CGRect(x: -CGFloat(image.width / 2), y: -CGFloat(image.height / 2),
                                       width: CGFloat(image.width), height: CGFloat(image.height)))
        return pixel[1]
    }

    func testAScreenshotHasTheSizeOfTheScreenSpace() async throws {
        try addSession(id: "usb:large", width: 1170, height: 2532)
        let space = RemoteToolCatalog.screenSize(forVideo: CGSize(width: 1170, height: 2532))
        let result = try await toolbox.call("screenshot", arguments: [:])
        let (image, mimeType) = try decode(result)
        XCTAssertEqual(mimeType, "image/jpeg")
        XCTAssertEqual(CGSize(width: image.width, height: image.height), space)
        XCTAssertEqual(result.structured?["width"], .number(Double(space.width)))
        XCTAssertEqual(result.structured?["size"], "screen")
        XCTAssertTrue(text(result).contains("\(Int(space.width))×\(Int(space.height))"), text(result))

        let full = try await toolbox.call("screenshot", arguments: ["size": "full", "format": "png"])
        let (fullImage, fullType) = try decode(full)
        XCTAssertEqual(fullType, "image/png")
        XCTAssertEqual(CGSize(width: fullImage.width, height: fullImage.height), CGSize(width: 1170, height: 2532))
        XCTAssertTrue(text(full).contains("do not apply"), text(full))

        let framed = try await toolbox.call("screenshot", arguments: ["deviceFrame": true])
        let (framedImage, _) = try decode(framed)
        XCTAssertLessThanOrEqual(max(framedImage.width, framedImage.height), Int(RemoteToolCatalog.maxLongSide))
        XCTAssertEqual(framed.structured?["deviceFrame"], true)
    }

    /// A screenshot right after an input waits for the picture of its result
    func testAScreenshotAfterAnInputShowsTheFrameThatFollowed() async throws {
        let session = try addSession(gray: 40)
        _ = try await toolbox.call("tap", arguments: ["x": 1, "y": 1])
        let sink = session.sink
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.3) {
            if let next = try? TestFrames.blank(width: 600, height: 1200, format: kCVPixelFormatType_32BGRA, gray: 220) {
                sink.push(next)
            }
        }
        let started = Date()
        let result = try await toolbox.call("screenshot", arguments: ["format": "png"])
        let waited = Date().timeIntervalSince(started)
        XCTAssertEqual(Int(gray(try decode(result).image)), 220, accuracy: 3)
        XCTAssertGreaterThan(waited, 0.25)
        XCTAssertLessThan(waited, RemoteScreen.settleLimit)
    }

    /// A frame that follows the input at once can still show the screen before it: the device
    /// takes a moment to show an input (typed text on a Samsung A27). The screenshot shows what
    /// came after that moment.
    func testAScreenshotAfterAnInputSkipsTheFramesOfTheFirstMoment() async throws {
        let session = try addSession(gray: 40)
        _ = try await toolbox.call("tap", arguments: ["x": 1, "y": 1])
        let sink = session.sink
        for (delay, gray) in [(0.05, 100), (0.45, 220)] {
            DispatchQueue.global().asyncAfter(deadline: .now() + delay) {
                if let next = try? TestFrames.blank(width: 600, height: 1200, format: kCVPixelFormatType_32BGRA,
                                                    gray: UInt8(gray)) {
                    sink.push(next)
                }
            }
        }
        let result = try await toolbox.call("screenshot", arguments: ["format": "png"])
        XCTAssertEqual(Int(gray(try decode(result).image)), 220, accuracy: 3)
    }

    /// Without a new frame the screenshot waits at most `settleLimit` after the input, and not
    /// at all once that has passed
    func testAScreenshotOfAStillScreenWaitsOnlyALittle() async throws {
        try addSession(gray: 40)
        var started = Date()
        _ = try await toolbox.call("screenshot", arguments: [:])
        XCTAssertLessThan(Date().timeIntervalSince(started), 0.3, "no input, no wait")
        _ = try await toolbox.call("tap", arguments: ["x": 1, "y": 1])
        started = Date()
        let result = try await toolbox.call("screenshot", arguments: ["format": "png"])
        XCTAssertEqual(Int(gray(try decode(result).image)), 40, accuracy: 3)
        XCTAssertLessThan(Date().timeIntervalSince(started), RemoteScreen.settleLimit + 0.3)
    }

    func testThumbnailsThatHardlyDifferCountAsTheSame() {
        let base = LumaImage(width: 100, height: 200, fill: 128)
        var caret = base
        for y in 0..<5 { caret[50, y] = 0 }
        XCTAssertTrue(RemoteScreen.same(base, base))
        XCTAssertTrue(RemoteScreen.same(base, caret), "a caret is no change")
        var moved = base
        for y in 0..<200 { for x in 0..<50 { moved[x, y] = 30 } }
        XCTAssertFalse(RemoteScreen.same(base, moved))
        XCTAssertFalse(RemoteScreen.same(base, LumaImage(width: 50, height: 200, fill: 128)))
    }

    // MARK: Text

    private let lines = [
        TestFrames.Line(text: "General", x: 60, top: 200),
        TestFrames.Line(text: "Privacy and Security", x: 60, top: 600),
    ]

    @discardableResult
    private func textSession() throws -> MirrorSession {
        let session = MirrorSession(id: "usb:text", kind: .cable, deviceName: "Phone", modelIdentifier: "iPhone14,2",
                                    muted: true)
        let (frame, _) = try TestFrames.text(lines, width: 600, height: 1200, format: kCVPixelFormatType_32BGRA)
        session.sink.push(frame)
        session.state = .live
        session.control = RemoteFakeControl()
        host.sessions.append(session)
        return session
    }

    func testReadTextListsTheLinesWithTheirPlaces() async throws {
        try textSession()
        let result = try await toolbox.call("read_text", arguments: [:])
        let read = try XCTUnwrap(result.structured?["lines"]?.arrayValue)
        XCTAssertEqual(read.compactMap { $0["text"]?.stringValue }, ["General", "Privacy and Security"])
        let first = try XCTUnwrap(read.first)
        XCTAssertEqual(first["x"]?.doubleValue ?? 0, 60, accuracy: 8)
        XCTAssertEqual(first["y"]?.doubleValue ?? 0, 200, accuracy: 20)
        XCTAssertTrue(text(result).contains("\"Privacy and Security\""), text(result))
    }

    func testTapOnTextTapsTheMiddleOfItsLine() async throws {
        let session = try textSession()
        let result = try await toolbox.call("tap", arguments: ["text": "privacy"])
        let point = try XCTUnwrap(control(of: session).touches.first?.point)
        XCTAssertEqual(point.y * 1200, 600 + 24, accuracy: 25)
        XCTAssertGreaterThan(point.x * 600, 100)
        XCTAssertEqual(result.structured?["text"], "Privacy and Security")

        let none = await failure("tap", ["text": "Bluetooth"])
        XCTAssertEqual(none?.kind, .notFound)
    }

    func testMatchingTextPrefersTheExactLine() {
        func line(_ text: String, _ top: CGFloat) -> RecognizedLine {
            RecognizedLine(text: text, rect: CGRect(x: 0.1, y: top, width: 0.5, height: 0.03))
        }
        let lines = [line("Settings and Privacy", 0.5), line("Settings", 0.2), line("OK", 0.7), line("OK", 0.8),
                     line("Wi-Fi  Network", 0.4)]
        XCTAssertEqual(RemoteScreen.match("Settings", in: lines), .one(lines[1]))
        XCTAssertEqual(RemoteScreen.match(" Settings ", in: lines), .one(lines[1]))
        // no exact match: every line containing it, ignoring case, in reading order
        XCTAssertEqual(RemoteScreen.match("settings", in: lines), .several([lines[1], lines[0]]))
        XCTAssertEqual(RemoteScreen.match("privacy", in: lines), .one(lines[0]))
        XCTAssertEqual(RemoteScreen.match("OK", in: lines), .several([lines[2], lines[3]]))
        XCTAssertEqual(RemoteScreen.match("Wi-Fi Network", in: lines), .one(lines[4]))
        XCTAssertEqual(RemoteScreen.match("Bluetooth", in: lines), RemoteScreen.TextMatch.none)
    }

    // MARK: list_devices, open_device, close_device

    func testListDevicesDescribesMirroredAndConnectedDevices() async throws {
        let phone = try addSession(id: "usb:phone", width: 1200, height: 600)
        control(of: phone).state = .failed("The agent is not built.")
        host.connectedDevices = [
            RemoteAvailableDevice(id: "usb:phone", name: "Phone", platform: .ios, connection: "cable"),
            RemoteAvailableDevice(id: "android:p", name: "Pixel", platform: .android, connection: "usb",
                                  blocker: "USB debugging is not allowed yet"),
        ]
        let result = try await toolbox.call("list_devices", arguments: [:])
        let devices = try XCTUnwrap(result.structured?["devices"]?.arrayValue)
        XCTAssertEqual(devices.compactMap { $0["id"]?.stringValue }, ["usb:phone", "android:p"],
                       "a mirrored device is listed once")
        let mirrored = devices[0]
        XCTAssertEqual(mirrored["platform"], "ios")
        XCTAssertEqual(mirrored["connection"], "cable")
        XCTAssertEqual(mirrored["state"], "live")
        XCTAssertEqual(mirrored["control"], "failed")
        XCTAssertEqual(mirrored["controlMessage"], "The agent is not built.")
        XCTAssertEqual(mirrored["screen"], ["width": 1200, "height": 600, "orientation": "landscape"])
        XCTAssertEqual(mirrored["buttons"]?.arrayValue?.count, RemoteFakeControl.phoneButtons.count)
        let available = devices[1]
        XCTAssertEqual(available["state"], "available")
        XCTAssertEqual(available["platform"], "android")
        XCTAssertEqual(available["note"], "USB debugging is not allowed yet")
        XCTAssertTrue(text(result).contains("usb:phone"), text(result))
    }

    func testOpenDeviceWaitsForThePicture() async throws {
        host.connectedDevices = [RemoteAvailableDevice(id: "usb:new", name: "iPad", platform: .ios, connection: "cable")]
        host.onOpen = { [unowned self] device in
            let session = MirrorSession(id: device.id, kind: .cable, deviceName: device.name, modelIdentifier: nil, muted: true)
            self.host.sessions.append(session)
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 200_000_000)
                if let frame = try? TestFrames.blank(width: 600, height: 800, format: kCVPixelFormatType_32BGRA) {
                    session.sink.push(frame)
                }
                session.state = .live
            }
        }
        let result = try await toolbox.call("open_device", arguments: ["device": "usb:new"])
        XCTAssertEqual(host.opened, ["usb:new"])
        XCTAssertEqual(result.structured?["state"], "live")
        XCTAssertEqual(result.structured?["screen"]?["width"], 600)
        let again = try await toolbox.call("open_device", arguments: ["device": "usb:new"])
        XCTAssertTrue(text(again).contains("already"), text(again))
        XCTAssertEqual(host.opened, ["usb:new"])
    }

    func testOpenDeviceTimesOutAndHonoursBlockers() async throws {
        host.connectedDevices = [
            RemoteAvailableDevice(id: "usb:dark", name: "iPhone", platform: .ios, connection: "cable"),
            RemoteAvailableDevice(id: "android:locked", name: "Pixel", platform: .android, connection: "usb",
                                  blocker: "USB debugging is not allowed yet"),
        ]
        host.onOpen = { [unowned self] device in
            self.host.sessions.append(MirrorSession(id: device.id, kind: .cable, deviceName: device.name,
                                                    modelIdentifier: nil, muted: true))
        }
        toolbox.openLimit = 0.3
        let timeout = await failure("open_device", ["device": "usb:dark"])
        XCTAssertEqual(timeout?.kind, .timeout)
        let blocked = await failure("open_device", ["device": "android:locked"])
        XCTAssertEqual(blocked?.kind, .notReady)
        XCTAssertEqual(host.opened, ["usb:dark"])
        host.openError = RemoteToolError(.notReady, "no camera access")
        host.sessions = []
        let camera = await failure("open_device", ["device": "usb:dark"])
        XCTAssertEqual(camera, RemoteToolError(.notReady, "no camera access"))
    }

    /// A window that shows its device went away is opened anew once the device is back
    func testOpenDeviceReopensADisconnectedWindow() async throws {
        let old = try addSession(id: "usb:back")
        old.state = .disconnected("Cable disconnected")
        host.connectedDevices = [RemoteAvailableDevice(id: "usb:back", name: "iPhone", platform: .ios, connection: "cable")]
        host.onOpen = { [unowned self] device in
            let session = MirrorSession(id: device.id, kind: .cable, deviceName: device.name, modelIdentifier: nil, muted: true)
            session.sink.push(try! TestFrames.blank(width: 600, height: 800, format: kCVPixelFormatType_32BGRA))
            session.state = .live
            self.host.sessions.append(session)
        }
        _ = try await toolbox.call("open_device", arguments: ["device": "usb:back"])
        XCTAssertEqual(host.closed, ["usb:back"])
        XCTAssertEqual(host.opened, ["usb:back"])
        XCTAssertFalse(host.sessions.contains { $0 === old })
    }

    /// The capture of an iPhone that does not start is reported at once, not after `openLimit`
    func testOpenDeviceReportsAFailureOfTheHostAtOnce() async throws {
        host.connectedDevices = [RemoteAvailableDevice(id: "usb:busy", name: "iPhone", platform: .ios, connection: "cable")]
        host.openDelay = 0.1
        host.openError = RemoteToolError(.failed, "iPhone could not be opened: The device is already open in another app.")
        let started = Date()
        let error = await failure("open_device", ["device": "usb:busy"])
        XCTAssertEqual(error, host.openError)
        XCTAssertLessThan(Date().timeIntervalSince(started), 2)
    }

    func testCloseDeviceClosesTheWindow() async throws {
        try addSession()
        host.connectedDevices = [RemoteAvailableDevice(id: "android:p", name: "Pixel", platform: .android, connection: "usb")]
        let closed = try await toolbox.call("close_device", arguments: ["device": "usb:phone"])
        XCTAssertEqual(closed.structured?["closed"], true)
        XCTAssertEqual(host.closed, ["usb:phone"])
        let notOpen = try await toolbox.call("close_device", arguments: ["device": "android:p"])
        XCTAssertEqual(notOpen.structured?["closed"], false)
    }

    // MARK: Recording

    /// Only the refusals: a real recording would be saved on the desktop
    func testRecordingNeedsAPictureAndStopNeedsARecording() async throws {
        let session = MirrorSession(id: "usb:blank", kind: .cable, deviceName: "Phone", modelIdentifier: nil, muted: true)
        session.state = .live
        host.sessions = [session]
        let start = await failure("start_recording")
        XCTAssertEqual(start?.kind, .notReady)
        let stop = await failure("stop_recording")
        XCTAssertEqual(stop?.kind, .notReady)
        XCTAssertFalse(session.isRecording)
    }
}
