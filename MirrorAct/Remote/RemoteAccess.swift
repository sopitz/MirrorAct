// SPDX-License-Identifier: GPL-3.0-or-later
import CryptoKit
import Foundation

/// Who may use the remote API: whoever sends the token, and no web page.
///
/// The token travels as `Authorization: Bearer <token>`, as MCP clients and curl send it.
/// Browsers send an `Origin` header with every request a page makes to another site by `fetch`
/// or with a method other than GET, and the intended clients (scripts, MCP clients, curl) send
/// none: a request with an Origin is refused unless that origin was allowed, so that a web page
/// cannot reach the API through the browser, not even after rebinding a DNS name to this Mac (the
/// MCP specification asks servers to check the Origin for that reason). What a page loads without
/// an Origin (an image, a script) is told apart by its Fetch Metadata (`isFromBrowser`). There is
/// no CORS: no page is meant to use the API.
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

    /// Whether a request without an Origin header comes from a browser all the same. Browsers
    /// send Fetch Metadata to this Mac's own addresses with every request, also with those that
    /// carry no Origin (an image, a script, a `no-cors` fetch, a link that is followed):
    /// `Sec-Fetch-Site` says where the request comes from, `Sec-Fetch-Mode` how it was made.
    /// Node's fetch sends `Sec-Fetch-Mode: cors` by itself, and MCP clients run on it, so that
    /// alone is no browser; neither is `Sec-Fetch-Site: none`, which no web page can cause.
    static func isFromBrowser(fetchSite: String?, fetchMode: String?) -> Bool {
        if let site = fetchSite?.trimmingCharacters(in: .whitespaces).lowercased(), site != "none" { return true }
        if let mode = fetchMode?.trimmingCharacters(in: .whitespaces).lowercased(), mode != "cors" { return true }
        return false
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

/// Counts requests without the right token per client address: after `maxFailures` within
/// `window` seconds, requests from that address without the right token get 429 for
/// `blockDuration` seconds, without counting further. A request with the right token always
/// passes and changes nothing here: every program on this Mac comes from 127.0.0.1, and so does
/// everything a tunnel forwards, so a block of the address must not lock out a client that knows
/// the token. With a token of 256 random bits there is nothing to guess; the block keeps a
/// client that keeps trying from filling the log.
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

    /// Drops what no longer counts, so that many clients over a long time do not add up
    private mutating func forgetOld(now: TimeInterval) {
        guard failures.count + blockedUntil.count > 64 else { return }
        failures = failures.filter { _, times in times.contains { now - $0 < window } }
        blockedUntil = blockedUntil.filter { _, until in until > now }
    }
}

/// Keeps refused requests from filling the log: anyone who reaches the port can cause refusals,
/// as fast as the network carries them, and the log file has no limit. Of the refusals of one
/// kind (`key`, e.g. a client and why it was refused), one line per `interval` is written, and
/// at most `maxLines` lines per `interval` in all; the rest are counted, and the next line that
/// is written says how many were left out.
///
/// Times are seconds of any steady clock, passed by the caller. Not thread safe: the caller locks.
struct RemoteRefusalLog {
    var interval: TimeInterval = 60
    var maxLines = 20

    private struct Entry {
        /// when the last line of this kind was written
        var written: TimeInterval
        /// refusals of this kind left out since
        var leftOut: Int
    }

    private var entries: [String: Entry] = [:]
    private var windowStart = -TimeInterval.infinity
    private var linesInWindow = 0
    /// refusals left out that the next line counts as "other"
    private var otherLeftOut = 0

    /// The line to write for a refusal of kind `key`, or nil when it is only counted. `text`
    /// makes the line; it is called only for a line that is written.
    mutating func line(for key: String, now: TimeInterval, _ text: () -> String) -> String? {
        if let entry = entries[key], now - entry.written < interval {
            entries[key]?.leftOut += 1
            return nil
        }
        if now - windowStart >= interval {
            windowStart = now
            linesInWindow = 0
        }
        guard linesInWindow < maxLines else {
            otherLeftOut += 1
            return nil
        }
        linesInWindow += 1
        var notes: [String] = []
        if let leftOut = entries[key]?.leftOut, leftOut > 0 {
            notes.append("\(leftOut) more like it since the last such line")
        }
        if otherLeftOut > 0 {
            notes.append("\(otherLeftOut) other refusals not logged")
            otherLeftOut = 0
        }
        entries[key] = Entry(written: now, leftOut: 0)
        forgetOld(now: now)
        return notes.isEmpty ? text() : "\(text()) (\(notes.joined(separator: "; ")))"
    }

    /// Drops kinds whose last line is older than `interval`, counting what they left out as
    /// "other", so that many clients over a long time do not add up
    private mutating func forgetOld(now: TimeInterval) {
        guard entries.count > 64 else { return }
        for (key, entry) in entries where now - entry.written >= interval {
            otherLeftOut += entry.leftOut
            entries[key] = nil
        }
    }
}
