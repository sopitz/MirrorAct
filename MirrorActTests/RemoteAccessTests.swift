// SPDX-License-Identifier: GPL-3.0-or-later
import XCTest
@testable import MirrorAct

/// The token, the Origin check and the count of failed logins, without a network
final class RemoteAccessTests: XCTestCase {
    func testTheBearerTokenIsTakenFromTheHeader() {
        XCTAssertEqual(RemoteAccess.bearerToken(in: "Bearer abc"), "abc")
        XCTAssertEqual(RemoteAccess.bearerToken(in: "bearer   abc "), "abc")
        XCTAssertNil(RemoteAccess.bearerToken(in: "Basic YTpi"))
        XCTAssertNil(RemoteAccess.bearerToken(in: "Bearer"))
        XCTAssertNil(RemoteAccess.bearerToken(in: "abc"))
        XCTAssertNil(RemoteAccess.bearerToken(in: nil))
    }

    func testOnlyTheTokenItselfIsAccepted() {
        let access = RemoteAccess(token: "s3cret-token")
        XCTAssertTrue(access.accepts("s3cret-token"))
        XCTAssertFalse(access.accepts("s3cret-toke"))
        XCTAssertFalse(access.accepts("s3cret-token2"))
        XCTAssertFalse(access.accepts("S3CRET-TOKEN"))
        XCTAssertFalse(access.accepts(""))
        XCTAssertFalse(access.accepts(nil))
    }

    func testWithoutATokenNothingIsAccepted() {
        let access = RemoteAccess(token: "")
        XCTAssertFalse(access.accepts(""))
        XCTAssertFalse(access.accepts("anything"))
    }

    func testOnlyAllowedOriginsPass() {
        XCTAssertFalse(RemoteAccess(token: "t").allows(origin: "http://localhost:5173"))
        XCTAssertFalse(RemoteAccess(token: "t").allows(origin: "null"))
        let access = RemoteAccess(token: "t", allowedOrigins: ["http://localhost:5173/"])
        XCTAssertTrue(access.allows(origin: "http://localhost:5173"))
        XCTAssertTrue(access.allows(origin: "HTTP://LOCALHOST:5173"))
        XCTAssertFalse(access.allows(origin: "http://localhost:5174"))
        XCTAssertFalse(access.allows(origin: "https://localhost:5173"))
    }

    func testTenFailuresWithinAMinuteBlockTheClientForAMinute() {
        var throttle = RemoteLoginThrottle()
        for second in 0..<9 {
            XCTAssertFalse(throttle.recordFailure(of: "10.0.0.2", now: Double(second)))
            XCTAssertNil(throttle.wait(for: "10.0.0.2", now: Double(second)))
        }
        XCTAssertTrue(throttle.recordFailure(of: "10.0.0.2", now: 9))
        XCTAssertEqual(throttle.wait(for: "10.0.0.2", now: 9), 60)
        XCTAssertEqual(throttle.wait(for: "10.0.0.2", now: 68.5), 0.5)
        // another client is not affected
        XCTAssertNil(throttle.wait(for: "10.0.0.3", now: 10))
        XCTAssertNil(throttle.wait(for: "10.0.0.2", now: 69))
        // and the count starts over
        XCTAssertFalse(throttle.recordFailure(of: "10.0.0.2", now: 70))
    }

    func testFailuresFurtherApartThanAMinuteDoNotAddUp() {
        var throttle = RemoteLoginThrottle()
        for minute in 0..<20 {
            XCTAssertFalse(throttle.recordFailure(of: "10.0.0.2", now: Double(minute) * 7))
        }
        XCTAssertNil(throttle.wait(for: "10.0.0.2", now: 140))
    }

    func testASuccessForgetsTheFailures() {
        var throttle = RemoteLoginThrottle()
        for second in 0..<9 {
            _ = throttle.recordFailure(of: "10.0.0.2", now: Double(second))
        }
        throttle.recordSuccess(of: "10.0.0.2")
        XCTAssertFalse(throttle.recordFailure(of: "10.0.0.2", now: 10))
    }

    func testManyClientsAreForgottenOnceTheyNoLongerCount() {
        var throttle = RemoteLoginThrottle()
        for client in 0..<200 {
            _ = throttle.recordFailure(of: "10.0.\(client / 256).\(client % 256)", now: 0)
        }
        // long after, one more failure clears what no longer counts; nobody is blocked
        XCTAssertFalse(throttle.recordFailure(of: "10.1.0.1", now: 1000))
        XCTAssertNil(throttle.wait(for: "10.0.0.1", now: 1000))
    }
}
