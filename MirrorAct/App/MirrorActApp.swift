// SPDX-License-Identifier: GPL-3.0-or-later
import AppKit
import SwiftUI

@main
struct MirrorActApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    /// The scene of the start window; AppKit saves the window's frame under this name
    static let launcherID = "launcher"

    var body: some Scene {
        Window("MirrorAct", id: Self.launcherID) {
            LauncherView()
        }
        .windowStyle(.hiddenTitleBar)
        .windowResizability(.contentSize)
        // As the test host the app opens no start window: it would be on the screen for the
        // whole test run, and AppKit would save its frame into the preferences of the installed
        // app, which the host shares its bundle identifier with. `.automatic` is what a scene
        // has without this modifier.
        .defaultLaunchBehavior(AppDelegate.isTesting ? .suppressed : .automatic)
        .commands { MirrorCommands() }

        Settings {
            SettingsView()
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    /// runs as the test host (scripts/test.sh): no start window, no receiver, no USB, no adb.
    /// XCTest is loaded with the app, so this already holds when the scenes are built.
    static var isTesting: Bool { NSClassFromString("XCTestCase") != nil }

    func applicationDidFinishLaunching(_ notification: Notification) {
        if Self.isTesting { return }
        if let index = CommandLine.arguments.firstIndex(of: "--render-test") {
            let dir = CommandLine.arguments.count > index + 1 ? CommandLine.arguments[index + 1] : NSTemporaryDirectory()
            RenderTest.run(into: URL(fileURLWithPath: dir))
            RenderTest.recordTest(into: URL(fileURLWithPath: dir)) { exit(0) }
            return
        }
        #if DEBUG
        if let index = CommandLine.arguments.firstIndex(of: "--showcase") {
            let dir = CommandLine.arguments.count > index + 1 ? CommandLine.arguments[index + 1] : NSTemporaryDirectory()
            MainActor.assumeIsolated { Showcase.export(to: URL(fileURLWithPath: dir)) }
            exit(0)
        }
        MainActor.assumeIsolated {
            Showcase.install()
            AndroidDebug.install()
        }
        #endif
        Log.info("MirrorAct starting")
        MainActor.assumeIsolated {
            AppModel.shared.start()
            // the remote API runs from here on whenever the settings say so
            RemoteAPIController.shared.activate()
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationWillTerminate(_ notification: Notification) {
        MainActor.assumeIsolated {
            RemoteAPIController.shared.deactivate()
            AppModel.shared.receiver.stop()
            AppModel.shared.stopAndroid()
        }
    }
}

struct MirrorCommands: Commands {
    @ObservedObject private var settings = AppSettings.shared
    @ObservedObject private var model = AppModel.shared

    private var mirror: MirrorWindowController? { MainActor.assumeIsolated { AppModel.shared.keyMirror } }

    var body: some Commands {
        CommandGroup(after: .newItem) {
            Button("Mirror iPhone or iPad …") { AppModel.shared.mirrorFirstAvailable() }
                .keyboardShortcut("n")
            Button("Edit Screenshot or Video …") { AppModel.shared.openEditorPanel() }
                .keyboardShortcut("e")
        }
        CommandMenu("Device") {
            Button("Save Screenshot") { mirror?.session.saveScreenshot(withFrame: settings.showFrame) }
                .keyboardShortcut("s")
            Button("Copy Screenshot") { mirror?.session.copyScreenshot(withFrame: settings.showFrame) }
                .keyboardShortcut("c", modifiers: [.command, .shift])
            Button("Start / Stop Recording") {
                mirror?.session.toggleRecording()
            }
            .keyboardShortcut("r")
            Toggle("Record with Device Frame", isOn: $settings.recordWithFrame)
            Divider()
            // only with the setting "Experimental features" (`FeatureGate`), and with them their
            // shortcuts
            let gated = settings.featureGate.menuItems
            if gated.contains(.copyText) {
                Button("Copy Text on Screen") { mirror?.session.copyText() }
                    .keyboardShortcut("t", modifiers: [.command, .option])
            }
            if gated.contains(.translate) {
                Toggle("Translate Text on Screen", isOn: Binding(
                    get: { model.keyMirrorIsTranslating },
                    set: { _ in MainActor.assumeIsolated { mirror?.session.toggleTranslation() } }))
                    .keyboardShortcut("t", modifiers: [.command, .shift])
            }
            if !gated.isEmpty {
                Divider()
            }
            Button("Control Device") { mirror?.toggleControl() }
                .keyboardShortcut("c", modifiers: [.command, .option])
            // only while the remote API runs (Settings → Remote, experimental)
            if settings.remoteAPIActive {
                Button("Stop Remote Control") {
                    MainActor.assumeIsolated {
                        if let mirror { mirror.stopRemoteControl() } else { RemoteAPIController.shared.stopRemoteControl() }
                    }
                }
            }
            Divider()
            Button("Larger") { mirror?.zoomIn() }
                .keyboardShortcut("+")
            Button("Smaller") { mirror?.zoomOut() }
                .keyboardShortcut("-")
            Button("Point-Perfect (as on the iPhone)") { mirror?.actualSize() }
                .keyboardShortcut("0")
            Button("Life-Size") { mirror?.lifeSize() }
                .keyboardShortcut("1")
            Button("Pixel-Perfect") { mirror?.pixelPerfect() }
                .keyboardShortcut("2")
            Button("Fit to Screen") { mirror?.fitToScreen() }
                .keyboardShortcut("9")
            Divider()
            Button("Present") { mirror?.togglePresentation() }
                .keyboardShortcut("f", modifiers: [.command, .control])
            Button("Style …") { mirror?.showStylePanel() }
                .keyboardShortcut("k")
            Toggle("Always Show Tools", isOn: $settings.alwaysShowTools)
            Toggle("Keep on Top", isOn: $settings.alwaysOnTop)
                .keyboardShortcut("t")
            Toggle("Also Above Full-Screen Apps", isOn: $settings.onTopEverywhere)
                .disabled(!settings.alwaysOnTop)
            Toggle("Show Device Frame", isOn: $settings.showFrame)
                .keyboardShortcut("f", modifiers: [.command, .shift])
            Toggle("Play Sound", isOn: Binding(
                get: { settings.playAudio },
                set: { value in
                    settings.playAudio = value
                    MainActor.assumeIsolated { AppModel.shared.keyMirror?.session.muted = !value }
                }))
        }
    }
}
