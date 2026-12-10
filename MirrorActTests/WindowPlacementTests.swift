// SPDX-License-Identifier: GPL-3.0-or-later
import CoreGraphics
import XCTest
@testable import MirrorAct

/// Where a mirror window goes when the device it belongs to is mirrored again
/// (`WindowPlacement`), and how the app keeps those places. No window here.
@MainActor
final class WindowPlacementTests: XCTestCase {
    private typealias Display = WindowPlacement.Display

    /// a laptop's display with a menu bar and a Dock, and a larger display to its right
    private let laptop = Display(frame: CGRect(x: 0, y: 0, width: 1512, height: 982),
                                 visibleFrame: CGRect(x: 0, y: 70, width: 1512, height: 874))
    private let desk = Display(frame: CGRect(x: 1512, y: 0, width: 2560, height: 1440),
                               visibleFrame: CGRect(x: 1512, y: 0, width: 2560, height: 1415))
    private let rail: CGFloat = 76

    /// A window like the mirror window: a device of 800 × 600 at zoom 1, lying, with the rail to
    /// its right, and never lower than the rail
    private func lying(_ zoom: CGFloat) -> CGSize {
        CGSize(width: (800 * zoom).rounded() + rail, height: max((600 * zoom).rounded(), 200))
    }

    /// the same device standing
    private func standing(_ zoom: CGFloat) -> CGSize {
        CGSize(width: (600 * zoom).rounded() + rail, height: max((800 * zoom).rounded(), 200))
    }

    private func placement(zoom: CGFloat, topLeft: CGPoint, on display: Display,
                           size: ((CGFloat) -> CGSize)? = nil) -> WindowPlacement {
        WindowPlacement(zoom: zoom, topLeft: topLeft, size: (size ?? lying)(zoom), display: display.frame)
    }

    private func resolve(_ placement: WindowPlacement, on displays: [Display],
                         size: ((CGFloat) -> CGSize)? = nil) -> (zoom: CGFloat, frame: CGRect) {
        let size = size ?? lying
        let spot = placement.resolved(on: displays, overhang: rail, minZoom: 0.25, size: size)
        let fitted = size(spot.zoom)
        return (spot.zoom, CGRect(x: spot.topLeft.x, y: spot.topLeft.y - fitted.height,
                                  width: fitted.width, height: fitted.height))
    }

    // MARK: Where the window goes

    /// On the display it was on, with the shape it had, the window goes exactly where it was
    func testTheWindowGoesWhereItWas() {
        let saved = placement(zoom: 0.5, topLeft: CGPoint(x: 300, y: 800), on: laptop)
        let now = resolve(saved, on: [laptop, desk])
        XCTAssertEqual(now.zoom, 0.5)
        XCTAssertEqual(now.frame, saved.frame)
    }

    /// Also where the user had put part of it outside the display: that was their choice
    func testAWindowLeftPartlyOutsideTheDisplayGoesBackThere() {
        // hangs over the right edge and reaches below the Dock
        let saved = placement(zoom: 0.5, topLeft: CGPoint(x: 1300, y: 300), on: laptop)
        XCTAssertGreaterThan(saved.frame.maxX, laptop.frame.maxX)
        XCTAssertLessThan(saved.frame.minY, laptop.visibleFrame.minY)
        let now = resolve(saved, on: [laptop])
        XCTAssertEqual(now.zoom, 0.5)
        XCTAssertEqual(now.frame, saved.frame)
    }

    /// The device was turned since: its window has another shape, and the device is brought into
    /// view. The rail beside it may still lie outside the display, where the user had it.
    func testATurnedDeviceIsBroughtIntoView() {
        // left standing at the right edge of the display, the rail outside
        let saved = placement(zoom: 0.5, topLeft: CGPoint(x: 1212, y: 600), on: laptop, size: standing)
        XCTAssertEqual(saved.frame.maxX - rail, laptop.frame.maxX)
        let now = resolve(saved, on: [laptop])
        XCTAssertEqual(now.zoom, 0.5)
        XCTAssertEqual(now.frame.size, lying(0.5))
        // the device ends at the edge of the display, the rail hangs over
        XCTAssertEqual(now.frame.maxX - rail, laptop.visibleFrame.maxX)
        XCTAssertEqual(now.frame.maxY, 600)
    }

    /// The display is gone: the whole window, rail and all, comes to a display that is there
    func testAWindowOfADisplayThatIsGoneComesToOneThatIsThere() {
        let saved = placement(zoom: 0.5, topLeft: CGPoint(x: 3000, y: 1200), on: desk)
        let now = resolve(saved, on: [laptop])
        XCTAssertEqual(now.zoom, 0.5)
        XCTAssertTrue(laptop.visibleFrame.contains(now.frame), "\(now.frame)")
        // as near to where it was as the display allows: at the right, at the top
        XCTAssertEqual(now.frame.maxX, laptop.visibleFrame.maxX)
        XCTAssertEqual(now.frame.maxY, laptop.visibleFrame.maxY)
    }

    /// A window too large for the display it comes to gets smaller, not cut off
    func testAWindowTooLargeForTheDisplayGetsSmaller() {
        let saved = placement(zoom: 2, topLeft: CGPoint(x: 1600, y: 1300), on: desk)
        XCTAssertGreaterThan(saved.size.height, laptop.visibleFrame.height)
        let now = resolve(saved, on: [laptop])
        XCTAssertLessThan(now.zoom, 2)
        XCTAssertLessThanOrEqual(now.frame.width, laptop.visibleFrame.width + 1)
        XCTAssertLessThanOrEqual(now.frame.height, laptop.visibleFrame.height + 1)
        // as large as fits: the height is what limits it
        XCTAssertGreaterThan(now.frame.height, laptop.visibleFrame.height - 4)
        // and as near to where it was as the display allows
        XCTAssertEqual(now.frame.maxX, laptop.visibleFrame.maxX)
        XCTAssertEqual(now.frame.maxY, laptop.visibleFrame.maxY)
    }

    /// Never smaller than the smallest the window can be
    func testTheZoomStaysAboveTheSmallest() {
        let tiny = Display(frame: CGRect(x: 0, y: 0, width: 200, height: 150),
                           visibleFrame: CGRect(x: 0, y: 0, width: 200, height: 150))
        let saved = placement(zoom: 1, topLeft: CGPoint(x: 1600, y: 1300), on: desk)
        XCTAssertEqual(resolve(saved, on: [tiny]).zoom, 0.25)
    }

    /// The display has another size now (another resolution): the window stays on the display
    /// most of it was on, not on the main one
    func testTheWindowStaysOnTheDisplayItWasOn() {
        let saved = placement(zoom: 1, topLeft: CGPoint(x: 3100, y: 1400), on: desk)
        let smaller = Display(frame: CGRect(x: 1512, y: 0, width: 1920, height: 1080),
                              visibleFrame: CGRect(x: 1512, y: 0, width: 1920, height: 1055))
        let now = resolve(saved, on: [laptop, smaller])
        XCTAssertEqual(now.zoom, 1)
        XCTAssertTrue(smaller.visibleFrame.contains(now.frame), "\(now.frame)")
    }

    /// Nothing to go by without a display: the placement stays as it is
    func testWithoutADisplayThePlacementStays() {
        let saved = placement(zoom: 0.5, topLeft: CGPoint(x: 300, y: 800), on: laptop)
        let spot = saved.resolved(on: [], overhang: rail, minZoom: 0.25, size: lying)
        XCTAssertEqual(spot.zoom, 0.5)
        XCTAssertEqual(spot.topLeft, saved.topLeft)
    }

    // MARK: What the app keeps

    private var settings: AppSettings { .shared }

    private func key(_ name: String = "device") -> String { "test:\(name)-\(UUID().uuidString)" }

    func testThePlaceIsKeptPerDevice() {
        let first = key(), second = key()
        XCTAssertNil(settings.windowPlacement(for: first))
        let here = placement(zoom: 0.5, topLeft: CGPoint(x: 300, y: 800), on: laptop)
        let there = placement(zoom: 1.25, topLeft: CGPoint(x: 2000, y: 900), on: desk)
        settings.rememberWindowPlacement(here, for: first)
        settings.rememberWindowPlacement(there, for: second)
        XCTAssertEqual(settings.windowPlacement(for: first), here)
        XCTAssertEqual(settings.windowPlacement(for: second), there)

        // a new place takes the old one's
        settings.rememberWindowPlacement(there, for: first)
        XCTAssertEqual(settings.windowPlacement(for: first), there)
    }

    /// The places are in the settings, where the next start of the app reads them
    func testThePlacesAreStoredInTheSettings() throws {
        let device = key()
        let here = placement(zoom: 0.5, topLeft: CGPoint(x: 300.5, y: 800), on: laptop)
        settings.rememberWindowPlacement(here, for: device)

        struct Stored: Decodable {
            var key: String
            var placement: WindowPlacement
        }
        let data = try XCTUnwrap(settings.defaults.data(forKey: "windowPlacements"))
        let stored = try JSONDecoder().decode([Stored].self, from: data)
        XCTAssertEqual(stored.first?.key, device)
        XCTAssertEqual(stored.first?.placement, here)
    }

    /// Only so many devices: the one whose window was changed longest ago makes room
    func testTheOldestPlaceMakesRoom() {
        let here = placement(zoom: 0.5, topLeft: CGPoint(x: 300, y: 800), on: laptop)
        let oldest = key("oldest"), second = key("second")
        settings.rememberWindowPlacement(here, for: oldest)
        settings.rememberWindowPlacement(here, for: second)
        for _ in 0..<(AppSettings.windowPlacementLimit - 2) {
            settings.rememberWindowPlacement(here, for: key())
        }
        XCTAssertNotNil(settings.windowPlacement(for: oldest))

        // the oldest is used again, so the second is the one to go
        settings.rememberWindowPlacement(placement(zoom: 0.75, topLeft: .zero, on: laptop), for: oldest)
        settings.rememberWindowPlacement(here, for: key())
        XCTAssertNotNil(settings.windowPlacement(for: oldest))
        XCTAssertNil(settings.windowPlacement(for: second))
    }
}
