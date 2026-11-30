// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

/// The arguments of one tool call, checked against the tool's input schema in
/// `RemoteToolCatalog`: the server passes them on unchecked, and the schema is what the caller
/// was shown, so the same schema decides what is accepted. A JSON null counts as left out.
struct RemoteArguments {
    let tool: RemoteToolDefinition
    private let values: [String: JSONValue]
    private let properties: [String: JSONValue]

    init(_ arguments: [String: JSONValue], for tool: RemoteToolDefinition) throws {
        self.tool = tool
        let properties = tool.inputSchema["properties"]?.objectValue ?? [:]
        self.properties = properties
        for name in arguments.keys.sorted() where properties[name] == nil {
            let known = properties.keys.sorted()
            throw RemoteToolError(.invalidArguments, known.isEmpty
                ? "\(tool.name) takes no arguments, not \(name)."
                : "\(tool.name) has no argument \(name); it takes \(known.joined(separator: ", ")).")
        }
        var values: [String: JSONValue] = [:]
        for (name, value) in arguments where value != .null {
            try Self.check(value, named: name, against: properties[name] ?? [:], tool: tool.name)
            values[name] = value
        }
        let required = tool.inputSchema["required"]?.arrayValue?.compactMap(\.stringValue) ?? []
        for name in required where values[name] == nil {
            throw RemoteToolError(.invalidArguments, "\(tool.name) needs the argument \(name).")
        }
        self.values = values
    }

    /// Type, enum and range as the schema of the property gives them
    private static func check(_ value: JSONValue, named name: String, against schema: JSONValue, tool: String) throws {
        func wrong(_ expected: String) -> RemoteToolError {
            RemoteToolError(.invalidArguments, "\(name) of \(tool) must be \(expected).")
        }
        switch schema["type"]?.stringValue {
        case "string":
            guard let text = value.stringValue else { throw wrong("a string") }
            if let options = schema["enum"]?.arrayValue?.compactMap(\.stringValue), !options.contains(text) {
                throw wrong("one of \(options.joined(separator: ", "))")
            }
        case "boolean":
            guard value.boolValue != nil else { throw wrong("true or false") }
        case "number", "integer":
            let integer = schema["type"]?.stringValue == "integer"
            guard let number = value.doubleValue, number.isFinite else { throw wrong(integer ? "an integer" : "a number") }
            if integer, number.rounded() != number { throw wrong("an integer") }
            let minimum = schema["minimum"]?.doubleValue, maximum = schema["maximum"]?.doubleValue
            if let minimum, number < minimum || maximum.map({ number > $0 }) == true {
                throw wrong(maximum.map { "between \(Self.format(minimum)) and \(Self.format($0))" }
                    ?? "at least \(Self.format(minimum))")
            }
            if minimum == nil, let maximum, number > maximum { throw wrong("at most \(Self.format(maximum))") }
        default:
            break
        }
    }

    static func format(_ number: Double) -> String {
        number.rounded() == number && abs(number) < 1e15 ? String(Int64(number)) : String(number)
    }

    /// Whether the caller gave the argument (null counts as left out)
    func has(_ name: String) -> Bool { values[name] != nil }

    /// The argument, else the default of its schema
    private func value(_ name: String) -> JSONValue? {
        values[name] ?? properties[name]?["default"]
    }

    func string(_ name: String) -> String? { value(name)?.stringValue }
    func number(_ name: String) -> Double? { value(name)?.doubleValue }
    func integer(_ name: String) -> Int? { number(name).map { Int($0) } }
    func bool(_ name: String) -> Bool { value(name)?.boolValue ?? false }
}
