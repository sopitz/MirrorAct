// SPDX-License-Identifier: GPL-3.0-or-later
import Combine
import Darwin
import Foundation

/// Runs the remote API the way the settings say (Settings → Remote): owns the device toolbox and
/// the server, starts, stops and restarts the server when the settings, the setting
/// "Experimental features" or the token change, and tells the mirror windows which devices a
/// remote client acts on.
///
/// The app hands it the settings once it is up (`activate`) and stops it when it quits. As the
/// test host it never runs by itself: a test makes a controller of its own, with its own token
/// store and port.
@MainActor
final class RemoteAPIController: ObservableObject {
    static let shared = RemoteAPIController()

    /// How long a mirror window shows that a remote client acted on its device, in seconds
    nonisolated static let indicatorSeconds: TimeInterval = 10

    /// What the server does: stopped, starting, listening, or why it cannot
    @Published private(set) var state = RemoteServer.State.stopped
    /// The token clients send; nil until the API is turned on for the first time (the keychain is
    /// read only then)
    @Published private(set) var token: String?
    /// The keychain did not hand the token out, or did not take a new one
    @Published private(set) var tokenProblem: TokenProblem?

    enum TokenProblem: Equatable {
        /// the server does not run until the user makes a new token
        case unreadable
        /// the token is used until MirrorAct quits; the next start makes another one
        case notStored
    }

    let server: RemoteServer
    private let settings: AppSettings
    private let tokens: RemoteTokenStore
    /// the app's toolbox, which plays no more input once the API is off
    private let devices: DeviceToolbox?
    /// the sessions of the open mirror windows, for the indicator
    private let sessions: () -> [MirrorSession]
    private let indicatorDuration: TimeInterval
    private var observation: AnyCancellable?

    init(settings: AppSettings = .shared, toolbox: RemoteToolbox, tokens: RemoteTokenStore,
         sessions: @escaping () -> [MirrorSession],
         indicatorDuration: TimeInterval = RemoteAPIController.indicatorSeconds,
         limits: RemoteHTTPServer.Limits = RemoteHTTPServer.Limits()) {
        self.settings = settings
        self.tokens = tokens
        devices = toolbox as? DeviceToolbox
        self.sessions = sessions
        self.indicatorDuration = indicatorDuration
        server = RemoteServer(toolbox: toolbox, limits: limits)
        server.$state.assign(to: &$state)
        server.onActivity = { [weak self] activity in self?.record(activity) }
    }

    /// The app's: its devices and windows, the token in the keychain
    convenience init() {
        self.init(toolbox: DeviceToolbox(),
                  tokens: Self.tokenStore(launchArguments: UserDefaults.standard.volatileDomain(forName: UserDefaults.argumentDomain)),
                  sessions: { AppModel.shared.openSessions })
    }

    /// The keychain. In debug builds a token given at launch (`-remoteAPIToken <token>`, which
    /// UserDefaults keeps in its argument domain) takes its place, in memory only and never
    /// stored, so that a lab build can run the API without touching the keychain. A release
    /// build ignores it.
    static func tokenStore(launchArguments: [String: Any]) -> RemoteTokenStore {
        #if DEBUG
        if let given = launchArguments["remoteAPIToken"] as? String, !given.isEmpty {
            return .memory(given)
        }
        #endif
        return .keychain
    }

    // MARK: Following the settings

    /// What the settings ask for
    struct Wanted: Equatable {
        var experimental: Bool
        var enabled: Bool
        var port: Int
        var network: Bool
    }

    /// Whether the server runs: turned on, and allowed by "Experimental features"
    static func runs(_ wanted: Wanted) -> Bool {
        wanted.enabled && FeatureGate(experimental: wanted.experimental).allows(.remoteAPI)
    }

    /// The configuration the server runs with for `wanted`; nil = it does not run
    static func configuration(for wanted: Wanted, token: String) -> RemoteServer.Configuration? {
        guard runs(wanted) else { return nil }
        // 0 (any free port) is for the tests; the settings let a user choose 1024 to 65535
        let port = UInt16(exactly: wanted.port) ?? UInt16(AppSettings.defaultRemoteAPIPort)
        return RemoteServer.Configuration(port: port, networkAccess: wanted.network ? .allInterfaces : .loopback,
                                          token: token)
    }

    /// From now on the server follows the settings
    func activate() {
        guard observation == nil else { return }
        // @Published hands over the new value before it is stored: the values are taken from here
        observation = Publishers.CombineLatest4(settings.$experimentalFeatures, settings.$remoteAPIEnabled,
                                                settings.$remoteAPIPort, settings.$remoteAPINetwork)
            .map { Wanted(experimental: $0, enabled: $1, port: $2, network: $3) }
            .removeDuplicates()
            .sink { [weak self] wanted in self?.apply(wanted) }
    }

    /// Stops following the settings and closes the port (the app quits)
    func deactivate() {
        observation = nil
        lastWanted = nil
        server.stop()
        devices?.isStopped = true
        endIndicators()
    }

    private var lastWanted: Wanted?
    /// the keychain is being read, off the main thread
    private var loadingToken = false

    private func apply(_ wanted: Wanted) {
        lastWanted = wanted
        // (the server logs when it listens and when it stops)
        guard Self.runs(wanted), let token,
              let configuration = Self.configuration(for: wanted, token: token) else {
            server.stop()
            devices?.isStopped = true
            endIndicators()
            // the server starts once the token is read
            if Self.runs(wanted), token == nil { loadToken() }
            return
        }
        devices?.isStopped = false
        server.start(configuration)
    }

    /// Reads the token from the keychain, the first time the API is to run, and then applies the
    /// settings again. The keychain may ask the user first (an item that another build of
    /// MirrorAct wrote, a locked keychain), which would hold the app while it is read on the
    /// main thread, at launch before any window is up; so it is read on another thread.
    private func loadToken() {
        guard !loadingToken else { return }
        loadingToken = true
        let tokens = tokens
        Task { [weak self] in
            let lookup = await Task.detached(priority: .userInitiated) { tokens.load() }.value
            self?.tokenLoaded(lookup)
        }
    }

    /// The keychain answered: the token in use, made and stored if there is none
    private func tokenLoaded(_ lookup: RemoteTokenStore.Lookup) {
        loadingToken = false
        // a new token made meanwhile (Settings → Remote) stays
        guard token == nil else { return }
        switch lookup {
        case let .found(stored):
            token = stored
            tokenProblem = nil
        case .missing:
            // a new item: macOS asks nothing for it
            store(RemoteToken.generate())
        case .unreadable:
            // the server stays off until the user makes a new token or changes a setting
            tokenProblem = .unreadable
        }
        if token != nil, let lastWanted { apply(lastWanted) }
    }

    private func store(_ fresh: String) {
        token = fresh
        tokenProblem = tokens.save(fresh) ? nil : .notStored
    }

    /// Replaces the token. The server takes the new one with the next request; every client has
    /// to be given it.
    func newToken() {
        store(RemoteToken.generate())
        Log.info("Remote API: a new token was made")
        if let lastWanted { apply(lastWanted) }
    }

    /// "Stop Remote Control" in the Device menu and the mirror window's context menu: turns the
    /// API off, as the switch in Settings → Remote does
    func stopRemoteControl() {
        Log.info("Remote API: stopped from the menu")
        settings.remoteAPIEnabled = false
    }

    /// The IPv4 addresses other devices in the network can reach this Mac at (Wi-Fi, Ethernet,
    /// a VPN such as Tailscale), for the settings; without loopback and self-assigned addresses
    static func networkAddresses() -> [String] {
        var first: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&first) == 0, let first else { return [] }
        defer { freeifaddrs(first) }
        var addresses: [String] = []
        for entry in sequence(first: first, next: { $0.pointee.ifa_next }) {
            let flags = Int32(entry.pointee.ifa_flags)
            guard let address = entry.pointee.ifa_addr, address.pointee.sa_family == UInt8(AF_INET),
                  flags & IFF_UP != 0, flags & IFF_RUNNING != 0, flags & IFF_LOOPBACK == 0 else { continue }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            guard getnameinfo(address, socklen_t(address.pointee.sa_len), &host, socklen_t(host.count), nil, 0,
                              NI_NUMERICHOST) == 0 else { continue }
            let text = String(cString: host)
            if !text.hasPrefix("169.254."), !addresses.contains(text) { addresses.append(text) }
        }
        return addresses
    }

    // MARK: Activity

    /// Every tool call: a line in the log (never the token, nor what was read from the screen),
    /// and the mirror window of the device it acted on shows that for a while
    private func record(_ activity: RemoteActivity) {
        let outcome = activity.error.map { "failed: \(Self.loggedReason($0))" } ?? "done"
        Log.info("Remote API: \(activity.tool) on \(activity.device ?? "the current device") from \(activity.client) (\(activity.via)), \(outcome)")
        // A call that ends after the API was turned off ("Stop Remote Control") was cancelled:
        // the window has just said that remote control is off and does not show it again.
        // Listing the devices acts on none.
        guard server.configuration != nil, activity.tool != RemoteToolCatalog.listDevices.name,
              let session = DeviceToolbox.session(named: activity.device, among: sessions()) else { return }
        session.noteRemoteControl(for: indicatorDuration)
    }

    /// What the log keeps of the message of a failed call: its first part, before the details
    /// that follow a colon or a line break, with quoted text left out. A message can hold text
    /// read from the device's screen (the lines a tap on text matched, an error of the agent);
    /// the caller gets it in the answer, but the log, which users attach to issues, does not.
    nonisolated static func loggedReason(_ message: String) -> String {
        var reason = message
            .replacingOccurrences(of: "\"[^\"\n]*\"", with: "\"…\"", options: .regularExpression)
            .replacingOccurrences(of: "“[^”\n]*”", with: "“…”", options: .regularExpression)
        if let end = [reason.range(of: ": "), reason.range(of: "\n")].compactMap({ $0?.lowerBound }).min() {
            reason = String(reason[..<end])
        }
        // a quote that does not end before the cut
        let straight = reason.filter { $0 == "\"" }.count
        if straight % 2 == 1, let open = reason.lastIndex(of: "\"") {
            reason = String(reason[..<open]) + "…"
        }
        if reason.filter({ $0 == "“" }).count > reason.filter({ $0 == "”" }).count,
           let open = reason.lastIndex(of: "“") {
            reason = String(reason[..<open]) + "…"
        }
        let limit = 120
        return reason.count > limit ? String(reason.prefix(limit)) + "…" : reason
    }

    private func endIndicators() {
        sessions().forEach { $0.endRemoteControl() }
    }
}
