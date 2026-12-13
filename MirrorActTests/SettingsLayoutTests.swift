// SPDX-License-Identifier: GPL-3.0-or-later
import AppKit
import SwiftUI
import XCTest
@testable import MirrorAct

/// Settings on small screens (issue #14: MacBook Air 13" with 1470 × 956)
@MainActor
final class SettingsLayoutTests: XCTestCase {
    /// visible height at 1470 × 956: minus the menu bar with Notch
    private let smallScreen: CGFloat = 956 - 37
    private let largeScreen: CGFloat = 1692 - 25

    func testGeneralFitsOnSmallScreen() {
        let height = pageHeight(GeneralSettingsView(), visibleHeight: smallScreen)
        XCTAssertLessThanOrEqual(height + SettingsView.windowChrome, smallScreen)
    }

    func testStyleFitsOnSmallScreen() {
        let height = pageHeight(DesignSettingsView(), visibleHeight: smallScreen)
        XCTAssertLessThanOrEqual(height + SettingsView.windowChrome, smallScreen)
    }

    func testTextFitsOnSmallScreen() {
        let height = pageHeight(TextSettingsView(), visibleHeight: smallScreen)
        XCTAssertLessThanOrEqual(height + SettingsView.windowChrome, smallScreen)
    }

    /// the longest the text page gets: a service with address, key and all its lines
    func testTextWithALanguageModelServiceFitsOnSmallScreen() {
        let settings = AppSettings.shared
        let engine = settings.translationEngine, provider = settings.llmProvider
        defer {
            settings.translationEngine = engine
            settings.llmProvider = provider
        }
        settings.translationEngine = "llm"
        settings.llmProvider = LLMProvider.custom.id
        let height = pageHeight(TextSettingsView(), visibleHeight: smallScreen)
        XCTAssertLessThanOrEqual(height + SettingsView.windowChrome, smallScreen)
    }

    /// the remote page at its longest: the API on, with the token and the setup of clients
    func testRemoteFitsOnSmallScreen() {
        let settings = AppSettings.shared
        let enabled = settings.remoteAPIEnabled
        defer { settings.remoteAPIEnabled = enabled }
        settings.remoteAPIEnabled = true
        let height = pageHeight(RemoteSettingsView(preview: Self.remotePreview), visibleHeight: smallScreen)
        XCTAssertLessThanOrEqual(height + SettingsView.windowChrome, smallScreen)
    }

    /// the remote page as the README picture shows it, with a made-up token
    private static let remotePreview = RemoteSettingsView.Preview(port: 8790, network: true,
                                                                   state: .listening(port: 8790),
                                                                   token: RemoteToken.generate())

    /// on large screens everything stays visible without scrolling
    func testPagesKeepTheirFullHeightOnLargeScreens() {
        XCTAssertEqual(pageHeight(GeneralSettingsView(), visibleHeight: largeScreen),
                       naturalHeight(GeneralSettingsView()), accuracy: 1)
        XCTAssertEqual(pageHeight(DesignSettingsView(), visibleHeight: largeScreen),
                       naturalHeight(DesignSettingsView()), accuracy: 1)
        XCTAssertEqual(pageHeight(RemoteSettingsView(preview: Self.remotePreview), visibleHeight: largeScreen),
                       naturalHeight(RemoteSettingsView(preview: Self.remotePreview)), accuracy: 1)
    }

    /// windowChrome must cover the title bar and toolbar of the real settings window
    func testWindowChromeCoversTheRealSettingsWindow() throws {
        let window = try openSettingsWindow()
        defer { window.close() }
        let chrome = window.frame.height - window.contentLayoutRect.height
        XCTAssertGreaterThan(chrome, 0)
        XCTAssertLessThanOrEqual(chrome, SettingsView.windowChrome)
    }

    // MARK: The Text page in every language

    /// Each menu button shows its whole choice, in every language of the app and for every
    /// service: in German, "Übersetzen mit" read "Ein Sprachmodell-Dienst, mit eigenem API-…".
    /// The language chosen is the one with the longest name of those that need Apple Intelligence.
    func testTheTextPageShowsEveryChoiceInFull() throws {
        let name = chosenLanguage.name
        try forEachTextPage { page, situation in
            let menus = try page.menuButtons()
            XCTAssertGreaterThanOrEqual(menus.count, 2, situation)
            // the button shows the language's name; the note “needs Apple Intelligence” is in the
            // menu and in a line of its own
            XCTAssertTrue(try page.shows(name, inOneOf: menus), situation)
            for menu in menus {
                XCTAssertGreaterThanOrEqual(menu.room, menu.needed, "\(menu.name) is cut off, \(situation)")
            }
        }
    }

    /// No field looks empty: with nothing entered, each says what belongs there. For Azure,
    /// Custom, Ollama and LM Studio the model field showed nothing, as they have no default model.
    func testEveryEmptyFieldSaysWhatBelongsThere() throws {
        try forEachTextPage { page, situation in
            let fields = self.textFields(in: page.view).filter { !($0 is NSSecureTextField) }
            // a service has a model field at least
            XCTAssertEqual(fields.isEmpty, situation.hasSuffix("this Mac"), situation)
            for field in fields {
                XCTAssertEqual(field.stringValue, "", situation)
                XCTAssertFalse(field.placeholderString?.trimmingCharacters(in: .whitespaces).isEmpty ?? true,
                               "a field without a placeholder, \(situation)")
            }
        }
    }

    // MARK: Helpers

    /// The Text page as the settings window shows it, in each language of the app (as SwiftUI
    /// looks its texts up), with “This Mac” and with each service. The page gets a key store of
    /// its own, so that the keychain is never read.
    private func forEachTextPage(_ check: (HostedPage, String) throws -> Void) throws {
        let settings = AppSettings.shared
        let saved = (settings.translationEngine, settings.llmProvider, settings.translationLanguage,
                     settings.llmModels, settings.llmBaseURLs)
        defer {
            settings.translationEngine = saved.0
            settings.llmProvider = saved.1
            settings.translationLanguage = saved.2
            settings.llmModels = saved.3
            settings.llmBaseURLs = saved.4
        }
        settings.translationLanguage = chosenLanguage.id
        settings.llmModels = [:]
        settings.llmBaseURLs = [:]
        let keys = TextSettingsView.KeyStore(hasKey: { _ in false }, key: { _ in nil }, set: { _, _ in true })
        let languages = Bundle.main.localizations.filter { $0 != "Base" }
        XCTAssertTrue(languages.contains("de") && languages.contains("en"), "\(languages)")
        let services: [String?] = [nil] + LLMProvider.all.map(\.id)
        for language in languages {
            for service in services {
                settings.translationEngine = service == nil ? "apple" : "llm"
                if let service { settings.llmProvider = service }
                let page = HostedPage(TextSettingsView(keys: keys, languages: Self.languages)
                                          .settingsPage(maxHeight: 2000)
                                          .frame(width: SettingsView.width),
                                      in: Locale(identifier: language))
                defer { page.close() }
                XCTAssertTrue(waitUntil { page.menuButtonCount >= (service == nil ? 2 : 4) },
                              "the menus of the page did not appear: \(page.menuButtonNames)")
                try check(page, "in “\(language)” with \(service ?? "this Mac")")
            }
        }
    }

    /// what Apple's Translation offers on macOS 26.5, whatever this Mac has
    private static let languages = AppleTranslationLanguages(onDevice: TextSettingsLanguageMenuTests.onDevice,
                                                             all: TextSettingsLanguageMenuTests.supported)

    /// of the languages that need Apple Intelligence, the one with the longest name
    private var chosenLanguage: TextSettingsView.LanguageRow {
        let locale = Locale(identifier: Bundle.main.preferredLocalizations.first ?? "en")
        let font = NSFont.systemFont(ofSize: NSFont.systemFontSize)
        return TextSettingsView.languageRows(for: Self.languages, engine: "apple", in: locale)
            .filter(\.needsAppleIntelligence)
            .max { ($0.name as NSString).size(withAttributes: [.font: font]).width
                < ($1.name as NSString).size(withAttributes: [.font: font]).width }!
    }

    /// the fields the user types into
    private func textFields(in view: NSView) -> [NSTextField] {
        if let field = view as? NSTextField, field.isEditable { return [field] }
        return view.subviews.flatMap(textFields)
    }

    private func waitUntil(_ condition: () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(5)
        while !condition() {
            if Date() > deadline { return false }
            RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        }
        return true
    }

    private func pageHeight<V: View>(_ page: V, visibleHeight: CGFloat) -> CGFloat {
        let maxHeight = SettingsView.maxPageHeight(visibleHeight: visibleHeight)
        return fittingHeight(page.settingsPage(maxHeight: maxHeight))
    }

    private func naturalHeight<V: View>(_ page: V) -> CGFloat {
        fittingHeight(page.fixedSize(horizontal: false, vertical: true))
    }

    private func fittingHeight<V: View>(_ view: V) -> CGFloat {
        let host = NSHostingView(rootView: view.frame(width: SettingsView.width))
        host.layoutSubtreeIfNeeded()
        return host.fittingSize.height
    }

    /// like “MirrorAct > Settings…” (⌘,)
    private func openSettingsWindow() throws -> NSWindow {
        let appMenu = try XCTUnwrap(NSApp.mainMenu?.items.first?.submenu)
        let index = try XCTUnwrap(appMenu.items.firstIndex { $0.keyEquivalent == "," })
        appMenu.performActionForItem(at: index)
        var window: NSWindow?
        let deadline = Date().addingTimeInterval(5)
        while window == nil, Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.1))
            window = NSApp.windows.first { $0.isVisible && $0.identifier?.rawValue.contains("Settings") == true }
        }
        return try XCTUnwrap(window, "Einstellungsfenster nicht gefunden")
    }
}

// MARK: - A page and its menu buttons

/// A menu button of a page
private struct MenuButton {
    /// what the button shows; nil for a button that SwiftUI draws itself, which does not say it
    let title: String?
    /// the room the button has for its title, and the room the title needs; for a button that
    /// SwiftUI draws itself, the width the button has and the width it wants to have
    let room: CGFloat
    let needed: CGFloat

    /// the button in the message of a failed test
    var name: String {
        title.map { "“\($0)”" } ?? "a menu button that wants \(needed) pt"
    }
}

/// A page of the settings in a window that lies outside every display, in the language given.
///
/// Up to macOS 26 each menu button of a form is an `NSPopUpButton`, which says what it shows and
/// how much room it has for it. From macOS 27 on SwiftUI draws the menu buttons itself, whatever
/// SDK the app was built with, and nothing of AppKit stands for them under the hosting view:
/// there the page is laid out with `ControlSizes`, which has SwiftUI's own layout say how wide
/// each button is and wants to be.
@MainActor
private final class HostedPage {
    let view: NSView
    private let window: NSWindow
    private let locale: Locale
    /// nil where the menu buttons are AppKit's
    private let sizes: ControlSizes?

    private static var swiftUIDrawsTheMenuButtons: Bool {
        if #available(macOS 27, *) { return true }
        return false
    }

    init<Page: View>(_ page: Page, in locale: Locale) {
        self.locale = locale
        if Self.swiftUIDrawsTheMenuButtons {
            let sizes = ControlSizes()
            view = NSHostingView(rootView: page.measuringControls(into: sizes).environment(\.locale, locale))
            self.sizes = sizes
        } else {
            view = NSHostingView(rootView: page.environment(\.locale, locale))
            sizes = nil
        }
        window = NSWindow(contentRect: CGRect(x: -20_000, y: -20_000, width: SettingsView.width, height: 800),
                          styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = view
        window.orderFrontRegardless()
        window.setContentSize(view.fittingSize)
        view.layoutSubtreeIfNeeded()
    }

    func close() {
        window.orderOut(nil)
        window.contentView = nil
    }

    func menuButtons() throws -> [MenuButton] {
        if let sizes {
            return sizes.menuButtons.map { MenuButton(title: nil, room: $0.given.width, needed: $0.wanted.width) }
        }
        return try popUpButtons(in: view).map { popUp in
            let cell = try XCTUnwrap(popUp.cell as? NSPopUpButtonCell)
            // (not rounded up to whole points: at 2x a button is laid out in half points)
            return MenuButton(title: popUp.title, room: cell.titleRect(forBounds: popUp.bounds).width,
                              needed: popUp.attributedTitle.size().width)
        }
    }

    var menuButtonCount: Int {
        sizes?.menuButtons.count ?? popUpButtons(in: view).count
    }

    var menuButtonNames: [String] {
        (try? menuButtons().map(\.name)) ?? []
    }

    /// Whether one of the menu buttons shows `title` and nothing else. A button that SwiftUI
    /// draws itself does not say what it shows; it shows the title if it wants to be exactly as
    /// wide as the menu button of such a form that shows nothing but the title.
    func shows(_ title: String, inOneOf menus: [MenuButton]) throws -> Bool {
        guard sizes != nil else { return menus.contains { $0.title == title } }
        let width = try Self.widthOfAMenuButton(showing: title, in: locale)
        return menus.contains { abs($0.needed - width) < 0.5 }
    }

    /// the widths measured so far, by language and title
    private static var widths: [String: CGFloat] = [:]

    /// How wide the menu button of a grouped form wants to be that shows `title`
    private static func widthOfAMenuButton(showing title: String, in locale: Locale) throws -> CGFloat {
        let known = "\(locale.identifier): \(title)"
        if let width = widths[known] { return width }
        let form = Form {
            Picker(selection: .constant(title)) {
                Text(verbatim: title).tag(title)
            } label: {
                EmptyView()
            }
        }
        .formStyle(.grouped)
        .frame(width: SettingsView.width)
        let reference = HostedPage(form, in: locale)
        defer { reference.close() }
        let width = try XCTUnwrap(reference.menuButtons().first, "the menu button to compare with did not appear").needed
        widths[known] = width
        return width
    }

    private func popUpButtons(in view: NSView) -> [NSPopUpButton] {
        (view as? NSPopUpButton).map { [$0] } ?? view.subviews.flatMap(popUpButtons)
    }
}

// MARK: - The menu buttons that SwiftUI draws itself

/// The sizes of a page's controls, as SwiftUI's layout has them
private final class ControlSizes {
    struct Sizes {
        /// the size the control has on the page
        let given: CGSize
        /// the sizes the control takes when it is offered the room it wants, endless room, and none
        let wanted: CGSize
        let most: CGSize
        let least: CGSize
    }

    private var sizes: [UUID: Sizes] = [:]
    /// (a layout is not bound to the main thread)
    private let lock = NSLock()

    func note(_ sizes: Sizes?, of control: UUID) {
        lock.withLock { self.sizes[control] = sizes }
    }

    /// The menu buttons among the controls. A menu button is as wide as its title: it takes no
    /// more room than the title needs, and with less room it cuts the title short. A field
    /// grows with the room it is offered, and a switch has the same width whatever it is offered.
    var menuButtons: [Sizes] {
        lock.withLock {
            sizes.values.filter { $0.most.width == $0.wanted.width && $0.least.width < $0.wanted.width }
        }
    }
}

/// Lays its one view out as if it were not around it, and notes the sizes of that view. (With
/// the layout around its picker, a row of a form comes out 3 pt taller; every control stays
/// where it is and as wide as it is.)
private struct MeasuringLayout: Layout {
    let note: (ControlSizes.Sizes) -> Void

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        subviews.first?.sizeThatFits(proposal) ?? .zero
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard let view = subviews.first else { return }
        view.place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
        note(ControlSizes.Sizes(given: bounds.size, wanted: view.sizeThatFits(.unspecified),
                                most: view.sizeThatFits(.infinity), least: view.sizeThatFits(.zero)))
    }
}

/// A control with the layout around it that measures it
private struct Measured<Control: View>: View {
    let sizes: ControlSizes
    @ViewBuilder var control: Control
    /// tells the controls of a page apart
    @State private var id = UUID()

    var body: some View {
        MeasuringLayout(note: { sizes.note($0, of: id) }) { control }
            .onDisappear { sizes.note(nil, of: id) }
    }
}

/// Measures the control of every labeled row of a form; the row of a picker is such a row
private struct MeasuringRows: LabeledContentStyle {
    let sizes: ControlSizes

    func makeBody(configuration: Configuration) -> some View {
        LabeledContent {
            Measured(sizes: sizes) { configuration.content }
        } label: {
            configuration.label
        }
    }
}

/// Measures every menu
private struct MeasuringMenus: MenuStyle {
    let sizes: ControlSizes

    func makeBody(configuration: Configuration) -> some View {
        Measured(sizes: sizes) { Menu(configuration) }
    }
}

private extension View {
    /// The view with every control of a labeled row and every menu measured into `sizes`
    func measuringControls(into sizes: ControlSizes) -> some View {
        labeledContentStyle(MeasuringRows(sizes: sizes)).menuStyle(MeasuringMenus(sizes: sizes))
    }
}
