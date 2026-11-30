// SPDX-License-Identifier: GPL-3.0-or-later
import XCTest
@testable import MirrorAct

/// How the remote API's server reads requests and writes answers, without a network
final class RemoteHTTPParserTests: XCTestCase {
    private func parse(_ text: String, maxHeaderBytes: Int = 32 * 1024, maxBodyBytes: Int = 1024 * 1024)
        -> RemoteHTTPParser.Step {
        var parser = RemoteHTTPParser(maxHeaderBytes: maxHeaderBytes, maxBodyBytes: maxBodyBytes)
        parser.append(Data(text.utf8))
        return parser.next()
    }

    private struct NoRequest: Error {}

    private func request(_ text: String, file: StaticString = #filePath, line: UInt = #line) throws -> RemoteHTTPRequest {
        guard case let .request(request) = parse(text) else {
            XCTFail("no request in \(text.debugDescription): \(parse(text))", file: file, line: line)
            throw NoRequest()
        }
        return request
    }

    private func failureStatus(_ text: String, maxHeaderBytes: Int = 32 * 1024, maxBodyBytes: Int = 1024 * 1024) -> Int? {
        if case let .failure(failure) = parse(text, maxHeaderBytes: maxHeaderBytes, maxBodyBytes: maxBodyBytes) {
            return failure.status
        }
        return nil
    }

    func testReadsTheRequestLineTheHeadersAndTheBody() throws {
        let request = try request("POST /v1/devices/usb%3A0001/tap?x=1&normalized HTTP/1.1\r\n"
            + "Host: localhost\r\nContent-Length: 5\r\nX-Thing:  spaced value \t\r\n\r\nhello")
        XCTAssertEqual(request.method, "POST")
        XCTAssertEqual(request.path, "/v1/devices/usb%3A0001/tap")
        XCTAssertEqual(request.segments, ["v1", "devices", "usb:0001", "tap"])
        XCTAssertEqual(request.query.map(\.name), ["x", "normalized"])
        XCTAssertEqual(request.query.map(\.value), ["1", nil])
        XCTAssertEqual(request.header("content-length"), "5")
        XCTAssertEqual(request.header("X-THING"), "spaced value")
        XCTAssertEqual(request.body, Data("hello".utf8))
        XCTAssertTrue(request.keepAlive)
    }

    func testARequestThatArrivesByteByByteIsReadOnceComplete() {
        let text = "POST /mcp HTTP/1.1\r\nHost: a\r\nContent-Length: 2\r\n\r\n{}"
        var parser = RemoteHTTPParser()
        for (index, byte) in text.utf8.enumerated() {
            parser.append(Data([byte]))
            let step = parser.next()
            if index < text.utf8.count - 1 {
                guard case .needMore = step else { return XCTFail("step \(index): \(step)") }
            } else {
                guard case let .request(request) = step else { return XCTFail("last step: \(step)") }
                XCTAssertEqual(request.body, Data("{}".utf8))
            }
        }
        XCTAssertTrue(parser.isIdle)
    }

    func testRequestsSentTogetherAreReadInTheirOrder() {
        var parser = RemoteHTTPParser()
        parser.append(Data("GET /a HTTP/1.1\r\nHost: x\r\n\r\nPOST /b HTTP/1.1\r\nHost: x\r\nContent-Length: 1\r\n\r\nzGET /c".utf8))
        guard case let .request(first) = parser.next(), case let .request(second) = parser.next() else {
            return XCTFail("two requests expected")
        }
        XCTAssertEqual(first.path, "/a")
        XCTAssertEqual(second.path, "/b")
        XCTAssertEqual(second.body, Data("z".utf8))
        guard case .needMore = parser.next() else { return XCTFail("the third is incomplete") }
        XCTAssertFalse(parser.isIdle)
    }

    func testKeepAliveFollowsTheVersionAndTheConnectionHeader() throws {
        XCTAssertTrue(try request("GET / HTTP/1.1\r\nHost: x\r\n\r\n").keepAlive)
        XCTAssertFalse(try request("GET / HTTP/1.1\r\nHost: x\r\nConnection: Close\r\n\r\n").keepAlive)
        XCTAssertFalse(try request("GET / HTTP/1.0\r\n\r\n").keepAlive)
        XCTAssertTrue(try request("GET / HTTP/1.0\r\nConnection: keep-alive\r\n\r\n").keepAlive)
    }

    func testPathAndQueryArePercentDecoded() throws {
        let request = try request("GET /v1/devices/a%2Fb/text/?text=Hello+World%21&empty=&x=%C3%A4 HTTP/1.1\r\nHost: x\r\n\r\n")
        // an encoded slash stays inside its segment; the slash at the end is left out
        XCTAssertEqual(request.segments, ["v1", "devices", "a/b", "text"])
        XCTAssertEqual(request.query.map(\.name), ["text", "empty", "x"])
        XCTAssertEqual(request.query.map(\.value), ["Hello World!", "", "ä"])
        XCTAssertEqual(try self.request("GET /v1/ HTTP/1.1\r\nHost: x\r\n\r\n").segments, ["v1"])
        XCTAssertEqual(try self.request("GET / HTTP/1.1\r\nHost: x\r\n\r\n").segments, [])
    }

    func testAnAbsoluteTargetIsReadAsItsPath() throws {
        let request = try request("GET http://127.0.0.1:8765/v1/devices?x=1 HTTP/1.1\r\nHost: x\r\n\r\n")
        XCTAssertEqual(request.segments, ["v1", "devices"])
        XCTAssertEqual(request.query.first?.value, "1")
    }

    func testEmptyLinesBeforeARequestAreSkipped() throws {
        XCTAssertEqual(try request("\r\n\r\nGET /a HTTP/1.1\r\nHost: x\r\n\r\n").path, "/a")
        // two before every request, not two in all
        var parser = RemoteHTTPParser()
        parser.append(Data("\r\nGET /a HTTP/1.1\r\nHost: x\r\n\r\n\r\n\r\nGET /b HTTP/1.1\r\nHost: x\r\n\r\n".utf8))
        guard case let .request(first) = parser.next(), case let .request(second) = parser.next() else {
            return XCTFail("two requests expected")
        }
        XCTAssertEqual([first.path, second.path], ["/a", "/b"])
    }

    func testMoreThanTwoEmptyLinesAre400() {
        XCTAssertEqual(failureStatus("\r\n\r\n\r\nGET /a HTTP/1.1\r\nHost: x\r\n\r\n"), 400)
        // also when they come one at a time
        var parser = RemoteHTTPParser()
        for _ in 0..<2 {
            parser.append(Data("\r\n".utf8))
            guard case .needMore = parser.next() else { return XCTFail("two empty lines are taken") }
        }
        parser.append(Data("\r\n".utf8))
        guard case let .failure(failure) = parser.next() else { return XCTFail("the third is refused") }
        XCTAssertEqual(failure.status, 400)
    }

    func testAStreamOfEmptyLinesIsRefusedAtOnce() {
        var parser = RemoteHTTPParser()
        parser.append(Data(String(repeating: "\r\n", count: 512 * 1024).utf8))
        let started = Date()
        guard case let .failure(failure) = parser.next() else { return XCTFail("refused") }
        XCTAssertEqual(failure.status, 400)
        XCTAssertLessThan(Date().timeIntervalSince(started), 0.5)
    }

    func testMalformedRequestsAreRefusedWith400() {
        let malformed = [
            "GET /\r\n\r\n",
            "GET  / HTTP/1.1\r\nHost: x\r\n\r\n",
            "G(T / HTTP/1.1\r\nHost: x\r\n\r\n",
            "GET / FTP/1.1\r\nHost: x\r\n\r\n",
            "GET / HTTP/1.1\r\n\r\n",
            "GET / HTTP/1.1\r\nHost: x\r\nHost: y\r\n\r\n",
            "GET / HTTP/1.1\r\nHost: x\r\nNoColon\r\n\r\n",
            "GET / HTTP/1.1\r\nHost: x\r\nBad Name: 1\r\n\r\n",
            "GET / HTTP/1.1\r\nHost : x\r\n\r\n",
            "GET / HTTP/1.1\r\nHost: x\r\nX-A: 1\r\n continued\r\n\r\n",
            "GET / HTTP/1.1\r\nHost: x\r\nX-A: 1\nX-B: 2\r\n\r\n",
            "GET / HTTP/1.1\r\nHost: x\r\nX-A: a\0b\r\n\r\n",
            "GET /%zz HTTP/1.1\r\nHost: x\r\n\r\n",
            "GET /a?b=%FF HTTP/1.1\r\nHost: x\r\n\r\n",
            "GET nopath HTTP/1.1\r\nHost: x\r\n\r\n",
            "POST / HTTP/1.1\r\nHost: x\r\nContent-Length: abc\r\n\r\n",
            "POST / HTTP/1.1\r\nHost: x\r\nContent-Length: -1\r\n\r\n",
            "POST / HTTP/1.1\r\nHost: x\r\nContent-Length: 1\r\nContent-Length: 2\r\n\r\nab",
        ]
        for text in malformed {
            XCTAssertEqual(failureStatus(text), 400, text.debugDescription)
        }
        // the same length twice is one length
        XCTAssertNil(failureStatus("POST / HTTP/1.1\r\nHost: x\r\nContent-Length: 1\r\nContent-Length: 1\r\n\r\na"))
    }

    // MARK: Chunked bodies

    private let chunkedHead = "POST /mcp HTTP/1.1\r\nHost: x\r\nTransfer-Encoding: chunked\r\n\r\n"

    func testAChunkedBodyIsDecoded() throws {
        var parser = RemoteHTTPParser()
        // sizes in either case, an extension ignored, a trailer field dropped, then the next request
        parser.append(Data((chunkedHead + "5\r\nhello\r\nA;name=\"value\"\r\n, world!!!\r\n0\r\nX-Checksum: 1\r\n\r\n"
            + "GET /next HTTP/1.1\r\nHost: x\r\n\r\n").utf8))
        guard case let .request(request) = parser.next(), case let .request(next) = parser.next() else {
            return XCTFail("two requests expected")
        }
        XCTAssertEqual(String(decoding: request.body, as: UTF8.self), "hello, world!!!")
        XCTAssertEqual(next.path, "/next")
        XCTAssertTrue(parser.isIdle)
        XCTAssertEqual(try self.request(chunkedHead + "0\r\n\r\n").body, Data())
        XCTAssertEqual(try self.request(chunkedHead.replacingOccurrences(of: "chunked", with: "Chunked") + "1\r\na\r\n0\r\n\r\n").body,
                       Data("a".utf8))
    }

    func testAChunkedBodyThatArrivesByteByByteIsReadOnceComplete() {
        let text = chunkedHead + "3;x=1\r\nabc\r\n10\r\n0123456789abcdef\r\n0\r\nA: b\r\n\r\n"
        var parser = RemoteHTTPParser()
        for (index, byte) in text.utf8.enumerated() {
            parser.append(Data([byte]))
            let step = parser.next()
            if index < text.utf8.count - 1 {
                guard case .needMore = step else { return XCTFail("step \(index): \(step)") }
            } else {
                guard case let .request(request) = step else { return XCTFail("last step: \(step)") }
                XCTAssertEqual(request.body, Data("abc0123456789abcdef".utf8))
            }
        }
        XCTAssertTrue(parser.isIdle)
    }

    func testExpectContinueIsSignalledForAChunkedBody() {
        var parser = RemoteHTTPParser()
        parser.append(Data((chunkedHead.replacingOccurrences(of: "\r\n\r\n", with: "\r\nExpect: 100-continue\r\n\r\n")).utf8))
        guard case .needMore(sendContinue: true) = parser.next() else { return XCTFail("100 Continue expected") }
        parser.append(Data("2\r\n{}\r\n".utf8))
        guard case .needMore(sendContinue: false) = parser.next() else { return XCTFail("only once") }
        parser.append(Data("0\r\n\r\n".utf8))
        guard case .request = parser.next() else { return XCTFail("request expected") }
    }

    func testTransferCodingsOtherThanChunkedOnceAreRefused() {
        let heads = [
            "Transfer-Encoding: gzip": 501,
            "Transfer-Encoding: gzip, chunked": 501,
            "Transfer-Encoding: chunked, identity": 501,
            "Transfer-Encoding: chunked;q=1": 501,
            "Transfer-Encoding: chunked, chunked": 400,
            "Transfer-Encoding: chunked\r\nTransfer-Encoding: chunked": 400,
            "Transfer-Encoding: chunked,": 400,
            "Transfer-Encoding: ": 400,
            // both ways of giving a body's length: smuggling
            "Transfer-Encoding: chunked\r\nContent-Length: 5": 400,
            "Content-Length: 5\r\nTransfer-Encoding: chunked": 400,
        ]
        for (headers, status) in heads {
            XCTAssertEqual(failureStatus("POST / HTTP/1.1\r\nHost: x\r\n\(headers)\r\n\r\n0\r\n\r\n"), status, headers)
        }
        XCTAssertEqual(failureStatus("POST / HTTP/1.0\r\nTransfer-Encoding: chunked\r\n\r\n0\r\n\r\n"), 400)
    }

    func testMalformedChunksAreRefused() {
        let bodies = [
            "0x5\r\nhello\r\n0\r\n\r\n",
            " 5\r\nhello\r\n0\r\n\r\n",
            "+5\r\nhello\r\n0\r\n\r\n",
            "-5\r\nhello\r\n0\r\n\r\n",
            "5 \r\nhello\r\n0\r\n\r\n",
            "5 x\r\nhello\r\n0\r\n\r\n",
            "g\r\nhello\r\n0\r\n\r\n",
            "\r\nhello\r\n0\r\n\r\n",
            "0000000000000005\r\nhello\r\n0\r\n\r\n",
            "5\nhello\r\n0\r\n\r\n",
            "5\rhello\r\n0\r\n\r\n",
            "5;a\u{1}b\r\nhello\r\n0\r\n\r\n",
            "5\r\nhelloXY0\r\n\r\n",
            "5\r\nhello\n0\r\n\r\n",
            "3\r\nhello\r\n0\r\n\r\n",
            "5\r\nhello\r\n0\r\nNoColon\r\n\r\n",
            "5\r\nhello\r\n0\r\n folded: x\r\n\r\n",
            "5\r\nhello\r\n0\r\nBad Name: x\r\n\r\n",
            "5\r\nhello\r\n0\r\nA: b\nC: d\r\n\r\n",
        ]
        for body in bodies {
            XCTAssertEqual(failureStatus(chunkedHead + body), 400, body.debugDescription)
        }
    }

    func testAChunkedBodyOverTheLimitIs413() {
        XCTAssertEqual(failureStatus(chunkedHead + "B\r\n", maxBodyBytes: 10), 413)
        XCTAssertEqual(failureStatus(chunkedHead + "6\r\nabcdef\r\n5\r\n", maxBodyBytes: 10), 413)
        XCTAssertNil(failureStatus(chunkedHead + "6\r\nabcdef\r\n4\r\nabcd\r\n0\r\n\r\n", maxBodyBytes: 10))
        // nor may the framing take much more room than the body: endless tiny chunks with long extensions
        let padded = (0..<10).map { _ in "1;\(String(repeating: "x", count: 500))\r\na\r\n" }.joined()
        XCTAssertEqual(failureStatus(chunkedHead + padded, maxHeaderBytes: 1000, maxBodyBytes: 100), 413)
        // long size lines and trailers
        XCTAssertEqual(failureStatus(chunkedHead + "1;\(String(repeating: "x", count: 2000))\r\n"), 400)
        XCTAssertEqual(failureStatus(chunkedHead + "0\r\nX-A: \(String(repeating: "x", count: 5000))\r\n\r\n"), 431)
    }

    func testOtherHTTPVersionsAre505() {
        XCTAssertEqual(failureStatus("GET / HTTP/2.0\r\nHost: x\r\n\r\n"), 505)
    }

    func testAHeadOverTheLimitIs431() {
        let long = "GET / HTTP/1.1\r\nHost: x\r\nX-Long: \(String(repeating: "a", count: 2000))\r\n\r\n"
        XCTAssertEqual(failureStatus(long, maxHeaderBytes: 1000), 431)
        // also before its end has arrived
        XCTAssertEqual(failureStatus(String(long.prefix(1500)), maxHeaderBytes: 1000), 431)
        let many = "GET / HTTP/1.1\r\nHost: x\r\n" + (0..<120).map { "X-\($0): 1\r\n" }.joined() + "\r\n"
        XCTAssertEqual(failureStatus(many), 431)
        XCTAssertNil(failureStatus(long, maxHeaderBytes: 4000))
    }

    func testABodyOverTheLimitIs413BeforeItArrives() {
        XCTAssertEqual(failureStatus("POST / HTTP/1.1\r\nHost: x\r\nContent-Length: 1001\r\n\r\n", maxBodyBytes: 1000), 413)
        guard case .needMore = parse("POST / HTTP/1.1\r\nHost: x\r\nContent-Length: 1000\r\n\r\n", maxBodyBytes: 1000) else {
            return XCTFail("a body at the limit is read")
        }
    }

    func testExpectContinueIsSignalledOnce() {
        var parser = RemoteHTTPParser()
        parser.append(Data("POST / HTTP/1.1\r\nHost: x\r\nExpect: 100-continue\r\nContent-Length: 4\r\n\r\n".utf8))
        guard case .needMore(sendContinue: true) = parser.next() else { return XCTFail("100 Continue expected") }
        parser.append(Data("ab".utf8))
        guard case .needMore(sendContinue: false) = parser.next() else { return XCTFail("only once") }
        parser.append(Data("cd".utf8))
        guard case .request = parser.next() else { return XCTFail("request expected") }
    }

    func testAFailureStaysAFailure() {
        var parser = RemoteHTTPParser()
        parser.append(Data("BROKEN\r\n\r\n".utf8))
        guard case .failure = parser.next() else { return XCTFail("failure expected") }
        parser.append(Data("GET / HTTP/1.1\r\nHost: x\r\n\r\n".utf8))
        guard case .failure = parser.next() else { return XCTFail("the connection cannot recover") }
    }

    func testAnswersCarryTheirLengthAndConnection() {
        let response = RemoteHTTPResponse.json(["a": 1], status: 404)
        let keepAlive = String(decoding: response.serialized(keepAlive: true, keepAliveTimeout: 60), as: UTF8.self)
        XCTAssertTrue(keepAlive.hasPrefix("HTTP/1.1 404 Not Found\r\n"), keepAlive)
        XCTAssertTrue(keepAlive.contains("\r\nContent-Type: application/json\r\n"))
        XCTAssertTrue(keepAlive.contains("\r\nContent-Length: 7\r\n"))
        XCTAssertTrue(keepAlive.contains("\r\nCache-Control: no-store\r\n"))
        XCTAssertTrue(keepAlive.contains("\r\nKeep-Alive: timeout=60\r\n"))
        XCTAssertFalse(keepAlive.contains("Connection: close"))
        XCTAssertTrue(keepAlive.hasSuffix("\r\n\r\n{\"a\":1}"))
        let closing = String(decoding: response.serialized(keepAlive: false), as: UTF8.self)
        XCTAssertTrue(closing.contains("\r\nConnection: close\r\n"))
        XCTAssertFalse(closing.contains("Keep-Alive"))
    }

    func testTheAnswerToHEADHasNoBody() {
        let response = RemoteHTTPResponse.json(["a": 1], status: 405)
        let head = String(decoding: response.serialized(keepAlive: true, includeBody: false), as: UTF8.self)
        XCTAssertTrue(head.hasPrefix("HTTP/1.1 405 Method Not Allowed\r\n"), head)
        // the length of the body that a GET would have got
        XCTAssertTrue(head.contains("\r\nContent-Length: 7\r\n"))
        XCTAssertTrue(head.hasSuffix("\r\n\r\n"), head)
    }

    func testErrorsHaveOneForm() throws {
        let response = RemoteHTTPResponse.error(409, kind: "notReady", "Wait.")
        XCTAssertEqual(response.status, 409)
        XCTAssertEqual(try JSONValue.parse(response.body), ["error": ["kind": "notReady", "message": "Wait."]])
    }
}
