// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

// The HTTP/1.1 messages of the remote API: what the server reads off a connection and what it
// writes back. Only the part of HTTP the API needs: requests with a Content-Length or a chunked
// body (tunnels such as cloudflared and `tailscale serve` forward a body of unknown length
// chunked), answers with a Content-Length body, keep-alive. No other transfer codings, no
// pipelining in parallel, no upgrades. The intended clients (curl, scripts, URLSession, MCP
// clients) need nothing more, and whatever the server does not read cannot go wrong in it.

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
    /// `includeBody` false is the answer to HEAD: the same head, Content-Length included, but no
    /// body, which the client does not read and would take for the start of the next answer.
    func serialized(keepAlive: Bool, keepAliveTimeout: TimeInterval? = nil, includeBody: Bool = true) -> Data {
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
        if includeBody { data.append(body) }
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
    /// Most bytes of a body, also of a chunked one once decoded
    let maxBodyBytes: Int
    /// Most header lines
    let maxHeaderCount = 100
    /// Most empty lines before a request line. RFC 9112 (2.2) asks a server to ignore at least
    /// one; more is no client's habit, and a stream of them would only keep the server busy.
    let maxEmptyLines = 2
    /// Most bytes of a chunk's size line, extensions included
    let maxChunkLineBytes = 1024
    /// Most bytes of the trailer section after the last chunk (its fields are dropped)
    let maxTrailerBytes = 4096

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
        /// set when the body comes chunked: how far its decoding is
        var chunked: ChunkedBody?
        var expectsContinue: Bool
    }

    /// Where the decoding of a chunked body stands (RFC 9112, 7.1)
    private struct ChunkedBody {
        enum Phase {
            /// the size line of the next chunk
            case size
            /// this many bytes of a chunk's data are still to come
            case data(Int)
            /// the CRLF after a chunk's data
            case dataEnd
            /// the trailer section after the last chunk, up to an empty line
            case trailer
        }

        var phase = Phase.size
        var body = Data()
        /// bytes of the body on the wire so far, its framing included
        var wireBytes = 0
        var trailerBytes = 0
    }

    init(maxHeaderBytes: Int = 32 * 1024, maxBodyBytes: Int = 1024 * 1024) {
        self.maxHeaderBytes = maxHeaderBytes
        self.maxBodyBytes = maxBodyBytes
    }

    /// No bytes are waiting: the connection is between requests
    var isIdle: Bool { buffer.isEmpty && pending == nil }

    /// Bytes received and not yet taken as a request
    var bufferedByteCount: Int { buffer.count }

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
        if head.chunked != nil { return nextChunked() }
        guard buffer.count >= head.contentLength else {
            return needMore(expectsContinue: head.expectsContinue)
        }
        head.request.body = Data(buffer[0..<head.contentLength])
        buffer.removeFirst(head.contentLength)
        pending = nil
        return .request(head.request)
    }

    private mutating func needMore(expectsContinue: Bool) -> Step {
        let sendContinue = expectsContinue && !continueSent
        continueSent = true
        return .needMore(sendContinue: sendContinue)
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

    // MARK: Chunked body

    private enum ChunkOutcome {
        case needMore
        case done
        case failure(Int, String)
    }

    /// Decodes what has arrived of a chunked body and takes it from the buffer; the request once
    /// the last chunk and the trailer section are in
    private mutating func nextChunked() -> Step {
        guard var head = pending, var chunked = head.chunked else { return .needMore(sendContinue: false) }
        var position = 0
        let outcome = decodeChunks(&chunked, position: &position)
        buffer.removeFirst(position)
        chunked.wireBytes += position
        switch outcome {
        case let .failure(status, message):
            return fail(status, message)
        case .needMore:
            head.chunked = chunked
            pending = head
            return needMore(expectsContinue: head.expectsContinue)
        case .done:
            head.request.body = chunked.body
            pending = nil
            return .request(head.request)
        }
    }

    /// Reads chunks from `position` on: hex sizes, a CRLF after every line and after every
    /// chunk's data, extensions ignored, trailer fields dropped, the decoded body no larger than
    /// `maxBodyBytes`. Anything else is refused: two programs that read the same bytes
    /// differently are how a request gets smuggled past one of them. The framing may not take
    /// much more room than the body either, so that a client cannot send endless tiny chunks.
    private func decodeChunks(_ chunked: inout ChunkedBody, position: inout Int) -> ChunkOutcome {
        let wireLimit = 2 * maxBodyBytes + maxHeaderBytes
        while true {
            if chunked.wireBytes + position > wireLimit {
                return .failure(413, "The chunked body takes more than \(wireLimit) bytes with its framing.")
            }
            switch chunked.phase {
            case .size:
                switch line(from: position, limit: maxChunkLineBytes) {
                case .incomplete:
                    return .needMore
                case .tooLong:
                    return .failure(400, "A chunk size line is longer than \(maxChunkLineBytes) bytes.")
                case .malformed:
                    return .failure(400, "A chunk size line contains a stray CR, LF or NUL.")
                case let .complete(end):
                    guard let size = Self.chunkSize(buffer[position..<end]) else {
                        return .failure(400, "A chunk size is not a hexadecimal number.")
                    }
                    position = end + 2
                    if size == 0 {
                        chunked.phase = .trailer
                    } else if size > maxBodyBytes - chunked.body.count {
                        return .failure(413, "The body is larger than \(maxBodyBytes) bytes.")
                    } else {
                        chunked.phase = .data(size)
                    }
                }
            case let .data(remaining):
                let available = min(remaining, buffer.count - position)
                guard available > 0 else { return .needMore }
                chunked.body.append(contentsOf: buffer[position..<(position + available)])
                position += available
                chunked.phase = available == remaining ? .dataEnd : .data(remaining - available)
            case .dataEnd:
                guard buffer.count - position >= 2 else { return .needMore }
                guard buffer[position] == 13, buffer[position + 1] == 10 else {
                    return .failure(400, "The data of a chunk is not followed by CRLF.")
                }
                position += 2
                chunked.phase = .size
            case .trailer:
                switch line(from: position, limit: maxTrailerBytes - chunked.trailerBytes) {
                case .incomplete:
                    return .needMore
                case .tooLong:
                    return .failure(431, "The trailer fields are longer than \(maxTrailerBytes) bytes.")
                case .malformed:
                    return .failure(400, "A trailer line contains a stray CR, LF or NUL.")
                case let .complete(end):
                    if end == position {
                        position += 2
                        return .done
                    }
                    guard Self.isFieldLine(buffer[position..<end]) else {
                        return .failure(400, "A trailer field is not valid.")
                    }
                    chunked.trailerBytes += end + 2 - position
                    position = end + 2
                }
            }
        }
    }

    private enum Line {
        /// the line ends with the CRLF at this index
        case complete(Int)
        case incomplete
        case tooLong
        case malformed
    }

    /// The line that begins at `start`, up to its CRLF. A CR or LF on its own, or a NUL, makes
    /// it malformed; more than `limit` bytes before the CRLF, too long.
    private func line(from start: Int, limit: Int) -> Line {
        var index = start
        while index < buffer.count {
            switch buffer[index] {
            case 13:
                guard index + 1 < buffer.count else { return .incomplete }
                return buffer[index + 1] == 10 ? .complete(index) : .malformed
            case 10, 0:
                return .malformed
            default:
                guard index - start < limit else { return .tooLong }
                index += 1
            }
        }
        return .incomplete
    }

    /// The size from a chunk's size line: hex digits, then nothing or extensions after ";",
    /// which are ignored. No sign, no "0x", no space before the digits, at most 15 digits (a
    /// size beyond any body this server takes, and no overflow).
    private static func chunkSize(_ line: ArraySlice<UInt8>) -> Int? {
        var size = 0
        var index = line.startIndex
        while index < line.endIndex, let digit = hexValue(line[index]) {
            guard index - line.startIndex < 15 else { return nil }
            size = size * 16 + digit
            index += 1
        }
        guard index > line.startIndex else { return nil }
        let rest = line[index...]
        if rest.isEmpty { return size }
        // chunk extensions: optional blanks, ";", then anything but control characters
        guard let semicolon = rest.firstIndex(where: { $0 != 32 && $0 != 9 }), rest[semicolon] == 59,
              rest.allSatisfy(isFieldValueByte) else { return nil }
        return size
    }

    private static func hexValue(_ byte: UInt8) -> Int? {
        switch byte {
        case 48...57: Int(byte - 48)
        case 65...70: Int(byte - 55)
        case 97...102: Int(byte - 87)
        default: nil
        }
    }

    /// A field line of the trailer: a token, a colon, a value without control characters
    private static func isFieldLine(_ bytes: ArraySlice<UInt8>) -> Bool {
        guard let colon = bytes.firstIndex(of: 58), colon > bytes.startIndex else { return false }
        return bytes[..<colon].allSatisfy { isTokenCharacter(Unicode.Scalar($0)) }
            && bytes[(colon + 1)...].allSatisfy(isFieldValueByte)
    }

    /// A tab, a visible character, a space, or a byte of UTF-8 beyond ASCII
    private static func isFieldValueByte(_ byte: UInt8) -> Bool {
        byte == 9 || (byte >= 32 && byte != 127)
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

        // A body comes with Content-Length or chunked, never with both: where two programs on
        // the way go by different ones, the rest of a body reads as a request of its own
        // (RFC 9112, 6.1 and 11.2). Only chunked is taken, once, and only from HTTP/1.1.
        let codings = values("Transfer-Encoding")
            .flatMap { $0.split(separator: ",", omittingEmptySubsequences: false) }
            .map { $0.trimmingCharacters(in: CharacterSet(charactersIn: " \t")).lowercased() }
        let chunked = !codings.isEmpty
        if chunked {
            guard version == "HTTP/1.1" else { return bad("Transfer-Encoding is not valid in HTTP/1.0.") }
            guard !codings.contains(where: \.isEmpty) else { return bad("The Transfer-Encoding header is not valid.") }
            guard codings.allSatisfy({ $0 == "chunked" }) else {
                return bad("Transfer codings other than chunked are not supported: send the body with Content-Length or chunked.", 501)
            }
            guard codings.count == 1 else { return bad("The body is chunked more than once.") }
            guard values("Content-Length").isEmpty else {
                return bad("A request cannot have both Content-Length and Transfer-Encoding.")
            }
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
        let expectsContinue = version == "HTTP/1.1" && (contentLength > 0 || chunked)
            && values("Expect").contains { $0.lowercased() == "100-continue" }

        switch parseTarget(target) {
        case let .failure(failure):
            return .failure(failure)
        case let .success(parsed):
            let request = RemoteHTTPRequest(method: method, path: parsed.path, segments: parsed.segments,
                                            query: parsed.query,
                                            version: version, headers: headers, body: Data(), keepAlive: keepAlive)
            return .success(Head(request: request, contentLength: contentLength,
                                 chunked: chunked ? ChunkedBody() : nil, expectsContinue: expectsContinue))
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
