// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

/// Answers the requests of the remote API: checks who asks (`RemoteAccess`, the failed-login
/// count), sends /v1 to `RemoteREST` and /mcp to `RemoteMCP`, runs the tools through the
/// toolbox and reports every call. Called from the server's queue and from several requests at
/// once; what it keeps is behind a lock.
///
/// The order of the checks: a request from a web page or a browser (`Origin`, Fetch Metadata) is
/// refused first and never counts as a failed login, since a page the user merely opened cannot
/// help sending it; then the token, and a request with the right token always passes; a request
/// without it is refused, with 429 once its address sent too many of them (`RemoteLoginThrottle`).
/// Only then does the path matter, so that without the token nobody learns which routes exist.
final class RemoteAPI: @unchecked Sendable {
    let version: String
    private let toolbox: RemoteToolbox
    private let log: @Sendable (String) -> Void
    private let lock = NSLock()
    private var currentAccess: RemoteAccess
    private var throttle = RemoteLoginThrottle()
    private var refusalLog = RemoteRefusalLog()
    private var reporter: (@Sendable (RemoteActivity) -> Void)?

    /// `log` gets the lines about refused requests (the tests read them)
    init(toolbox: RemoteToolbox, access: RemoteAccess, version: String,
         log: @escaping @Sendable (String) -> Void = { Log.info($0) }) {
        self.toolbox = toolbox
        currentAccess = access
        self.version = version
        self.log = log
    }

    /// Takes effect with the next request; connections that are open stay open
    var access: RemoteAccess {
        get { locked { currentAccess } }
        set { locked { currentAccess = newValue } }
    }

    /// Gets every tool call, on the queue of the call
    var report: (@Sendable (RemoteActivity) -> Void)? {
        get { locked { reporter } }
        set { locked { reporter = newValue } }
    }

    private func locked<T>(_ body: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body()
    }

    func handle(_ request: RemoteHTTPRequest, client: String) async -> RemoteHTTPResponse {
        if let refusal = refusal(of: request, client: client) { return refusal }
        switch request.segments.first {
        case "v1":
            return await RemoteREST.respond(to: request, version: version) { [self] tool, arguments in
                try await run(tool, arguments: arguments, client: client, via: "rest")
            }
        case "mcp" where request.segments.count == 1:
            return await RemoteMCP.respond(to: request, version: version) { [self] tool, arguments in
                try await run(tool, arguments: arguments, client: client, via: "mcp")
            }
        default:
            return .error(404, kind: "notFound",
                          "Nothing at \(request.path). The REST API is under /v1 (GET /v1 lists its routes), MCP at /mcp.")
        }
    }

    /// The answer to a request that may not go on, nil for one that may. Never logs the token
    /// or the Authorization header, only that it was missing or wrong. Every refusal closes the
    /// connection, so that a client without the token holds none for long, and the lines about
    /// refusals are limited (`RemoteRefusalLog`): anyone who reaches the port can cause them.
    private func refusal(of request: RemoteHTTPRequest, client: String) -> RemoteHTTPResponse? {
        let now = ProcessInfo.processInfo.systemUptime
        let access = access
        let what = "\(Self.clipped(request.method, limit: 20)) \(Self.clipped(request.path))"
        if let origin = request.header("Origin") {
            if !access.allows(origin: origin) {
                note("webPage", client: client, now: now) {
                    "Remote API: refused \(what) from \(client), sent by a web page (Origin \(Self.clipped(origin)))"
                }
                return .error(403, kind: "forbidden",
                              "Requests from web pages are refused (Origin \(Self.clipped(origin))). Call the API from a program, a script or an MCP client, which send no Origin header.",
                              closesConnection: true)
            }
        } else if RemoteAccess.isFromBrowser(fetchSite: request.header("Sec-Fetch-Site"),
                                             fetchMode: request.header("Sec-Fetch-Mode")) {
            note("browser", client: client, now: now) {
                "Remote API: refused \(what) from \(client), sent by a browser (Sec-Fetch-Site \(Self.clipped(request.header("Sec-Fetch-Site") ?? "-", limit: 20)))"
            }
            return .error(403, kind: "forbidden",
                          "Requests from web browsers are refused. Call the API from a program, a script or an MCP client.",
                          closesConnection: true)
        }
        let headers = request.headerValues("Authorization")
        let offered = headers.count == 1 ? RemoteAccess.bearerToken(in: headers[0]) : nil
        // the right token passes, whatever others at the same address did
        if access.accepts(offered) { return nil }
        if let wait = locked({ throttle.wait(for: client, now: now) }) {
            let seconds = Int(wait.rounded(.up))
            note("blocked", client: client, now: now) {
                "Remote API: refused \(what) from \(client): blocked after too many requests without the right token"
            }
            return .error(429, kind: "tooManyRequests",
                          "Too many requests without the right token; try again in \(seconds) seconds.",
                          headers: [("Retry-After", "\(seconds)")], closesConnection: true)
        }
        let blocked = locked { throttle.recordFailure(of: client, now: now) }
        let reason = access.token.isEmpty ? "no token is set" : offered == nil ? "no token" : "wrong token"
        note("unauthorized", client: client, now: now) {
            "Remote API: refused \(what) from \(client): \(reason)"
        }
        if blocked {
            let throttle = locked { self.throttle }
            note("block", client: client, now: now) {
                "Remote API: refusing requests without the right token from \(client) for \(Int(throttle.blockDuration)) s after \(throttle.maxFailures) of them"
            }
        }
        return .error(401, kind: "unauthorized",
                      "Send the token from MirrorAct's settings as \"Authorization: Bearer <token>\".",
                      headers: [("WWW-Authenticate", offered == nil ? "Bearer realm=\"MirrorAct\""
                                    : "Bearer realm=\"MirrorAct\", error=\"invalid_token\"")],
                      closesConnection: true)
    }

    /// Logs a refusal of this kind from this client, unless the log has had enough of them
    private func note(_ kind: String, client: String, now: TimeInterval, _ text: () -> String) {
        if let line = locked({ refusalLog.line(for: "\(client) \(kind)", now: now, text) }) {
            log(line)
        }
    }

    /// For the log and the answers: at most `limit` characters, control characters as "?". A
    /// path or an Origin can take up most of a request's head, 32 KiB.
    static func clipped(_ text: String, limit: Int = 200) -> String {
        var scalars = String.UnicodeScalarView()
        for scalar in text.unicodeScalars.prefix(limit) {
            scalars.append(scalar.value < 0x20 || scalar.value == 0x7F ? "?" : scalar)
        }
        let start = String(scalars)
        return text.unicodeScalars.dropFirst(limit).isEmpty ? start : start + "…"
    }

    /// Runs a tool and reports it, whether it worked or not
    private func run(_ tool: RemoteToolDefinition, arguments: [String: JSONValue], client: String,
                     via: String) async throws -> RemoteToolResult {
        let started = Date()
        // "current" names no device, like leaving the argument out
        let device = arguments["device"]?.stringValue.flatMap { $0 == RemoteToolCatalog.currentDevice ? nil : $0 }
        let reporter = report
        func tell(_ error: String?) {
            reporter?(RemoteActivity(tool: tool.name, device: device, client: client, via: via, date: started, error: error))
        }
        do {
            let result = try await toolbox.call(tool.name, arguments: arguments)
            tell(nil)
            return result
        } catch let error as RemoteToolError {
            tell(error.message)
            throw error
        } catch {
            if !(error is CancellationError) {
                Log.error("Remote API: \(tool.name) from \(client) failed: \(error)")
            }
            tell(error.localizedDescription)
            throw error
        }
    }
}
