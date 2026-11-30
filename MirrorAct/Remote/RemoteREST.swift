// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

/// Runs one tool for the REST or the MCP side and reports the call; throws what the toolbox
/// throws
typealias RemoteToolRunner = @Sendable (_ tool: RemoteToolDefinition, _ arguments: [String: JSONValue]) async throws
    -> RemoteToolResult

/// The REST side of the remote API: the routes of `RemoteToolCatalog` under /v1.
///
/// Arguments come from three places: a `{name}` segment of the path is the argument of that
/// name, as a string; the query and a POST body (a JSON object, or a form as `curl -d` sends
/// it) give the others. A value that arrives as text (the query, a form, a string in JSON) is
/// converted to the type the tool's schema names: a boolean from true, false, 1 or 0 (or a name
/// alone, "?all"), a number or integer from its digits. Whether the arguments fit the tool is
/// the toolbox's to say, not the server's.
///
/// A result is answered with its `structured` value as JSON, or `{"text": …}` from its text
/// when it has none. A route that returns a picture answers with the picture itself and its
/// MIME type, unless the client asks for JSON only (`Accept: application/json`): then the
/// picture comes base64-encoded in the JSON, under "image".
enum RemoteREST {
    enum Segment: Equatable {
        case literal(String)
        case argument(String)
    }

    struct Route {
        var tool: RemoteToolDefinition
        var segments: [Segment]
    }

    static let routes: [Route] = RemoteToolCatalog.all.map { tool in
        let segments = tool.route.path.split(separator: "/").map { part -> Segment in
            if part.hasPrefix("{"), part.hasSuffix("}") { return .argument(String(part.dropFirst().dropLast())) }
            return .literal(String(part))
        }
        return Route(tool: tool, segments: segments)
    }

    enum Match {
        case tool(RemoteToolDefinition, pathArguments: [String: String])
        /// the path exists, but not for this method
        case wrongMethod(allowed: [String])
        case none
    }

    static func match(method: String, segments: [String]) -> Match {
        var allowed: [String] = []
        for route in routes where route.segments.count == segments.count {
            var arguments: [String: String] = [:]
            let fits = zip(route.segments, segments).allSatisfy { pattern, segment in
                switch pattern {
                case let .literal(literal): return literal == segment
                case let .argument(name):
                    arguments[name] = segment
                    return !segment.isEmpty
                }
            }
            guard fits else { continue }
            if route.tool.route.method == method { return .tool(route.tool, pathArguments: arguments) }
            allowed.append(route.tool.route.method)
        }
        return allowed.isEmpty ? .none : .wrongMethod(allowed: Array(Set(allowed)).sorted())
    }

    /// `GET /v1`: what the server is and its routes, for a person or a script finding its way
    static func discovery(version: String) -> JSONValue {
        [
            "name": "MirrorAct",
            "version": .string(version),
            "mcp": "/mcp",
            "currentDevice": .string(RemoteToolCatalog.currentDevice),
            "tools": .array(RemoteToolCatalog.all.map { tool in
                var entry: [String: JSONValue] = [
                    "name": .string(tool.name),
                    "title": .string(tool.title),
                    "method": .string(tool.route.method),
                    "path": .string(tool.route.path),
                ]
                if tool.route.returnsImage { entry["returnsImage"] = true }
                return .object(entry)
            }),
        ]
    }

    /// Answers a request whose path begins with /v1
    static func respond(to request: RemoteHTTPRequest, version: String,
                        run: RemoteToolRunner) async -> RemoteHTTPResponse {
        if request.segments == ["v1"] {
            guard request.method == "GET" else {
                return .error(405, kind: "methodNotAllowed", "/v1 takes GET.", headers: [("Allow", "GET")])
            }
            return .json(discovery(version: version))
        }
        switch match(method: request.method, segments: request.segments) {
        case .none:
            return .error(404, kind: "notFound",
                          "There is no route \(request.method) \(request.path); GET /v1 lists the routes.")
        case let .wrongMethod(allowed):
            return .error(405, kind: "methodNotAllowed",
                          "\(request.path) takes \(allowed.joined(separator: ", ")), not \(request.method).",
                          headers: [("Allow", allowed.joined(separator: ", "))])
        case let .tool(tool, pathArguments):
            let arguments: [String: JSONValue]
            do {
                arguments = try self.arguments(for: tool, path: pathArguments, request: request)
            } catch let refusal as Refusal {
                return .error(refusal.status, kind: refusal.kind, refusal.message)
            } catch {
                return .error(400, kind: "invalidArguments", "\(error)")
            }
            do {
                let result = try await run(tool, arguments)
                return response(for: result, tool: tool, accept: request.header("Accept"))
            } catch {
                return response(for: error)
            }
        }
    }

    // MARK: Arguments

    /// A request whose arguments cannot be read
    struct Refusal: Error, Equatable {
        var status: Int
        var kind: String
        var message: String

        static func invalid(_ message: String) -> Refusal {
            Refusal(status: 400, kind: RemoteToolError.Kind.invalidArguments.name, message: message)
        }
    }

    static func arguments(for tool: RemoteToolDefinition, path: [String: String],
                          request: RemoteHTTPRequest) throws -> [String: JSONValue] {
        var arguments: [String: JSONValue] = [:]
        func add(_ name: String, _ value: JSONValue) throws {
            if let existing = arguments[name], existing != value {
                throw Refusal.invalid("\(name) is given twice, with different values.")
            }
            arguments[name] = value
        }
        for (name, value) in path {
            try add(name, .string(value))
        }
        for (name, value) in request.query {
            try add(name, converted(value, name: name, tool: tool))
        }
        if request.method == "POST", !request.body.isEmpty {
            for (name, value) in try bodyArguments(request, tool: tool) {
                try add(name, value)
            }
        }
        return arguments
    }

    private static func bodyArguments(_ request: RemoteHTTPRequest,
                                      tool: RemoteToolDefinition) throws -> [(String, JSONValue)] {
        let mediaType = (request.header("Content-Type") ?? "").split(separator: ";").first
            .map { $0.trimmingCharacters(in: .whitespaces).lowercased() } ?? ""
        if mediaType == "application/x-www-form-urlencoded" {
            let text = String(decoding: request.body, as: UTF8.self)
            var pairs: [(String, JSONValue)] = []
            for pair in text.split(separator: "&") {
                let parts = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
                guard let name = RemoteHTTPParser.formDecoded(parts[0]), !name.isEmpty else {
                    throw Refusal.invalid("The form in the body is not valid percent-encoded UTF-8.")
                }
                var value: String?
                if parts.count == 2 {
                    guard let decoded = RemoteHTTPParser.formDecoded(parts[1]) else {
                        throw Refusal.invalid("The form in the body is not valid percent-encoded UTF-8.")
                    }
                    value = decoded
                }
                pairs.append((name, try converted(value, name: name, tool: tool)))
            }
            return pairs
        }
        guard mediaType.isEmpty || mediaType == "application/json" || mediaType.hasSuffix("+json") else {
            throw Refusal(status: 415, kind: "unsupportedMediaType",
                          message: "Send the arguments as a JSON object (Content-Type: application/json) or as a form.")
        }
        guard let json = try? JSONValue.parse(request.body) else {
            throw Refusal.invalid("The body is not valid JSON.")
        }
        guard case let .object(object) = json else {
            throw Refusal.invalid("The body must be a JSON object of arguments.")
        }
        return try object.sorted { $0.key < $1.key }.map { name, value in
            // text where the schema wants a boolean or a number is read like a query value
            if case let .string(text) = value, schemaType(of: name, in: tool) != "string" {
                return (name, try converted(text, name: name, tool: tool))
            }
            return (name, value)
        }
    }

    /// The type the tool's schema names for an argument ("boolean", "number", "integer",
    /// "string"), nil for an argument it does not know
    static func schemaType(of name: String, in tool: RemoteToolDefinition) -> String? {
        tool.inputSchema["properties"]?[name]?["type"]?.stringValue
    }

    /// A value that arrived as text, as the type the schema names for it. nil: the name stood
    /// alone, without "=".
    static func converted(_ text: String?, name: String, tool: RemoteToolDefinition) throws -> JSONValue {
        switch schemaType(of: name, in: tool) {
        case "boolean":
            switch text?.lowercased() {
            case nil, "true", "1": return true
            case "false", "0": return false
            default: throw Refusal.invalid("\(name) must be true or false (or 1 or 0).")
            }
        case "number":
            guard let text, let number = Double(text), number.isFinite else {
                throw Refusal.invalid("\(name) must be a number.")
            }
            return .number(number)
        case "integer":
            guard let text, let number = Double(text), number.isFinite, number.rounded() == number else {
                throw Refusal.invalid("\(name) must be a whole number.")
            }
            return .number(number)
        default:
            // a string, or an argument the tool does not know: the toolbox says what is wrong
            return .string(text ?? "")
        }
    }

    // MARK: Results

    static func response(for result: RemoteToolResult, tool: RemoteToolDefinition, accept: String?) -> RemoteHTTPResponse {
        let image = result.content.lazy.compactMap { content -> (data: Data, mimeType: String)? in
            if case let .image(data, mimeType) = content { return (data, mimeType) }
            return nil
        }.first
        if tool.route.returnsImage, let image, !prefersJSON(accept) {
            return RemoteHTTPResponse(status: 200, headers: [("Content-Type", image.mimeType)], body: image.data)
        }
        var body: [String: JSONValue]
        if let structured = result.structured?.objectValue {
            body = structured
        } else {
            let texts = result.content.compactMap { content -> String? in
                if case let .text(text) = content { return text }
                return nil
            }
            body = texts.isEmpty ? [:] : ["text": .string(texts.joined(separator: "\n"))]
        }
        if let image {
            body["image"] = ["data": .string(image.data.base64EncodedString()), "mimeType": .string(image.mimeType)]
        }
        return .json(.object(body))
    }

    static func response(for error: Error) -> RemoteHTTPResponse {
        if let error = error as? RemoteToolError {
            return .error(error.httpStatus, kind: error.kind.name, error.message)
        }
        return .error(500, kind: RemoteToolError.Kind.failed.name,
                      "The tool failed unexpectedly; MirrorAct's log has the details.")
    }

    /// Whether the client wants JSON rather than the picture: it names application/json and no
    /// image type. "*/*", as curl and URLSession send it, gets the picture.
    static func prefersJSON(_ accept: String?) -> Bool {
        guard let accept else { return false }
        let types = accept.split(separator: ",").map {
            $0.split(separator: ";").first.map { $0.trimmingCharacters(in: .whitespaces).lowercased() } ?? ""
        }
        return types.contains("application/json") && !types.contains { $0.hasPrefix("image/") }
    }
}

extension RemoteToolError.Kind {
    /// The word for the kind in the JSON of an error: "invalidArguments", "notFound", …
    var name: String {
        switch self {
        case .invalidArguments: "invalidArguments"
        case .notFound: "notFound"
        case .notReady: "notReady"
        case .unsupported: "unsupported"
        case .timeout: "timeout"
        case .failed: "failed"
        }
    }
}
