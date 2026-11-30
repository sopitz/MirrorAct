// SPDX-License-Identifier: GPL-3.0-or-later
import XCTest
@testable import MirrorAct

/// The token, the checks for web pages, the count of failed logins and what the log gets of
/// refusals, without a network
final class RemoteAccessTests: XCTestCase {
    func testTheBearerTokenIsTakenFromTheHeader() {
        XCTAssertEqual(RemoteAccess.bearerToken(in: "Bearer abc"), "abc")
        XCTAssertEqual(RemoteAccess.bearerToken(in: "bearer   abc "), "abc")
        XCTAssertNil(RemoteAccess.bearerToken(in: "Basic YTpi"))
        XCTAssertNil(RemoteAccess.bearerToken(in: "Bearer"))
        XCTAssertNil(RemoteAccess.bearerToken(in: "abc"))
        XCTAssertNil(RemoteAccess.bearerToken(in: nil))
    }

    func testOnlyTheTokenItselfIsAccepted() {
        let access = RemoteAccess(token: "s3cret-token")
        XCTAssertTrue(access.accepts("s3cret-token"))
        XCTAssertFalse(access.accepts("s3cret-toke"))
        XCTAssertFalse(access.accepts("s3cret-token2"))
        XCTAssertFalse(access.accepts("S3CRET-TOKEN"))
        XCTAssertFalse(access.accepts(""))
        XCTAssertFalse(access.accepts(nil))
    }

    func testWithoutATokenNothingIsAccepted() {
        let access = RemoteAccess(token: "")
        XCTAssertFalse(access.accepts(""))
        XCTAssertFalse(access.accepts("anything"))
    }

    func testOnlyAllowedOriginsPass() {
        XCTAssertFalse(RemoteAccess(token: "t").allows(origin: "http://localhost:5173"))
        XCTAssertFalse(RemoteAccess(token: "t").allows(origin: "null"))
        let access = RemoteAccess(token: "t", allowedOrigins: ["http://localhost:5173/"])
        XCTAssertTrue(access.allows(origin: "http://localhost:5173"))
        XCTAssertTrue(access.allows(origin: "HTTP://LOCALHOST:5173"))
        XCTAssertFalse(access.allows(origin: "http://localhost:5174"))
        XCTAssertFalse(access.allows(origin: "https://localhost:5173"))
    }

    func testBrowsersAreToldApartByTheirFetchMetadata() {
        // what pages send without an Origin: an image, a script, a no-cors fetch, a followed link
        XCTAssertTrue(RemoteAccess.isFromBrowser(fetchSite: "cross-site", fetchMode: "no-cors"))
        XCTAssertTrue(RemoteAccess.isFromBrowser(fetchSite: "same-site", fetchMode: "cors"))
        XCTAssertTrue(RemoteAccess.isFromBrowser(fetchSite: "Cross-Site", fetchMode: nil))
        XCTAssertTrue(RemoteAccess.isFromBrowser(fetchSite: nil, fetchMode: "navigate"))
        XCTAssertTrue(RemoteAccess.isFromBrowser(fetchSite: "none", fetchMode: "navigate"))
        // Node's fetch sends Sec-Fetch-Mode: cors by itself; no page can send Sec-Fetch-Site: none
        XCTAssertFalse(RemoteAccess.isFromBrowser(fetchSite: nil, fetchMode: "cors"))
        XCTAssertFalse(RemoteAccess.isFromBrowser(fetchSite: "none", fetchMode: "cors"))
        XCTAssertFalse(RemoteAccess.isFromBrowser(fetchSite: nil, fetchMode: nil))
    }

    func testTenFailuresWithinAMinuteBlockTheClientForAMinute() {
        var throttle = RemoteLoginThrottle()
        for second in 0..<9 {
            XCTAssertFalse(throttle.recordFailure(of: "10.0.0.2", now: Double(second)))
            XCTAssertNil(throttle.wait(for: "10.0.0.2", now: Double(second)))
        }
        XCTAssertTrue(throttle.recordFailure(of: "10.0.0.2", now: 9))
        XCTAssertEqual(throttle.wait(for: "10.0.0.2", now: 9), 60)
        XCTAssertEqual(throttle.wait(for: "10.0.0.2", now: 68.5), 0.5)
        // another client is not affected
        XCTAssertNil(throttle.wait(for: "10.0.0.3", now: 10))
        XCTAssertNil(throttle.wait(for: "10.0.0.2", now: 69))
        // and the count starts over
        XCTAssertFalse(throttle.recordFailure(of: "10.0.0.2", now: 70))
    }

    func testFailuresFurtherApartThanAMinuteDoNotAddUp() {
        var throttle = RemoteLoginThrottle()
        for minute in 0..<20 {
            XCTAssertFalse(throttle.recordFailure(of: "10.0.0.2", now: Double(minute) * 7))
        }
        XCTAssertNil(throttle.wait(for: "10.0.0.2", now: 140))
    }

    func testManyClientsAreForgottenOnceTheyNoLongerCount() {
        var throttle = RemoteLoginThrottle()
        for client in 0..<200 {
            _ = throttle.recordFailure(of: "10.0.\(client / 256).\(client % 256)", now: 0)
        }
        // long after, one more failure clears what no longer counts; nobody is blocked
        XCTAssertFalse(throttle.recordFailure(of: "10.1.0.1", now: 1000))
        XCTAssertNil(throttle.wait(for: "10.0.0.1", now: 1000))
    }

    // MARK: The log

    func testTheLogGetsOneLinePerKindAndMinute() {
        var log = RemoteRefusalLog()
        XCTAssertEqual(log.line(for: "a", now: 0) { "a refused" }, "a refused")
        for second in 1...10 {
            XCTAssertNil(log.line(for: "a", now: Double(second)) { XCTFail("not made"); return "" })
        }
        XCTAssertEqual(log.line(for: "b", now: 5) { "b refused" }, "b refused")
        XCTAssertNil(log.line(for: "a", now: 59.9) { "a refused" })
        XCTAssertEqual(log.line(for: "a", now: 60) { "a refused" }, "a refused (11 more like it since the last such line)")
        XCTAssertNil(log.line(for: "a", now: 61) { "a refused" })
    }

    func testTheLogGetsAtMostTwentyLinesAMinuteInAll() {
        var log = RemoteRefusalLog()
        // an IPv6 host can take a new address for every request
        for client in 0..<30 {
            let line = log.line(for: "2001:db8::\(client)", now: Double(client) / 10) { "refused \(client)" }
            XCTAssertEqual(line, client < 20 ? "refused \(client)" : nil, "\(client)")
        }
        XCTAssertEqual(log.line(for: "2001:db8::99", now: 61) { "refused 99" }, "refused 99 (10 other refusals not logged)")
        XCTAssertEqual(log.line(for: "2001:db8::98", now: 62) { "refused 98" }, "refused 98")
    }

    func testWhatForgottenKindsLeftOutIsStillCounted() {
        var log = RemoteRefusalLog()
        log.maxLines = 1000
        for client in 0..<70 {
            _ = log.line(for: "c\(client)", now: 0) { "" }
            _ = log.line(for: "c\(client)", now: 1) { "" }
        }
        // long after, the next line clears the old kinds and counts what they left out
        XCTAssertEqual(log.line(for: "new", now: 1000) { "new" }, "new")
        XCTAssertEqual(log.line(for: "newer", now: 1001) { "newer" }, "newer (70 other refusals not logged)")
    }

    func testClippedTextIsShortAndPrintable() {
        XCTAssertEqual(RemoteAPI.clipped("/v1/\u{1B}[31mred\u{7F}"), "/v1/?[31mred?")
        XCTAssertEqual(RemoteAPI.clipped(String(repeating: "a", count: 200)), String(repeating: "a", count: 200))
        XCTAssertEqual(RemoteAPI.clipped(String(repeating: "a", count: 30000)), String(repeating: "a", count: 200) + "…")
        XCTAssertEqual(RemoteAPI.clipped("abcdef", limit: 3), "abc…")
    }

    // MARK: The checks of RemoteAPI

    private final class Lines: @unchecked Sendable {
        private let lock = NSLock()
        private var lines: [String] = []
        func add(_ line: String) { lock.withLock { lines.append(line) } }
        var all: [String] { lock.withLock { lines } }
    }

    private func makeAPI(token: String = "s3cret") -> (RemoteAPI, Lines) {
        let lines = Lines()
        let api = RemoteAPI(toolbox: FakeToolbox(), access: RemoteAccess(token: token), version: "1") { lines.add($0) }
        return (api, lines)
    }

    private func request(_ path: String = "/v1", token: String? = nil,
                         headers: [(name: String, value: String)] = []) throws -> RemoteHTTPRequest {
        let target = try RemoteHTTPParser.parseTarget(path).get()
        var headers = headers
        if let token { headers.append(("Authorization", "Bearer \(token)")) }
        return RemoteHTTPRequest(method: "GET", path: target.path, segments: target.segments, query: target.query,
                                 version: "HTTP/1.1", headers: headers, body: Data(), keepAlive: true)
    }

    func testTheRightTokenPassesWhileItsAddressIsBlocked() async throws {
        let (api, _) = makeAPI()
        for _ in 0..<10 {
            try await assertEqual(await api.handle(try request(token: "guess"), client: "127.0.0.1").status, 401)
        }
        try await assertEqual(await api.handle(try request(token: "guess"), client: "127.0.0.1").status, 429)
        try await assertEqual(await api.handle(try request(), client: "127.0.0.1").status, 429)
        try await assertEqual(await api.handle(try request(token: "s3cret"), client: "127.0.0.1").status, 200)
        // and that ended nothing
        try await assertEqual(await api.handle(try request(token: "guess"), client: "127.0.0.1").status, 429)
    }

    func testEveryRefusalClosesTheConnection() async throws {
        let (api, _) = makeAPI()
        let refusals = [
            try request(headers: [("Origin", "http://evil.example")]),
            try request(token: "s3cret", headers: [("Sec-Fetch-Site", "cross-site"), ("Sec-Fetch-Mode", "no-cors")]),
            try request(),
            try request(token: "guess"),
        ]
        for request in refusals {
            let response = await api.handle(request, client: "10.0.0.2")
            XCTAssertTrue([401, 403].contains(response.status), "\(response.status)")
            XCTAssertTrue(response.closesConnection, "\(response.status)")
        }
        for _ in 0..<10 { _ = await api.handle(try request(token: "guess"), client: "10.0.0.2") }
        let blocked = await api.handle(try request(token: "guess"), client: "10.0.0.2")
        XCTAssertEqual(blocked.status, 429)
        XCTAssertTrue(blocked.closesConnection)
        let passed = await api.handle(try request(token: "s3cret"), client: "10.0.0.2")
        XCTAssertEqual(passed.status, 200)
        XCTAssertFalse(passed.closesConnection)
    }

    func testRefusalsDoNotFloodTheLog() async throws {
        let (api, lines) = makeAPI()
        // a page that sends the longest path it can, again and again
        let long = "/" + String(repeating: "a", count: 30000)
        for _ in 0..<1000 {
            _ = await api.handle(try request(long, headers: [("Origin", "http://evil.example/" + String(repeating: "o", count: 2000))]),
                                 client: "127.0.0.1")
        }
        XCTAssertEqual(lines.all.count, 1)
        XCTAssertLessThan(lines.all[0].count, 600, lines.all[0])
        XCTAssertTrue(lines.all[0].hasPrefix("Remote API: refused GET /aaa"), lines.all[0])
        // and a client that keeps trying tokens: the first refusal, the start of the block, the first 429
        for _ in 0..<1000 {
            _ = await api.handle(try request(long, token: "guess"), client: "127.0.0.1")
        }
        XCTAssertEqual(lines.all.count, 4, "\(lines.all)")
        XCTAssertFalse(lines.all.joined().contains("guess"))
        // many addresses do not get a line each
        for client in 0..<500 {
            _ = await api.handle(try request(token: "guess"), client: "2001:db8::\(client)")
        }
        XCTAssertEqual(lines.all.count, 20, "\(lines.all.count)")
    }
}
