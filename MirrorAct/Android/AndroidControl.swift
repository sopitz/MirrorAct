// SPDX-License-Identifier: GPL-3.0-or-later
import AppKit

/// Control of an Android device: mouse, trackpad and keyboard as control messages of the
/// scrcpy server (format: app/src/control_msg.c in the scrcpy project, all big-endian).
final class AndroidControl: DeviceControl {
    private let client: ScrcpyClient
    private let samsung: Bool
    private var clipboardSequence: UInt64 = 0
    /// When the last paste went to the phone, the remote API's or the user's ⌘V (main thread)
    private var lastPaste: ContinuousClock.Instant?
    /// How long a paste waits after the one before: the app reads the clipboard only when it
    /// handles the paste key, and a paste that came sooner would replace what it reads
    static let pasteGap: Duration = .milliseconds(250)
    let buttons: [DeviceButton]

    init(client: ScrcpyClient, info: AndroidDeviceInfo?) {
        self.client = client
        samsung = info?.manufacturer?.lowercased() == "samsung"
        // like the phone's navigation bar: Samsung defaults to Recents | Home | Back (configurable)
        let navigation: [DeviceButton] = samsung && info?.samsungKeyOrder != 1
            ? [.recents, .home, .back] : [.back, .home, .recents]
        buttons = navigation + [.notifications, .volumeUp, .volumeDown, .power, .rotate]
    }

    /// Icons as on the phone: Samsung "|||  ▢  <", otherwise the Android default "◁  ○  □"
    func glyph(for button: DeviceButton) -> DeviceButton.Glyph {
        switch (samsung, button) {
        case (true, .recents): DeviceButton.Glyph(symbol: "line.3.horizontal", rotation: 90)
        case (true, .home): DeviceButton.Glyph(symbol: "app")
        case (true, .back): DeviceButton.Glyph(symbol: "chevron.backward")
        case (false, .back): DeviceButton.Glyph(symbol: "arrowtriangle.backward")
        case (false, .home): DeviceButton.Glyph(symbol: "circle")
        case (false, .recents): DeviceButton.Glyph(symbol: "square")
        default: DeviceButton.Glyph(symbol: button.symbol)
        }
    }
    /// always controllable while the connection is up
    let startsOnDemand = false

    // MARK: Touch and scrolling

    /// "Finger" instead of mouse: Android treats the input like a touch on the screen
    private static let fingerPointer = UInt64(bitPattern: -2)

    func touch(_ phase: TouchPhase, at point: CGPoint) {
        guard let position = position(point) else { return }
        let action: UInt8, pressure: UInt16, buttons: UInt32
        switch phase {
        case .began: (action, pressure, buttons) = (0, 0xFFFF, 1)   // ACTION_DOWN
        case .moved: (action, pressure, buttons) = (2, 0xFFFF, 1)   // ACTION_MOVE
        case .ended: (action, pressure, buttons) = (1, 0, 0)        // ACTION_UP
        }
        var message = Message(type: 2)
        message.u8(action)
        message.u64(Self.fingerPointer)
        message.append(position)
        message.u16(pressure)
        message.u32(1)          // action button: primary
        message.u32(buttons)
        client.send(message.data)
    }

    func scroll(at point: CGPoint, dx: CGFloat, dy: CGFloat, precise: Bool) {
        guard let position = position(point) else { return }
        // like SDL: scale precise trackpad values (points) down to wheel steps
        let factor: CGFloat = precise ? 0.1 : 1
        func fixed(_ value: CGFloat) -> UInt16 {
            let normalized = max(-1, min(1, value * factor / 16))
            return UInt16(bitPattern: Int16(max(-0x8000, min(0x7FFF, (normalized * 0x8000).rounded()))))
        }
        var message = Message(type: 3)
        message.append(position)
        message.u16(fixed(dx))
        message.u16(fixed(dy))
        message.u32(0)
        client.send(message.data)
    }

    /// Point (0…1) → pixel in the video image + image size; the server drops events for an old size
    private func position(_ point: CGPoint) -> Message.Position? {
        let size = client.videoSize
        guard size.width > 0, size.height > 0 else { return nil }
        let x = Int32(max(0, min(size.width - 1, (point.x * size.width).rounded(.down))))
        let y = Int32(max(0, min(size.height - 1, (point.y * size.height).rounded(.down))))
        return Message.Position(x: x, y: y, width: UInt16(size.width), height: UInt16(size.height))
    }

    // MARK: Keys

    func press(_ button: DeviceButton) {
        switch button {
        case .back:
            // back, or turn the screen on if it is off
            for action: UInt8 in [0, 1] {
                var message = Message(type: 4)
                message.u8(action)
                client.send(message.data)
            }
        case .home: tap(keycode: 3)
        case .recents: tap(keycode: 187)
        case .volumeUp: tap(keycode: 24)
        case .volumeDown: tap(keycode: 25)
        case .power: tap(keycode: 26)
        case .notifications: client.send(Message(type: 5).data)
        case .rotate: client.send(Message(type: 11).data)
        }
    }

    private func tap(keycode: UInt32) {
        sendKey(keycode, down: true, repeat: 0, meta: 0)
        sendKey(keycode, down: false, repeat: 0, meta: 0)
    }

    private func sendKey(_ keycode: UInt32, down: Bool, repeat: UInt32, meta: UInt32) {
        var message = Message(type: 0)
        message.u8(down ? 0 : 1)
        message.u32(keycode)
        message.u32(`repeat`)
        message.u32(meta)
        client.send(message.data)
    }

    func key(_ event: NSEvent) -> Bool {
        let down = event.type == .keyDown
        let flags = event.modifierFlags
        guard !flags.contains(.command) else { return false }
        var meta: UInt32 = 0
        if flags.contains(.shift) { meta |= 0x41 }      // META_SHIFT_ON | META_SHIFT_LEFT_ON
        if flags.contains(.option) { meta |= 0x12 }     // META_ALT_ON | META_ALT_LEFT_ON
        if flags.contains(.control) { meta |= 0x3000 }  // META_CTRL_ON | META_CTRL_LEFT_ON

        if let keycode = Self.specialKeys[event.keyCode] {
            sendKey(keycode, down: down, repeat: event.isARepeat ? 1 : 0, meta: meta)
            return true
        }
        // ⌃ + letter/digit (e.g. ⌃A) as a key code
        if flags.contains(.control), let char = event.charactersIgnoringModifiers?.lowercased().unicodeScalars.first,
           let keycode = Self.keycode(for: char) {
            sendKey(keycode, down: down, repeat: event.isARepeat ? 1 : 0, meta: meta)
            return true
        }
        // everything else as text: umlauts and special characters as the Mac keyboard produces them
        guard let text = event.characters, !text.isEmpty,
              !text.unicodeScalars.contains(where: { $0.properties.generalCategory == .control
                                                     || (0xF700...0xF8FF).contains($0.value) }) else { return false }
        if down {
            var message = Message(type: 1)
            message.string(text)
            client.send(message.data)
        }
        return true
    }

    /// macOS key code → Android key code
    private static let specialKeys: [UInt16: UInt32] = [
        36: 66, 76: 66,     // Return, Enter → ENTER
        48: 61,             // Tab
        51: 67,             // ⌫ → DEL
        117: 112,           // ⌦ → FORWARD_DEL
        53: 4,              // Esc → BACK
        123: 21, 124: 22, 125: 20, 126: 19,   // arrows
        115: 122, 119: 123, // Home, End
        116: 92, 121: 93,   // Page Up/Down
    ]

    private static func keycode(for char: Unicode.Scalar) -> UInt32? {
        switch char.value {
        case 0x61...0x7A: return 29 + char.value - 0x61   // a…z → KEYCODE_A…
        case 0x30...0x39: return 7 + char.value - 0x30    // 0…9 → KEYCODE_0…
        default: return nil
        }
    }

    // MARK: Clipboard

    func paste(_ text: String) {
        clipboardSequence += 1
        var message = Message(type: 9)
        message.u64(clipboardSequence)
        message.u8(1)               // paste right away
        message.string(text)
        client.send(message.data)
        lastPaste = .now
    }

    // MARK: Remote API

    /// Text and keys as `textSteps` plan them, gestures and buttons through `replay`. Returns
    /// once the messages have left the Mac: the scrcpy server injects them in order as they
    /// arrive, it does not say when the phone has carried them out. Throws if the connection
    /// to the phone is gone, and stops between the steps of a text once the call is cancelled.
    @MainActor func perform(_ input: DeviceInput) async throws {
        switch input {
        case let .text(text):
            for step in Self.textSteps(text) {
                try Task.checkCancellation()
                switch step {
                case let .type(part):
                    var message = Message(type: 1)
                    message.string(part)
                    client.send(message.data)
                case let .paste(part):
                    try await waitAfterLastPaste()
                    paste(part)
                case let .key(keycode):
                    tap(keycode: keycode)
                }
            }
        case let .key(key, count):
            for _ in 0..<max(1, count) { tap(keycode: Self.keycode(for: key)) }
        case .gesture, .button:
            try await replay(input)
        }
        try await requireSent()
    }

    /// Waits until the last paste, also one of an earlier call or the user's ⌘V, is `pasteGap`
    /// old: the app may not have read the clipboard before
    @MainActor private func waitAfterLastPaste() async throws {
        guard let lastPaste else { return }
        // the last paste has left the Mac; the gap is counted from when it was handed on
        try await requireSent()
        let ready = lastPaste.advanced(by: Self.pasteGap)
        if ContinuousClock.now < ready {
            try await Task.sleep(until: ready, clock: .continuous)
        }
    }

    /// The messages sent so far have been written to the phone's socket
    @MainActor private func requireSent() async throws {
        guard await client.sent() else {
            throw DeviceInputError(message: "The connection to the phone has ended.")
        }
    }

    /// One piece of text as it goes to the phone
    enum TextStep: Equatable {
        /// typed as key presses (scrcpy's "inject text")
        case type(String)
        /// through the phone's clipboard and its paste key
        case paste(String)
        /// an Android key code: Return and Tab
        case key(UInt32)
    }

    /// The scrcpy server types text with the key map of a virtual keyboard: it has the printable
    /// ASCII characters and fails on others (umlauts, emoji, other scripts), and it takes at most
    /// 300 bytes per message. A piece of text with only such characters is typed (in parts of at
    /// most 300 characters); any other piece goes through the clipboard, which takes all of
    /// Unicode but replaces what the phone's clipboard held. Line breaks and tabs are the keys
    /// Return and Tab between the pieces, as on iOS, where the agent types them as keys too.
    static func textSteps(_ text: String) -> [TextStep] {
        var steps: [TextStep] = []
        var piece = ""
        func finishPiece() {
            guard !piece.isEmpty else { return }
            if piece.unicodeScalars.allSatisfy({ (0x20...0x7E).contains($0.value) }) {
                var rest = Substring(piece)
                while !rest.isEmpty {
                    steps.append(.type(String(rest.prefix(300))))
                    rest = rest.dropFirst(300)
                }
            } else {
                steps.append(.paste(piece))
            }
            piece = ""
        }
        for character in text {
            switch character {
            case "\n", "\r\n", "\r":
                finishPiece()
                steps.append(.key(66))   // KEYCODE_ENTER
            case "\t":
                finishPiece()
                steps.append(.key(61))   // KEYCODE_TAB
            default:
                piece.append(character)
            }
        }
        finishPiece()
        return steps
    }

    /// Android key codes of the keys of the remote API
    static func keycode(for key: DeviceKey) -> UInt32 {
        switch key {
        case .return: 66        // KEYCODE_ENTER
        case .backspace: 67     // KEYCODE_DEL
        case .delete: 112       // KEYCODE_FORWARD_DEL
        case .tab: 61           // KEYCODE_TAB
        }
    }
}

/// Control message in the scrcpy server's binary format
private struct Message {
    struct Position {
        let x: Int32, y: Int32, width: UInt16, height: UInt16
    }

    private(set) var data = Data()

    init(type: UInt8) { data.append(type) }

    mutating func u8(_ value: UInt8) { data.append(value) }
    mutating func u16(_ value: UInt16) { withUnsafeBytes(of: value.bigEndian) { data.append(contentsOf: $0) } }
    mutating func u32(_ value: UInt32) { withUnsafeBytes(of: value.bigEndian) { data.append(contentsOf: $0) } }
    mutating func u64(_ value: UInt64) { withUnsafeBytes(of: value.bigEndian) { data.append(contentsOf: $0) } }

    mutating func append(_ position: Position) {
        u32(UInt32(bitPattern: position.x))
        u32(UInt32(bitPattern: position.y))
        u16(position.width)
        u16(position.height)
    }

    /// Length (4 bytes) + UTF-8; the server takes at most 300 bytes of text or 256 KiB of clipboard
    mutating func string(_ text: String) {
        var bytes = Array(text.utf8)
        let limit = data.first == 1 ? 300 : (1 << 18) - 14
        if bytes.count > limit {
            bytes = Array(bytes.prefix(limit))
            while let last = bytes.last, last & 0xC0 == 0x80 { bytes.removeLast() }   // no half characters
            if let last = bytes.last, last & 0x80 != 0 { bytes.removeLast() }
        }
        u32(UInt32(bytes.count))
        data.append(contentsOf: bytes)
    }
}
