// SPDX-License-Identifier: GPL-3.0-or-later
import XCTest
@testable import MirrorAct

/// The REST side of the remote API on a real port: routes, arguments, results, errors and the
/// activity it reports. Opens no windows.
final class RemoteRESTTests: RemoteServerTestCase {
    @MainActor
    func testDiscoveryListsEveryRoute() async throws {
        let (_, toolbox, port) = try await startServer()
        let reply = try await send("GET", "/v1", port: port)
        XCTAssertEqual(reply.status, 200)
        XCTAssertEqual(reply.headers["content-type"], "application/json")
        let json = try XCTUnwrap(reply.json)
        XCTAssertEqual(json["name"], "MirrorAct")
        XCTAssertEqual(json["version"]?.stringValue, Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String)
        XCTAssertEqual(json["mcp"], "/mcp")
        XCTAssertEqual(json["currentDevice"], "current")
        let tools = try XCTUnwrap(json["tools"]?.arrayValue)
        XCTAssertEqual(tools.map { $0["name"]?.stringValue }, RemoteToolCatalog.all.map(\.name))
        XCTAssertEqual(tools.map { $0["method"]?.stringValue }, RemoteToolCatalog.all.map(\.route.method))
        XCTAssertEqual(tools.map { $0["path"]?.stringValue }, RemoteToolCatalog.all.map(\.route.path))
        XCTAssertEqual(tools.filter { $0["returnsImage"] == true }.map { $0["name"] }, ["screenshot"])
        XCTAssertTrue(toolbox.calls.isEmpty)
    }

    @MainActor
    func testEveryRouteReachesItsTool() async throws {
        let (_, toolbox, port) = try await startServer()
        for tool in RemoteToolCatalog.all {
            let path = tool.route.path.replacingOccurrences(of: "{device}", with: "dev")
            let reply = try await send(tool.route.method, path, port: port)
            XCTAssertEqual(reply.status, 200, tool.name)
        }
        XCTAssertEqual(toolbox.calls.map(\.name), RemoteToolCatalog.all.map(\.name))
        for call in toolbox.calls where call.name != "list_devices" {
            XCTAssertEqual(call.arguments, ["device": "dev"], call.name)
        }
    }

    // MARK: Arguments

    @MainActor
    func testThePathGivesTheDeviceDecoded() async throws {
        let (_, toolbox, port) = try await startServer()
        let reply = try await post("/v1/devices/usb%3A00008110-001A%2F2/tap", port: port, json: ["x": 10, "y": 20.5])
        XCTAssertEqual(reply.status, 200)
        XCTAssertEqual(toolbox.calls, [.init(name: "tap", arguments: ["device": "usb:00008110-001A/2", "x": 10, "y": 20.5])])
    }

    @MainActor
    func testQueryValuesTakeTheTypeOfTheSchema() async throws {
        let (_, toolbox, port) = try await startServer()
        try await assertEqual(try await send("GET", "/v1/devices/current/screenshot?format=png&deviceFrame=1&size=full", port: port).status, 200)
        try await assertEqual(try await send("GET", "/v1/devices/a/ui?all", port: port).status, 200)
        try await assertEqual(try await send("GET", "/v1/devices/a/ui?all=false", port: port).status, 200)
        try await assertEqual(try await send("POST", "/v1/devices/a/tap?x=1.5&y=2&normalized=TRUE&duration=0", port: port).status, 200)
        try await assertEqual(try await send("POST", "/v1/devices/a/key?key=tab&count=3", port: port).status, 200)
        try await assertEqual(try await send("POST", "/v1/devices/a/type?text=1%2B1+is+2", port: port).status, 200)
        XCTAssertEqual(toolbox.calls.map(\.arguments), [
            ["device": "current", "format": "png", "deviceFrame": true, "size": "full"],
            ["device": "a", "all": true],
            ["device": "a", "all": false],
            ["device": "a", "x": 1.5, "y": 2, "normalized": true, "duration": 0],
            ["device": "a", "key": "tab", "count": 3],
            // text stays text, even when it looks like a number
            ["device": "a", "text": "1+1 is 2"],
        ])
    }

    @MainActor
    func testAValueThatDoesNotFitItsTypeIs400() async throws {
        let (_, toolbox, port) = try await startServer()
        for path in ["/v1/devices/a/tap?x=abc", "/v1/devices/a/tap?x=nan", "/v1/devices/a/tap?x", "/v1/devices/a/tap?normalized=yes",
                     "/v1/devices/a/key?key=tab&count=1.5"] {
            let reply = try await send("POST", path, port: port)
            XCTAssertEqual(reply.status, 400, path)
            XCTAssertEqual(reply.errorKind, "invalidArguments", path)
        }
        XCTAssertTrue(toolbox.calls.isEmpty)
    }

    @MainActor
    func testAFormBodyIsReadLikeAQuery() async throws {
        let (_, toolbox, port) = try await startServer()
        let reply = try await send("POST", "/v1/devices/a/type", port: port,
                                   headers: ["Content-Type": "application/x-www-form-urlencoded"],
                                   body: Data("text=Hello+W%C3%B6rld&submit=true".utf8))
        XCTAssertEqual(reply.status, 200)
        XCTAssertEqual(toolbox.calls.first?.arguments, ["device": "a", "text": "Hello Wörld", "submit": true])
    }

    @MainActor
    func testTextInAJSONBodyIsConvertedWhereTheSchemaWantsANumber() async throws {
        let (_, toolbox, port) = try await startServer()
        let reply = try await post("/v1/devices/a/swipe?duration=0.5", port: port,
                                   json: ["fromX": "10", "fromY": 20, "toX": 30, "toY": 40, "normalized": "0", "extra": [1, 2]])
        XCTAssertEqual(reply.status, 200)
        // what the schema does not know goes to the toolbox as it is, which refuses it
        XCTAssertEqual(toolbox.calls.first?.arguments, ["device": "a", "fromX": 10, "fromY": 20, "toX": 30, "toY": 40,
                                                         "normalized": false, "duration": 0.5, "extra": [1, 2]])
    }

    @MainActor
    func testAnArgumentGivenTwiceDifferentlyIs400() async throws {
        let (_, toolbox, port) = try await startServer()
        let reply = try await post("/v1/devices/a/tap", port: port, json: ["device": "b", "x": 1, "y": 1])
        XCTAssertEqual(reply.status, 400)
        XCTAssertEqual(reply.errorKind, "invalidArguments")
        try await assertEqual(try await send("POST", "/v1/devices/a/tap?x=1&x=2&y=1", port: port).status, 400)
        // the same value twice is one value
        try await assertEqual(try await post("/v1/devices/a/tap?x=1", port: port, json: ["device": "a", "x": 1, "y": 1]).status, 200)
        XCTAssertEqual(toolbox.calls.count, 1)
    }

    @MainActor
    func testTheBodyMustBeAJSONObjectOrAForm() async throws {
        let (_, toolbox, port) = try await startServer()
        let notJSON = try await send("POST", "/v1/devices/a/tap", port: port,
                                     headers: ["Content-Type": "application/json"], body: Data("{x: 1}".utf8))
        XCTAssertEqual(notJSON.status, 400)
        XCTAssertEqual(notJSON.errorKind, "invalidArguments")
        try await assertEqual(try await post("/v1/devices/a/tap", port: port, json: [1, 2]).status, 400)
        let xml = try await send("POST", "/v1/devices/a/tap", port: port,
                                 headers: ["Content-Type": "text/xml"], body: Data("<x>1</x>".utf8))
        XCTAssertEqual(xml.status, 415)
        XCTAssertEqual(xml.errorKind, "unsupportedMediaType")
        XCTAssertTrue(toolbox.calls.isEmpty)
    }

    // MARK: Results

    @MainActor
    func testTheStructuredResultIsTheBody() async throws {
        let (_, toolbox, port) = try await startServer()
        let devices: JSONValue = ["devices": [["id": "usb:1", "name": "iPhone", "width": 590, "height": 1278]]]
        toolbox.answer { _, _ in .text("One device: iPhone.", structured: devices) }
        let reply = try await send("GET", "/v1/devices", port: port)
        XCTAssertEqual(reply.status, 200)
        XCTAssertEqual(reply.headers["content-type"], "application/json")
        XCTAssertEqual(reply.json, devices)
    }

    @MainActor
    func testWithoutAStructuredResultTheTextIsTheBody() async throws {
        let (_, toolbox, port) = try await startServer()
        toolbox.answer { _, _ in RemoteToolResult(content: [.text("Tapped."), .text("Second line.")]) }
        try await assertEqual(try await send("POST", "/v1/devices/a/tap?x=1&y=1", port: port).json, ["text": "Tapped.\nSecond line."])
        toolbox.answer { _, _ in RemoteToolResult(content: []) }
        try await assertEqual(try await send("POST", "/v1/devices/a/tap?x=1&y=1", port: port).json, JSONValue.object([:]))
    }

    @MainActor
    func testAPictureRouteAnswersWithThePicture() async throws {
        let (_, toolbox, port) = try await startServer()
        let picture = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 1, 2, 3])
        toolbox.answer { _, _ in
            RemoteToolResult(content: [.text("590 × 1278"), .image(picture, mimeType: "image/png")],
                             structured: ["width": 590, "height": 1278, "format": "png"])
        }
        let reply = try await send("GET", "/v1/devices/a/screenshot?format=png", port: port)
        XCTAssertEqual(reply.status, 200)
        XCTAssertEqual(reply.headers["content-type"], "image/png")
        XCTAssertEqual(reply.body, picture)
        // also when the client takes anything, or pictures first
        let any = try await send("GET", "/v1/devices/a/screenshot", port: port, headers: ["Accept": "image/*, application/json;q=0.5"])
        XCTAssertEqual(any.body, picture)
    }

    @MainActor
    func testAPictureRouteAnswersJSONWhenAskedTo() async throws {
        let (_, toolbox, port) = try await startServer()
        let picture = Data([0xFF, 0xD8, 0xFF, 0xE0, 9, 8, 7])
        toolbox.answer { _, _ in
            RemoteToolResult(content: [.text("590 × 1278"), .image(picture, mimeType: "image/jpeg")],
                             structured: ["width": 590, "height": 1278, "format": "jpeg"])
        }
        let reply = try await send("GET", "/v1/devices/a/screenshot", port: port, headers: ["Accept": "application/json"])
        XCTAssertEqual(reply.status, 200)
        XCTAssertEqual(reply.headers["content-type"], "application/json")
        XCTAssertEqual(reply.json, ["width": 590, "height": 1278, "format": "jpeg",
                                    "image": ["data": .string(picture.base64EncodedString()), "mimeType": "image/jpeg"]])
    }

    @MainActor
    func testNumbersOutsideTheRangeOfADecimalAreEchoed() async throws {
        let (_, toolbox, port) = try await startServer()
        // the toolbox puts a tap's duration into its result; NSDecimalNumber has no room for
        // these numbers, and a NaN would end the app in JSONSerialization
        toolbox.answer { _, arguments in .text("Tapped.", structured: .object(arguments)) }
        let reply = try await send("POST", "/v1/devices/a/tap?x=1e200&y=1e128&duration=1e-300", port: port)
        XCTAssertEqual(reply.status, 200)
        XCTAssertEqual(reply.json, ["device": "a", "x": .number(1e200), "y": .number(1e128), "duration": .number(1e-300)])
        let body = try await post("/v1/devices/a/swipe", port: port,
                                  json: ["fromX": 1.5e300, "fromY": 2, "toX": -1e-310, "toY": 4, "duration": 1e-200])
        XCTAssertEqual(body.status, 200)
        XCTAssertEqual(body.json?["fromX"], .number(1.5e300))
        XCTAssertEqual(body.json?["toX"], .number(-1e-310))
        XCTAssertEqual(body.json?["duration"], .number(1e-200))
    }

    @MainActor
    func testToolErrorsAnswerWithTheStatusOfTheirKind() async throws {
        let (_, toolbox, port) = try await startServer()
        let kinds: [(RemoteToolError.Kind, Int, String)] = [
            (.invalidArguments, 400, "invalidArguments"), (.notFound, 404, "notFound"), (.notReady, 409, "notReady"),
            (.unsupported, 422, "unsupported"), (.timeout, 504, "timeout"), (.failed, 500, "failed"),
        ]
        for (kind, status, name) in kinds {
            toolbox.answer { _, _ in throw RemoteToolError(kind, "Message for \(name).") }
            let reply = try await send("POST", "/v1/devices/a/button?button=home", port: port)
            XCTAssertEqual(reply.status, status, name)
            XCTAssertEqual(reply.json, ["error": ["kind": .string(name), "message": .string("Message for \(name).")]])
        }
    }

    @MainActor
    func testOtherErrorsAre500WithAGeneralMessage() async throws {
        let (_, toolbox, port) = try await startServer()
        toolbox.answer { _, _ in throw NSError(domain: "Inner", code: 7, userInfo: [NSLocalizedDescriptionKey: "secret detail"]) }
        let reply = try await send("GET", "/v1/devices", port: port)
        XCTAssertEqual(reply.status, 500)
        XCTAssertEqual(reply.errorKind, "failed")
        XCTAssertFalse(reply.errorMessage?.contains("secret detail") ?? true)
    }

    // MARK: Activity

    @MainActor
    func testEveryCallIsReported() async throws {
        let (server, toolbox, port) = try await startServer()
        var activities: [RemoteActivity] = []
        let reported = expectation(description: "two calls reported")
        reported.expectedFulfillmentCount = 2
        server.onActivity = { activity in
            XCTAssertTrue(Thread.isMainThread)
            activities.append(activity)
            reported.fulfill()
        }
        let before = Date()
        try await assertEqual(try await post("/v1/devices/usb%3A1/tap", port: port, json: ["x": 1, "y": 1]).status, 200)
        toolbox.answer { _, _ in throw RemoteToolError(.notReady, "Control is starting.") }
        try await assertEqual(try await send("GET", "/v1/devices/current/text", port: port).status, 409)
        // refused requests are no activity
        try await assertEqual(try await send("GET", "/v1/devices", port: port, token: nil).status, 401)
        await wait(for: reported)

        XCTAssertEqual(activities.map(\.tool), ["tap", "read_text"])
        XCTAssertEqual(activities.map(\.device), ["usb:1", nil])
        XCTAssertEqual(activities.map(\.client), ["127.0.0.1", "127.0.0.1"])
        XCTAssertEqual(activities.map(\.via), ["rest", "rest"])
        XCTAssertEqual(activities.map(\.error), [nil, "Control is starting."])
        XCTAssertTrue(activities.allSatisfy { $0.date >= before.addingTimeInterval(-1) && $0.date <= Date() })
    }

    @MainActor
    func testTheClientOfAnIPv6CallIsNamedAsSuch() async throws {
        let (server, _, port) = try await startServer()
        let reported = expectation(description: "call reported")
        var client: String?
        server.onActivity = { activity in
            client = activity.client
            reported.fulfill()
        }
        try await assertEqual(try await send("GET", "/v1/devices", port: port, host: "[::1]").status, 200)
        await wait(for: reported)
        XCTAssertEqual(client, "::1")
    }

    // MARK: Without a network

    func testRoutesMatchTheirTemplates() {
        guard case let .tool(tool, arguments) = RemoteREST.match(method: "POST", segments: ["v1", "devices", "a:b", "recording", "stop"]) else {
            return XCTFail("route expected")
        }
        XCTAssertEqual(tool.name, "stop_recording")
        XCTAssertEqual(arguments, ["device": "a:b"])
        guard case .none = RemoteREST.match(method: "GET", segments: ["v1", "devices", "", "text"]) else {
            return XCTFail("an empty device is no route")
        }
        guard case let .wrongMethod(allowed) = RemoteREST.match(method: "PUT", segments: ["v1", "devices", "a", "screenshot"]) else {
            return XCTFail("wrong method expected")
        }
        XCTAssertEqual(allowed, ["GET"])
    }

    func testJSONIsPreferredOnlyWhenNoPictureIsAccepted() {
        XCTAssertFalse(RemoteREST.prefersJSON(nil))
        XCTAssertFalse(RemoteREST.prefersJSON("*/*"))
        XCTAssertTrue(RemoteREST.prefersJSON("application/json"))
        XCTAssertTrue(RemoteREST.prefersJSON("application/json, */*;q=0.1"))
        XCTAssertFalse(RemoteREST.prefersJSON("image/png, application/json"))
    }
}
