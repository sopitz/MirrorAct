// SPDX-License-Identifier: GPL-3.0-or-later
import XCTest
@testable import MirrorAct

/// The settings of the remote API, the gate it is behind and its token. Opens no window and
/// touches no item of the user's keychain.
@MainActor
final class RemoteSettingsTests: XCTestCase {
    private var settings: AppSettings { .shared }

    // MARK: Settings

    /// Off, port 8790, this Mac only: what a user who never opened Settings → Remote has
    func testTheSettingsHaveSafeDefaults() throws {
        let suite = try XCTUnwrap(UserDefaults(suiteName: try XCTUnwrap(AppSettings.testSuiteName)))
        let keys = ["remoteAPIEnabled", "remoteAPIPort", "remoteAPINetwork"]
        let stored = keys.map { suite.object(forKey: $0) }
        defer { zip(keys, stored).forEach { suite.set($1, forKey: $0) } }
        keys.forEach(suite.removeObject(forKey:))

        XCTAssertEqual(settings.defaults.object(forKey: "remoteAPIEnabled") as? Bool, false)
        XCTAssertEqual(settings.defaults.object(forKey: "remoteAPIPort") as? Int, 8790)
        XCTAssertEqual(settings.defaults.object(forKey: "remoteAPINetwork") as? Bool, false)
        XCTAssertEqual(AppSettings.defaultRemoteAPIPort, 8790)
    }

    /// What is changed ends up in the tests' own settings, where the next start reads it
    func testTheSettingsAreStored() throws {
        let suite = try XCTUnwrap(UserDefaults(suiteName: try XCTUnwrap(AppSettings.testSuiteName)))
        let before = (settings.remoteAPIEnabled, settings.remoteAPIPort, settings.remoteAPINetwork)
        defer {
            settings.remoteAPIEnabled = before.0
            settings.remoteAPIPort = before.1
            settings.remoteAPINetwork = before.2
        }
        settings.remoteAPIEnabled = true
        settings.remoteAPIPort = 9123
        settings.remoteAPINetwork = true
        XCTAssertEqual(suite.object(forKey: "remoteAPIEnabled") as? Bool, true)
        XCTAssertEqual(suite.object(forKey: "remoteAPIPort") as? Int, 9123)
        XCTAssertEqual(suite.object(forKey: "remoteAPINetwork") as? Bool, true)
        // the token is not among them
        let domain = try XCTUnwrap(suite.persistentDomain(forName: try XCTUnwrap(AppSettings.testSuiteName)))
        XCTAssertFalse(domain.keys.contains { $0.localizedCaseInsensitiveContains("token") }, "\(domain.keys)")
    }

    // MARK: The gate

    func testTheGateAllowsTheRemoteAPIOnlyWithExperimentalFeatures() {
        XCTAssertFalse(FeatureGate(experimental: false).allows(.remoteAPI))
        XCTAssertTrue(FeatureGate(experimental: true).allows(.remoteAPI))
    }

    /// Turned on in Settings → Remote is not enough: with "Experimental features" off it does not run
    func testTheRemoteAPIIsActiveOnlyWhenTurnedOnAndAllowed() {
        let before = (settings.remoteAPIEnabled, settings.experimentalFeatures)
        defer {
            settings.remoteAPIEnabled = before.0
            settings.experimentalFeatures = before.1
        }
        for (experimental, enabled, active) in [(false, false, false), (false, true, false),
                                                (true, false, false), (true, true, true)] {
            settings.experimentalFeatures = experimental
            settings.remoteAPIEnabled = enabled
            XCTAssertEqual(settings.remoteAPIActive, active, "experimental \(experimental), enabled \(enabled)")
        }
    }

    // MARK: The token

    func testATokenIsLongRandomAndFitsInAHeader() throws {
        let tokens = (0..<50).map { _ in RemoteToken.generate() }
        XCTAssertEqual(Set(tokens).count, tokens.count)
        let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_")
        for token in tokens {
            XCTAssertTrue(token.hasPrefix("mirroract_"), token)
            let body = String(token.dropFirst("mirroract_".count))
            // 32 bytes in base64url without padding
            XCTAssertEqual(body.count, 43, token)
            XCTAssertTrue(body.unicodeScalars.allSatisfy(allowed.contains), token)
            var base64 = body.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
            base64 += String(repeating: "=", count: (4 - base64.count % 4) % 4)
            XCTAssertEqual(try XCTUnwrap(Data(base64Encoded: base64)).count, 32, token)
        }
    }

    func testBase64URLUsesNoCharactersAShellOrAURLWouldChange() {
        XCTAssertEqual(RemoteToken.base64url(Data([0xFB, 0xFF, 0xBF])), "-_-_")
        XCTAssertEqual(RemoteToken.base64url(Data([0x01])), "AQ")
    }

    /// The tests' token is filed under a name of its own, never under the app's
    func testTheTestsKeepTheirTokenApartFromTheUsers() {
        XCTAssertTrue(RemoteTokenStore.service.hasSuffix(".remote-api.tests"), RemoteTokenStore.service)
        XCTAssertNotEqual(RemoteTokenStore.service, KeychainStore.service)
    }

    func testAStoreInMemoryKeepsWhatItIsGiven() {
        let empty = RemoteTokenStore.memory()
        XCTAssertEqual(empty.load(), .missing)
        XCTAssertTrue(empty.save("mirroract_a"))
        XCTAssertEqual(empty.load(), .found("mirroract_a"))
        XCTAssertEqual(RemoteTokenStore.memory("given").load(), .found("given"))
    }

    /// The keychain under the tests' service name, with an account of this test alone. Skipped
    /// where the keychain cannot be used (a machine without a login session, for example).
    func testTheKeychainKeepsAndReplacesTheToken() throws {
        let account = "test-" + UUID().uuidString.lowercased()
        let store = RemoteTokenStore.keychain(service: RemoteTokenStore.service, account: account)
        defer { RemoteTokenStore.removeKeychainItem(service: RemoteTokenStore.service, account: account) }
        XCTAssertEqual(store.load(), .missing)
        try XCTSkipUnless(store.save("mirroract_first"), "the keychain of this machine cannot be used")
        XCTAssertEqual(store.load(), .found("mirroract_first"))
        XCTAssertTrue(store.save("mirroract_second"))
        XCTAssertEqual(store.load(), .found("mirroract_second"))
        XCTAssertTrue(RemoteTokenStore.removeKeychainItem(service: RemoteTokenStore.service, account: account))
        XCTAssertEqual(store.load(), .missing)
    }
}
