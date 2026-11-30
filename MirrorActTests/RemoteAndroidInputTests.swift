// SPDX-License-Identifier: GPL-3.0-or-later
import CoreVideo
import Darwin
import XCTest
@testable import MirrorAct

/// What the remote API's input sends to an Android phone: the control messages of a scrcpy
/// client whose control socket is one end of a socket pair, read at the other end. No phone and
/// no adb; nothing here opens a window.
@MainActor
final class RemoteAndroidInputTests: XCTestCase {
    private var client: ScrcpyClient!
    private var control: AndroidControl!
    private var reader: ControlReader!
    private var readerFD: Int32 = -1

    override func setUp() async throws {
        var fds: [Int32] = [-1, -1]
        XCTAssertEqual(socketpair(AF_UNIX, SOCK_STREAM, 0, &fds), 0)
        var on: Int32 = 1
        setsockopt(fds[0], SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        client = ScrcpyClient(serial: "test", options: ScrcpyClient.Options())
        client.useControlSocketForTesting(fds[0])
        readerFD = fds[1]
        reader = ControlReader(fd: fds[1])
        control = AndroidControl(client: client, info: nil)
    }

    override func tearDown() async throws {
        // closes the client's end: the reader sees the end of the stream and stops
        client.stop()
        try await Task.sleep(nanoseconds: 20_000_000)
        close(readerFD)
    }

    /// The pastes (SET_CLIPBOARD with paste) that arrived, with their text and time
    private func pastes() -> [(text: String, time: ContinuousClock.Instant)] {
        reader.messages.compactMap { entry in
            entry.message.type == 9 ? (entry.message.text ?? "", entry.time) : nil
        }
    }

    private func waitForMessages(_ count: Int) async throws {
        let deadline = Date().addingTimeInterval(5)
        while reader.messages.count < count {
            guard Date() < deadline else { throw RemoteTestError.timeout("\(count) messages") }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
    }

    private func seconds(_ duration: Duration) -> Double {
        Double(duration.components.seconds) + Double(duration.components.attoseconds) / 1e18
    }

    /// Two texts the phone cannot type, one call after the other (`type_text("Zürich")`, then
    /// `type_text("Genève")`): the second paste waits until the app had time to read the first
    func testAPasteWaitsForThePasteOfTheCallBefore() async throws {
        try await control.perform(.text("Zürich"))
        try await control.perform(.text("Genève"))
        try await waitForMessages(2)
        let pastes = pastes()
        XCTAssertEqual(pastes.map(\.text), ["Zürich", "Genève"])
        XCTAssertGreaterThanOrEqual(seconds(pastes[1].time - pastes[0].time), seconds(AndroidControl.pasteGap) - 0.03)
    }

    /// … also after the user's ⌘V in the window, and within one text
    func testAPasteWaitsForTheUsersPasteAndTheOneBeforeInTheSameText() async throws {
        control.paste("from the Mac")
        try await control.perform(.text("Grüsse\nAdieu – à bientôt"))
        try await waitForMessages(5)
        let pastes = pastes()
        XCTAssertEqual(pastes.map(\.text), ["from the Mac", "Grüsse", "Adieu – à bientôt"])
        for (earlier, later) in zip(pastes, pastes.dropFirst()) {
            XCTAssertGreaterThanOrEqual(seconds(later.time - earlier.time), seconds(AndroidControl.pasteGap) - 0.03)
        }
        // Return between them, down and up
        XCTAssertEqual(reader.messages.compactMap(\.message.keycode), [66, 66])
    }

    /// Text that the phone can type goes at once, without waiting for an earlier paste
    func testTypedTextDoesNotWait() async throws {
        try await control.perform(.text("Zürich"))
        let started = ContinuousClock.now
        try await control.perform(.text("ok"))
        XCTAssertLessThan(seconds(ContinuousClock.now - started), 0.1)
        try await waitForMessages(2)
        XCTAssertEqual(reader.messages.map(\.message.type), [9, 1])
    }

    /// A cancelled call stops between the steps of its text: what follows is not sent
    func testACancelledTextStopsBetweenItsSteps() async throws {
        let control = control!
        let typing = Task { try await control.perform(.text("Zürich\nGenève\nok")) }
        // the first paste and Return are sent, the second paste waits for the gap
        try await waitForMessages(3)
        typing.cancel()
        do {
            try await typing.value
            XCTFail("the text should stop")
        } catch {
            XCTAssertTrue(error is CancellationError, "\(error)")
        }
        try await Task.sleep(nanoseconds: 400_000_000)
        XCTAssertEqual(pastes().map(\.text), ["Zürich"])
        XCTAssertFalse(reader.messages.contains { $0.message.type == 1 }, "\"ok\" was typed")
    }

    /// Input after the connection ended fails instead of being dropped in silence
    func testInputAfterTheConnectionEndedFails() async throws {
        try await control.perform(.key(.tab, count: 1))
        client.stop()
        for input: DeviceInput in [.text("hello"), .text("Grüsse"), .key(.return, count: 1),
                                   .gesture([GesturePoint(x: 0.5, y: 0.5, time: 0)])] {
            do {
                try await control.perform(input)
                XCTFail("\(input) should fail")
            } catch let error as DeviceInputError {
                XCTAssertTrue(error.message.contains("connection"), error.message)
            }
        }
        // a client that never connected
        let unconnected = AndroidControl(client: ScrcpyClient(serial: "none", options: ScrcpyClient.Options()), info: nil)
        do {
            try await unconnected.perform(.text("hello"))
            XCTFail("an unconnected phone took the text")
        } catch is DeviceInputError {}
    }

    /// Through the toolbox: the caller learns that the input did not reach the phone
    func testTheToolboxReportsInputThatDidNotReachThePhone() async throws {
        let host = RemoteFakeHost()
        let session = MirrorSession(id: "android:p", kind: .android, deviceName: "Pixel", modelIdentifier: "android",
                                    muted: true)
        session.sink.push(try TestFrames.blank(width: 600, height: 1200, format: kCVPixelFormatType_32BGRA))
        session.state = .live
        session.control = control
        host.sessions = [session]
        let toolbox = DeviceToolbox(host: host)
        _ = try await toolbox.call("type_text", arguments: ["text": "hi"])
        client.stop()
        do {
            _ = try await toolbox.call("tap", arguments: ["x": 10, "y": 10])
            XCTFail("the tap cannot have reached the phone")
        } catch let error as RemoteToolError {
            XCTAssertEqual(error.kind, .failed)
            XCTAssertTrue(error.message.contains("connection to the phone has ended"), error.message)
        }
    }
}

/// Reads the control messages a scrcpy client writes, with the time each one arrived: the
/// messages the remote API's text needs (keys, typed text, the clipboard)
final class ControlReader: @unchecked Sendable {
    struct Message: Equatable {
        var type: UInt8
        var text: String?
        var keycode: UInt32?
    }

    private let lock = NSLock()
    private var buffer: [UInt8] = []
    private var parsed: [(message: Message, time: ContinuousClock.Instant)] = []

    init(fd: Int32) {
        Thread.detachNewThread { [self] in
            var chunk = [UInt8](repeating: 0, count: 4096)
            while true {
                let count = read(fd, &chunk, chunk.count)
                guard count > 0 else { return }
                let now = ContinuousClock.now
                lock.withLock {
                    buffer += chunk[0..<count]
                    parse(at: now)
                }
            }
        }
    }

    var messages: [(message: Message, time: ContinuousClock.Instant)] {
        lock.withLock { parsed }
    }

    private func u32(at offset: Int) -> UInt32 {
        buffer[offset..<offset + 4].reduce(0) { $0 << 8 | UInt32($1) }
    }

    /// Takes the complete messages off the buffer (format: app/src/control_msg.c of scrcpy)
    private func parse(at time: ContinuousClock.Instant) {
        while let type = buffer.first {
            let message: Message, length: Int
            switch type {
            case 0:     // INJECT_KEYCODE: action, keycode, repeat, meta
                guard buffer.count >= 14 else { return }
                (message, length) = (Message(type: type, keycode: u32(at: 2)), 14)
            case 1:     // INJECT_TEXT: length, UTF-8
                guard buffer.count >= 5, buffer.count >= 5 + Int(u32(at: 1)) else { return }
                let size = Int(u32(at: 1))
                (message, length) = (Message(type: type, text: String(decoding: buffer[5..<5 + size], as: UTF8.self)), 5 + size)
            case 2:     // INJECT_TOUCH_EVENT
                guard buffer.count >= 32 else { return }
                (message, length) = (Message(type: type), 32)
            case 9:     // SET_CLIPBOARD: sequence, paste, length, UTF-8
                guard buffer.count >= 14, buffer.count >= 14 + Int(u32(at: 10)) else { return }
                let size = Int(u32(at: 10))
                (message, length) = (Message(type: type, text: String(decoding: buffer[14..<14 + size], as: UTF8.self)), 14 + size)
            default:
                XCTFail("unexpected control message \(type)")
                buffer = []
                return
            }
            parsed.append((message, time))
            buffer.removeFirst(length)
        }
    }
}
