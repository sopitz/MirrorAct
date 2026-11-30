// SPDX-License-Identifier: GPL-3.0-or-later
import CoreGraphics
import Foundation

/// The tools of the remote API, for MCP and REST alike: names, arguments, descriptions and routes.
/// The descriptions are written for a language model that drives the device, in English like the
/// rest of the protocol.
///
/// Positions: every tool that takes or returns a place on the screen uses the device's screen
/// space, the pixels of the picture `screenshot` returns by default: (0, 0) top left, `width` ×
/// `height` as `list_devices` and `screenshot` report them, oriented like the picture. It is the
/// device's video scaled down so that a language model sees the picture without the service
/// scaling it again (`screenSize(forVideo:)`); a model's positions then fit the picture it was
/// shown. With `normalized: true` positions are fractions 0…1 of width and height instead.
enum RemoteToolCatalog {
    // MARK: Screen space

    /// Longest side of the screen space; Claude scales larger pictures down before the model sees
    /// them, and its positions would then no longer fit
    static let maxLongSide: CGFloat = 1568
    /// Most pixels of the screen space (about 1.15 megapixels, the same reason)
    static let maxPixels: CGFloat = 1_150_000

    /// The screen space for a video of `size` pixels: scaled down (never up) to fit both limits,
    /// rounded to whole pixels, the aspect ratio kept as close as whole pixels allow
    static func screenSize(forVideo size: CGSize) -> CGSize {
        guard size.width > 0, size.height > 0 else { return .zero }
        let byLongSide = maxLongSide / max(size.width, size.height)
        let byPixels = (maxPixels / (size.width * size.height)).squareRoot()
        let scale = min(1, byLongSide, byPixels)
        // a side scaled to exactly the limit can come out a hair below it (2340 × 1568/2340 =
        // 1567.9999…): the small allowance keeps it from losing a whole pixel
        return CGSize(width: max(1, (size.width * scale + 0.001).rounded(.down)),
                      height: max(1, (size.height * scale + 0.001).rounded(.down)))
    }

    // MARK: Tools

    static let all: [RemoteToolDefinition] = [
        listDevices, openDevice, closeDevice, screenshot, tap, swipe, scroll, typeText, pressKey,
        pressButton, readText, uiTree, startRecording, stopRecording,
    ]

    static func tool(named name: String) -> RemoteToolDefinition? { all.first { $0.name == name } }

    /// The device id a REST path uses for "the device that is mirrored" (the routes need an id
    /// in the path): it means the same as leaving the `device` argument out
    static let currentDevice = "current"

    /// What the MCP server says about itself in `initialize`, for the model
    static let instructions = """
        MirrorAct mirrors iPhones, iPads and Android phones on a Mac and controls them. Start with \
        list_devices. Look at the screen with screenshot, act with tap, swipe, scroll, type_text, \
        press_key and press_button, and take a new screenshot to see the result. read_text and \
        ui_tree list what is on the screen with positions, often more reliably than reading the \
        picture. Positions are pixels of the screenshot as it is returned by default, (0, 0) top \
        left. The device argument may be left out while exactly one device is mirrored. An \
        iPhone or iPad can only be controlled when the Mac has the control agent set up \
        (MirrorAct's README); its first command after connecting can take a while.
        """

    private static let device: JSONValue = [
        "type": "string",
        "description": "Device id from list_devices. May be left out while exactly one device is mirrored.",
    ]

    private static let normalized: JSONValue = [
        "type": "boolean",
        "description": "Positions are fractions 0…1 of the screen's width and height instead of pixels.",
        "default": false,
    ]

    private static func object(_ properties: [String: JSONValue], required: [String] = []) -> JSONValue {
        var schema: [String: JSONValue] = [
            "type": "object",
            "properties": .object(properties),
            "additionalProperties": false,
        ]
        if !required.isEmpty { schema["required"] = .array(required.map { .string($0) }) }
        return .object(schema)
    }

    static let listDevices = RemoteToolDefinition(
        name: "list_devices",
        title: "List devices",
        description: """
            Lists the devices MirrorAct mirrors or can mirror: id, name, platform (ios, android), \
            connection (cable, airplay, usb, wifi), state (available, connecting, live, \
            disconnected), control (ready, starting, off, failed, none), the screen space \
            (width, height in pixels, orientation) and the buttons it has. A device that is \
            available but not mirrored can be opened with open_device.
            """,
        inputSchema: object([:]),
        readOnly: true,
        route: .init(method: "GET", path: "/v1/devices"))

    static let openDevice = RemoteToolDefinition(
        name: "open_device",
        title: "Open device",
        description: """
            Starts mirroring a device that list_devices shows as available (an iPhone or iPad on \
            a cable, an Android phone over adb) and waits until its picture is live. An iPhone or \
            iPad over AirPlay has to start Screen Mirroring on the device itself.
            """,
        inputSchema: object(["device": device], required: ["device"]),
        readOnly: false,
        route: .init(method: "POST", path: "/v1/devices/{device}/open"))

    static let closeDevice = RemoteToolDefinition(
        name: "close_device",
        title: "Close device",
        description: "Stops mirroring the device and closes its window on the Mac.",
        inputSchema: object(["device": device], required: ["device"]),
        readOnly: false,
        route: .init(method: "POST", path: "/v1/devices/{device}/close"))

    static let screenshot = RemoteToolDefinition(
        name: "screenshot",
        title: "Screenshot",
        description: """
            The current picture of the device's screen. By default its pixels are the screen \
            space that tap, swipe and the other tools use. Taken after the last input sent \
            through this API has been carried out, so it shows the result.
            """,
        inputSchema: object([
            "device": device,
            "format": ["type": "string", "enum": ["jpeg", "png"], "default": "jpeg"],
            "size": [
                "type": "string", "enum": ["screen", "full"], "default": "screen",
                "description": "screen: the screen space; full: the full resolution of the video (positions do not apply to it).",
            ],
            "deviceFrame": [
                "type": "boolean", "default": false,
                "description": "Draw the device frame and background as set in MirrorAct, like MirrorAct's own screenshots (positions do not apply to it).",
            ],
        ]),
        readOnly: true,
        route: .init(method: "GET", path: "/v1/devices/{device}/screenshot", returnsImage: true))

    static let tap = RemoteToolDefinition(
        name: "tap",
        title: "Tap",
        description: """
            Taps the screen at x, y, or on visible text: with text instead of x and y it taps the \
            middle of the line that reads exactly that (or, failing that, contains it, ignoring \
            case), found by text recognition. If several lines match, it fails and lists them; tap \
            one of them by position. A duration of 0.5 seconds or more is a long press.
            """,
        inputSchema: object([
            "device": device,
            "x": ["type": "number"],
            "y": ["type": "number"],
            "text": ["type": "string", "description": "Tap on this visible text instead of x and y."],
            "duration": ["type": "number", "minimum": 0, "maximum": 10, "default": 0.05,
                         "description": "Seconds the finger stays down."],
            "normalized": normalized,
        ]),
        readOnly: false,
        route: .init(method: "POST", path: "/v1/devices/{device}/tap"))

    static let swipe = RemoteToolDefinition(
        name: "swipe",
        title: "Swipe",
        description: "Moves a finger in a straight line from fromX, fromY to toX, toY.",
        inputSchema: object([
            "device": device,
            "fromX": ["type": "number"],
            "fromY": ["type": "number"],
            "toX": ["type": "number"],
            "toY": ["type": "number"],
            "duration": ["type": "number", "minimum": 0.05, "maximum": 10, "default": 0.3,
                         "description": "Seconds the movement takes; short swipes fling the content."],
            "normalized": normalized,
        ], required: ["fromX", "fromY", "toX", "toY"]),
        readOnly: false,
        route: .init(method: "POST", path: "/v1/devices/{device}/swipe"))

    static let scroll = RemoteToolDefinition(
        name: "scroll",
        title: "Scroll",
        description: """
            Scrolls the content with a calm swipe. direction is where to go: down shows what is \
            further down (the finger moves up). amount is the share of the screen to move.
            """,
        inputSchema: object([
            "device": device,
            "direction": ["type": "string", "enum": ["up", "down", "left", "right"]],
            "amount": ["type": "number", "minimum": 0.1, "maximum": 0.9, "default": 0.5],
            "x": ["type": "number", "description": "Where to start the swipe; default the middle of the screen."],
            "y": ["type": "number"],
            "normalized": normalized,
        ], required: ["direction"]),
        readOnly: false,
        route: .init(method: "POST", path: "/v1/devices/{device}/scroll"))

    static let typeText = RemoteToolDefinition(
        name: "type_text",
        title: "Type text",
        description: """
            Types text into the field that has the focus (tap the field first). With submit it \
            presses Return afterwards.
            """,
        inputSchema: object([
            "device": device,
            "text": ["type": "string"],
            "submit": ["type": "boolean", "default": false],
        ], required: ["text"]),
        readOnly: false,
        route: .init(method: "POST", path: "/v1/devices/{device}/type"))

    static let pressKey = RemoteToolDefinition(
        name: "press_key",
        title: "Press key",
        description: "Presses a key of the keyboard: return, backspace, delete (forward) or tab.",
        inputSchema: object([
            "device": device,
            "key": ["type": "string", "enum": ["return", "backspace", "delete", "tab"]],
            "count": ["type": "integer", "minimum": 1, "maximum": 100, "default": 1],
        ], required: ["key"]),
        readOnly: false,
        route: .init(method: "POST", path: "/v1/devices/{device}/key"))

    static let pressButton = RemoteToolDefinition(
        name: "press_button",
        title: "Press button",
        description: """
            Presses a button of the device or its system navigation. Which ones a device has is \
            in list_devices (an iPhone has no back button; on an iPhone, back is a swipe from the \
            left edge).
            """,
        inputSchema: object([
            "device": device,
            "button": ["type": "string",
                       "enum": ["home", "back", "recents", "notifications", "volumeUp", "volumeDown", "power", "rotate"]],
        ], required: ["button"]),
        readOnly: false,
        route: .init(method: "POST", path: "/v1/devices/{device}/button"))

    static let readText = RemoteToolDefinition(
        name: "read_text",
        title: "Read text",
        description: """
            Reads the text on the screen with text recognition on the Mac: one entry per line, \
            with its position (x, y, width, height) in the screen space, in reading order.
            """,
        inputSchema: object(["device": device]),
        readOnly: true,
        route: .init(method: "GET", path: "/v1/devices/{device}/text"))

    static let uiTree = RemoteToolDefinition(
        name: "ui_tree",
        title: "UI elements",
        description: """
            Lists the elements on the screen from the accessibility hierarchy: type, label, \
            value, identifier and position (x, y, width, height) in the screen space. By default \
            only elements that are visible and have a label, value or identifier, or can be \
            tapped. On an iPhone or iPad this comes from the control agent and can take a few \
            seconds; on Android from uiautomator.
            """,
        inputSchema: object([
            "device": device,
            "all": ["type": "boolean", "default": false,
                    "description": "Every element, also containers without a label and hidden ones."],
        ]),
        readOnly: true,
        route: .init(method: "GET", path: "/v1/devices/{device}/ui"))

    static let startRecording = RemoteToolDefinition(
        name: "start_recording",
        title: "Start recording",
        description: """
            Starts a video recording of the device's screen on the Mac, with frame and background \
            as set in MirrorAct.
            """,
        inputSchema: object(["device": device]),
        readOnly: false,
        route: .init(method: "POST", path: "/v1/devices/{device}/recording/start"))

    static let stopRecording = RemoteToolDefinition(
        name: "stop_recording",
        title: "Stop recording",
        description: "Stops the recording and saves it on the Mac's desktop; returns the file's path.",
        inputSchema: object(["device": device]),
        readOnly: false,
        route: .init(method: "POST", path: "/v1/devices/{device}/recording/stop"))
}
