// SPDX-License-Identifier: GPL-3.0-or-later
import AppKit
import SwiftUI

/// Starts the app, or the test host. The host has the windows of the app but not its menu bar
/// icon: AppKit would store whether the icon shows in the preferences of the installed app, whose
/// bundle identifier the host shares, even while it is not in the menu bar. A scene can only be
/// left out by its app, as a list of scenes takes no `if`.
@main
enum MirrorActLaunch {
    /// whether the test host was started
    private(set) static var startedTestHost = false

    static func main() {
        if AppDelegate.isTesting {
            startedTestHost = true
            TestHostApp.main()
        } else {
            MirrorActApp.main()
        }
    }
}

struct MirrorActApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @ObservedObject private var settings = AppSettings.shared

    /// The scene of the start window; AppKit saves the window's frame under this name
    static let launcherID = "launcher"

    /// Whether the start window opens at launch: not for the test host, and not in menu bar mode,
    /// where the menu bar icon shows what it holds
    static func opensStartWindowAtLaunch(testing: Bool, menuBarMode: Bool) -> Bool {
        !testing && !menuBarMode
    }

    /// A binding that passes on only what changes its value. The menu bar icon writes back
    /// whether it is in the menu bar each time SwiftUI updates the scenes, also when nothing
    /// changed; the setting would announce that as a change and have the scenes updated again,
    /// for ever.
    static func changesOnly(_ binding: Binding<Bool>) -> Binding<Bool> {
        Binding(get: { binding.wrappedValue },
                set: { value in if value != binding.wrappedValue { binding.wrappedValue = value } })
    }

    var body: some Scene {
        WindowScenes(opensStartWindow: Self.opensStartWindowAtLaunch(testing: AppDelegate.isTesting,
                                                                     menuBarMode: settings.menuBarMode))

        // Menu bar mode: the icon is there while the setting is on. Taking it out of the menu bar
        // (⌘-drag) turns the setting off, and with it the Dock icon comes back.
        MenuBarExtra(isInserted: Self.changesOnly($settings.menuBarMode)) {
            MenuBarView()
        } label: {
            Image(systemName: "iphone")
                .accessibilityLabel(Text(verbatim: "MirrorAct"))
        }
        .menuBarExtraStyle(.window)
    }
}

/// The app as the host of the tests (scripts/test.sh): its windows, none of them open at launch
struct TestHostApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    var body: some Scene {
        WindowScenes(opensStartWindow: MirrorActApp.opensStartWindowAtLaunch(testing: true, menuBarMode: false))
    }
}

/// The start window, the menu bar's commands and Settings
struct WindowScenes: Scene {
    let opensStartWindow: Bool

    var body: some Scene {
        Window("MirrorAct", id: MirrorActApp.launcherID) {
            LauncherView()
        }
        .windowStyle(.hiddenTitleBar)
        .windowResizability(.contentSize)
        // As the test host the app opens no start window: it would be on the screen for the
        // whole test run, and AppKit would save its frame into the preferences of the installed
        // app, which the host shares its bundle identifier with. `.automatic` is what a scene
        // has without this modifier.
        .defaultLaunchBehavior(opensStartWindow ? .automatic : .suppressed)
        // nor does it bring back a start window that was open when the app ended
        .restorationBehavior(opensStartWindow ? .automatic : .disabled)
        .commands { MirrorCommands() }

        Settings {
            SettingsView()
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    /// runs as the test host (scripts/test.sh): no start window, no menu bar icon, no receiver,
    /// no USB, no adb. XCTest is loaded with the app, so this already holds when it starts.
    static var isTesting: Bool { NSClassFromString("XCTestCase") != nil }

    func applicationWillFinishLaunching(_ notification: Notification) {
        if Self.isTesting { return }
        // in menu bar mode the Dock icon goes before the app is done launching
        MainActor.assumeIsolated { MenuBarMode.shared.start() }
    }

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
