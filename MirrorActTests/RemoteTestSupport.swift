// SPDX-License-Identifier: GPL-3.0-or-later
import Network
import XCTest
@testable import MirrorAct

/// A toolbox that records every call and answers as the test says
final class FakeToolbox: RemoteToolbox, @unchecked Sendable {
    struct Call: Equatable {
        var name: String
        var arguments: [String: JSONValue]
    }

    typealias Answer = @Sendable (_ name: String, _ arguments: [String: JSONValue]) async throws -> RemoteToolResult

    private let lock = NSLock()
    private var recorded: [Call] = []
    private var answer: Answer = { name, _ in .text("\(name) done") }

    var calls: [Call] {
        lock.withLock { recorded }
    }

    /// what the next calls answer
    func answer(with answer: @escaping Answer) {
        lock.withLock { self.answer = answer }
    }

    func call(_ name: String, arguments: [String: JSONValue]) async throws -> RemoteToolResult {
        let answer = lock.withLock {
            recorded.append(Call(name: name, arguments: arguments))
            return self.answer
        }
        return try await answer(name, arguments)
    }
}

/// What a test reads from an answer
struct HTTPReply {
    var status: Int
    /// names in lower case
    var headers: [String: String]
    var body: Data

    var json: JSONValue? { try? JSONValue.parse(body) }
    var errorKind: String? { json?["error"]?["kind"]?.stringValue }
    var errorMessage: String? { json?["error"]?["message"]?.stringValue }
}

enum RemoteTestError: Error {
    case timeout(String)
    case closed
    case notListening(RemoteServer.State)
}

extension XCTestCase {
    /// XCTAssertEqual for a value that has to be awaited, which XCTest's own cannot take
    func assertEqual<T: Equatable>(_ value: @autoclosure () async throws -> T, _ expected: @autoclosure () -> T,
                                   _ message: @autoclosure () -> String = "",
                                   file: StaticString = #filePath, line: UInt = #line) async throws {
        let actual = try await value()
        XCTAssertEqual(actual, expected(), message(), file: file, line: line)
    }
}

/// Starts real servers on loopback, port 0, and talks to them with URLSession
class RemoteServerTestCase: XCTestCase {
    static let token = "test-token-0123456789"

    /// Starts a server with a fake toolbox on a free port of 127.0.0.1 and ::1; it is stopped
    /// when the test ends
    @MainActor
    func startServer(token: String = RemoteServerTestCase.token, allowedOrigins: [String] = [],
                     limits: RemoteHTTPServer.Limits = RemoteHTTPServer.Limits(),
                     toolbox: FakeToolbox = FakeToolbox()) async throws -> (RemoteServer, FakeToolbox, UInt16) {
        let server = RemoteServer(toolbox: toolbox, limits: limits)
        addTeardownBlock { @MainActor in
            server.stop()
            await server.waitUntilStopped()
        }
        server.start(.init(port: 0, token: token, allowedOrigins: allowedOrigins))
        let port = try await waitUntilListening(server)
        return (server, toolbox, port)
    }

    @MainActor
    func waitUntilListening(_ server: RemoteServer, timeout: TimeInterval = 5) async throws -> UInt16 {
        let state = try await waitForState(server, timeout: timeout) {
            if case .starting = $0 { return false }
            return true
        }
        guard case let .listening(port) = state else { throw RemoteTestError.notListening(state) }
        return port
    }

    @MainActor
    func waitForState(_ server: RemoteServer, timeout: TimeInterval = 5,
                      until done: (RemoteServer.State) -> Bool) async throws -> RemoteServer.State {
        let deadline = Date().addingTimeInterval(timeout)
        while !done(server.state) {
            guard Date() < deadline else { throw RemoteTestError.timeout("state stayed \(server.state)") }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        return server.state
    }

    /// Waits for an expectation without blocking the main actor, which delivers the activity
    func wait(for expectation: XCTestExpectation, timeout: TimeInterval = 5) async {
        await fulfillment(of: [expectation], timeout: timeout)
    }

    private lazy var session: URLSession = {
        let session = URLSession(configuration: .ephemeral)
        addTeardownBlock { session.invalidateAndCancel() }
        return session
    }()

    /// One request through URLSession. `token` nil sends no Authorization header.
    func send(_ method: String, _ path: String, port: UInt16, host: String = "127.0.0.1",
              token: String? = RemoteServerTestCase.token, headers: [String: String] = [:],
              body: Data? = nil) async throws -> HTTPReply {
        var request = URLRequest(url: URL(string: "http://\(host):\(port)\(path)")!)
        request.httpMethod = method
        request.timeoutInterval = 10
        if let token { request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
        request.httpBody = body
        let (data, response) = try await session.data(for: request)
        let http = try XCTUnwrap(response as? HTTPURLResponse)
        var fields: [String: String] = [:]
        for (name, value) in http.allHeaderFields {
            fields["\(name)".lowercased()] = "\(value)"
        }
        return HTTPReply(status: http.statusCode, headers: fields, body: data)
    }

    /// POST of a JSON value
    func post(_ path: String, port: UInt16, json: JSONValue, token: String? = RemoteServerTestCase.token,
              headers: [String: String] = [:]) async throws -> HTTPReply {
        var headers = headers
        if headers["Content-Type"] == nil { headers["Content-Type"] = "application/json" }
        return try await send("POST", path, port: port, token: token, headers: headers, body: json.data())
    }
}

/// A TCP connection that sends exactly the bytes a test writes: for requests URLSession would
/// not send, and to see what the server does with the connection
final class RawHTTPConnection: @unchecked Sendable {
    private let connection: NWConnection
    private let queue = DispatchQueue(label: "mirroract.tests.raw-http")
    /// read and written by the test's task only, one call after the other
    private var buffer = Data()
    private(set) var closedByServer = false

    init(port: UInt16) {
        connection = NWConnection(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: port)!, using: .tcp)
    }

    deinit {
        connection.cancel()
    }

    func open(timeout: TimeInterval = 5) async throws {
        let once = Once()
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            connection.stateUpdateHandler = { state in
                switch state {
                case .ready: once.run { continuation.resume() }
                case let .failed(error), let .waiting(error): once.run { continuation.resume(throwing: error) }
                default: break
                }
            }
            connection.start(queue: queue)
            queue.asyncAfter(deadline: .now() + timeout) {
                once.run { continuation.resume(throwing: RemoteTestError.timeout("connecting")) }
            }
        }
    }

    func send(_ text: String) async throws {
        try await send(Data(text.utf8))
    }

    func send(_ data: Data) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            connection.send(content: data, completion: .contentProcessed { error in
                if let error {
                    continuation.resume(throwing: error)
                } else {
                    continuation.resume()
                }
            })
        }
    }

    func close() {
        connection.cancel()
    }

    /// The next answer: status line, headers and a Content-Length body. `bodyless`: the answer
    /// to HEAD, whose Content-Length names a body that is not sent.
    func readResponse(timeout: TimeInterval = 5, bodyless: Bool = false) async throws -> HTTPReply {
        while true {
            if let reply = takeResponse(bodyless: bodyless) { return reply }
            if closedByServer { throw RemoteTestError.closed }
            try await receive(timeout: timeout)
        }
    }

    /// Reads until the server closes the connection; throws if it does not within `timeout`
    func waitUntilClosed(timeout: TimeInterval = 5) async throws {
        while !closedByServer {
            try await receive(timeout: timeout)
        }
    }

    private func receive(timeout: TimeInterval) async throws {
        let once = Once()
        let (data, ended): (Data, Bool) = try await withCheckedThrowingContinuation { continuation in
            connection.receive(minimumIncompleteLength: 1, maximumLength: 4 * 1024 * 1024) { data, _, isComplete, error in
                // a reset after the server closed is a close as well
                once.run { continuation.resume(returning: (data ?? Data(), isComplete || error != nil)) }
            }
            queue.asyncAfter(deadline: .now() + timeout) {
                once.run { continuation.resume(throwing: RemoteTestError.timeout("reading")) }
            }
        }
        buffer.append(data)
        if ended { closedByServer = true }
    }

    /// Bytes received and not yet read as an answer
    var unreadByteCount: Int { buffer.count }

    private func takeResponse(bodyless: Bool) -> HTTPReply? {
        guard let end = buffer.range(of: Data("\r\n\r\n".utf8)) else { return nil }
        let head = String(decoding: buffer[buffer.startIndex..<end.lowerBound], as: UTF8.self)
        var lines = head.components(separatedBy: "\r\n")
        let statusLine = lines.removeFirst().split(separator: " ")
        guard statusLine.count >= 2, let status = Int(statusLine[1]) else { return nil }
        var headers: [String: String] = [:]
        for line in lines {
            guard let colon = line.firstIndex(of: ":") else { continue }
            headers[line[..<colon].lowercased()] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        }
        let length = bodyless ? 0 : Int(headers["content-length"] ?? "0") ?? 0
        let bodyStart = end.upperBound
        guard buffer.endIndex - bodyStart >= length else { return nil }
        let body = Data(buffer[bodyStart..<(bodyStart + length)])
        buffer = Data(buffer[(bodyStart + length)...])
        return HTTPReply(status: status, headers: headers, body: body)
    }
}

/// Runs its block once, from whichever thread comes first
final class Once: @unchecked Sendable {
    private let lock = NSLock()
    private var done = false

    func run(_ block: () -> Void) {
        lock.lock()
        let first = !done
        done = true
        lock.unlock()
        if first { block() }
    }
}
