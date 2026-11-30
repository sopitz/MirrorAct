// SPDX-License-Identifier: GPL-3.0-or-later
import Combine
import Foundation
import Network

/// The remote API as the app uses it: one object that listens with a configuration, says how
/// that goes (`state`, for the settings) and reports every tool call (`onActivity`). Behind it,
/// `RemoteHTTPServer` takes the connections and `RemoteAPI` answers the requests, both off the
/// main thread; this facade lives on the main actor.
///
/// `start` may be called again with a new configuration at any time. A new token or new origins
/// take effect with the next request, without closing anything; another port or another
/// network access closes the listener and every connection, and opens anew.
@MainActor
final class RemoteServer: ObservableObject {
    struct Configuration: Equatable, Sendable {
        enum NetworkAccess: String, Equatable, Sendable, CaseIterable {
            /// only programs on this Mac (127.0.0.1 and ::1)
            case loopback
            /// also other computers in the network (every interface)
            case allInterfaces
        }

        /// 0: any free port (the tests use it; `State.listening` names the port)
        var port: UInt16
        var networkAccess: NetworkAccess
        /// every request must carry it; empty refuses every request
        var token: String
        /// origins of web pages whose requests are let through; empty by default (see
        /// `RemoteAccess`), and the app's settings offer none
        var allowedOrigins: [String]

        init(port: UInt16, networkAccess: NetworkAccess = .loopback, token: String, allowedOrigins: [String] = []) {
            self.port = port
            self.networkAccess = networkAccess
            self.token = token
            self.allowedOrigins = allowedOrigins
        }
    }

    enum Failure: Equatable, Sendable {
        /// another program listens on that port
        case portInUse(UInt16)
        /// anything else, as the system said it
        case other(String)

        /// In English, for the log; the settings can say `portInUse` in the user's language
        var message: String {
            switch self {
            case let .portInUse(port): "Port \(port) is in use by another program."
            case let .other(message): message
            }
        }
    }

    enum State: Equatable, Sendable {
        case stopped
        /// waiting for the port
        case starting
        case listening(port: UInt16)
        case failed(Failure)
    }

    @Published private(set) var state = State.stopped
    /// what `start` was last called with; nil after `stop`
    private(set) var configuration: Configuration?
    /// Every tool call, REST or MCP, once it has ended; on the main actor. Requests without the
    /// right token are no activity (they go to the log).
    var onActivity: ((RemoteActivity) -> Void)?

    private let api: RemoteAPI
    private let limits: RemoteHTTPServer.Limits
    private var http: RemoteHTTPServer?
    /// stopping servers, which must have let their port go before a new one takes it
    private var retiring: Task<Void, Never>?
    /// counts starts and stops, so that what an old listener reports late is ignored
    private var generation = 0

    init(toolbox: RemoteToolbox, limits: RemoteHTTPServer.Limits = RemoteHTTPServer.Limits()) {
        self.limits = limits
        api = RemoteAPI(toolbox: toolbox, access: RemoteAccess(token: ""), version: Self.appVersion)
        api.report = { [weak self] activity in
            Task { @MainActor [weak self] in self?.onActivity?(activity) }
        }
    }

    static var appVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "unknown"
    }

    /// Listens with `configuration`, or goes on with it if only the token or the origins
    /// changed. `state` says when the port is open, or why not.
    func start(_ configuration: Configuration) {
        api.access = RemoteAccess(token: configuration.token, allowedOrigins: configuration.allowedOrigins)
        if configuration.token.isEmpty {
            Log.info("Remote API: no token set, every request will be refused")
        }
        if let current = self.configuration, http != nil, current.port == configuration.port,
           current.networkAccess == configuration.networkAccess {
            switch state {
            case .starting, .listening:
                self.configuration = configuration
                return
            case .stopped, .failed:
                break
            }
        }

        let previous = retire()
        generation += 1
        let generation = generation
        self.configuration = configuration
        state = .starting
        let api = api
        let http = RemoteHTTPServer(limits: limits) { request, client in
            await api.handle(request, client: client)
        }
        self.http = http
        Task { @MainActor [weak self] in
            await previous?.value
            guard let self, self.generation == generation else { return }
            http.start(port: configuration.port, loopbackOnly: configuration.networkAccess == .loopback) { [weak self] event in
                Task { @MainActor [weak self] in
                    self?.handle(event, generation: generation, configuration: configuration)
                }
            }
        }
    }

    /// Closes the port and every connection; calls still running are cancelled
    func stop() {
        let wasRunning = http != nil
        _ = retire()
        generation += 1
        configuration = nil
        state = .stopped
        if wasRunning { Log.info("Remote API: stopped") }
    }

    /// Waits until the port is free again after `stop` or a restart: for the tests, and for
    /// whoever wants to take the port with something else
    func waitUntilStopped() async {
        await retiring?.value
    }

    private func handle(_ event: RemoteHTTPServer.Event, generation: Int, configuration: Configuration) {
        guard generation == self.generation else { return }
        switch event {
        case let .listening(port):
            state = .listening(port: port)
            let reach = configuration.networkAccess == .loopback ? "this Mac only" : "all networks"
            Log.info("Remote API: listening on port \(port) (\(reach))")
        case let .failed(error):
            let failure: Failure
            if case .posix(.EADDRINUSE) = error {
                failure = .portInUse(configuration.port)
            } else {
                failure = .other(error.localizedDescription)
            }
            state = .failed(failure)
            Log.error("Remote API: cannot listen on port \(configuration.port): \(failure.message)")
            _ = retire()
        }
    }

    /// Takes the running server out of service; the task ends once its port is free
    private func retire() -> Task<Void, Never>? {
        guard let old = http else { return retiring }
        http = nil
        let before = retiring
        let task = Task {
            await before?.value
            await old.stop()
        }
        retiring = task
        return task
    }
}
