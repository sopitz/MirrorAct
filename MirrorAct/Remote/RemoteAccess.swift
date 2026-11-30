// SPDX-License-Identifier: GPL-3.0-or-later
import CryptoKit
import Foundation

/// Who may use the remote API: whoever sends the token, and no web page.
///
/// The token travels as `Authorization: Bearer <token>`, as MCP clients and curl send it.
/// Browsers send an `Origin` header with every request a page makes to another site, and the
/// intended clients (scripts, MCP clients, curl) send none: a request with an Origin is refused
/// unless that origin was allowed, so that a web page cannot reach the API through the browser,
/// not even after rebinding a DNS name to this Mac (the MCP specification asks servers to check
/// the Origin for that reason). There is no CORS: no page is meant to use the API.
struct RemoteAccess: Equatable, Sendable {
    /// The token every request must carry; empty refuses every request
    var token: String
    /// Origins whose requests are let through, e.g. "http://localhost:5173"; empty by default
    var allowedOrigins: [String]

    init(token: String, allowedOrigins: [String] = []) {
        self.token = token
        self.allowedOrigins = allowedOrigins
    }

    /// Whether a request with this Origin header may go on. Origins are compared without case
    /// and without a slash at the end, as browsers write them in lower case anyway.
    func allows(origin: String) -> Bool {
        let given = Self.normalized(origin)
        return allowedOrigins.contains { Self.normalized($0) == given }
    }

    private static func normalized(_ origin: String) -> String {
        var text = origin.trimmingCharacters(in: .whitespaces).lowercased()
        while text.hasSuffix("/") { text.removeLast() }
        return text
    }

    /// The token of an Authorization header ("Bearer abc" gives "abc"); nil for another scheme
    static func bearerToken(in header: String?) -> String? {
        guard let header else { return nil }
        let parts = header.trimmingCharacters(in: .whitespaces).split(separator: " ", maxSplits: 1)
        guard parts.count == 2, parts[0].caseInsensitiveCompare("Bearer") == .orderedSame else { return nil }
        return parts[1].trimmingCharacters(in: .whitespaces)
    }

    /// Whether `given` is the token. Takes the same time however much of it is right: both are
    /// hashed first, so that neither the length nor the place of the first wrong character can
    /// be measured from outside, and the hashes are compared byte by byte to the end.
    func accepts(_ given: String?) -> Bool {
        guard !token.isEmpty, let given else { return false }
        let expected = SHA256.hash(data: Data(token.utf8))
        let offered = SHA256.hash(data: Data(given.utf8))
        var difference: UInt8 = 0
        for (a, b) in zip(expected, offered) { difference |= a ^ b }
        return difference == 0
    }
}

/// Counts failed logins per client address: after `maxFailures` within `window` seconds the
/// client is refused (429) for `blockDuration` seconds, also with the right token. The server
/// may listen on the local network, and a token must not be guessed by trying.
///
/// Times are seconds of any steady clock; the caller passes them, so that the tests need not
/// wait. Not thread safe: the caller locks.
struct RemoteLoginThrottle {
    var maxFailures = 10
    var window: TimeInterval = 60
    var blockDuration: TimeInterval = 60

    private var failures: [String: [TimeInterval]] = [:]
    private var blockedUntil: [String: TimeInterval] = [:]

    /// Seconds `client` still has to wait, or nil when it may try
    mutating func wait(for client: String, now: TimeInterval) -> TimeInterval? {
        guard let until = blockedUntil[client] else { return nil }
        if until > now { return until - now }
        blockedUntil[client] = nil
        return nil
    }

    /// Counts a failure; true when it starts a block
    mutating func recordFailure(of client: String, now: TimeInterval) -> Bool {
        forgetOld(now: now)
        var times = (failures[client] ?? []).filter { now - $0 < window }
        times.append(now)
        if times.count >= maxFailures {
            failures[client] = nil
            blockedUntil[client] = now + blockDuration
            return true
        }
        failures[client] = times
        return false
    }

    /// A client that knows the token has nothing left to guess
    mutating func recordSuccess(of client: String) {
        failures[client] = nil
    }

    /// Drops what no longer counts, so that many clients over a long time do not add up
    private mutating func forgetOld(now: TimeInterval) {
        guard failures.count + blockedUntil.count > 64 else { return }
        failures = failures.filter { _, times in times.contains { now - $0 < window } }
        blockedUntil = blockedUntil.filter { _, until in until > now }
    }
}
