// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import Network

/// Serves HTTP/1.1 for the remote API on `NWListener`: reads requests (`RemoteHTTPParser`),
/// hands each to `handler` and writes its answer. It knows nothing about the API itself.
///
/// Everything it keeps lives on its own serial queue. A connection carries one request at a
/// time: while the handler works on one, nothing more is read from that connection, so a client
/// that sends its next request early (pipelining) gets its answers in order. Requests on
/// different connections run at the same time.
///
/// Limits, because the server may listen on the local network: at most `maxConnections` at once
/// (the next one gets 503), a request must arrive within `requestTimeout` of its first byte
/// (408; a client that sends a byte now and then cannot hold a connection for ever), and a
/// connection without a request is closed after `idleTimeout`.
final class RemoteHTTPServer: @unchecked Sendable {
    struct Limits: Sendable {
        var maxConnections = 32
        var idleTimeout: TimeInterval = 60
        var requestTimeout: TimeInterval = 30
        var maxHeaderBytes = 32 * 1024
        var maxBodyBytes = 1024 * 1024
        /// How long the server goes on reading after an answer that closes the connection.
        /// Closing at once while the client still sends (the rest of a body that was too large)
        /// would make the system answer with a reset, and the client would see the reset
        /// instead of the answer.
        var lingerTimeout: TimeInterval = 2
    }

    enum Event: Sendable {
        case listening(port: UInt16)
        case failed(NWError)
    }

    /// Answers one request; `client` is the caller's address ("127.0.0.1")
    typealias Handler = @Sendable (_ request: RemoteHTTPRequest, _ client: String) async -> RemoteHTTPResponse

    let limits: Limits
    private let handler: Handler
    private let queue = DispatchQueue(label: "mirroract.remote.http")

    // On `queue` only
    private var listeners: [NWListener] = []
    private var connections: [ObjectIdentifier: Connection] = [:]
    private var onEvent: (@Sendable (Event) -> Void)?
    private var stopped = false
    /// listeners cancelled whose port is not free yet, and what waits for them
    private var closingListeners = 0
    private var whenListenersClosed: [() -> Void] = []

    init(limits: Limits = Limits(), handler: @escaping Handler) {
        self.limits = limits
        self.handler = handler
    }

    deinit {
        // A server that was let go without `stop` must not keep its port
        for listener in listeners { listener.cancel() }
        for connection in connections.values { connection.connection.cancel() }
    }

    /// Starts listening on `port` (0: any free port) of the loopback addresses only (127.0.0.1
    /// and ::1) or of every interface. `onEvent` says once whether that worked, on the server's
    /// queue, and later reports a listener that fails.
    func start(port: UInt16, loopbackOnly: Bool, onEvent: @escaping @Sendable (Event) -> Void) {
        queue.async { [self] in
            guard !stopped, listeners.isEmpty else { return }
            self.onEvent = onEvent
            if loopbackOnly {
                probe(port: port) { [weak self] taken in
                    guard let self, !self.stopped else { return }
                    if taken {
                        self.fail(.posix(.EADDRINUSE))
                    } else {
                        self.listenOnLoopback(port: port)
                    }
                }
            } else {
                // One listener for IPv4 and IPv6; without SO_REUSEADDR its bind fails while any
                // other program has the port on any address, and no other can take it after
                listen(host: nil, port: port, reuse: false) { [weak self] bound in
                    self?.report(.listening(port: bound))
                } failed: { [weak self] error in
                    self?.fail(error)
                }
            }
        }
    }

    /// 127.0.0.1 and ::1 on the same port, so that "localhost" reaches the server whichever
    /// address a client tries first (Node's fetch tries ::1 and gives up when it is refused).
    ///
    /// How macOS binds the two, tried out: the second of them only binds when the first has
    /// SO_REUSEADDR, so 127.0.0.1 has it; ::1 has it not, and then no other program can bind
    /// the port on any address while the server runs. Both still fail when another program
    /// holds the port, except for one that listens on every interface with SO_REUSEADDR
    /// itself: `probe` finds that one.
    private func listenOnLoopback(port: UInt16) {
        listen(host: .ipv4(.loopback), port: port, reuse: true) { [weak self] bound in
            self?.listen(host: .ipv6(.loopback), port: bound, reuse: false) { [weak self] _ in
                self?.report(.listening(port: bound))
            } failed: { [weak self] error in
                // Without IPv6 on the loopback interface, 127.0.0.1 is enough. But when another
                // program has ::1 on this port, "localhost" would lead some clients to it, with
                // the token: that is a port in use.
                if case .posix(.EADDRNOTAVAIL) = error {
                    Log.info("Remote API: no IPv6 loopback address, listening on 127.0.0.1 only")
                    self?.report(.listening(port: bound))
                } else {
                    self?.fail(error)
                }
            }
        } failed: { [weak self] error in
            self?.fail(error)
        }
    }

    /// Whether a program already takes connections on 127.0.0.1 at `port`. A server that
    /// listens on every interface with SO_REUSEADDR (Node's and Python's do) does not keep the
    /// loopback listeners from binding, and they would then take its local connections without
    /// a word; a connection that is accepted shows it. A port that refuses, or does not answer
    /// within a second, is free.
    private func probe(port: UInt16, then answer: @escaping (Bool) -> Void) {
        guard port != 0, let nwPort = NWEndpoint.Port(rawValue: port) else { return answer(false) }
        let connection = NWConnection(host: .ipv4(.loopback), port: nwPort, using: .tcp)
        var answered = false
        func settle(_ taken: Bool) {
            guard !answered else { return }
            answered = true
            connection.stateUpdateHandler = nil
            connection.cancel()
            answer(taken)
        }
        connection.stateUpdateHandler = { state in
            switch state {
            case .ready: settle(true)
            case .waiting, .failed: settle(false)
            default: break
            }
        }
        connection.start(queue: queue)
        queue.asyncAfter(deadline: .now() + 1) { settle(false) }
    }

    /// Stops listening and closes every connection; requests still running are cancelled. Waits
    /// until the listeners have let their port go, so that a new server can take it at once.
    func stop() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            queue.async { [self] in
                stopped = true
                onEvent = nil
                closeEverything()
                guard closingListeners > 0 else {
                    continuation.resume()
                    return
                }
                var resumed = false
                let finish = {
                    guard !resumed else { return }
                    resumed = true
                    continuation.resume()
                }
                whenListenersClosed.append(finish)
                // a listener that never reports its end does not hold up a restart for ever
                queue.asyncAfter(deadline: .now() + 2, execute: finish)
            }
        }
    }

    /// Cancels the listeners and closes every connection. A cancelled listener lets its port go
    /// a moment later, which `stop` waits for, also after a failure closed them.
    private func closeEverything() {
        for connection in connections.values { connection.close() }
        connections = [:]
        for listener in listeners {
            listener.newConnectionHandler = nil
            closingListeners += 1
            var gone = false
            listener.stateUpdateHandler = { [weak self] state in
                switch state {
                case .cancelled, .failed:
                    guard !gone else { return }
                    gone = true
                    self?.listenerClosed()
                default:
                    break
                }
            }
            listener.cancel()
        }
        listeners = []
    }

    private func listenerClosed() {
        closingListeners -= 1
        guard closingListeners == 0 else { return }
        let waiting = whenListenersClosed
        whenListenersClosed = []
        waiting.forEach { $0() }
    }

    // MARK: Listeners

    /// `reuse` sets SO_REUSEADDR. Taking the port again right after a stop works without it,
    /// also while connections the server closed wait out their time (TIME_WAIT); without it,
    /// a listener on every interface does not bind a port that another program holds on one
    /// address, whose local clients would otherwise reach this server instead.
    private func listen(host: NWEndpoint.Host?, port: UInt16, reuse: Bool,
                        ready: @escaping (UInt16) -> Void, failed: @escaping (NWError) -> Void) {
        let parameters = NWParameters.tcp
        parameters.allowLocalEndpointReuse = reuse
        let nwPort = NWEndpoint.Port(rawValue: port) ?? .any
        let listener: NWListener
        do {
            if let host {
                parameters.requiredLocalEndpoint = .hostPort(host: host, port: nwPort)
                listener = try NWListener(using: parameters)
            } else {
                listener = try NWListener(using: parameters, on: nwPort)
            }
        } catch let error as NWError {
            failed(error)
            return
        } catch {
            failed(.posix(.EINVAL))
            return
        }
        var settled = false
        listener.stateUpdateHandler = { [weak self, weak listener] state in
            guard let self, let listener, !self.stopped else { return }
            switch state {
            case .ready:
                guard !settled else { return }
                settled = true
                ready(listener.port?.rawValue ?? port)
            case let .failed(error), let .waiting(error):
                // "waiting" is how a listener says it cannot bind yet; the server does not wait
                settled = true
                failed(error)
            default:
                break
            }
        }
        listener.newConnectionHandler = { [weak self] connection in
            self?.accept(connection)
        }
        listeners.append(listener)
        listener.start(queue: queue)
    }

    private func report(_ event: Event) {
        onEvent?(event)
    }

    private func fail(_ error: NWError) {
        closeEverything()
        onEvent?(.failed(error))
        onEvent = nil
    }

    // MARK: Connections

    private func accept(_ nwConnection: NWConnection) {
        guard !stopped else {
            nwConnection.cancel()
            return
        }
        let connection = Connection(nwConnection, server: self)
        connections[ObjectIdentifier(connection)] = connection
        if connections.count > limits.maxConnections {
            connection.refuse(.error(503, kind: "unavailable",
                                     "Too many connections at once; try again in a moment.",
                                     headers: [("Retry-After", "1")], closesConnection: true))
        } else {
            connection.start()
        }
    }

    fileprivate func ended(_ connection: Connection) {
        connections[ObjectIdentifier(connection)] = nil
    }

    fileprivate func run(_ request: RemoteHTTPRequest, client: String,
                         then deliver: @escaping (RemoteHTTPResponse) -> Void) -> Task<Void, Never> {
        let handler = handler
        let queue = queue
        return Task {
            let response = await handler(request, client)
            queue.async { deliver(response) }
        }
    }

    fileprivate var queueForConnections: DispatchQueue { queue }

    /// One client connection. Lives on the server's queue.
    fileprivate final class Connection {
        enum Phase {
            /// between requests
            case idle
            /// a request has begun to arrive
            case reading
            /// the handler works on a request
            case processing
            /// the last answer is out; reading only to let the client finish
            case closing
            case closed
        }

        let connection: NWConnection
        let client: String
        private weak var server: RemoteHTTPServer?
        private let limits: Limits
        private let queue: DispatchQueue
        private var parser: RemoteHTTPParser
        private var phase = Phase.idle
        private var timer: DispatchSourceTimer?
        private var task: Task<Void, Never>?
        /// the client has closed its side; what it sent is still answered
        private var peerClosed = false

        init(_ connection: NWConnection, server: RemoteHTTPServer) {
            self.connection = connection
            self.server = server
            limits = server.limits
            queue = server.queueForConnections
            client = Self.address(of: connection.endpoint)
            parser = RemoteHTTPParser(maxHeaderBytes: limits.maxHeaderBytes, maxBodyBytes: limits.maxBodyBytes)
        }

        /// "192.168.1.20", "::1"; an IPv4 client of a listener on every interface arrives as an
        /// IPv4-mapped IPv6 address and is named in its IPv4 form, so that it is the same
        /// client whichever way it came (the failed-login count goes by this)
        static func address(of endpoint: NWEndpoint) -> String {
            guard case let .hostPort(host, _) = endpoint else { return "\(endpoint)" }
            switch host {
            case let .ipv4(address):
                return "\(address)"
            case let .ipv6(address):
                if let mapped = address.asIPv4 { return "\(mapped)" }
                let text = "\(address)"
                return text.firstIndex(of: "%").map { String(text[..<$0]) } ?? text
            case let .name(name, _):
                return name
            @unknown default:
                return "\(host)"
            }
        }

        func start() {
            connection.stateUpdateHandler = { [weak self] state in
                guard let self else { return }
                switch state {
                case .ready:
                    self.arm(self.limits.idleTimeout)
                    self.receive()
                case .failed, .cancelled:
                    self.close()
                default:
                    break
                }
            }
            connection.start(queue: queue)
        }

        /// Answers at once and closes: a connection over the limit
        func refuse(_ response: RemoteHTTPResponse) {
            connection.stateUpdateHandler = { [weak self] state in
                guard let self else { return }
                switch state {
                case .ready:
                    self.send(response, keepAlive: false)
                case .failed, .cancelled:
                    self.close()
                default:
                    break
                }
            }
            connection.start(queue: queue)
        }

        private func receive() {
            guard phase != .closed else { return }
            connection.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { [weak self] data, _, isComplete, error in
                guard let self, self.phase != .closed else { return }
                if let data, !data.isEmpty {
                    if self.phase == .closing { return self.lingered(complete: isComplete || error != nil) }
                    self.parser.append(data)
                    if self.phase == .idle {
                        self.phase = .reading
                        self.arm(self.limits.requestTimeout)
                    }
                } else if self.phase == .closing {
                    return self.lingered(complete: isComplete || error != nil)
                }
                if error != nil {
                    self.close()
                    return
                }
                if isComplete { self.peerClosed = true }
                self.advance()
            }
        }

        /// Takes the next request from what has arrived, or reads more
        private func advance() {
            switch parser.next() {
            case let .request(request):
                phase = .processing
                disarm()
                task = server?.run(request, client: client) { [weak self] response in
                    self?.answer(request, with: response)
                }
                if task == nil { close() }
            case let .needMore(sendContinue):
                if peerClosed {
                    // the client is gone before its request was complete
                    close()
                    return
                }
                if sendContinue {
                    connection.send(content: RemoteHTTPResponse.continueBytes, completion: .contentProcessed { _ in })
                }
                receive()
            case let .failure(failure):
                let kind = switch failure.status {
                case 411: "lengthRequired"
                case 413: "payloadTooLarge"
                case 431: "headersTooLarge"
                case 501: "notImplemented"
                case 505: "versionNotSupported"
                default: "badRequest"
                }
                send(.error(failure.status, kind: kind, failure.message, closesConnection: true), keepAlive: false)
            }
        }

        private func answer(_ request: RemoteHTTPRequest, with response: RemoteHTTPResponse) {
            guard phase == .processing else { return }
            task = nil
            let keepAlive = request.keepAlive && !response.closesConnection && !peerClosed
            send(response, keepAlive: keepAlive, includeBody: request.method != "HEAD")
        }

        private func send(_ response: RemoteHTTPResponse, keepAlive: Bool, includeBody: Bool = true) {
            guard phase != .closed, phase != .closing else { return }
            let bytes = response.serialized(keepAlive: keepAlive,
                                            keepAliveTimeout: keepAlive ? limits.idleTimeout : nil,
                                            includeBody: includeBody)
            if keepAlive {
                connection.send(content: bytes, completion: .contentProcessed { [weak self] error in
                    guard let self, self.phase != .closed else { return }
                    if error != nil {
                        self.close()
                        return
                    }
                    self.phase = self.parser.isIdle ? .idle : .reading
                    self.arm(self.phase == .idle ? self.limits.idleTimeout : self.limits.requestTimeout)
                    self.advance()
                })
            } else {
                // The answer with the end of the stream (FIN) behind it; then reading on until
                // the client closes too, or the linger time is over
                phase = .closing
                arm(limits.lingerTimeout)
                connection.send(content: bytes, contentContext: .finalMessage, isComplete: true,
                                completion: .contentProcessed { [weak self] error in
                    guard let self, self.phase != .closed else { return }
                    if error != nil || self.peerClosed {
                        self.close()
                    } else {
                        self.receive()
                    }
                })
            }
        }

        private func lingered(complete: Bool) {
            if complete {
                close()
            } else {
                receive()
            }
        }

        // MARK: Timer

        private func arm(_ seconds: TimeInterval) {
            disarm()
            let timer = DispatchSource.makeTimerSource(queue: queue)
            timer.schedule(deadline: .now() + seconds)
            timer.setEventHandler { [weak self] in self?.timedOut() }
            timer.resume()
            self.timer = timer
        }

        private func disarm() {
            timer?.cancel()
            timer = nil
        }

        private func timedOut() {
            switch phase {
            case .reading:
                send(.error(408, kind: "requestTimeout",
                            "The request did not arrive completely within \(Int(limits.requestTimeout)) seconds.",
                            closesConnection: true), keepAlive: false)
            case .idle, .closing:
                close()
            case .processing, .closed:
                break
            }
        }

        func close() {
            guard phase != .closed else { return }
            phase = .closed
            disarm()
            task?.cancel()
            task = nil
            connection.stateUpdateHandler = nil
            connection.cancel()
            server?.ended(self)
        }
    }
}
