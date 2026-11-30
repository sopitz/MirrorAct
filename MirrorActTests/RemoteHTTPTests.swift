// SPDX-License-Identifier: GPL-3.0-or-later
import XCTest
@testable import MirrorAct

/// The remote API's server on a real port of the loopback interface: listening, access,
/// connections and the limits. Opens no windows.
final class RemoteHTTPTests: RemoteServerTestCase {
    // MARK: Listening

    @MainActor
    func testListensOnBothLoopbackAddresses() async throws {
        let (_, _, port) = try await startServer()
        XCTAssertNotEqual(port, 0)
        try await assertEqual(try await send("GET", "/v1", port: port).status, 200)
        try await assertEqual(try await send("GET", "/v1", port: port, host: "[::1]").status, 200)
    }

    @MainActor
    func testANewTokenTakesEffectWithoutClosingThePort() async throws {
        let (server, _, port) = try await startServer()
        server.start(.init(port: 0, token: "another-token"))
        XCTAssertEqual(server.state, .listening(port: port))
        try await assertEqual(try await send("GET", "/v1", port: port).status, 401)
        try await assertEqual(try await send("GET", "/v1", port: port, token: "another-token").status, 200)
    }

    @MainActor
    func testThePortCanBeTakenAgainRightAfterAStop() async throws {
        let (server, _, port) = try await startServer()
        // a connection the server closes itself, as after an idle time
        let connection = RawHTTPConnection(port: port)
        try await connection.open()
        try await connection.send("GET /v1 HTTP/1.1\r\nHost: x\r\nAuthorization: Bearer \(Self.token)\r\nConnection: close\r\n\r\n")
        try await assertEqual(try await connection.readResponse().status, 200)
        try await connection.waitUntilClosed()

        server.stop()
        XCTAssertEqual(server.state, .stopped)
        server.start(.init(port: port, token: Self.token))
        try await assertEqual(try await waitUntilListening(server), port)
        try await assertEqual(try await send("GET", "/v1", port: port).status, 200)
    }

    @MainActor
    func testAPortInUseIsReportedAndCanBeTriedAgain() async throws {
        let (first, _, port) = try await startServer()
        let second = RemoteServer(toolbox: FakeToolbox())
        addTeardownBlock { @MainActor in
            second.stop()
            await second.waitUntilStopped()
        }
        second.start(.init(port: port, token: "second"))
        let state = try await waitForState(second) { $0 != .starting }
        XCTAssertEqual(state, .failed(.portInUse(port)))
        XCTAssertEqual(RemoteServer.Failure.portInUse(port).message, "Port \(port) is in use by another program.")
        // the first goes on undisturbed
        try await assertEqual(try await send("GET", "/v1", port: port).status, 200)

        first.stop()
        await first.waitUntilStopped()
        second.start(.init(port: port, token: "second"))
        try await assertEqual(try await waitUntilListening(second), port)
        try await assertEqual(try await send("GET", "/v1", port: port, token: "second").status, 200)
    }

    @MainActor
    func testAStoppedServerTakesNoConnections() async throws {
        let (server, _, port) = try await startServer()
        server.stop()
        await server.waitUntilStopped()
        do {
            _ = try await send("GET", "/v1", port: port)
            XCTFail("the port is still open")
        } catch {
            XCTAssertEqual((error as? URLError)?.code, .cannotConnectToHost, "\(error)")
        }
    }

    @MainActor
    func testStoppingCancelsACallThatIsRunning() async throws {
        let (server, toolbox, port) = try await startServer()
        let gate = Gate()
        toolbox.answer { _, _ in
            try await gate.wait()
            return .text("never")
        }
        let call = Task { try? await self.send("GET", "/v1/devices", port: port) }
        let deadline = Date().addingTimeInterval(5)
        while gate.counts.waiting == 0, Date() < deadline {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertEqual(gate.counts.waiting, 1)
        server.stop()
        await server.waitUntilStopped()
        while gate.counts.cancelled == 0, Date() < deadline {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertEqual(gate.counts.cancelled, 1)
        _ = await call.value
    }

    // MARK: Access

    @MainActor
    func testARequestWithoutTheTokenIsRefused() async throws {
        let (_, toolbox, port) = try await startServer()
        let reply = try await send("GET", "/v1/devices", port: port, token: nil)
        XCTAssertEqual(reply.status, 401)
        XCTAssertEqual(reply.headers["www-authenticate"], "Bearer realm=\"MirrorAct\"")
        XCTAssertEqual(reply.errorKind, "unauthorized")
        XCTAssertTrue(toolbox.calls.isEmpty)
    }

    @MainActor
    func testAWrongTokenIsRefused() async throws {
        let (_, toolbox, port) = try await startServer()
        let reply = try await send("GET", "/v1/devices", port: port, token: "wrong")
        XCTAssertEqual(reply.status, 401)
        XCTAssertEqual(reply.headers["www-authenticate"], "Bearer realm=\"MirrorAct\", error=\"invalid_token\"")
        // without the token, nobody learns which routes exist
        try await assertEqual(try await send("GET", "/nothing", port: port, token: "wrong").status, 401)
        try await assertEqual(try await send("POST", "/mcp", port: port, token: nil, body: Data("{}".utf8)).status, 401)
        XCTAssertTrue(toolbox.calls.isEmpty)
    }

    @MainActor
    func testAnotherSchemeIsRefused() async throws {
        let (_, _, port) = try await startServer()
        let reply = try await send("GET", "/v1", port: port, token: nil,
                                   headers: ["Authorization": "Basic \(Data("a:\(Self.token)".utf8).base64EncodedString())"])
        XCTAssertEqual(reply.status, 401)
    }

    @MainActor
    func testWithoutATokenEveryRequestIsRefused() async throws {
        let (_, _, port) = try await startServer(token: "")
        try await assertEqual(try await send("GET", "/v1", port: port, token: "").status, 401)
        try await assertEqual(try await send("GET", "/v1", port: port, token: nil).status, 401)
    }

    @MainActor
    func testTenWrongTokensBlockOnlyRequestsWithoutTheRightOne() async throws {
        let (_, _, port) = try await startServer()
        for _ in 0..<10 {
            try await assertEqual(try await send("GET", "/v1", port: port, token: "guess").status, 401)
        }
        let reply = try await send("GET", "/v1", port: port, token: "guess")
        XCTAssertEqual(reply.status, 429)
        XCTAssertEqual(reply.errorKind, "tooManyRequests")
        let retryAfter = try XCTUnwrap(Int(reply.headers["retry-after"] ?? ""))
        XCTAssertTrue((59...60).contains(retryAfter), "\(retryAfter)")
        try await assertEqual(try await send("GET", "/v1", port: port, token: nil).status, 429)
        // a client with the right token on the same address is never locked out, and ends no block
        try await assertEqual(try await send("GET", "/v1", port: port).status, 200)
        try await assertEqual(try await send("GET", "/v1", port: port, token: "guess").status, 429)
        // the block is for that address: ::1 is another client
        try await assertEqual(try await send("GET", "/v1", port: port, host: "[::1]", token: "guess").status, 401)
    }

    @MainActor
    func testEveryRefusalClosesTheConnection() async throws {
        let (_, _, port) = try await startServer()
        func refused(_ headers: String) async throws -> HTTPReply {
            let connection = RawHTTPConnection(port: port)
            try await connection.open()
            try await connection.send("GET /v1 HTTP/1.1\r\nHost: x\r\n\(headers)\r\n")
            let reply = try await connection.readResponse()
            XCTAssertEqual(reply.headers["connection"], "close", headers)
            try await connection.waitUntilClosed()
            return reply
        }
        try await assertEqual(try await refused("").status, 401)
        try await assertEqual(try await refused("Origin: http://evil.example\r\n").status, 403)
        try await assertEqual(try await refused("Sec-Fetch-Site: cross-site\r\nSec-Fetch-Mode: no-cors\r\n").status, 403)
        for _ in 0..<9 {
            _ = try await refused("Authorization: Bearer guess\r\n")
        }
        try await assertEqual(try await refused("Authorization: Bearer guess\r\n").status, 429)
    }

    @MainActor
    func testARequestFromAWebPageIsRefused() async throws {
        let (_, toolbox, port) = try await startServer()
        for _ in 0..<12 {
            let reply = try await send("POST", "/v1/devices/current/tap", port: port,
                                       headers: ["Origin": "http://evil.example", "Content-Type": "application/json"],
                                       body: Data("{\"x\":1,\"y\":1}".utf8))
            XCTAssertEqual(reply.status, 403)
            XCTAssertEqual(reply.errorKind, "forbidden")
            // the settings offer no list of allowed origins, so the answer does not send anyone there
            XCTAssertFalse(reply.errorMessage?.localizedCaseInsensitiveContains("settings") ?? true,
                           reply.errorMessage ?? "")
        }
        try await assertEqual(try await send("GET", "/mcp", port: port, headers: ["Origin": "http://localhost:3000"]).status, 403)
        XCTAssertTrue(toolbox.calls.isEmpty)
        // a page does not count as a failed login: 13 requests, and a wrong token is still 401
        try await assertEqual(try await send("GET", "/v1", port: port, token: "guess").status, 401)
        try await assertEqual(try await send("GET", "/v1", port: port).status, 200)
    }

    @MainActor
    func testARequestFromABrowserWithoutAnOriginIsRefused() async throws {
        let (_, toolbox, port) = try await startServer()
        // what an <img> or a no-cors fetch of a page sends: no Origin, but Fetch Metadata
        let image = ["Sec-Fetch-Site": "cross-site", "Sec-Fetch-Mode": "no-cors", "Sec-Fetch-Dest": "image"]
        for _ in 0..<12 {
            let reply = try await send("GET", "/v1/devices/x", port: port, token: nil, headers: image)
            XCTAssertEqual(reply.status, 403)
            XCTAssertEqual(reply.errorKind, "forbidden")
        }
        // also with the token, and for a link that is followed or an address typed in
        try await assertEqual(try await send("GET", "/v1", port: port, headers: image).status, 403)
        try await assertEqual(try await send("GET", "/v1", port: port, token: nil,
                                             headers: ["Sec-Fetch-Site": "none", "Sec-Fetch-Mode": "navigate"]).status, 403)
        XCTAssertTrue(toolbox.calls.isEmpty)
        // none of them counted as a failed login
        try await assertEqual(try await send("GET", "/v1", port: port, token: "guess").status, 401)
    }

    @MainActor
    func testTheFetchMetadataOfNodeIsNoBrowser() async throws {
        let (_, _, port) = try await startServer()
        // Node's fetch, which MCP clients use, sends Sec-Fetch-Mode: cors by itself
        try await assertEqual(try await send("POST", "/mcp", port: port,
                                             headers: ["Sec-Fetch-Mode": "cors", "Content-Type": "application/json"],
                                             body: Data(#"{"jsonrpc":"2.0","id":1,"method":"ping"}"#.utf8)).status, 200)
        try await assertEqual(try await send("GET", "/v1", port: port,
                                             headers: ["Sec-Fetch-Site": "none", "Sec-Fetch-Mode": "cors"]).status, 200)
    }

    @MainActor
    func testAnAllowedOriginPasses() async throws {
        let (_, _, port) = try await startServer(allowedOrigins: ["http://localhost:5173"])
        try await assertEqual(try await send("GET", "/v1", port: port, headers: ["Origin": "http://localhost:5173"]).status, 200)
        try await assertEqual(try await send("GET", "/v1", port: port, headers: ["Origin": "http://localhost:5174"]).status, 403)
    }

    // MARK: Paths

    @MainActor
    func testAnUnknownPathIs404() async throws {
        let (_, toolbox, port) = try await startServer()
        for path in ["/", "/v2", "/v1/nothing", "/v1/devices/a/b/c/d", "/mcp/x"] {
            let reply = try await send("GET", path, port: port)
            XCTAssertEqual(reply.status, 404, path)
            XCTAssertEqual(reply.errorKind, "notFound", path)
        }
        XCTAssertTrue(toolbox.calls.isEmpty)
    }

    @MainActor
    func testAWrongMethodIs405WithTheAllowedOnes() async throws {
        let (_, toolbox, port) = try await startServer()
        let tap = try await send("GET", "/v1/devices/x/tap", port: port)
        XCTAssertEqual(tap.status, 405)
        XCTAssertEqual(tap.headers["allow"], "POST")
        XCTAssertEqual(tap.errorKind, "methodNotAllowed")
        let list = try await send("DELETE", "/v1/devices", port: port)
        XCTAssertEqual(list.status, 405)
        XCTAssertEqual(list.headers["allow"], "GET")
        try await assertEqual(try await send("POST", "/v1", port: port).headers["allow"], "GET")
        XCTAssertTrue(toolbox.calls.isEmpty)
    }

    // MARK: Connections

    @MainActor
    func testTwoRequestsShareOneConnection() async throws {
        let (_, toolbox, port) = try await startServer()
        let connection = RawHTTPConnection(port: port)
        try await connection.open()
        let request = "GET /v1/devices HTTP/1.1\r\nHost: x\r\nAuthorization: Bearer \(Self.token)\r\n\r\n"
        try await connection.send(request)
        let first = try await connection.readResponse()
        XCTAssertEqual(first.status, 200)
        XCTAssertNil(first.headers["connection"])
        XCTAssertEqual(first.headers["keep-alive"], "timeout=60")
        try await connection.send(request)
        try await assertEqual(try await connection.readResponse().status, 200)
        // and two sent at once are answered in their order
        try await connection.send(request + "GET /v1/nothing HTTP/1.1\r\nHost: x\r\nAuthorization: Bearer \(Self.token)\r\n\r\n")
        try await assertEqual(try await connection.readResponse().status, 200)
        try await assertEqual(try await connection.readResponse().status, 404)
        XCTAssertFalse(connection.closedByServer)
        XCTAssertEqual(toolbox.calls.count, 3)
    }

    @MainActor
    func testConnectionCloseIsHonoured() async throws {
        let (_, _, port) = try await startServer()
        let connection = RawHTTPConnection(port: port)
        try await connection.open()
        try await connection.send("GET /v1 HTTP/1.1\r\nHost: x\r\nAuthorization: Bearer \(Self.token)\r\nConnection: close\r\n\r\n")
        let reply = try await connection.readResponse()
        XCTAssertEqual(reply.status, 200)
        XCTAssertEqual(reply.headers["connection"], "close")
        try await connection.waitUntilClosed()
    }

    @MainActor
    func testAnHTTP10ClientGetsItsAnswerAndTheConnectionCloses() async throws {
        let (_, _, port) = try await startServer()
        let connection = RawHTTPConnection(port: port)
        try await connection.open()
        try await connection.send("GET /v1 HTTP/1.0\r\nAuthorization: Bearer \(Self.token)\r\n\r\n")
        try await assertEqual(try await connection.readResponse().status, 200)
        try await connection.waitUntilClosed()
    }

    @MainActor
    func testAMalformedRequestIs400AndClosesTheConnection() async throws {
        let (_, _, port) = try await startServer()
        let connection = RawHTTPConnection(port: port)
        try await connection.open()
        try await connection.send("NOT HTTP AT ALL\r\n\r\n")
        let reply = try await connection.readResponse()
        XCTAssertEqual(reply.status, 400)
        XCTAssertEqual(reply.errorKind, "badRequest")
        XCTAssertEqual(reply.headers["connection"], "close")
        try await connection.waitUntilClosed()
    }

    @MainActor
    func testABodyOverTheLimitIs413() async throws {
        let (_, toolbox, port) = try await startServer()
        let connection = RawHTTPConnection(port: port)
        try await connection.open()
        try await connection.send("POST /v1/devices/x/type HTTP/1.1\r\nHost: x\r\nAuthorization: Bearer \(Self.token)\r\n"
            + "Content-Type: application/json\r\nContent-Length: \(2 * 1024 * 1024)\r\n\r\n")
        // the client goes on sending; the server reads it away and answers all the same
        try await connection.send(Data(count: 256 * 1024))
        let reply = try await connection.readResponse()
        XCTAssertEqual(reply.status, 413)
        XCTAssertEqual(reply.errorKind, "payloadTooLarge")
        try await connection.waitUntilClosed()
        XCTAssertTrue(toolbox.calls.isEmpty)
    }

    @MainActor
    func testAHeadOverTheLimitIs431() async throws {
        let (_, _, port) = try await startServer()
        let connection = RawHTTPConnection(port: port)
        try await connection.open()
        try await connection.send("GET /v1 HTTP/1.1\r\nHost: x\r\nX-Long: \(String(repeating: "a", count: 40 * 1024))\r\n\r\n")
        try await assertEqual(try await connection.readResponse().status, 431)
        try await connection.waitUntilClosed()
    }

    @MainActor
    func testAChunkedBodyIsRead() async throws {
        let (_, toolbox, port) = try await startServer()
        let connection = RawHTTPConnection(port: port)
        try await connection.open()
        // as a tunnel forwards a body whose length it does not know
        func chunk(_ text: String) -> String { String(text.utf8.count, radix: 16) + "\r\n" + text + "\r\n" }
        try await connection.send("POST /mcp HTTP/1.1\r\nHost: x\r\nAuthorization: Bearer \(Self.token)\r\n"
            + "Content-Type: application/json\r\nTransfer-Encoding: chunked\r\n\r\n"
            + chunk(#"{"jsonrpc":"2.0","id":7,""#))
        try await connection.send(chunk(#"method":"ping"}"#) + "0\r\n\r\n")
        let reply = try await connection.readResponse()
        XCTAssertEqual(reply.status, 200)
        XCTAssertEqual(reply.json, ["jsonrpc": "2.0", "id": 7, "result": [:]])
        // and the connection goes on
        try await connection.send("POST /v1/devices/x/type HTTP/1.1\r\nHost: x\r\nAuthorization: Bearer \(Self.token)\r\n"
            + "Content-Type: application/json\r\nTransfer-Encoding: chunked\r\n\r\n" + chunk(#"{"text":"hi"}"#) + "0\r\n\r\n")
        try await assertEqual(try await connection.readResponse().status, 200)
        XCTAssertEqual(toolbox.calls, [.init(name: "type_text", arguments: ["device": "x", "text": "hi"])])
        XCTAssertFalse(connection.closedByServer)
    }

    @MainActor
    func testAChunkedBodyWithAContentLengthIs400() async throws {
        let (_, toolbox, port) = try await startServer()
        let connection = RawHTTPConnection(port: port)
        try await connection.open()
        try await connection.send("POST /mcp HTTP/1.1\r\nHost: x\r\nAuthorization: Bearer \(Self.token)\r\n"
            + "Content-Length: 4\r\nTransfer-Encoding: chunked\r\n\r\n0\r\n\r\n")
        try await assertEqual(try await connection.readResponse().status, 400)
        try await connection.waitUntilClosed()
        XCTAssertTrue(toolbox.calls.isEmpty)
    }

    @MainActor
    func testHEADIsAnsweredWithoutABody() async throws {
        let (_, toolbox, port) = try await startServer()
        let connection = RawHTTPConnection(port: port)
        try await connection.open()
        try await connection.send("HEAD /v1/devices HTTP/1.1\r\nHost: x\r\nAuthorization: Bearer \(Self.token)\r\n\r\n")
        let head = try await connection.readResponse(bodyless: true)
        XCTAssertEqual(head.status, 405)
        XCTAssertGreaterThan(Int(head.headers["content-length"] ?? "") ?? 0, 0)
        // nothing follows the head: the next answer on the connection is read as itself
        try await connection.send("GET /v1/devices HTTP/1.1\r\nHost: x\r\nAuthorization: Bearer \(Self.token)\r\n\r\n")
        let next = try await connection.readResponse()
        XCTAssertEqual(next.status, 200)
        XCTAssertNotNil(next.json)
        XCTAssertEqual(connection.unreadByteCount, 0)
        XCTAssertEqual(toolbox.calls.map(\.name), ["list_devices"])

        // nor does a refusal carry one
        let refused = RawHTTPConnection(port: port)
        try await refused.open()
        try await refused.send("HEAD /v1 HTTP/1.1\r\nHost: x\r\nConnection: close\r\n\r\n")
        try await assertEqual(try await refused.readResponse(bodyless: true).status, 401)
        try await refused.waitUntilClosed()
        XCTAssertEqual(refused.unreadByteCount, 0)
    }

    @MainActor
    func testExpectContinueGetsAnInterimAnswer() async throws {
        let (_, toolbox, port) = try await startServer()
        let connection = RawHTTPConnection(port: port)
        try await connection.open()
        let body = "{\"text\":\"hi\"}"
        try await connection.send("POST /v1/devices/x/type HTTP/1.1\r\nHost: x\r\nAuthorization: Bearer \(Self.token)\r\n"
            + "Content-Type: application/json\r\nExpect: 100-continue\r\nContent-Length: \(body.utf8.count)\r\n\r\n")
        try await assertEqual(try await connection.readResponse().status, 100)
        try await connection.send(body)
        try await assertEqual(try await connection.readResponse().status, 200)
        XCTAssertEqual(toolbox.calls, [.init(name: "type_text", arguments: ["device": "x", "text": "hi"])])
    }

    @MainActor
    func testAnIdleConnectionIsClosed() async throws {
        var limits = RemoteHTTPServer.Limits()
        limits.idleTimeout = 0.3
        let (_, _, port) = try await startServer(limits: limits)
        let connection = RawHTTPConnection(port: port)
        try await connection.open()
        try await connection.send("GET /v1 HTTP/1.1\r\nHost: x\r\nAuthorization: Bearer \(Self.token)\r\n\r\n")
        try await assertEqual(try await connection.readResponse().status, 200)
        try await connection.waitUntilClosed(timeout: 3)
    }

    @MainActor
    func testALaterRequestThatDoesNotArriveIs408() async throws {
        var limits = RemoteHTTPServer.Limits()
        limits.requestTimeout = 0.3
        let (_, _, port) = try await startServer(limits: limits)
        let connection = RawHTTPConnection(port: port)
        try await connection.open()
        try await connection.send("GET /v1 HTTP/1.1\r\nHost: x\r\nAuthorization: Bearer \(Self.token)\r\n\r\n")
        try await assertEqual(try await connection.readResponse().status, 200)
        try await connection.send("GET /v1 HTTP/1.1\r\nHost: x\r\n")
        let reply = try await connection.readResponse(timeout: 3)
        XCTAssertEqual(reply.status, 408)
        XCTAssertEqual(reply.errorKind, "requestTimeout")
        try await connection.waitUntilClosed()
    }

    @MainActor
    func testTheFirstRequestMustArriveSoonAfterConnecting() async throws {
        var limits = RemoteHTTPServer.Limits()
        limits.firstRequestTimeout = 0.5
        let (_, _, port) = try await startServer(limits: limits)
        // a connection that sends nothing is closed without an answer
        let silent = RawHTTPConnection(port: port)
        try await silent.open()
        try await silent.waitUntilClosed(timeout: 3)
        XCTAssertEqual(silent.unreadByteCount, 0)
        // one that trickles in its first request gets no more time for it
        let slow = RawHTTPConnection(port: port)
        try await slow.open()
        for line in ["GET /v1 HTTP/1.1\r\n", "Host: x\r\n", "X-A: 1\r\n", "X-B: 2\r\n", "X-C: 3\r\n"] {
            try? await slow.send(line)
            try await Task.sleep(nanoseconds: 150_000_000)
        }
        let reply = try await slow.readResponse(timeout: 3)
        XCTAssertEqual(reply.status, 408)
        try await slow.waitUntilClosed()
    }

    @MainActor
    func testConnectionsOverTheLimitAreDroppedAtOnce() async throws {
        var limits = RemoteHTTPServer.Limits()
        limits.maxConnections = 2
        let (_, _, port) = try await startServer(limits: limits)
        var open: [RawHTTPConnection] = []
        for _ in 0..<2 {
            let connection = RawHTTPConnection(port: port)
            try await connection.open()
            try await connection.send("GET /v1 HTTP/1.1\r\nHost: x\r\nAuthorization: Bearer \(Self.token)\r\n\r\n")
            try await assertEqual(try await connection.readResponse().status, 200)
            open.append(connection)
        }
        // without an answer, which would keep the connection until it is out
        for _ in 0..<20 {
            let extra = RawHTTPConnection(port: port)
            try await extra.open()
            try await extra.waitUntilClosed(timeout: 3)
            XCTAssertEqual(extra.unreadByteCount, 0)
            extra.close()
        }
        // those within the limit go on
        try await open[1].send("GET /v1 HTTP/1.1\r\nHost: x\r\nAuthorization: Bearer \(Self.token)\r\n\r\n")
        try await assertEqual(try await open[1].readResponse().status, 200)

        // once one closes, there is room again
        open[0].close()
        let deadline = Date().addingTimeInterval(5)
        var status = 0
        while status != 200, Date() < deadline {
            let next = RawHTTPConnection(port: port)
            try await next.open()
            try? await next.send("GET /v1 HTTP/1.1\r\nHost: x\r\nAuthorization: Bearer \(Self.token)\r\n\r\n")
            status = (try? await next.readResponse().status) ?? 0
            next.close()
            if status != 200 { try await Task.sleep(nanoseconds: 50_000_000) }
        }
        XCTAssertEqual(status, 200)
    }

    func testOnlyOtherComputersAreLimitedPerAddress() {
        var limits = RemoteHTTPServer.Limits()
        limits.maxConnections = 32
        limits.maxConnectionsPerAddress = 8
        let lan = "192.168.1.20"
        XCTAssertTrue(RemoteHTTPServer.admits(lan, open: Array(repeating: lan, count: 7), limits: limits))
        XCTAssertFalse(RemoteHTTPServer.admits(lan, open: Array(repeating: lan, count: 8), limits: limits))
        XCTAssertTrue(RemoteHTTPServer.admits("192.168.1.21", open: Array(repeating: lan, count: 8), limits: limits))
        // programs on this Mac, and a tunnel, all come from the loopback addresses
        for local in ["127.0.0.1", "::1"] {
            XCTAssertTrue(RemoteHTTPServer.admits(local, open: Array(repeating: local, count: 20), limits: limits))
            XCTAssertFalse(RemoteHTTPServer.admits(local, open: Array(repeating: local, count: 32), limits: limits))
        }
        XCTAssertFalse(RemoteHTTPServer.admits("10.0.0.1", open: Array(repeating: "127.0.0.1", count: 32), limits: limits))
        XCTAssertTrue(RemoteHTTPServer.isLoopback("127.0.0.1"))
        XCTAssertTrue(RemoteHTTPServer.isLoopback("127.3.2.1"))
        XCTAssertTrue(RemoteHTTPServer.isLoopback("::1"))
        XCTAssertFalse(RemoteHTTPServer.isLoopback("192.168.1.20"))
        XCTAssertFalse(RemoteHTTPServer.isLoopback("fe80::1"))
    }

    @MainActor
    func testTheLimitOfOpenFilesIsRaised() async throws {
        _ = try await startServer()
        var original = rlimit()
        XCTAssertEqual(getrlimit(RLIMIT_NOFILE, &original), 0)
        let enough = min(rlim_t(1024), original.rlim_max)
        XCTAssertGreaterThanOrEqual(original.rlim_cur, enough)
        XCTAssertNotNil(RemoteHTTPServer.raisedFileLimit)
        // the test host may start with more than an app opened from the Finder: lowered for a moment
        defer { _ = setrlimit(RLIMIT_NOFILE, &original) }
        var low = original
        low.rlim_cur = min(original.rlim_cur, 512)
        XCTAssertEqual(setrlimit(RLIMIT_NOFILE, &low), 0)
        XCTAssertEqual(RemoteHTTPServer.raiseFileLimit(), enough)
        var raised = rlimit()
        XCTAssertEqual(getrlimit(RLIMIT_NOFILE, &raised), 0)
        XCTAssertEqual(raised.rlim_cur, enough)
        // a higher limit stays as it is
        XCTAssertEqual(RemoteHTTPServer.raiseFileLimit(to: 600), enough)
    }

    // MARK: A call that runs

    @MainActor
    func testClosingTheConnectionCancelsTheCallThatRuns() async throws {
        let (_, toolbox, port) = try await startServer()
        let gate = Gate()
        toolbox.answer { _, _ in
            try await gate.wait()
            return .text("never")
        }
        let connection = RawHTTPConnection(port: port)
        try await connection.open()
        try await connection.send("GET /v1/devices HTTP/1.1\r\nHost: x\r\nAuthorization: Bearer \(Self.token)\r\n\r\n")
        let deadline = Date().addingTimeInterval(5)
        while gate.counts.waiting == 0, Date() < deadline {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertEqual(gate.counts.waiting, 1)
        // the client gives up, as an HTTP client does after its timeout
        connection.close()
        while gate.counts.cancelled == 0, Date() < deadline {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertEqual(gate.counts.cancelled, 1)
    }

    @MainActor
    func testARequestSentWhileAnotherRunsWaitsItsTurn() async throws {
        let (_, toolbox, port) = try await startServer()
        let gate = Gate()
        toolbox.answer { name, _ in
            if name == "list_devices" { try await gate.wait() }
            return .text("\(name) done")
        }
        let connection = RawHTTPConnection(port: port)
        try await connection.open()
        try await connection.send("GET /v1/devices HTTP/1.1\r\nHost: x\r\nAuthorization: Bearer \(Self.token)\r\n\r\n")
        let deadline = Date().addingTimeInterval(5)
        while gate.counts.waiting == 0, Date() < deadline {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        try await connection.send("GET /v1/devices/a/text HTTP/1.1\r\nHost: x\r\nAuthorization: Bearer \(Self.token)\r\n\r\n")
        try await Task.sleep(nanoseconds: 200_000_000)
        XCTAssertEqual(toolbox.calls.map(\.name), ["list_devices"])
        gate.open()
        try await assertEqual(try await connection.readResponse().json, ["text": "list_devices done"])
        try await assertEqual(try await connection.readResponse().json, ["text": "read_text done"])
        XCTAssertEqual(toolbox.calls.map(\.name), ["list_devices", "read_text"])
        XCTAssertFalse(connection.closedByServer)
    }
}
