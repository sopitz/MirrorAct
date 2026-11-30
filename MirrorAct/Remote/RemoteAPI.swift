// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

/// Answers the requests of the remote API: checks who asks (`RemoteAccess`, the failed-login
/// count), sends /v1 to `RemoteREST` and /mcp to `RemoteMCP`, runs the tools through the
/// toolbox and reports every call. Called from the server's queue and from several requests at
/// once; what it keeps is behind a lock.
///
/// The order of the checks: a client that failed to log in too often is refused first, so that
/// it learns nothing more; then a request from a web page (Origin), which never counts as a
/// failed login, since a page the user merely opened cannot help sending it; then the token.
/// Only then does the path matter, so that without the token nobody learns which routes exist.
final class RemoteAPI: @unchecked Sendable {
    let version: String
    private let toolbox: RemoteToolbox
    private let lock = NSLock()
    private var currentAccess: RemoteAccess
    private var throttle = RemoteLoginThrottle()
    private var reporter: (@Sendable (RemoteActivity) -> Void)?

    init(toolbox: RemoteToolbox, access: RemoteAccess, version: String) {
        self.toolbox = toolbox
        currentAccess = access
        self.version = version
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
    /// or the Authorization header, only that it was missing or wrong.
    private func refusal(of request: RemoteHTTPRequest, client: String) -> RemoteHTTPResponse? {
        let now = ProcessInfo.processInfo.systemUptime
        let access = access
        if let wait = locked({ throttle.wait(for: client, now: now) }) {
            return .error(429, kind: "tooManyRequests",
                          "Too many requests without the right token; try again in \(Int(wait.rounded(.up))) seconds.",
                          headers: [("Retry-After", "\(Int(wait.rounded(.up)))")])
        }
        if let origin = request.header("Origin"), !access.allows(origin: origin) {
            Log.info("Remote API: refused \(request.method) \(request.path) from \(client), sent by a web page (Origin \(origin))")
            return .error(403, kind: "forbidden",
                          "Requests from web pages are refused (Origin \(origin)). Call the API from a program, a script or an MCP client, which send no Origin header.")
        }
        let headers = request.headerValues("Authorization")
        let offered = headers.count == 1 ? RemoteAccess.bearerToken(in: headers[0]) : nil
        if access.accepts(offered) {
            locked { throttle.recordSuccess(of: client) }
            return nil
        }
        let blocked = locked { throttle.recordFailure(of: client, now: now) }
        let reason = access.token.isEmpty ? "no token is set" : offered == nil ? "no token" : "wrong token"
        Log.info("Remote API: refused \(request.method) \(request.path) from \(client): \(reason)")
        if blocked {
            let throttle = locked { self.throttle }
            Log.info("Remote API: refusing \(client) for \(Int(throttle.blockDuration)) s after \(throttle.maxFailures) requests without the right token")
        }
        return .error(401, kind: "unauthorized",
                      "Send the token from MirrorAct's settings as \"Authorization: Bearer <token>\".",
                      headers: [("WWW-Authenticate", offered == nil ? "Bearer realm=\"MirrorAct\""
                                    : "Bearer realm=\"MirrorAct\", error=\"invalid_token\"")])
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
