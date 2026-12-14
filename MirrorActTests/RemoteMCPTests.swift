// SPDX-License-Identifier: GPL-3.0-or-later
import XCTest
@testable import MirrorAct

/// The MCP side of the remote API (Streamable HTTP, without sessions) on a real port. Opens no
/// windows.
final class RemoteMCPTests: RemoteServerTestCase {
    private func rpc(_ method: String, id: JSONValue? = 1, params: JSONValue? = nil) -> JSONValue {
        var message: [String: JSONValue] = ["jsonrpc": "2.0", "method": .string(method)]
        if let id { message["id"] = id }
        if let params { message["params"] = params }
        return .object(message)
    }

    private func mcp(_ message: JSONValue, port: UInt16, headers: [String: String] = [:]) async throws -> HTTPReply {
        var headers = headers
        headers["Accept"] = headers["Accept"] ?? "application/json, text/event-stream"
        return try await post("/mcp", port: port, json: message, headers: headers)
    }

    // MARK: Lifecycle

    @MainActor
    func testInitializeAgreesOnTheClientsVersion() async throws {
        let (_, toolbox, port) = try await startServer()
        for version in ["2024-11-05", "2025-03-26", "2025-06-18", "2025-11-25"] {
            let reply = try await mcp(rpc("initialize", params: [
                "protocolVersion": .string(version),
                "capabilities": [:],
                "clientInfo": ["name": "test", "version": "1"],
            ]), port: port)
            XCTAssertEqual(reply.status, 200)
            XCTAssertEqual(reply.headers["content-type"], "application/json")
            XCTAssertNil(reply.headers["mcp-session-id"], "the server keeps no sessions")
            let json = try XCTUnwrap(reply.json)
            XCTAssertEqual(json["jsonrpc"], "2.0")
            XCTAssertEqual(json["id"], 1)
            let result = try XCTUnwrap(json["result"])
            XCTAssertEqual(result["protocolVersion"]?.stringValue, version)
            XCTAssertEqual(result["capabilities"], ["tools": ["listChanged": false]])
            XCTAssertEqual(result["serverInfo"]?["name"], "MirrorAct")
            XCTAssertEqual(result["serverInfo"]?["title"], "MirrorAct")
            XCTAssertEqual(result["serverInfo"]?["version"]?.stringValue,
                           Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String)
            XCTAssertEqual(result["instructions"]?.stringValue, RemoteToolCatalog.instructions)
        }
        XCTAssertTrue(toolbox.calls.isEmpty)
    }

    @MainActor
    func testInitializeOffersTheNewestVersionForAnUnknownOne() async throws {
        let (_, _, port) = try await startServer()
        let reply = try await mcp(rpc("initialize", id: "init", params: ["protocolVersion": "2099-01-01"]), port: port)
        XCTAssertEqual(reply.json?["id"], "init")
        XCTAssertEqual(reply.json?["result"]?["protocolVersion"]?.stringValue, RemoteMCP.latestVersion)
        XCTAssertEqual(RemoteMCP.latestVersion, "2025-11-25")
    }

    @MainActor
    func testTheProtocolVersionHeaderIsChecked() async throws {
        let (_, _, port) = try await startServer()
        let wrong = try await mcp(rpc("ping"), port: port, headers: ["MCP-Protocol-Version": "1999-01-01"])
        XCTAssertEqual(wrong.status, 400)
        XCTAssertEqual(wrong.json?["error"]?["code"], .number(Double(RemoteMCP.invalidRequest)))
        let right = try await mcp(rpc("ping"), port: port, headers: ["MCP-Protocol-Version": "2025-06-18"])
        XCTAssertEqual(right.status, 200)
        XCTAssertEqual(right.json, ["jsonrpc": "2.0", "id": 1, "result": [:]])
    }

    @MainActor
    func testNotificationsAndResponsesAreAcceptedWithoutABody() async throws {
        let (_, _, port) = try await startServer()
        for message in [rpc("notifications/initialized", id: nil), rpc("notifications/cancelled", id: nil, params: ["requestId": 3]),
                        ["jsonrpc": "2.0", "id": 5, "result": [:]] as JSONValue] {
            let reply = try await mcp(message, port: port)
            XCTAssertEqual(reply.status, 202, "\(message)")
            XCTAssertTrue(reply.body.isEmpty)
        }
    }

    @MainActor
    func testGetAndDeleteAre405() async throws {
        let (_, _, port) = try await startServer()
        for method in ["GET", "DELETE"] {
            let reply = try await send(method, "/mcp", port: port, headers: ["Accept": "text/event-stream"])
            XCTAssertEqual(reply.status, 405, method)
            XCTAssertEqual(reply.headers["allow"], "POST")
        }
    }

    // MARK: Tools

    @MainActor
    func testToolsListDescribesTheCatalog() async throws {
        let (_, _, port) = try await startServer()
        let reply = try await mcp(rpc("tools/list", params: ["cursor": "ignored"]), port: port)
        let tools = try XCTUnwrap(reply.json?["result"]?["tools"]?.arrayValue)
        XCTAssertNil(reply.json?["result"]?["nextCursor"])
        XCTAssertEqual(tools.count, RemoteToolCatalog.all.count)
        for (listed, tool) in zip(tools, RemoteToolCatalog.all) {
            XCTAssertEqual(listed["name"]?.stringValue, tool.name)
            XCTAssertEqual(listed["title"]?.stringValue, tool.title)
            XCTAssertEqual(listed["description"]?.stringValue, tool.description)
            XCTAssertEqual(listed["inputSchema"], tool.inputSchema, tool.name)
            XCTAssertEqual(listed["annotations"], [
                "title": .string(tool.title),
                "readOnlyHint": .bool(tool.readOnly),
                "destructiveHint": false,
                "idempotentHint": .bool(tool.readOnly),
                "openWorldHint": false,
            ], tool.name)
        }
        XCTAssertEqual(tools.filter { $0["annotations"]?["readOnlyHint"] == true }.compactMap { $0["name"]?.stringValue },
                       ["list_devices", "screenshot", "read_text", "ui_tree"])
    }

    @MainActor
    func testACallAnswersWithItsContentAndStructuredResult() async throws {
        let (_, toolbox, port) = try await startServer()
        let picture = Data([0xFF, 0xD8, 0xFF, 1, 2, 3])
        toolbox.answer { _, _ in
            RemoteToolResult(content: [.text("590 × 1278 pixels."), .image(picture, mimeType: "image/jpeg")],
                             structured: ["width": 590, "height": 1278])
        }
        let reply = try await mcp(rpc("tools/call", id: 7, params: [
            "name": "screenshot",
            "arguments": ["device": "usb:1", "format": "jpeg"],
            "_meta": ["progressToken": 1],
        ]), port: port)
        XCTAssertEqual(reply.status, 200)
        XCTAssertEqual(reply.json, ["jsonrpc": "2.0", "id": 7, "result": [
            "content": [
                ["type": "text", "text": "590 × 1278 pixels."],
                ["type": "image", "data": .string(picture.base64EncodedString()), "mimeType": "image/jpeg"],
            ],
            "structuredContent": ["width": 590, "height": 1278],
        ]])
        XCTAssertEqual(toolbox.calls, [.init(name: "screenshot", arguments: ["device": "usb:1", "format": "jpeg"])])
    }

    @MainActor
    func testACallWithoutArgumentsGetsNone() async throws {
        let (_, toolbox, port) = try await startServer()
        let reply = try await mcp(rpc("tools/call", params: ["name": "list_devices"]), port: port)
        XCTAssertEqual(reply.json?["result"]?["content"], [["type": "text", "text": "list_devices done"]])
        XCTAssertNil(reply.json?["result"]?["structuredContent"])
        XCTAssertNil(reply.json?["result"]?["isError"])
        XCTAssertEqual(toolbox.calls, [.init(name: "list_devices", arguments: [:])])
    }

    @MainActor
    func testAStructuredResultWithoutContentIsAlsoText() async throws {
        let (_, toolbox, port) = try await startServer()
        toolbox.answer { _, _ in RemoteToolResult(content: [], structured: ["path": "/tmp/a.mov"]) }
        let reply = try await mcp(rpc("tools/call", params: ["name": "stop_recording"]), port: port)
        XCTAssertEqual(reply.json?["result"]?["content"], [["type": "text", "text": "{\"path\":\"/tmp/a.mov\"}"]])
        XCTAssertEqual(reply.json?["result"]?["structuredContent"], ["path": "/tmp/a.mov"])
    }

    @MainActor
    func testAToolErrorIsAResultTheModelReads() async throws {
        let (_, toolbox, port) = try await startServer()
        toolbox.answer { _, _ in throw RemoteToolError(.unsupported, "An iPhone has no back button; swipe from the left edge.") }
        let reply = try await mcp(rpc("tools/call", params: ["name": "press_button", "arguments": ["button": "back"]]), port: port)
        XCTAssertEqual(reply.status, 200)
        XCTAssertNil(reply.json?["error"])
        XCTAssertEqual(reply.json?["result"], [
            "content": [["type": "text", "text": "An iPhone has no back button; swipe from the left edge."]],
            "isError": true,
        ])
    }

    @MainActor
    func testAnyOtherErrorIsAResultToo() async throws {
        let (_, toolbox, port) = try await startServer()
        toolbox.answer { _, _ in throw NSError(domain: "Inner", code: 1, userInfo: [NSLocalizedDescriptionKey: "The disk is full."]) }
        let reply = try await mcp(rpc("tools/call", params: ["name": "stop_recording"]), port: port)
        XCTAssertEqual(reply.json?["result"]?["isError"], true)
        XCTAssertEqual(reply.json?["result"]?["content"]?.arrayValue?.first?["text"], "The tool failed: The disk is full.")
    }

    @MainActor
    func testAnUnknownToolIsAnInvalidParamsError() async throws {
        let (server, toolbox, port) = try await startServer()
        server.onActivity = { _ in XCTFail("an unknown tool is no call") }
        for params: JSONValue in [["name": "format_disk"], ["arguments": [:]], ["name": "tap", "arguments": "x=1"]] {
            let reply = try await mcp(rpc("tools/call", id: 3, params: params), port: port)
            XCTAssertEqual(reply.status, 200)
            XCTAssertEqual(reply.json?["id"], 3)
            XCTAssertEqual(reply.json?["error"]?["code"], .number(Double(RemoteMCP.invalidParams)), "\(params)")
            XCTAssertNil(reply.json?["result"])
        }
        XCTAssertTrue(toolbox.calls.isEmpty)
    }

    // MARK: JSON-RPC

    @MainActor
    func testAnUnknownMethodIsNotFound() async throws {
        let (_, _, port) = try await startServer()
        for method in ["resources/list", "prompts/list", "logging/setLevel"] {
            let reply = try await mcp(rpc(method, id: 9), port: port)
            XCTAssertEqual(reply.status, 200)
            XCTAssertEqual(reply.json?["error"]?["code"], .number(Double(RemoteMCP.methodNotFound)), method)
            XCTAssertEqual(reply.json?["id"], 9)
        }
    }

    @MainActor
    func testABodyThatIsNotJSONIsAParseError() async throws {
        let (_, _, port) = try await startServer()
        let reply = try await send("POST", "/mcp", port: port, headers: ["Content-Type": "application/json"],
                                   body: Data("{\"jsonrpc\": \"2.0\",".utf8))
        XCTAssertEqual(reply.status, 400)
        XCTAssertEqual(reply.json?["error"]?["code"], .number(Double(RemoteMCP.parseError)))
        XCTAssertEqual(reply.json?["id"], .null)
    }

    @MainActor
    func testAMessageThatIsNotJSONRPCIsAnInvalidRequest() async throws {
        let (_, toolbox, port) = try await startServer()
        let invalid: [JSONValue] = [
            ["id": 1, "method": "ping"],
            ["jsonrpc": "1.0", "id": 1, "method": "ping"],
            ["jsonrpc": "2.0", "id": 1],
            ["jsonrpc": "2.0", "id": 1, "method": 5],
            ["jsonrpc": "2.0", "id": nil, "method": "ping"],
            ["jsonrpc": "2.0", "id": [1], "method": "tools/list"],
            "ping",
        ]
        for message in invalid {
            let reply = try await mcp(message, port: port)
            XCTAssertEqual(reply.status, 400, "\(message)")
            XCTAssertEqual(reply.json?["error"]?["code"], .number(Double(RemoteMCP.invalidRequest)), "\(message)")
        }
        // the id is echoed where it can be
        try await assertEqual(try await mcp(["id": "x", "method": "ping"], port: port).json?["id"], "x")
        XCTAssertTrue(toolbox.calls.isEmpty)
    }

    @MainActor
    func testParamsMustBeAnObject() async throws {
        let (_, _, port) = try await startServer()
        let reply = try await mcp(rpc("tools/list", params: [1, 2]), port: port)
        XCTAssertEqual(reply.json?["error"]?["code"], .number(Double(RemoteMCP.invalidParams)))
    }

    @MainActor
    func testABatchIsAnsweredWithAnArray() async throws {
        let (_, toolbox, port) = try await startServer()
        let reply = try await mcp([
            rpc("initialize", id: 1, params: ["protocolVersion": "2025-03-26"]),
            rpc("notifications/initialized", id: nil),
            rpc("tools/call", id: 2, params: ["name": "tap", "arguments": ["x": 1, "y": 2]]),
            rpc("tools/call", id: 3, params: ["name": "screenshot"]),
            rpc("nothing", id: 4),
        ], port: port)
        XCTAssertEqual(reply.status, 200)
        let answers = try XCTUnwrap(reply.json?.arrayValue)
        XCTAssertEqual(answers.map { $0["id"] }, [1, 2, 3, 4])
        XCTAssertEqual(answers[0]["result"]?["protocolVersion"], "2025-03-26")
        XCTAssertEqual(answers[3]["error"]?["code"], .number(Double(RemoteMCP.methodNotFound)))
        // one after the other, in their order
        XCTAssertEqual(toolbox.calls.map(\.name), ["tap", "screenshot"])

        let notifications = try await mcp([rpc("notifications/initialized", id: nil)], port: port)
        XCTAssertEqual(notifications.status, 202)
        XCTAssertTrue(notifications.body.isEmpty)
        let empty = try await mcp([], port: port)
        XCTAssertEqual(empty.status, 400)
        XCTAssertEqual(empty.json?["error"]?["code"], .number(Double(RemoteMCP.invalidRequest)))
    }

    @MainActor
    func testABatchHoldsAtMost32Messages() async throws {
        let (_, toolbox, port) = try await startServer()
        let calls = (1...33).map { rpc("tools/call", id: .number(Double($0)), params: ["name": "screenshot"]) }
        let tooMany = try await mcp(.array(calls), port: port)
        XCTAssertEqual(tooMany.status, 400)
        XCTAssertEqual(tooMany.json?["error"]?["code"], .number(Double(RemoteMCP.invalidRequest)))
        XCTAssertEqual(tooMany.json?["id"], .null)
        XCTAssertTrue(toolbox.calls.isEmpty)
        let enough = try await mcp(.array(Array(calls.prefix(32))), port: port)
        XCTAssertEqual(enough.status, 200)
        XCTAssertEqual(enough.json?.arrayValue?.count, 32)
        XCTAssertEqual(toolbox.calls.count, 32)
    }

    @MainActor
    func testClosingTheConnectionStopsABatch() async throws {
        let (_, toolbox, port) = try await startServer()
        let gate = Gate()
        toolbox.answer { _, _ in
            try await gate.wait()
            return .text("done")
        }
        let body = JSONValue.array((1...3).map { rpc("tools/call", id: .number(Double($0)),
                                                     params: ["name": "press_key", "arguments": ["key": "tab", "count": 100]]) }).data()
        let connection = RawHTTPConnection(port: port)
        try await connection.open()
        try await connection.send(Data(("POST /mcp HTTP/1.1\r\nHost: x\r\nAuthorization: Bearer \(Self.token)\r\n"
            + "Content-Type: application/json\r\nContent-Length: \(body.count)\r\n\r\n").utf8) + body)
        let deadline = Date().addingTimeInterval(5)
        while gate.counts.waiting == 0, Date() < deadline {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        connection.close()
        while gate.counts.cancelled == 0, Date() < deadline {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertEqual(gate.counts.cancelled, 1)
        // the calls after the cancelled one never start
        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertEqual(toolbox.calls.count, 1)
        XCTAssertEqual(gate.counts.entered, 1)
    }

    @MainActor
    func testNumbersOutsideTheRangeOfADecimalAreEchoed() async throws {
        let (_, toolbox, port) = try await startServer()
        // as ids: NSDecimalNumber has no room for these, and a NaN would end the app in JSONSerialization
        for id in ["1e200", "1e-300", "1e128", "-1.5e300", "1.7976931348623157e308"] {
            let reply = try await send("POST", "/mcp", port: port, headers: ["Content-Type": "application/json"],
                                       body: Data(#"{"jsonrpc":"2.0","id":\#(id),"method":"ping"}"#.utf8))
            XCTAssertEqual(reply.status, 200, id)
            XCTAssertEqual(reply.json?["id"], .number(try XCTUnwrap(Double(id))), id)
        }
        // as arguments that come back in the result, structured and as text
        toolbox.answer { _, arguments in RemoteToolResult(content: [], structured: .object(arguments)) }
        let reply = try await send("POST", "/mcp", port: port, headers: ["Content-Type": "application/json"], body: Data(
            #"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"tap","arguments":{"x":1e200,"y":1e128,"duration":1e-300}}}"#.utf8))
        XCTAssertEqual(reply.status, 200)
        let expected: JSONValue = ["x": .number(1e200), "y": .number(1e128), "duration": .number(1e-300)]
        XCTAssertEqual(reply.json?["result"]?["structuredContent"], expected)
        let text = try XCTUnwrap(reply.json?["result"]?["content"]?.arrayValue?.first?["text"]?.stringValue)
        XCTAssertEqual(try JSONValue.parse(Data(text.utf8)), expected)
    }

    // MARK: Activity

    @MainActor
    func testEveryCallIsReportedAsMCP() async throws {
        let (server, toolbox, port) = try await startServer()
        var activities: [RemoteActivity] = []
        let reported = expectation(description: "two calls reported")
        reported.expectedFulfillmentCount = 2
        server.onActivity = { activity in
            activities.append(activity)
            reported.fulfill()
        }
        _ = try await mcp(rpc("tools/call", params: ["name": "tap", "arguments": ["device": "android:R5C", "x": 1, "y": 1]]), port: port)
        toolbox.answer { _, _ in throw RemoteToolError(.notFound, "No device is mirrored.") }
        _ = try await mcp(rpc("tools/call", params: ["name": "screenshot"]), port: port)
        // initialize, tools/list and ping are no tool calls
        _ = try await mcp(rpc("tools/list"), port: port)
        await wait(for: reported)
        XCTAssertEqual(activities.map(\.tool), ["tap", "screenshot"])
        XCTAssertEqual(activities.map(\.device), ["android:R5C", nil])
        XCTAssertEqual(activities.map(\.via), ["mcp", "mcp"])
        XCTAssertEqual(activities.map(\.client), ["127.0.0.1", "127.0.0.1"])
        XCTAssertEqual(activities.map(\.error), [nil, "No device is mirrored."])
    }
}
