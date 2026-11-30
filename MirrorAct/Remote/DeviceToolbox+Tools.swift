// SPDX-License-Identifier: GPL-3.0-or-later
import AppKit
import CoreVideo

/// The tools that look at the screen and act on it
extension DeviceToolbox {
    // MARK: screenshot

    func screenshot(_ arguments: RemoteArguments) async throws -> RemoteToolResult {
        let session = try session(arguments)
        try requireLive(session)
        let format = RemoteScreen.Format(rawValue: arguments.string("format") ?? "jpeg") ?? .jpeg
        let full = arguments.string("size") == "full"
        let withFrame = arguments.bool("deviceFrame")
        return try await inLane(session) {
            let frame = try await settledFrame(of: session)
            guard let screen = FrameRenderer.cgImage(from: frame) else {
                throw RemoteToolError(.failed, "The picture of \(session.deviceName) could not be read.")
            }
            let space = RemoteScreenSpace(video: CGSize(width: screen.width, height: screen.height))
            var image = screen
            if withFrame {
                // like MirrorAct's own screenshots: the frame, with the style set in the app
                guard let framed = FrameRenderer.render(screen: screen, profile: session.profile, showFrame: true,
                                                        style: AppSettings.shared.style) else {
                    throw RemoteToolError(.failed, "The device frame could not be drawn.")
                }
                image = framed
            }
            let natural = CGSize(width: image.width, height: image.height)
            let size = full ? natural : withFrame ? RemoteToolCatalog.screenSize(forVideo: natural) : space.size
            let encoded = await Task.detached(priority: .userInitiated) {
                RemoteScreen.encode(image, size: size, format: format)
            }.value
            guard let data = encoded else {
                throw RemoteToolError(.failed, "The screenshot of \(session.deviceName) could not be encoded.")
            }
            let width = Int(size.width.rounded()), height = Int(size.height.rounded())
            var text = "Screenshot of \(session.deviceName): \(width)×\(height) pixels, \(format.rawValue.uppercased())."
            if full || withFrame {
                text += " Positions do not apply to this picture; tap, swipe and the other tools use the \(space.width)×\(space.height) screen space of the default screenshot."
            } else {
                text += " Positions for tap, swipe and the other tools are pixels of this picture, (0, 0) top left."
            }
            let structured: JSONValue = [
                "device": .string(session.id), "width": .number(Double(width)), "height": .number(Double(height)),
                "format": .string(format.rawValue), "size": full ? "full" : "screen", "deviceFrame": .bool(withFrame),
                "screen": ["width": .number(Double(space.width)), "height": .number(Double(space.height)),
                           "orientation": .string(space.orientation)],
            ]
            return RemoteToolResult(content: [.image(data, mimeType: format.mimeType), .text(text)], structured: structured)
        }
    }

    // MARK: tap / swipe / scroll

    func tap(_ arguments: RemoteArguments) async throws -> RemoteToolResult {
        let session = try session(arguments)
        let text = arguments.string("text")
        if let text {
            guard !arguments.has("x"), !arguments.has("y") else {
                throw RemoteToolError(.invalidArguments, "tap takes either text or x and y, not both.")
            }
            guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw RemoteToolError(.invalidArguments, "text of tap is empty.")
            }
        } else if !arguments.has("x") || !arguments.has("y") {
            throw RemoteToolError(.invalidArguments, "tap needs x and y, or text.")
        }
        try requireLive(session)
        let space = try screenSpace(of: session)
        let normalized = arguments.bool("normalized")
        let duration = arguments.number("duration") ?? 0.05
        var point: CGPoint?
        if text == nil {
            point = try space.unitPoint(x: arguments.number("x") ?? 0, y: arguments.number("y") ?? 0, normalized: normalized)
        }
        let control = try await readyControl(session)
        return try await inLane(session, with: control) {
            var matched: RecognizedLine?
            var current = space
            if let text {
                let frame = try await settledFrame(of: session)
                current = RemoteScreenSpace(video: CGSize(width: CVPixelBufferGetWidth(frame), height: CVPixelBufferGetHeight(frame)))
                guard let lines = await TextRecognizer.recognize(frame) else {
                    throw RemoteToolError(.failed, "Text recognition failed.")
                }
                switch RemoteScreen.match(text, in: lines) {
                case let .one(line):
                    matched = line
                    point = CGPoint(x: line.rect.midX, y: line.rect.midY)
                case let .several(found):
                    let listed = found.prefix(20).map { line -> String in
                        let center = current.pixels(CGPoint(x: line.rect.midX, y: line.rect.midY))
                        return "\"\(line.text)\" at \(Int(center.x.rounded())), \(Int(center.y.rounded()))"
                    }
                    throw RemoteToolError(.invalidArguments, "\(found.count) lines match \"\(text)\": "
                        + listed.joined(separator: "; ") + ". Tap one of them by its position.")
                case .none:
                    throw RemoteToolError(.notFound, "No line on the screen reads or contains \"\(text)\". read_text lists the text on the screen.")
                }
            }
            guard let point else { throw RemoteToolError(.failed, "tap has no position.") }
            try await play(.gesture(RemoteGestures.tap(at: point, duration: duration)), on: session, with: control)
            let pixel = current.pixels(point)
            let x = Int(pixel.x.rounded()), y = Int(pixel.y.rounded())
            let press = duration >= 0.5 ? "Long-pressed" : "Tapped"
            var structured: [String: JSONValue] = [
                "device": .string(session.id), "x": .number(Double(x)), "y": .number(Double(y)),
                "duration": .number(duration),
            ]
            var message = "\(press) \(session.deviceName) at \(x), \(y)"
            if let matched {
                structured["text"] = .string(matched.text)
                message += " on \"\(matched.text)\""
            }
            return .text(message + ".", structured: .object(structured))
        }
    }

    func swipe(_ arguments: RemoteArguments) async throws -> RemoteToolResult {
        let session = try session(arguments)
        try requireLive(session)
        let space = try screenSpace(of: session)
        let normalized = arguments.bool("normalized")
        let from = try space.unitPoint(x: arguments.number("fromX") ?? 0, y: arguments.number("fromY") ?? 0,
                                       normalized: normalized, names: ("fromX", "fromY"))
        let to = try space.unitPoint(x: arguments.number("toX") ?? 0, y: arguments.number("toY") ?? 0,
                                     normalized: normalized, names: ("toX", "toY"))
        let duration = arguments.number("duration") ?? 0.3
        let control = try await readyControl(session)
        return try await inLane(session, with: control) {
            try await play(.gesture(RemoteGestures.line(from: from, to: to, duration: duration)), on: session, with: control)
            let start = space.pixels(from), end = space.pixels(to)
            return .text("Swiped \(session.deviceName) from \(Int(start.x.rounded())), \(Int(start.y.rounded())) to \(Int(end.x.rounded())), \(Int(end.y.rounded())).",
                         structured: ["device": .string(session.id), "from": point(start), "to": point(end),
                                      "duration": .number(duration)])
        }
    }

    func scroll(_ arguments: RemoteArguments) async throws -> RemoteToolResult {
        let session = try session(arguments)
        try requireLive(session)
        let space = try screenSpace(of: session)
        let normalized = arguments.bool("normalized")
        guard let direction = RemoteGestures.Direction(rawValue: arguments.string("direction") ?? "") else {
            throw RemoteToolError(.invalidArguments, "direction of scroll must be up, down, left or right.")
        }
        let amount = arguments.number("amount") ?? 0.5
        // a coordinate left out is chosen by the gesture; one given is checked like any position
        let start = try space.unitPoint(x: arguments.number("x") ?? 0, y: arguments.number("y") ?? 0, normalized: normalized)
        let gesture = RemoteGestures.scroll(direction, amount: amount,
                                            startX: arguments.has("x") ? start.x : nil,
                                            startY: arguments.has("y") ? start.y : nil)
        let control = try await readyControl(session)
        return try await inLane(session, with: control) {
            try await play(.gesture(gesture.points), on: session, with: control)
            let from = space.pixels(gesture.from), to = space.pixels(gesture.to)
            return .text("Scrolled \(session.deviceName) \(direction.rawValue): the finger moved from \(Int(from.x.rounded())), \(Int(from.y.rounded())) to \(Int(to.x.rounded())), \(Int(to.y.rounded())).",
                         structured: ["device": .string(session.id), "direction": .string(direction.rawValue),
                                      "amount": .number(amount), "from": point(from), "to": point(to)])
        }
    }

    private func point(_ pixel: CGPoint) -> JSONValue {
        ["x": .number(Double(Int(pixel.x.rounded()))), "y": .number(Double(Int(pixel.y.rounded())))]
    }

    // MARK: type_text / press_key / press_button

    func typeText(_ arguments: RemoteArguments) async throws -> RemoteToolResult {
        let session = try session(arguments)
        // Windows line breaks and lone "\r" are one Return, as "\n" is, on every device
        let text = DeviceInput.normalizingLineBreaks(arguments.string("text") ?? "")
        let submit = arguments.bool("submit")
        guard !text.isEmpty || submit else {
            throw RemoteToolError(.invalidArguments, "text of type_text is empty.")
        }
        guard text.count <= Self.longestText else {
            throw RemoteToolError(.invalidArguments, "text of type_text has \(text.count) characters; it takes at most \(Self.longestText) at a time.")
        }
        let control = try await readyControl(session)
        return try await inLane(session, with: control) {
            if !text.isEmpty { try await play(.text(text), on: session, with: control) }
            if submit { try await play(.key(.return, count: 1), on: session, with: control) }
            var message = "Typed \(text.count) character\(text.count == 1 ? "" : "s") on \(session.deviceName)"
            if submit { message += text.isEmpty ? "; pressed Return" : " and pressed Return" }
            message += "."
            let clipboard = session.kind == .android
                && AndroidControl.textSteps(text).contains { if case .paste = $0 { true } else { false } }
            if clipboard {
                message += " Characters the phone cannot type went in through its clipboard, which now holds them."
            }
            return .text(message, structured: ["device": .string(session.id), "characters": .number(Double(text.count)),
                                               "submitted": .bool(submit), "clipboard": .bool(clipboard)])
        }
    }

    func pressKey(_ arguments: RemoteArguments) async throws -> RemoteToolResult {
        let session = try session(arguments)
        guard let key = DeviceKey(rawValue: arguments.string("key") ?? "") else {
            throw RemoteToolError(.invalidArguments, "key of press_key must be return, backspace, delete or tab.")
        }
        let count = arguments.integer("count") ?? 1
        let control = try await readyControl(session)
        return try await inLane(session, with: control) {
            try await play(.key(key, count: count), on: session, with: control)
            return .text("Pressed \(key.rawValue)\(count > 1 ? " \(count) times" : "") on \(session.deviceName).",
                         structured: ["device": .string(session.id), "key": .string(key.rawValue), "count": .number(Double(count))])
        }
    }

    func pressButton(_ arguments: RemoteArguments) async throws -> RemoteToolResult {
        let session = try session(arguments)
        let name = arguments.string("button") ?? ""
        guard let button = DeviceButton(remoteName: name) else {
            throw RemoteToolError(.invalidArguments, "There is no button \(name).")
        }
        try requireLive(session)
        guard let buttons = session.control?.buttons else {
            throw RemoteToolError(.notReady, "\(session.deviceName) cannot be controlled right now.")
        }
        guard buttons.contains(button) else {
            var message = "\(session.deviceName) has no \(name) button; it has \(buttons.map(\.remoteName).joined(separator: ", "))."
            if button == .back, session.kind != .android {
                message += " On an iPhone or iPad, back is a swipe from the left edge to the right."
            }
            throw RemoteToolError(.unsupported, message)
        }
        let control = try await readyControl(session)
        return try await inLane(session, with: control) {
            try await play(.button(button), on: session, with: control)
            return .text("Pressed \(name) on \(session.deviceName).",
                         structured: ["device": .string(session.id), "button": .string(name)])
        }
    }

    // MARK: read_text

    func readText(_ arguments: RemoteArguments) async throws -> RemoteToolResult {
        let session = try session(arguments)
        try requireLive(session)
        return try await inLane(session) {
            let frame = try await settledFrame(of: session)
            let space = RemoteScreenSpace(video: CGSize(width: CVPixelBufferGetWidth(frame), height: CVPixelBufferGetHeight(frame)))
            guard let recognized = await TextRecognizer.recognize(frame) else {
                throw RemoteToolError(.failed, "Text recognition failed.")
            }
            let lines = TextLayout.readingOrder(recognized).flatMap { $0 }
            var entries: [JSONValue] = []
            var text: [String] = []
            for line in lines {
                let rect = space.pixelRect(line.rect)
                var entry: [String: JSONValue] = [
                    "text": .string(line.text), "x": .number(Double(rect.x)), "y": .number(Double(rect.y)),
                    "width": .number(Double(rect.width)), "height": .number(Double(rect.height)),
                ]
                if let confidence = line.confidence { entry["confidence"] = .number((confidence * 100).rounded() / 100) }
                entries.append(.object(entry))
                text.append("\"\(line.text)\" \(rect.text)")
            }
            let header = lines.isEmpty
                ? "No text on the screen of \(session.deviceName)."
                : "\(lines.count) line\(lines.count == 1 ? "" : "s") on \(session.deviceName), positions (x, y, width×height) in the \(space.width)×\(space.height) screen space:"
            return .text(([header] + text).joined(separator: "\n"),
                         structured: ["device": .string(session.id), "width": .number(Double(space.width)),
                                      "height": .number(Double(space.height)), "lines": .array(entries)])
        }
    }

    // MARK: ui_tree

    func uiTree(_ arguments: RemoteArguments) async throws -> RemoteToolResult {
        let session = try session(arguments)
        try requireLive(session)
        let all = arguments.bool("all")
        // the agent of an iPhone or iPad reads the tree; Android needs only adb
        var control: DeviceControl?
        if session.kind != .android { control = try await readyControl(session) }
        return try await inLane(session, with: control) {
            // the screen should be done with the last input, as for a screenshot
            let frame = try await settledFrame(of: session)
            let video = CGSize(width: CVPixelBufferGetWidth(frame), height: CVPixelBufferGetHeight(frame))
            let space = RemoteScreenSpace(video: video)
            let elements: [RemoteUIElement]
            if let control {
                guard let agent = control as? IOSControl else {
                    throw RemoteToolError(.unsupported, "\(session.deviceName) cannot list its elements.")
                }
                let source: (tree: JSONValue, screenPoints: CGSize)
                do {
                    source = try await agent.accessibilitySource()
                } catch {
                    throw RemoteToolError(.failed, "The agent on \(session.deviceName) could not read the elements: \(error.localizedDescription)")
                }
                elements = AgentAccessibilityTree.elements(source.tree, screenPoints: source.screenPoints)
            } else {
                elements = try await androidElements(of: session, video: video)
            }
            let selection = RemoteUIList.select(elements, all: all)
            var lines = ["\(selection.elements.count) element\(selection.elements.count == 1 ? "" : "s") on \(session.deviceName), positions (x, y, width×height) in the \(space.width)×\(space.height) screen space:"]
            lines += RemoteUIList.text(selection, in: space)
            if selection.truncated {
                lines.append("… \(selection.matching - selection.elements.count) more left out.")
            }
            return .text(lines.joined(separator: "\n"), structured: [
                "device": .string(session.id), "width": .number(Double(space.width)), "height": .number(Double(space.height)),
                "elements": .array(RemoteUIList.json(selection, in: space)),
                "count": .number(Double(selection.elements.count)), "truncated": .bool(selection.truncated),
            ])
        }
    }

    /// `uiautomator dump` over adb; its bounds are pixels of the display in its current rotation,
    /// which the video may show scaled down
    private func androidElements(of session: MirrorSession, video: CGSize) async throws -> [RemoteUIElement] {
        guard let device = host.androidDevice(of: session) else {
            throw RemoteToolError(.notReady, "\(session.deviceName) is not connected over adb.")
        }
        let serial = device.serial
        let output = await Task.detached(priority: .userInitiated) { () -> Result<String, Error> in
            Result { try Self.uiautomatorDump(serial: serial) }
        }.value
        let parsed: UIAutomatorDump.Parsed
        switch output {
        case let .success(text):
            guard let xml = UIAutomatorDump.xml(in: text) else {
                let detail = text.trimmingCharacters(in: .whitespacesAndNewlines).prefix(300)
                throw RemoteToolError(.failed, "uiautomator on \(session.deviceName) gave no hierarchy" + (detail.isEmpty ? "." : ": \(detail)"))
            }
            parsed = try UIAutomatorDump.parse(xml)
        case let .failure(error):
            throw RemoteToolError(.failed, "uiautomator on \(session.deviceName) failed: \(error.localizedDescription)")
        }
        let landscape = parsed.rotation.map { $0 % 2 == 1 } ?? (video.width > video.height)
        var display = video
        if let portrait = device.info?.screenPixels, portrait.width > 0, portrait.height > 0 {
            let short = min(portrait.width, portrait.height), long = max(portrait.width, portrait.height)
            display = landscape ? CGSize(width: long, height: short) : CGSize(width: short, height: long)
        }
        return UIAutomatorDump.unit(parsed.elements, display: display)
    }

    /// The hierarchy straight to adb's output; where a device does not allow that, through a file
    nonisolated private static func uiautomatorDump(serial: String) throws -> String {
        let direct = (try? ADB.run(["exec-out", "uiautomator", "dump", "/dev/tty"], serial: serial, timeout: 30)) ?? ""
        if UIAutomatorDump.xml(in: direct) != nil { return direct }
        let file = "/data/local/tmp/mirroract-ui.xml"
        return try ADB.run(["shell", "uiautomator dump \(file) > /dev/null && cat \(file); rm -f \(file)"],
                           serial: serial, timeout: 30)
    }
}
