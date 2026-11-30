// SPDX-License-Identifier: GPL-3.0-or-later
import XCTest
@testable import MirrorAct

/// The remote API as the settings run it: the controller starts, stops and restarts a real server
/// on loopback, port 0, with a token store in memory; never the user's keychain, and no window.
/// The last tests go through the real device toolbox, with no device connected.
final class RemoteAPIControllerTests: RemoteServerTestCase {
    /// A token store in memory that counts how often it is asked
    private final class TokenBox: @unchecked Sendable {
        var lookup: RemoteTokenStore.Lookup
        var loads = 0
        var saved: [String] = []
        /// a load waits for it, as the keychain does while macOS asks the user
        var gate: DispatchSemaphore?
        private(set) var loadedOnMainThread: Bool?

        init(_ lookup: RemoteTokenStore.Lookup = .missing) {
            self.lookup = lookup
        }

        var store: RemoteTokenStore {
            RemoteTokenStore(load: {
                self.loadedOnMainThread = Thread.isMainThread
                _ = self.gate?.wait(timeout: .now() + 10)
                self.loads += 1
                return self.lookup
            }, save: { token in
                self.saved.append(token)
                self.lookup = .found(token)
                return true
            })
        }
    }

    /// A controller of the test's own on the tests' settings: off, port 0 (any free port), this
    /// Mac only. Everything is put back when the test ends.
    @MainActor
    private func makeController(tokens: TokenBox = TokenBox(), toolbox: RemoteToolbox = FakeToolbox(),
                                sessions: @escaping () -> [MirrorSession] = { [] },
                                indicator: TimeInterval = 10) -> RemoteAPIController {
        let settings = AppSettings.shared
        let saved = (settings.experimentalFeatures, settings.remoteAPIEnabled, settings.remoteAPIPort,
                     settings.remoteAPINetwork)
        settings.remoteAPIEnabled = false
        settings.remoteAPIPort = 0
        settings.remoteAPINetwork = false
        let controller = RemoteAPIController(settings: settings, toolbox: toolbox, tokens: tokens.store,
                                             sessions: sessions, indicatorDuration: indicator)
        addTeardownBlock { @MainActor in
            controller.deactivate()
            await controller.server.waitUntilStopped()
            settings.experimentalFeatures = saved.0
            settings.remoteAPIEnabled = saved.1
            settings.remoteAPIPort = saved.2
            settings.remoteAPINetwork = saved.3
        }
        return controller
    }

    @MainActor
    private func waitUntil(_ what: String, timeout: TimeInterval = 5, _ condition: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() {
            guard Date() < deadline else { throw RemoteTestError.timeout(what) }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
    }

    /// The port of the controller's server, once it has the token (read on another thread) and
    /// listens
    @MainActor
    private func waitUntilListening(_ controller: RemoteAPIController) async throws -> UInt16 {
        try await waitUntil("the server starts") { controller.state != .stopped }
        return try await waitUntilListening(controller.server)
    }

    // MARK: The settings

    @MainActor
    func testTheConfigurationFollowsTheSettings() {
        typealias Wanted = RemoteAPIController.Wanted
        let on = Wanted(experimental: true, enabled: true, port: 8790, network: false)
        let local = RemoteAPIController.configuration(for: on, token: "t")
        XCTAssertEqual(local, .init(port: 8790, networkAccess: .loopback, token: "t"))
        var network = on
        network.network = true
        XCTAssertEqual(RemoteAPIController.configuration(for: network, token: "t")?.networkAccess, .allInterfaces)
        var port = on
        port.port = 9001
        XCTAssertEqual(RemoteAPIController.configuration(for: port, token: "t")?.port, 9001)
        // a port no listener can have (from a hand-edited preference) falls back to the default
        port.port = 70000
        XCTAssertEqual(RemoteAPIController.configuration(for: port, token: "t")?.port, 8790)
        port.port = -1
        XCTAssertEqual(RemoteAPIController.configuration(for: port, token: "t")?.port, 8790)
        // off, or without "Experimental features", nothing runs
        XCTAssertNil(RemoteAPIController.configuration(for: Wanted(experimental: true, enabled: false, port: 8790,
                                                                    network: false), token: "t"))
        XCTAssertNil(RemoteAPIController.configuration(for: Wanted(experimental: false, enabled: true, port: 8790,
                                                                    network: true), token: "t"))
    }

    #if DEBUG
    /// A debug build takes a token given at launch instead of the keychain's, and keeps it in
    /// memory only
    @MainActor
    func testADebugBuildTakesATokenGivenAtLaunch() {
        let store = RemoteAPIController.tokenStore(launchArguments: ["remoteAPIToken": "mirroract_lab"])
        XCTAssertEqual(store.load(), .found("mirroract_lab"))
        XCTAssertTrue(store.save("mirroract_new"))
        XCTAssertEqual(store.load(), .found("mirroract_new"))
        XCTAssertEqual(RemoteAPIController.tokenStore(launchArguments: ["remoteAPIToken": "mirroract_lab"]).load(),
                       .found("mirroract_lab"), "nothing was stored")
    }
    #endif

    /// Turned on in Settings → Remote, but "Experimental features" is off: no server, and the
    /// keychain is not even asked
    @MainActor
    func testTheServerDoesNotRunWithExperimentalFeaturesOff() async throws {
        let tokens = TokenBox()
        let controller = makeController(tokens: tokens)
        setExperimentalFeatures(false)
        AppSettings.shared.remoteAPIEnabled = true
        controller.activate()
        try await Task.sleep(nanoseconds: 200_000_000)
        XCTAssertEqual(controller.state, .stopped)
        XCTAssertNil(controller.server.configuration)
        XCTAssertEqual(tokens.loads, 0)
        XCTAssertNil(controller.token)

        // the setting comes on: the server starts; it goes off: the server stops
        AppSettings.shared.experimentalFeatures = true
        _ = try await waitUntilListening(controller)
        AppSettings.shared.experimentalFeatures = false
        XCTAssertEqual(controller.state, .stopped)
    }

    /// The first time the API is turned on, a token is made and stored; requests need it
    @MainActor
    func testTurningTheAPIOnMakesATokenAndListens() async throws {
        let tokens = TokenBox()
        let controller = makeController(tokens: tokens)
        setExperimentalFeatures(true)
        controller.activate()
        XCTAssertEqual(controller.state, .stopped)
        XCTAssertEqual(tokens.loads, 0, "the keychain is asked only once the API is on")

        AppSettings.shared.remoteAPIEnabled = true
        let port = try await waitUntilListening(controller)
        let token = try XCTUnwrap(controller.token)
        XCTAssertTrue(token.hasPrefix(RemoteToken.prefix), token)
        XCTAssertEqual(tokens.saved, [token])
        XCTAssertEqual(controller.server.configuration?.networkAccess, .loopback)
        try await assertEqual(try await send("GET", "/v1", port: port, token: token).status, 200)
        try await assertEqual(try await send("GET", "/v1", port: port, token: nil).status, 401)
        try await assertEqual(try await send("GET", "/v1", port: port, token: Self.token).status, 401)

        // turned off: the port closes
        AppSettings.shared.remoteAPIEnabled = false
        XCTAssertEqual(controller.state, .stopped)
        await controller.server.waitUntilStopped()
        do {
            _ = try await send("GET", "/v1", port: port, token: token)
            XCTFail("the server still answered")
        } catch {}

        // on again: the same token, read once
        AppSettings.shared.remoteAPIEnabled = true
        _ = try await waitUntilListening(controller)
        XCTAssertEqual(controller.token, token)
        XCTAssertEqual(tokens.saved, [token])
        XCTAssertEqual(tokens.loads, 1)
    }

    /// At launch the keychain may ask the user for the token first (an item that another build of
    /// MirrorAct wrote, a locked keychain): it is read on another thread, so that the app is not
    /// held while the question is up, and the server starts once it is answered
    @MainActor
    func testTheTokenIsReadOffTheMainThread() async throws {
        let tokens = TokenBox(.found("mirroract_stored"))
        let gate = DispatchSemaphore(value: 0)
        tokens.gate = gate
        addTeardownBlock { gate.signal() }
        let controller = makeController(tokens: tokens)
        setExperimentalFeatures(true)
        AppSettings.shared.remoteAPIEnabled = true
        let started = Date()
        controller.activate()
        XCTAssertLessThan(Date().timeIntervalSince(started), 1, "the app waited for the keychain")
        try await Task.sleep(nanoseconds: 200_000_000)
        XCTAssertEqual(controller.state, .stopped)
        XCTAssertNil(controller.token)
        // the settings change meanwhile: the keychain is still asked once
        AppSettings.shared.remoteAPIEnabled = false
        AppSettings.shared.remoteAPIEnabled = true

        gate.signal()
        let port = try await waitUntilListening(controller)
        XCTAssertEqual(controller.token, "mirroract_stored")
        XCTAssertEqual(tokens.loads, 1)
        XCTAssertEqual(tokens.loadedOnMainThread, false)
        try await assertEqual(try await send("GET", "/v1", port: port, token: "mirroract_stored").status, 200)
    }

    /// Turned off while the keychain is read: the server does not start when it answers
    @MainActor
    func testTheServerStaysOffWhenTurnedOffWhileTheTokenIsRead() async throws {
        let tokens = TokenBox(.found("mirroract_stored"))
        let gate = DispatchSemaphore(value: 0)
        tokens.gate = gate
        addTeardownBlock { gate.signal() }
        let controller = makeController(tokens: tokens)
        setExperimentalFeatures(true)
        AppSettings.shared.remoteAPIEnabled = true
        controller.activate()
        AppSettings.shared.remoteAPIEnabled = false
        gate.signal()
        try await waitUntil("the token is read") { controller.token != nil }
        try await Task.sleep(nanoseconds: 200_000_000)
        XCTAssertEqual(controller.state, .stopped)
        XCTAssertNil(controller.server.configuration)
    }

    @MainActor
    func testAStoredTokenIsUsed() async throws {
        let controller = makeController(tokens: TokenBox(.found("mirroract_stored")))
        setExperimentalFeatures(true)
        AppSettings.shared.remoteAPIEnabled = true
        controller.activate()
        let port = try await waitUntilListening(controller)
        XCTAssertEqual(controller.token, "mirroract_stored")
        try await assertEqual(try await send("GET", "/v1", port: port, token: "mirroract_stored").status, 200)
    }

    /// A new token replaces the old one at once, without closing the port
    @MainActor
    func testANewTokenReplacesTheOldOne() async throws {
        let tokens = TokenBox(.found("mirroract_old"))
        let controller = makeController(tokens: tokens)
        setExperimentalFeatures(true)
        AppSettings.shared.remoteAPIEnabled = true
        controller.activate()
        let port = try await waitUntilListening(controller)

        controller.newToken()
        let fresh = try XCTUnwrap(controller.token)
        XCTAssertNotEqual(fresh, "mirroract_old")
        XCTAssertEqual(tokens.saved, [fresh])
        XCTAssertEqual(controller.state, .listening(port: port))
        try await assertEqual(try await send("GET", "/v1", port: port, token: "mirroract_old").status, 401)
        try await assertEqual(try await send("GET", "/v1", port: port, token: fresh).status, 200)
    }

    /// A token the keychain does not hand out is not replaced behind the user's back: the server
    /// stays off until the user makes a new one
    @MainActor
    func testAnUnreadableTokenKeepsTheServerOffUntilANewOne() async throws {
        let tokens = TokenBox(.unreadable)
        let controller = makeController(tokens: tokens)
        setExperimentalFeatures(true)
        AppSettings.shared.remoteAPIEnabled = true
        controller.activate()
        try await Task.sleep(nanoseconds: 200_000_000)
        XCTAssertEqual(controller.state, .stopped)
        XCTAssertEqual(controller.tokenProblem, .unreadable)
        XCTAssertNil(controller.token)
        XCTAssertEqual(tokens.saved, [])

        controller.newToken()
        let port = try await waitUntilListening(controller)
        XCTAssertNil(controller.tokenProblem)
        try await assertEqual(try await send("GET", "/v1", port: port, token: try XCTUnwrap(controller.token)).status, 200)
    }

    /// "Stop Remote Control" turns the API off, as the switch in the settings does
    @MainActor
    func testStopRemoteControlTurnsTheAPIOff() async throws {
        let controller = makeController()
        setExperimentalFeatures(true)
        AppSettings.shared.remoteAPIEnabled = true
        controller.activate()
        _ = try await waitUntilListening(controller)
        controller.stopRemoteControl()
        XCTAssertFalse(AppSettings.shared.remoteAPIEnabled)
        XCTAssertEqual(controller.state, .stopped)
    }

    @MainActor
    func testDeactivatingStopsTheServerAndNoLongerFollowsTheSettings() async throws {
        let controller = makeController()
        setExperimentalFeatures(true)
        AppSettings.shared.remoteAPIEnabled = true
        controller.activate()
        _ = try await waitUntilListening(controller)
        controller.deactivate()
        XCTAssertEqual(controller.state, .stopped)
        AppSettings.shared.remoteAPIEnabled = false
        AppSettings.shared.remoteAPIEnabled = true
        try await Task.sleep(nanoseconds: 200_000_000)
        XCTAssertEqual(controller.state, .stopped)
    }

    // MARK: The indicator

    /// A call on a device shows in its window for a while; listing the devices acts on none, and
    /// turning the API off ends it at once
    @MainActor
    func testACallShowsInTheWindowOfItsDevice() async throws {
        let first = MirrorSession(id: "usb:first", kind: .cable, deviceName: "iPhone", modelIdentifier: "iPhone14,2",
                                  muted: true)
        let second = MirrorSession(id: "android:second", kind: .android, deviceName: "Phone",
                                   modelIdentifier: "android", muted: true)
        var sessions = [first, second]
        let controller = makeController(sessions: { sessions }, indicator: 0.5)
        setExperimentalFeatures(true)
        AppSettings.shared.remoteAPIEnabled = true
        controller.activate()
        let port = try await waitUntilListening(controller)
        let token = try XCTUnwrap(controller.token)

        try await assertEqual(try await send("GET", "/v1/devices", port: port, token: token).status, 200)
        try await Task.sleep(nanoseconds: 200_000_000)
        XCTAssertFalse(first.isRemotelyControlled)
        XCTAssertFalse(second.isRemotelyControlled)

        try await assertEqual(try await post("/v1/devices/usb:first/tap", port: port, json: ["x": 1, "y": 1],
                                             token: token).status, 200)
        try await waitUntil("the first window shows the call") { first.isRemotelyControlled }
        XCTAssertFalse(second.isRemotelyControlled)
        // and goes once the time is up
        try await waitUntil("the indicator goes") { !first.isRemotelyControlled }

        // "current" with one device mirrored is that device
        sessions = [second]
        try await assertEqual(try await post("/v1/devices/current/swipe", port: port,
                                             json: ["fromX": 1, "fromY": 1, "toX": 2, "toY": 2], token: token).status, 200)
        try await waitUntil("the second window shows the call") { second.isRemotelyControlled }
        AppSettings.shared.remoteAPIEnabled = false
        XCTAssertFalse(second.isRemotelyControlled)
    }

    /// A call that ends after "Stop Remote Control" (it was cancelled, or ended anyway) does not
    /// bring the badge back: the window has just said that remote control is off
    @MainActor
    func testACallThatEndsAfterTheAPIWasTurnedOffIsNotShown() async throws {
        let session = MirrorSession(id: "usb:first", kind: .cable, deviceName: "iPhone", modelIdentifier: "iPhone14,2",
                                    muted: true)
        let toolbox = FakeToolbox()
        toolbox.answer { name, _ in
            // ends when it is cancelled, or after a while
            try? await Task.sleep(nanoseconds: 300_000_000)
            return .text("\(name) done")
        }
        let controller = makeController(toolbox: toolbox, sessions: { [session] }, indicator: 10)
        setExperimentalFeatures(true)
        AppSettings.shared.remoteAPIEnabled = true
        controller.activate()
        let port = try await waitUntilListening(controller)
        let token = try XCTUnwrap(controller.token)
        let call = Task { try? await self.post("/v1/devices/usb:first/tap", port: port, json: ["x": 1, "y": 1], token: token) }
        try await waitUntil("the call runs") { toolbox.calls.count == 1 }
        controller.stopRemoteControl()
        _ = await call.value
        try await Task.sleep(nanoseconds: 600_000_000)
        XCTAssertFalse(session.isRemotelyControlled)
    }

    // MARK: The log

    /// The log keeps the reason of a failed call without the text read from the device's screen,
    /// which the caller gets in the answer
    func testTheLogKeepsNoTextFromTheScreen() {
        let reason = RemoteAPIController.loggedReason
        XCTAssertEqual(reason("2 lines match \"Code\": \"Your code is 123456\" at 10, 20; \"Code: 99\" at 30, 40. Tap one of them by its position."),
                       "2 lines match \"…\"")
        XCTAssertEqual(reason("No line on the screen reads or contains \"Balance\". read_text lists the text on the screen."),
                       "No line on the screen reads or contains \"…\". read_text lists the text on the screen.")
        XCTAssertEqual(reason("The agent on iPhone could not read the elements: element \"Secret\" is gone"),
                       "The agent on iPhone could not read the elements")
        XCTAssertEqual(reason("uiautomator on Pixel gave no hierarchy: <node text=\"hello"),
                       "uiautomator on Pixel gave no hierarchy")
        XCTAssertEqual(reason("The agent could not be started on the device:\nerror: something"),
                       "The agent could not be started on the device:")
        // a quote that does not end, curly quotes, and a long message
        XCTAssertEqual(reason("No line reads \"Code: 1234"), "No line reads …")
        XCTAssertEqual(reason("Xcode doesn’t know “Anna’s iPhone” yet."), "Xcode doesn’t know “…” yet.")
        XCTAssertEqual(reason(String(repeating: "a", count: 300)), String(repeating: "a", count: 120) + "…")
        XCTAssertEqual(reason("Phone is still connecting. Try again in a moment."),
                       "Phone is still connecting. Try again in a moment.")
    }

    // MARK: End to end

    /// The real server and the real toolbox of the app, with no device: list_devices answers over
    /// REST and over MCP
    @MainActor
    func testListDevicesAnswersThroughTheRealToolbox() async throws {
        let controller = makeController(toolbox: DeviceToolbox())
        setExperimentalFeatures(true)
        AppSettings.shared.remoteAPIEnabled = true
        controller.activate()
        let port = try await waitUntilListening(controller)
        let token = try XCTUnwrap(controller.token)

        let rest = try await send("GET", "/v1/devices", port: port, token: token)
        XCTAssertEqual(rest.status, 200)
        XCTAssertEqual(rest.json?["devices"], .array([]), String(decoding: rest.body, as: UTF8.self))

        let mcp = try await post("/mcp", port: port, json: [
            "jsonrpc": "2.0", "id": 1, "method": "tools/call",
            "params": ["name": "list_devices", "arguments": [:]],
        ], token: token, headers: ["Accept": "application/json, text/event-stream"])
        XCTAssertEqual(mcp.status, 200)
        let result = try XCTUnwrap(mcp.json?["result"], String(decoding: mcp.body, as: UTF8.self))
        XCTAssertNotEqual(result["isError"], .bool(true))
        XCTAssertEqual(result["structuredContent"]?["devices"], .array([]))
    }
}
