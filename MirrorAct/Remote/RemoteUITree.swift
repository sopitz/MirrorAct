// SPDX-License-Identifier: GPL-3.0-or-later
import CoreGraphics
import Foundation

/// An element of the screen from the accessibility hierarchy, as `ui_tree` lists it. The two
/// platforms describe their elements differently; both are brought to these fields.
struct RemoteUIElement: Equatable {
    /// iOS: the XCUIElement type without its prefix ("Button"); Android: the class without its
    /// package ("Button", "TextView")
    var type: String
    /// iOS: the accessibility label; Android: the content description, else the text
    var label: String?
    /// iOS: the value (a field's text, a switch's state); Android: the text when it is not
    /// already the label
    var value: String?
    /// iOS: the accessibility identifier; Android: the resource id
    var identifier: String?
    /// iOS: the placeholder of an empty field
    var placeholder: String?
    var enabled = true
    var visible = true
    /// a control a finger acts on: by its type (iOS) or because it says so (Android: clickable)
    var tappable = false
    var focused = false
    /// Android: the state of something that can be checked; nil where nothing can be
    var checked: Bool?
    var selected = false
    /// 0…1 of the screen, oriented like the video
    var frame: CGRect
    /// index of the parent in the same list; nil at the top
    var parent: Int?
    /// how many ancestors it has in the same list
    var depth: Int

    var hasText: Bool { label != nil || value != nil || identifier != nil }
}

// MARK: - iOS

/// The tree WebDriverAgent sends for `GET /source?format=json`: per element `type`, `label`,
/// `value`, `rawIdentifier`, `rect` (x, y, width, height in iOS points, in the app's
/// orientation), the flags `isEnabled`, `isVisible`, `isFocused` as "1" or "0", and `children`
enum AgentAccessibilityTree {
    /// What a finger operates; the label of a static text or an image is no reason to list it
    static let tappableTypes: Set<String> = [
        "Button", "Link", "Cell", "Switch", "Toggle", "TextField", "SecureTextField", "SearchField", "TextView",
        "Slider", "Stepper", "SegmentedControl", "PickerWheel", "DatePicker", "Tab", "Key", "Icon", "MenuItem",
        "MenuBarItem", "PopUpButton", "ComboBox", "Incrementor", "PageIndicator", "ColorWell", "DisclosureTriangle",
        "CheckBox", "RadioButton",
    ]

    /// All elements depth first; frames as fractions of `screenPoints` (the screen in iOS points,
    /// oriented like the video)
    static func elements(_ tree: JSONValue, screenPoints: CGSize) -> [RemoteUIElement] {
        var elements: [RemoteUIElement] = []
        guard screenPoints.width > 0, screenPoints.height > 0 else { return [] }
        func visit(_ node: JSONValue, parent: Int?, depth: Int) {
            guard node.objectValue != nil else { return }
            let rect = node["rect"]
            let frame = CGRect(x: (rect?["x"]?.doubleValue ?? 0) / screenPoints.width,
                               y: (rect?["y"]?.doubleValue ?? 0) / screenPoints.height,
                               width: (rect?["width"]?.doubleValue ?? 0) / screenPoints.width,
                               height: (rect?["height"]?.doubleValue ?? 0) / screenPoints.height)
            let type = node["type"]?.stringValue.map { $0.replacingOccurrences(of: "XCUIElementType", with: "") } ?? "Other"
            let traits = node["traits"]?.stringValue ?? ""
            let element = RemoteUIElement(
                type: type,
                label: text(node["label"]),
                value: text(node["value"]),
                identifier: text(node["rawIdentifier"]),
                placeholder: text(node["placeholderValue"]),
                enabled: flag(node["isEnabled"]) ?? true,
                visible: flag(node["isVisible"]) ?? true,
                tappable: tappableTypes.contains(type) || traits.contains("Button") || traits.contains("Link"),
                focused: flag(node["isFocused"]) ?? false,
                selected: traits.contains("Selected"),
                frame: frame, parent: parent, depth: depth)
            let index = elements.count
            elements.append(element)
            for child in node["children"]?.arrayValue ?? [] {
                visit(child, parent: index, depth: depth + 1)
            }
        }
        visit(tree, parent: nil, depth: 0)
        return elements
    }

    /// A string attribute; numbers (a switch's value is "1" or 1, depending on the version) as text
    static func text(_ value: JSONValue?) -> String? {
        switch value {
        case let .string(text)?:
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        case let .number(number)?: return RemoteArguments.format(number)
        case let .bool(flag)?: return flag ? "true" : "false"
        default: return nil
        }
    }

    /// WebDriverAgent writes its flags as "1" and "0"; true and false are taken too
    static func flag(_ value: JSONValue?) -> Bool? {
        switch value {
        case let .string(text)?: return text == "1" || text.lowercased() == "true"
        case let .bool(flag)?: return flag
        case let .number(number)?: return number != 0
        default: return nil
        }
    }
}

// MARK: - Android

/// The XML of `uiautomator dump`: nested `node` elements with `class`, `text`, `content-desc`,
/// `resource-id`, flags such as `clickable`, and `bounds="[left,top][right,bottom]"` in pixels
/// of the display in its current rotation (`rotation` of `hierarchy`: 0…3)
enum UIAutomatorDump {
    struct Parsed: Equatable {
        /// 0…3 quarter turns; nil if the dump does not say
        var rotation: Int?
        /// frames in display pixels
        var elements: [RemoteUIElement]
    }

    struct ParseError: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    /// The XML in what adb printed: `exec-out uiautomator dump /dev/tty` adds a line after it
    /// ("UI hierchary dumped to: /dev/tty"), and errors come on the same output
    static func xml(in output: String) -> Data? {
        guard let start = output.range(of: "<?xml") ?? output.range(of: "<hierarchy"),
              let end = output.range(of: "</hierarchy>", options: .backwards), start.lowerBound < end.upperBound
        else { return nil }
        return Data(output[start.lowerBound..<end.upperBound].utf8)
    }

    static func parse(_ data: Data) throws -> Parsed {
        let reader = Reader()
        let parser = XMLParser(data: data)
        parser.delegate = reader
        guard parser.parse(), reader.sawHierarchy else {
            let reason = parser.parserError?.localizedDescription ?? "no hierarchy"
            throw ParseError(message: "The UI hierarchy of the phone could not be read (\(reason)).")
        }
        return Parsed(rotation: reader.rotation, elements: reader.elements)
    }

    /// `[0,0][1080,2400]` → a rectangle
    static func bounds(_ text: String) -> CGRect? {
        let numbers = text.split(whereSeparator: { "[],".contains($0) }).compactMap { Double($0) }
        guard numbers.count == 4 else { return nil }
        return CGRect(x: numbers[0], y: numbers[1], width: max(0, numbers[2] - numbers[0]),
                      height: max(0, numbers[3] - numbers[1]))
    }

    /// Frames from display pixels to 0…1 of a display of `size` (in its current rotation)
    static func unit(_ elements: [RemoteUIElement], display size: CGSize) -> [RemoteUIElement] {
        guard size.width > 0, size.height > 0 else { return elements }
        return elements.map { element in
            var element = element
            element.frame = CGRect(x: element.frame.minX / size.width, y: element.frame.minY / size.height,
                                   width: element.frame.width / size.width, height: element.frame.height / size.height)
            return element
        }
    }

    private final class Reader: NSObject, XMLParserDelegate {
        var rotation: Int?
        var sawHierarchy = false
        var elements: [RemoteUIElement] = []
        /// indexes of the open `node` elements
        private var open: [Int] = []

        func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?,
                    qualifiedName: String?, attributes: [String: String] = [:]) {
            switch name {
            case "hierarchy":
                sawHierarchy = true
                rotation = attributes["rotation"].flatMap { Int($0) }
            case "node":
                func value(_ key: String) -> String? {
                    guard let text = attributes[key]?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty
                    else { return nil }
                    return text
                }
                func flag(_ key: String) -> Bool { attributes[key] == "true" }
                let text = value("text"), description = value("content-desc")
                let className = value("class") ?? "View"
                let checkable = flag("checkable")
                let element = RemoteUIElement(
                    type: className.split(separator: ".").last.map(String.init) ?? className,
                    label: description ?? text,
                    value: description != nil && text != description ? text : nil,
                    identifier: value("resource-id"),
                    enabled: attributes["enabled"].map { $0 == "true" } ?? true,
                    // newer versions say it; the dump leaves out nodes the user cannot see anyway
                    visible: attributes["visible-to-user"].map { $0 == "true" } ?? true,
                    tappable: flag("clickable") || flag("long-clickable") || checkable,
                    focused: flag("focused"),
                    checked: checkable ? flag("checked") : nil,
                    selected: flag("selected"),
                    frame: value("bounds").flatMap(UIAutomatorDump.bounds) ?? .zero,
                    parent: open.last, depth: open.count)
                open.append(elements.count)
                elements.append(element)
            default:
                break
            }
        }

        func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
            if name == "node", !open.isEmpty { open.removeLast() }
        }
    }
}

// MARK: - List

/// What `ui_tree` hands back: the elements chosen and limited, as a list and as text
enum RemoteUIList {
    /// The most elements one answer holds; a screen rarely has more that matter, and a model
    /// reads every line
    static let limit = 400
    /// The longest label or value in the answer
    static let longestText = 200

    struct Selection: Equatable {
        var elements: [RemoteUIElement]
        /// elements that met the filter, before the limit
        var matching: Int
        var truncated: Bool { matching > elements.count }
    }

    /// With `all`, every element. Otherwise those that are visible on the screen and have a
    /// label, value or identifier or can be tapped, leaving out a text that only repeats the
    /// element it lies in (the title of a button). Parents and depths then refer to the elements
    /// kept.
    static func select(_ elements: [RemoteUIElement], all: Bool, limit: Int = limit) -> Selection {
        let screen = CGRect(x: 0, y: 0, width: 1, height: 1)
        var keptIndex: [Int: Int] = [:]
        var kept: [RemoteUIElement] = []
        for (index, element) in elements.enumerated() {
            // the nearest ancestor that is kept
            var ancestor = element.parent
            while let candidate = ancestor, keptIndex[candidate] == nil { ancestor = elements[candidate].parent }
            let parent = ancestor.flatMap { keptIndex[$0] }
            if !all {
                guard element.visible, element.hasText || element.tappable,
                      element.frame.width > 0, element.frame.height > 0, element.frame.intersects(screen) else { continue }
                if let parent, !element.tappable, repeats(element, kept[parent]) { continue }
            }
            var copy = element
            copy.label = copy.label.map(shortened)
            copy.value = copy.value.map(shortened)
            copy.parent = parent
            copy.depth = parent.map { kept[$0].depth + 1 } ?? 0
            keptIndex[index] = kept.count
            kept.append(copy)
        }
        return Selection(elements: Array(kept.prefix(limit)), matching: kept.count)
    }

    /// A text inside its parent that says nothing the parent does not say
    private static func repeats(_ element: RemoteUIElement, _ parent: RemoteUIElement) -> Bool {
        let texts = [element.label, element.value, element.identifier].compactMap { $0 }
        let parentTexts = Set([parent.label, parent.value, parent.identifier].compactMap { $0 }.map(shortened))
        return !texts.isEmpty && texts.allSatisfy { parentTexts.contains(shortened($0)) }
            && parent.frame.insetBy(dx: -0.002, dy: -0.002).contains(element.frame)
    }

    private static func shortened(_ text: String) -> String {
        text.count > longestText ? String(text.prefix(longestText - 1)) + "…" : text
    }

    /// The structured list, positions in pixels of `space`
    static func json(_ selection: Selection, in space: RemoteScreenSpace) -> [JSONValue] {
        selection.elements.map { element in
            let rect = space.pixelRect(element.frame)
            var object: [String: JSONValue] = [
                "type": .string(element.type),
                "enabled": .bool(element.enabled),
                "x": .number(Double(rect.x)), "y": .number(Double(rect.y)),
                "width": .number(Double(rect.width)), "height": .number(Double(rect.height)),
                "depth": .number(Double(element.depth)),
            ]
            if let label = element.label { object["label"] = .string(label) }
            if let value = element.value { object["value"] = .string(value) }
            if let identifier = element.identifier { object["identifier"] = .string(identifier) }
            if let placeholder = element.placeholder { object["placeholder"] = .string(placeholder) }
            if let parent = element.parent { object["parent"] = .number(Double(parent)) }
            if let checked = element.checked { object["checked"] = .bool(checked) }
            if element.tappable { object["tappable"] = true }
            if element.focused { object["focused"] = true }
            if element.selected { object["selected"] = true }
            if !element.visible { object["visible"] = false }
            return .object(object)
        }
    }

    /// One element per line, indented by depth: `Button "General" (20, 400, 350×44)`
    static func text(_ selection: Selection, in space: RemoteScreenSpace) -> [String] {
        selection.elements.map { element in
            var parts = [String(repeating: " ", count: min(element.depth, 12)) + element.type]
            if let label = element.label { parts.append(quoted(label)) }
            if let value = element.value { parts.append("value=" + quoted(value)) }
            if let identifier = element.identifier { parts.append("id=" + identifier) }
            if let placeholder = element.placeholder, element.value == nil { parts.append("placeholder=" + quoted(placeholder)) }
            if let checked = element.checked { parts.append(checked ? "checked" : "unchecked") }
            if element.focused { parts.append("focused") }
            if element.selected { parts.append("selected") }
            if !element.enabled { parts.append("disabled") }
            if !element.visible { parts.append("hidden") }
            parts.append(space.pixelRect(element.frame).text)
            return parts.joined(separator: " ")
        }
    }

    private static func quoted(_ text: String) -> String {
        "\"" + text.replacingOccurrences(of: "\n", with: " ") + "\""
    }
}
