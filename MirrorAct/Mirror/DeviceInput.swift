// SPDX-License-Identifier: GPL-3.0-or-later
import AppKit

/// Input that is played as a whole and awaited: the remote API returns only once the device has
/// carried it out, so that the next screenshot shows its result. The mouse and the keyboard of
/// the mirror window do not use this; they keep sending `touch`, `scroll`, `key`, `press` and
/// `paste` as the events arrive.
enum DeviceInput: Equatable {
    /// One finger: down at the first point, along the points in between, up at the last
    case gesture([GesturePoint])
    /// Text for the field that has the focus; "\n" is Return and "\t" Tab, as on a keyboard
    case text(String)
    /// A key of the keyboard, pressed `count` times
    case key(DeviceKey, count: Int)
    /// One of `DeviceControl.buttons`
    case button(DeviceButton)
}

extension DeviceInput {
    /// `text` with Windows ("\r\n") and old Mac ("\r") line breaks as "\n": one Return per line
    /// break on every device. The agent of an iPhone types "\r" as a Return of its own, so a
    /// "\r\n" would be two there.
    static func normalizingLineBreaks(_ text: String) -> String {
        text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
    }
}

/// A point of a gesture: 0…1 like `DeviceControl.touch` (oriented like the video), `time` in
/// seconds since the finger went down
struct GesturePoint: Equatable {
    var x: CGFloat
    var y: CGFloat
    var time: TimeInterval

    var position: CGPoint { CGPoint(x: x, y: y) }
}

/// The keys the remote API can press besides typing text
enum DeviceKey: String, CaseIterable {
    case `return`, backspace, delete, tab
}

/// Why awaited input failed, for the caller
struct DeviceInputError: LocalizedError, Equatable {
    let message: String
    var errorDescription: String? { message }
}

extension DeviceControl {
    @MainActor func perform(_ input: DeviceInput) async throws {
        try await replay(input)
    }

    /// Plays `input` through the methods the mirror window uses, with the real delays between
    /// the points of a gesture. That is all a device needs that injects every event as it arrives
    /// (Android: the scrcpy server); it returns once the last event has been handed on.
    @MainActor func replay(_ input: DeviceInput) async throws {
        switch input {
        case let .gesture(points):
            await replayGesture(points)
        case let .text(text):
            paste(text)
        case let .key(deviceKey, count):
            for _ in 0..<max(0, count) {
                // only the key going down says whether the device took it
                let taken = deviceKey.events().map { key($0) }
                guard taken.first == true else {
                    throw DeviceInputError(message: "The device does not take the key \(deviceKey.rawValue).")
                }
            }
        case let .button(button):
            press(button)
        }
    }

    /// Down, moves at the times of the points, up. Each point waits for its time measured from
    /// the start, so that delays do not add up. A cancelled task plays the rest at once: the
    /// finger must always lift again.
    @MainActor private func replayGesture(_ points: [GesturePoint]) async {
        guard let first = points.first else { return }
        let clock = ContinuousClock()
        let start = clock.now
        touch(.began, at: first.position)
        var last = first
        for point in points.dropFirst() {
            try? await clock.sleep(until: start.advanced(by: .seconds(point.time)), tolerance: .milliseconds(2))
            if point.position != last.position { touch(.moved, at: point.position) }
            last = point
        }
        touch(.ended, at: last.position)
    }
}

extension DeviceKey {
    /// What a Mac keyboard sends for the key, down and up: `DeviceControl.key` maps it like
    /// a key pressed in the mirror window
    func events() -> [NSEvent] {
        let code: UInt16, characters: String
        switch self {
        case .return: (code, characters) = (36, "\r")
        case .backspace: (code, characters) = (51, "\u{7F}")
        case .delete: (code, characters) = (117, String(UnicodeScalar(NSDeleteFunctionKey)!))
        case .tab: (code, characters) = (48, "\t")
        }
        return [NSEvent.EventType.keyDown, .keyUp].compactMap { type in
            NSEvent.keyEvent(with: type, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                             windowNumber: 0, context: nil, characters: characters,
                             charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code)
        }
    }
}
