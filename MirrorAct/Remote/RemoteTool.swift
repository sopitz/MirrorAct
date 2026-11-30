// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

// The remote API: other programs control a mirrored device over HTTP, either as REST calls or as
// the tools of an MCP server. Both ways lead to the same tools (`RemoteToolCatalog`), which a
// `RemoteToolbox` carries out on the devices. The server knows nothing about devices, and the
// toolbox nothing about HTTP: this file is all they share.

// MARK: - JSON

/// A JSON value as the remote API reads and writes it
enum JSONValue: Equatable, Sendable {
    case null
    case bool(Bool)
    case number(Double)
    case string(String)
    case array([JSONValue])
    case object([String: JSONValue])

    struct ParseError: Error, Equatable {}

    /// Parses JSON text; fragments (a bare string or number) are allowed
    static func parse(_ data: Data) throws -> JSONValue {
        let any: Any
        do {
            any = try JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])
        } catch {
            throw ParseError()
        }
        guard let value = JSONValue(any: any) else { throw ParseError() }
        return value
    }

    /// From what JSONSerialization reads; nil for anything JSON does not have
    init?(any: Any) {
        switch any {
        case is NSNull:
            self = .null
        case let number as NSNumber:
            // JSONSerialization reads true and false as NSNumber too: tell them apart by type
            if CFGetTypeID(number) == CFBooleanGetTypeID() {
                self = .bool(number.boolValue)
            } else {
                self = .number(number.doubleValue)
            }
        case let string as String:
            self = .string(string)
        case let array as [Any]:
            var values: [JSONValue] = []
            values.reserveCapacity(array.count)
            for element in array {
                guard let value = JSONValue(any: element) else { return nil }
                values.append(value)
            }
            self = .array(values)
        case let dictionary as [String: Any]:
            var values: [String: JSONValue] = [:]
            for (key, element) in dictionary {
                guard let value = JSONValue(any: element) else { return nil }
                values[key] = value
            }
            self = .object(values)
        default:
            return nil
        }
    }

    /// For JSONSerialization; whole numbers become integers, so 3 is written as 3 and not as 3.0,
    /// and other numbers keep their shortest form (0.05, not 0.050000000000000003)
    var any: Any {
        switch self {
        case .null: return NSNull()
        case let .bool(value): return value
        case let .number(value):
            if value.rounded() == value, abs(value) < 9_007_199_254_740_992 { return Int64(value) }
            guard value.isFinite else { return value }
            // NSDecimalNumber covers exponents from -128 to 127 only and is NaN beyond (1e200,
            // 1e-300), which JSONSerialization refuses with an exception that ends the app. Such
            // a number is written as a Double instead: 17 digits, read back exactly.
            let decimal = NSDecimalNumber(string: "\(value)", locale: Locale(identifier: "en_US_POSIX"))
            return decimal.decimalValue.isNaN ? NSNumber(value: value) : decimal
        case let .string(value): return value
        case let .array(values): return values.map(\.any)
        case let .object(values): return values.mapValues(\.any)
        }
    }

    /// JSON text, keys sorted so that the same value always gives the same bytes
    func data(pretty: Bool = false) -> Data {
        var options: JSONSerialization.WritingOptions = [.fragmentsAllowed, .sortedKeys, .withoutEscapingSlashes]
        if pretty { options.insert(.prettyPrinted) }
        // every value here is valid JSON, except a number that is not finite
        return (try? JSONSerialization.data(withJSONObject: sanitized.any, options: options)) ?? Data("null".utf8)
    }

    /// NaN and infinity have no JSON form: they become null
    private var sanitized: JSONValue {
        switch self {
        case let .number(value) where !value.isFinite: return .null
        case let .array(values): return .array(values.map(\.sanitized))
        case let .object(values): return .object(values.mapValues(\.sanitized))
        default: return self
        }
    }

    subscript(key: String) -> JSONValue? {
        if case let .object(values) = self { return values[key] }
        return nil
    }

    var stringValue: String? { if case let .string(value) = self { return value } else { return nil } }
    var doubleValue: Double? { if case let .number(value) = self { return value } else { return nil } }
    var boolValue: Bool? { if case let .bool(value) = self { return value } else { return nil } }
    var arrayValue: [JSONValue]? { if case let .array(values) = self { return values } else { return nil } }
    var objectValue: [String: JSONValue]? { if case let .object(values) = self { return values } else { return nil } }
}

extension JSONValue: ExpressibleByNilLiteral, ExpressibleByBooleanLiteral, ExpressibleByIntegerLiteral,
    ExpressibleByFloatLiteral, ExpressibleByStringLiteral, ExpressibleByArrayLiteral,
    ExpressibleByDictionaryLiteral {
    init(nilLiteral: ()) { self = .null }
    init(booleanLiteral value: Bool) { self = .bool(value) }
    init(integerLiteral value: Int) { self = .number(Double(value)) }
    init(floatLiteral value: Double) { self = .number(value) }
    init(stringLiteral value: String) { self = .string(value) }
    init(arrayLiteral elements: JSONValue...) { self = .array(elements) }
    init(dictionaryLiteral elements: (String, JSONValue)...) {
        self = .object(Dictionary(elements, uniquingKeysWith: { _, last in last }))
    }
}

// MARK: - Tools

/// What a tool hands back
struct RemoteToolResult: Equatable, Sendable {
    enum Content: Equatable, Sendable {
        /// a sentence for a language model (MCP: a text block)
        case text(String)
        /// encoded image, e.g. "image/jpeg" (MCP: an image block; REST: the body of a picture route)
        case image(Data, mimeType: String)
    }

    var content: [Content]
    /// The machine-readable result, always an object: MCP's `structuredContent` and the JSON body
    /// of a REST route
    var structured: JSONValue?

    init(content: [Content], structured: JSONValue? = nil) {
        self.content = content
        self.structured = structured
    }

    static func text(_ text: String, structured: JSONValue? = nil) -> RemoteToolResult {
        RemoteToolResult(content: [.text(text)], structured: structured)
    }
}

/// A failure that the caller can act on. MCP reports it as a tool result with `isError`, so the
/// model reads the message; REST answers with the status of its kind. Any other error a tool
/// throws counts as `.failed`.
struct RemoteToolError: Error, Equatable, Sendable {
    enum Kind: Equatable, Sendable {
        /// an argument is missing, has the wrong type or is out of range (HTTP 400)
        case invalidArguments
        /// no such device or tool, or no text matched (HTTP 404)
        case notFound
        /// the device is there but not ready: still connecting, control off or starting (HTTP 409)
        case notReady
        /// the device cannot do this, e.g. the Back button on an iPhone (HTTP 422)
        case unsupported
        /// the device did not finish in time (HTTP 504)
        case timeout
        /// anything else went wrong (HTTP 500)
        case failed
    }

    var kind: Kind
    /// for the caller, in English: says what is wrong and, where it can, what to do instead
    var message: String

    init(_ kind: Kind, _ message: String) {
        self.kind = kind
        self.message = message
    }

    var httpStatus: Int {
        switch kind {
        case .invalidArguments: 400
        case .notFound: 404
        case .notReady: 409
        case .unsupported: 422
        case .timeout: 504
        case .failed: 500
        }
    }
}

/// How a tool is offered: its MCP description and its REST route
struct RemoteToolDefinition: Sendable {
    struct Route: Sendable, Equatable {
        /// "GET" or "POST"
        var method: String
        /// e.g. "/v1/devices/{device}/tap": each {name} is the argument of that name
        var path: String
        /// GET routes whose result is a picture answer with the image itself, not with JSON
        var returnsImage: Bool = false
    }

    var name: String
    var title: String
    var description: String
    /// JSON Schema of the arguments (type "object")
    var inputSchema: JSONValue
    /// changes nothing on the device (MCP annotation `readOnlyHint`)
    var readOnly: Bool
    var route: Route
}

/// Carries the tools out on the devices. Called from the server's own queue, several calls may
/// run at once; the toolbox goes to the main thread itself where it has to.
protocol RemoteToolbox: AnyObject, Sendable {
    /// Runs the tool `name` (one of `RemoteToolCatalog.all`). Arguments are checked against the
    /// schema by the toolbox, not by the server, so a wrong one throws `.invalidArguments`.
    func call(_ name: String, arguments: [String: JSONValue]) async throws -> RemoteToolResult
}

/// What the server reports for every tool call, for the app's log and for the mirror window,
/// which shows while it is being controlled from outside
struct RemoteActivity: Sendable, Equatable {
    var tool: String
    /// the `device` argument, if the call named one
    var device: String?
    /// the caller's address, e.g. "192.168.1.20" or "127.0.0.1"
    var client: String
    /// "rest" or "mcp"
    var via: String
    var date: Date
    /// nil = the call succeeded
    var error: String?
}
