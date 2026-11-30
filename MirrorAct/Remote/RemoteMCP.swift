// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

/// The MCP side of the remote API: the Streamable HTTP transport at /mcp, without sessions.
///
/// Every message is a POST of JSON-RPC 2.0 and every request is answered in the response to
/// that POST, as one JSON object; the server never speaks first (no server-sent events, so GET
/// is refused with 405 as the transport allows) and keeps nothing between requests (no
/// Mcp-Session-Id). `initialize` is answered all the same, so that clients find what they look
/// for, but nothing depends on it having been sent. Notifications and responses from the client
/// are taken with 202 and no body. A JSON array of messages (a batch, which revision 2025-03-26
/// had and later ones dropped) is answered with an array; it holds at most `maxBatchSize`
/// messages, run one after the other, and once the client has closed the connection the rest
/// are not run.
///
/// A tool that fails answers with a result marked `isError` and the error's message as text,
/// so that the model reads what went wrong and can try otherwise; JSON-RPC errors are only for
/// requests that are wrong as such (an unknown tool, a missing name).
enum RemoteMCP {
    /// The protocol revisions the server speaks, newest first. The tools and their results
    /// look the same in all of them; `structuredContent` and tool titles are new in 2025-06-18
    /// and are left alone by older clients.
    static let supportedVersions = ["2025-11-25", "2025-06-18", "2025-03-26", "2024-11-05"]
    static var latestVersion: String { supportedVersions[0] }

    // JSON-RPC error codes
    static let parseError = -32700
    static let invalidRequest = -32600
    static let methodNotFound = -32601
    static let invalidParams = -32602

    /// Most messages in a batch: each may be a tool call, and a client can stop a batch only by
    /// closing the connection
    static let maxBatchSize = 32

    static func respond(to request: RemoteHTTPRequest, version: String,
                        run: RemoteToolRunner) async -> RemoteHTTPResponse {
        guard request.method == "POST" else {
            return .error(405, kind: "methodNotAllowed",
                          "/mcp takes POST: this server sends no events and keeps no sessions.",
                          headers: [("Allow", "POST")])
        }
        // Clients of 2025-06-18 and later name the revision they negotiated on every request
        if let named = request.header("MCP-Protocol-Version"), !supportedVersions.contains(named) {
            return .json(failure(id: nil, code: invalidRequest,
                                 "Unsupported MCP-Protocol-Version \(named); supported: \(supportedVersions.joined(separator: ", "))."),
                         status: 400)
        }
        guard let message = try? JSONValue.parse(request.body) else {
            return .json(failure(id: nil, code: parseError, "Parse error: the body is not JSON."), status: 400)
        }
        switch message {
        case let .array(messages):
            guard !messages.isEmpty else {
                return .json(failure(id: nil, code: invalidRequest, "Invalid request: the batch is empty."), status: 400)
            }
            guard messages.count <= maxBatchSize else {
                return .json(failure(id: nil, code: invalidRequest,
                                     "Invalid request: a batch holds at most \(maxBatchSize) messages; send the rest in another request."),
                             status: 400)
            }
            // one after the other, in their order: "tap" and then "screenshot" must not overlap
            var answers: [JSONValue] = []
            for message in messages {
                // the client has gone (or the server stops): the rest would act for nobody
                if Task.isCancelled { break }
                if let answer = await handle(message, version: version, run: run).answer {
                    answers.append(answer)
                }
            }
            return answers.isEmpty ? RemoteHTTPResponse(status: 202) : .json(.array(answers))
        default:
            let outcome = await handle(message, version: version, run: run)
            guard let answer = outcome.answer else { return RemoteHTTPResponse(status: 202) }
            return .json(answer, status: outcome.malformed ? 400 : 200)
        }
    }

    /// The answer to one message (nil for a notification or a response), and whether the
    /// message was not JSON-RPC at all
    static func handle(_ message: JSONValue, version: String,
                       run: RemoteToolRunner) async -> (answer: JSONValue?, malformed: Bool) {
        guard case let .object(fields) = message, fields["jsonrpc"] == "2.0" else {
            return (failure(id: validID(message["id"]), code: invalidRequest,
                            "Invalid request: not a JSON-RPC 2.0 message."), true)
        }
        let id = fields["id"]
        guard let method = fields["method"] else {
            if id != nil, fields["result"] != nil || fields["error"] != nil {
                // a response to a request the server never sends: taken and forgotten
                return (nil, false)
            }
            return (failure(id: validID(id), code: invalidRequest, "Invalid request: no method."), true)
        }
        guard case let .string(name) = method else {
            return (failure(id: validID(id), code: invalidRequest, "Invalid request: the method is not a string."), true)
        }
        guard let id else {
            // A notification (notifications/initialized, notifications/cancelled, …): none
            // needs anything. A call that a client cancels this way runs to its end, and its
            // answer goes nowhere; closing the connection stops it.
            return (nil, false)
        }
        guard let requestID = validID(id) else {
            return (failure(id: nil, code: invalidRequest, "Invalid request: the id must be a string or a number."), true)
        }
        let params: [String: JSONValue]
        switch fields["params"] {
        case nil, .null: params = [:]
        case let .object(object): params = object
        default:
            return (failure(id: requestID, code: invalidParams, "Invalid params: params must be an object."), false)
        }

        switch name {
        case "initialize":
            return (success(id: requestID, initializeResult(params: params, version: version)), false)
        case "ping":
            return (success(id: requestID, [:]), false)
        case "tools/list":
            return (success(id: requestID, toolsListResult), false)
        case "tools/call":
            return (await callTool(id: requestID, params: params, run: run), false)
        default:
            return (failure(id: requestID, code: methodNotFound, "Method not found: \(name)."), false)
        }
    }

    // MARK: Methods

    static func initializeResult(params: [String: JSONValue], version: String) -> JSONValue {
        // the client's revision if the server speaks it, else the newest the server speaks:
        // the client then decides whether it can go on with that
        let requested = params["protocolVersion"]?.stringValue
        let agreed = requested.flatMap { supportedVersions.contains($0) ? $0 : nil } ?? latestVersion
        return [
            "protocolVersion": .string(agreed),
            "capabilities": ["tools": ["listChanged": false]],
            "serverInfo": ["name": "MirrorAct", "title": "MirrorAct", "version": .string(version)],
            "instructions": .string(RemoteToolCatalog.instructions),
        ]
    }

    /// The tools as MCP describes them. The hints tell a client which tools it may call
    /// without asking the user: the read-only ones change nothing, and calling them again gives
    /// the same kind of answer. None destroys anything (each input can be undone on the device),
    /// and none reaches beyond the devices.
    static let toolsListResult: JSONValue = [
        "tools": .array(RemoteToolCatalog.all.map { tool in
            [
                "name": .string(tool.name),
                "title": .string(tool.title),
                "description": .string(tool.description),
                "inputSchema": tool.inputSchema,
                "annotations": [
                    // older clients read the title here
                    "title": .string(tool.title),
                    "readOnlyHint": .bool(tool.readOnly),
                    "destructiveHint": false,
                    "idempotentHint": .bool(tool.readOnly),
                    "openWorldHint": false,
                ],
            ]
        }),
    ]

    static func callTool(id: JSONValue, params: [String: JSONValue], run: RemoteToolRunner) async -> JSONValue {
        guard let name = params["name"]?.stringValue else {
            return failure(id: id, code: invalidParams, "Invalid params: tools/call needs the name of a tool.")
        }
        guard let tool = RemoteToolCatalog.tool(named: name) else {
            return failure(id: id, code: invalidParams, "Unknown tool: \(name). tools/list names the tools.")
        }
        let arguments: [String: JSONValue]
        switch params["arguments"] {
        case nil, .null: arguments = [:]
        case let .object(object): arguments = object
        default:
            return failure(id: id, code: invalidParams, "Invalid params: arguments must be an object.")
        }
        do {
            let result = try await run(tool, arguments)
            return success(id: id, toolResult(result))
        } catch let error as RemoteToolError {
            return success(id: id, ["content": [["type": "text", "text": .string(error.message)]], "isError": true])
        } catch {
            return success(id: id, ["content": [["type": "text", "text": .string("The tool failed: \(error.localizedDescription)")]],
                                    "isError": true])
        }
    }

    static func toolResult(_ result: RemoteToolResult) -> JSONValue {
        var content: [JSONValue] = result.content.map { block in
            switch block {
            case let .text(text):
                return ["type": "text", "text": .string(text)]
            case let .image(data, mimeType):
                return ["type": "image", "data": .string(data.base64EncodedString()), "mimeType": .string(mimeType)]
            }
        }
        // a client that does not read structuredContent still gets the result
        if content.isEmpty, let structured = result.structured {
            content = [["type": "text", "text": .string(String(decoding: structured.data(), as: UTF8.self))]]
        }
        var fields: [String: JSONValue] = ["content": .array(content)]
        if let structured = result.structured { fields["structuredContent"] = structured }
        return .object(fields)
    }

    // MARK: JSON-RPC

    /// The id of a request as it may be echoed: a string or a number; nil otherwise. A number is
    /// kept as a Double, like every number of `JSONValue`, so an integer id beyond 2^53 comes
    /// back rounded. Clients count their ids up from 0 or 1, and one in JavaScript cannot even
    /// write such an id exactly.
    static func validID(_ id: JSONValue?) -> JSONValue? {
        switch id {
        case .string?, .number?: return id
        default: return nil
        }
    }

    static func success(id: JSONValue, _ result: JSONValue) -> JSONValue {
        ["jsonrpc": "2.0", "id": id, "result": result]
    }

    static func failure(id: JSONValue?, code: Int, _ message: String) -> JSONValue {
        ["jsonrpc": "2.0", "id": id ?? .null, "error": ["code": .number(Double(code)), "message": .string(message)]]
    }
}
