// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

// The HTTP/1.1 messages of the remote API: what the server reads off a connection and what it
// writes back. Only the part of HTTP the API needs: requests with a Content-Length body, answers
// with a Content-Length body, keep-alive. No chunked bodies, no pipelining in parallel, no
// upgrades. The intended clients (curl, scripts, URLSession, MCP clients) need nothing more, and
// whatever the server does not read cannot go wrong in it.

/// A request as the server read it, with the path and the query already decoded
struct RemoteHTTPRequest: Sendable {
    var method: String
    /// The path as sent, still percent-encoded and without the query: for the log, which must
    /// not get the query (a client might put a secret there)
    var path: String
    /// The path's segments, each percent-decoded: "/v1/devices/usb%3A0001/tap" gives
    /// ["v1", "devices", "usb:0001", "tap"]. A device id contains ":" and may arrive encoded, and
    /// an encoded "/" stays inside its segment. A slash at the end is left out.
    var segments: [String]
    /// The query's pairs, decoded ("+" is a space), in their order; the value is nil for a name
    /// without "=" ("?all"), which a boolean argument takes as true
    var query: [(name: String, value: String?)]
    /// "HTTP/1.1" or "HTTP/1.0"
    var version: String
    var headers: [(name: String, value: String)]
    var body: Data
    /// whether the client wants to send another request on this connection
    var keepAlive: Bool

    /// The first header of that name; names are compared without case, as HTTP wants
    func header(_ name: String) -> String? {
        headers.first { $0.name.caseInsensitiveCompare(name) == .orderedSame }?.value
    }

    /// Every header of that name, in their order
    func headerValues(_ name: String) -> [String] {
        headers.filter { $0.name.caseInsensitiveCompare(name) == .orderedSame }.map(\.value)
    }
}

/// An answer. The server adds Content-Length and Connection itself when it writes it.
struct RemoteHTTPResponse: Sendable {
    var status: Int
    var headers: [(name: String, value: String)]
    var body: Data
    /// The server closes the connection after this answer, whatever the client asked: after a
    /// request it could not read, the next one on the connection cannot be found either.
    var closesConnection: Bool

    init(status: Int, headers: [(name: String, value: String)] = [], body: Data = Data(),
         closesConnection: Bool = false) {
        self.status = status
        self.headers = headers
        self.body = body
        self.closesConnection = closesConnection
    }

    /// JSON, keys sorted, so that the same value always gives the same bytes
    static func json(_ value: JSONValue, status: Int = 200,
                     headers: [(name: String, value: String)] = []) -> RemoteHTTPResponse {
        RemoteHTTPResponse(status: status,
                           headers: [("Content-Type", "application/json")] + headers,
                           body: value.data())
    }

    /// `{"error": {"kind": …, "message": …}}`: the form of every failure of the API. `kind` is
    /// a word a program can test, `message` an English sentence for a person or a model.
    static func error(_ status: Int, kind: String, _ message: String,
                      headers: [(name: String, value: String)] = [],
                      closesConnection: Bool = false) -> RemoteHTTPResponse {
        var response = json(["error": ["kind": .string(kind), "message": .string(message)]],
                            status: status, headers: headers)
        response.closesConnection = closesConnection
        return response
    }

    func header(_ name: String) -> String? {
        headers.first { $0.name.caseInsensitiveCompare(name) == .orderedSame }?.value
    }

    /// The bytes on the wire. `keepAliveTimeout` is said in a Keep-Alive header, so that a
    /// client stops sending on a connection shortly before the server closes it for idling
    /// (Node's fetch reads it); otherwise a request could cross the closing on the way.
    func serialized(keepAlive: Bool, keepAliveTimeout: TimeInterval? = nil) -> Data {
        var head = "HTTP/1.1 \(status) \(Self.reason(status))\r\n"
        for (name, value) in headers {
            head += "\(name): \(value)\r\n"
        }
        head += "Content-Length: \(body.count)\r\n"
        // nothing the API answers may be kept by a cache: screenshots, the device list
        if header("Cache-Control") == nil { head += "Cache-Control: no-store\r\n" }
        if keepAlive {
            if let keepAliveTimeout { head += "Keep-Alive: timeout=\(Int(keepAliveTimeout))\r\n" }
        } else {
            head += "Connection: close\r\n"
        }
        head += "\r\n"
        var data = Data(head.utf8)
        data.append(body)
        return data
    }

    /// The interim answer to `Expect: 100-continue`: curl waits for it (a second at most) before
    /// it sends a larger body
    static let continueBytes = Data("HTTP/1.1 100 Continue\r\n\r\n".utf8)

    static func reason(_ status: Int) -> String {
        switch status {
        case 100: "Continue"
        case 200: "OK"
        case 202: "Accepted"
        case 204: "No Content"
        case 400: "Bad Request"
        case 401: "Unauthorized"
        case 403: "Forbidden"
        case 404: "Not Found"
        case 405: "Method Not Allowed"
        case 406: "Not Acceptable"
        case 408: "Request Timeout"
        case 409: "Conflict"
        case 411: "Length Required"
        case 413: "Content Too Large"
        case 415: "Unsupported Media Type"
        case 422: "Unprocessable Content"
        case 429: "Too Many Requests"
        case 431: "Request Header Fields Too Large"
        case 500: "Internal Server Error"
        case 501: "Not Implemented"
        case 503: "Service Unavailable"
        case 504: "Gateway Timeout"
        case 505: "HTTP Version Not Supported"
        default: "Status \(status)"
        }
    }
}

/// Reads requests off the bytes of one connection, as they come in pieces. Strict on purpose:
/// the server may listen on the local network, and a request it cannot read for certain is
/// refused rather than guessed at.
struct RemoteHTTPParser {
    /// A request that cannot be read: the status and a sentence for the answer. The connection
    /// closes after it, since where the next request would begin is not known.
    struct Failure: Error, Equatable {
        var status: Int
        var message: String
    }

    enum Step {
        /// More bytes are needed. `sendContinue`: the client waits for "100 Continue" before it
        /// sends the body (said once per request)
        case needMore(sendContinue: Bool)
        case request(RemoteHTTPRequest)
        case failure(Failure)
    }

    /// Most bytes of the request line and the headers together
    let maxHeaderBytes: Int
    /// Most bytes of a body
    let maxBodyBytes: Int
    /// Most header lines
    let maxHeaderCount = 100
    /// Most empty lines before a request line. RFC 9112 (2.2) asks a server to ignore at least
    /// one; more is no client's habit, and a stream of them would only keep the server busy.
    let maxEmptyLines = 2

    private var buffer: [UInt8] = []
    /// how far the buffer has been searched for the end of the head
    private var scanned = 0
    /// the head of a request whose body has not arrived completely
    private var pending: Head?
    private var continueSent = false
    private var failed: Failure?
    /// empty lines skipped since the last request line
    private var emptyLines = 0

    private struct Head {
        var request: RemoteHTTPRequest
        var contentLength: Int
        var expectsContinue: Bool
    }

    init(maxHeaderBytes: Int = 32 * 1024, maxBodyBytes: Int = 1024 * 1024) {
        self.maxHeaderBytes = maxHeaderBytes
        self.maxBodyBytes = maxBodyBytes
    }

    /// No bytes are waiting: the connection is between requests
    var isIdle: Bool { buffer.isEmpty && pending == nil }

    mutating func append(_ data: Data) {
        buffer.append(contentsOf: data)
    }

    /// The next request, if its bytes are all there. Call again after a request: the client
    /// may have sent the next one already.
    mutating func next() -> Step {
        if let failed { return .failure(failed) }
        if pending == nil {
            if let failure = skipEmptyLines() { return failure }
            guard let end = headEnd() else {
                if buffer.count > maxHeaderBytes {
                    return fail(431, "The request line and headers are longer than \(maxHeaderBytes) bytes.")
                }
                return .needMore(sendContinue: false)
            }
            if end > maxHeaderBytes + 4 {
                return fail(431, "The request line and headers are longer than \(maxHeaderBytes) bytes.")
            }
            let headBytes = buffer[0..<(end - 4)]
            buffer.removeFirst(end)
            scanned = 0
            continueSent = false
            emptyLines = 0
            switch Self.parseHead(headBytes, maxBodyBytes: maxBodyBytes, maxHeaderCount: maxHeaderCount) {
            case let .success(head): pending = head
            case let .failure(failure): return fail(failure.status, failure.message)
            }
        }
        guard var head = pending else { return .needMore(sendContinue: false) }
        guard buffer.count >= head.contentLength else {
            let sendContinue = head.expectsContinue && !continueSent
            continueSent = true
            return .needMore(sendContinue: sendContinue)
        }
        head.request.body = Data(buffer[0..<head.contentLength])
        buffer.removeFirst(head.contentLength)
        pending = nil
        return .request(head.request)
    }

    private mutating func fail(_ status: Int, _ message: String) -> Step {
        let failure = Failure(status: status, message: message)
        failed = failure
        return .failure(failure)
    }

    /// Drops the empty lines a client may send before a request line (RFC 9112, 2.2), all of
    /// them at once; more than `maxEmptyLines` since the last request are refused
    private mutating func skipEmptyLines() -> Step? {
        var count = 0
        while 2 * count + 1 < buffer.count, buffer[2 * count] == 13, buffer[2 * count + 1] == 10 {
            count += 1
            if emptyLines + count > maxEmptyLines {
                return fail(400, "More than \(maxEmptyLines) empty lines came before the request line.")
            }
        }
        guard count > 0 else { return nil }
        emptyLines += count
        buffer.removeFirst(2 * count)
        scanned = 0
        return nil
    }

    /// The index just after the "\r\n\r\n" that ends the head, searching only what was not
    /// searched before (a head that trickles in byte by byte is not searched again and again)
    private mutating func headEnd() -> Int? {
        var index = max(0, scanned - 3)
        let limit = min(buffer.count, maxHeaderBytes + 4)
        while index + 3 < limit {
            if buffer[index] == 13, buffer[index + 1] == 10, buffer[index + 2] == 13, buffer[index + 3] == 10 {
                return index + 4
            }
            index += 1
        }
        scanned = limit
        return nil
    }

    // MARK: Head

    private static func parseHead(_ bytes: ArraySlice<UInt8>, maxBodyBytes: Int,
                                  maxHeaderCount: Int) -> Result<Head, Failure> {
        func bad(_ message: String, _ status: Int = 400) -> Result<Head, Failure> {
            .failure(Failure(status: status, message: message))
        }
        // NUL or a lone CR or LF inside a line could make two programs see two different
        // requests in the same bytes
        let text = String(decoding: bytes, as: UTF8.self)
        let lines = text.components(separatedBy: "\r\n")
        for line in lines where line.contains(where: { $0 == "\r" || $0 == "\n" || $0 == "\0" }) {
            return bad("A line of the request contains a stray CR, LF or NUL.")
        }
        guard let requestLine = lines.first else { return bad("The request line is missing.") }

        let parts = requestLine.split(separator: " ", omittingEmptySubsequences: false)
        guard parts.count == 3 else { return bad("The request line is not \"METHOD target HTTP/1.1\".") }
        let method = String(parts[0])
        let target = String(parts[1])
        let version = String(parts[2])
        guard !method.isEmpty, method.unicodeScalars.allSatisfy(isTokenCharacter) else {
            return bad("The method is not valid.")
        }
        guard version == "HTTP/1.1" || version == "HTTP/1.0" else {
            if version.hasPrefix("HTTP/") { return bad("Only HTTP/1.1 and HTTP/1.0 are supported.", 505) }
            return bad("The request line is not \"METHOD target HTTP/1.1\".")
        }

        var headers: [(name: String, value: String)] = []
        for line in lines.dropFirst() {
            guard headers.count < maxHeaderCount else {
                return bad("The request has more than \(maxHeaderCount) headers.", 431)
            }
            if line.first == " " || line.first == "\t" {
                return bad("Folded header lines are not supported.")
            }
            guard let colon = line.firstIndex(of: ":") else { return bad("A header line has no colon.") }
            let name = String(line[..<colon])
            guard !name.isEmpty, name.unicodeScalars.allSatisfy(isTokenCharacter) else {
                return bad("A header name is not valid.")
            }
            let value = line[line.index(after: colon)...].trimmingCharacters(in: CharacterSet(charactersIn: " \t"))
            headers.append((name, value))
        }
        func values(_ name: String) -> [String] {
            headers.filter { $0.name.caseInsensitiveCompare(name) == .orderedSame }.map(\.value)
        }

        // HTTP/1.1 requires exactly one Host (RFC 9112, 3.2)
        let hosts = values("Host")
        if version == "HTTP/1.1", hosts.count != 1 {
            return bad(hosts.isEmpty ? "The Host header is missing." : "The request has more than one Host header.")
        }

        let codings = values("Transfer-Encoding")
        if !codings.isEmpty {
            if codings.joined(separator: ",").lowercased().contains("chunked") {
                return bad("Chunked request bodies are not supported: send the body with Content-Length.", 411)
            }
            return bad("Transfer codings are not supported: send the body with Content-Length.", 501)
        }

        var contentLength = 0
        let lengths = values("Content-Length").flatMap { $0.split(separator: ",") }
            .map { $0.trimmingCharacters(in: CharacterSet(charactersIn: " \t")) }
        if let first = lengths.first {
            guard lengths.allSatisfy({ $0 == first }), !first.isEmpty, first.count <= 18,
                  first.unicodeScalars.allSatisfy({ ("0"..."9").contains($0) }), let length = Int(first) else {
                return bad("The Content-Length header is not valid.")
            }
            guard length <= maxBodyBytes else {
                return bad("The body is larger than \(maxBodyBytes) bytes.", 413)
            }
            contentLength = length
        }

        let connection = Set(values("Connection").flatMap { $0.lowercased().split(separator: ",") }
            .map { $0.trimmingCharacters(in: .whitespaces) })
        let keepAlive = version == "HTTP/1.1" ? !connection.contains("close") : connection.contains("keep-alive")
        let expectsContinue = version == "HTTP/1.1" && contentLength > 0
            && values("Expect").contains { $0.lowercased() == "100-continue" }

        switch parseTarget(target) {
        case let .failure(failure):
            return .failure(failure)
        case let .success(parsed):
            let request = RemoteHTTPRequest(method: method, path: parsed.path, segments: parsed.segments,
                                            query: parsed.query,
                                            version: version, headers: headers, body: Data(), keepAlive: keepAlive)
            return .success(Head(request: request, contentLength: contentLength, expectsContinue: expectsContinue))
        }
    }

    struct Target {
        var path: String
        var segments: [String]
        var query: [(name: String, value: String?)]
    }

    /// The path, its decoded segments and the decoded query of a request target. Takes the
    /// origin form ("/v1/devices?x=1") and, as servers must, the absolute form
    /// ("http://host/v1/devices"), whose host is not used.
    static func parseTarget(_ target: String) -> Result<Target, Failure> {
        func bad(_ message: String) -> Result<Target, Failure> {
            .failure(Failure(status: 400, message: message))
        }
        var rest = Substring(target)
        if let scheme = ["http://", "https://"].first(where: { target.lowercased().hasPrefix($0) }) {
            rest = rest.dropFirst(scheme.count)
            rest = rest.firstIndex(of: "/").map { rest[$0...] } ?? "/"
        }
        guard rest.first == "/" else { return bad("The request target is not a path.") }
        if let hash = rest.firstIndex(of: "#") { rest = rest[..<hash] }
        let path: Substring
        let queryText: Substring?
        if let mark = rest.firstIndex(of: "?") {
            path = rest[..<mark]
            queryText = rest[rest.index(after: mark)...]
        } else {
            path = rest
            queryText = nil
        }

        var segments: [String] = []
        let raw = path.split(separator: "/", omittingEmptySubsequences: false).dropFirst()
        for (index, segment) in raw.enumerated() {
            if segment.isEmpty, index == raw.count - 1 { break }
            guard let decoded = String(segment).removingPercentEncoding else {
                return bad("The path is not valid percent-encoded UTF-8.")
            }
            segments.append(decoded)
        }

        var query: [(name: String, value: String?)] = []
        for pair in (queryText ?? "").split(separator: "&") {
            let name: Substring
            let value: Substring?
            if let equals = pair.firstIndex(of: "=") {
                name = pair[..<equals]
                value = pair[pair.index(after: equals)...]
            } else {
                name = pair
                value = nil
            }
            guard let decodedName = formDecoded(name), !decodedName.isEmpty else {
                return bad("The query is not valid percent-encoded UTF-8.")
            }
            if let value {
                guard let decodedValue = formDecoded(value) else {
                    return bad("The query is not valid percent-encoded UTF-8.")
                }
                query.append((decodedName, decodedValue))
            } else {
                query.append((decodedName, nil))
            }
        }
        return .success(Target(path: String(path), segments: segments, query: query))
    }

    /// Percent-decoded, with "+" as a space, as HTML forms and most clients encode a query
    static func formDecoded(_ text: Substring) -> String? {
        String(text).replacingOccurrences(of: "+", with: " ").removingPercentEncoding
    }

    /// The characters of a method or a header name (RFC 9110, 5.6.2)
    private static func isTokenCharacter(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar {
        case "a"..."z", "A"..."Z", "0"..."9": true
        case "!", "#", "$", "%", "&", "'", "*", "+", "-", ".", "^", "_", "`", "|", "~": true
        default: false
        }
    }
}
