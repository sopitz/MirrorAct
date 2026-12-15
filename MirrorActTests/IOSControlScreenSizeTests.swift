// SPDX-License-Identifier: GPL-3.0-or-later
import XCTest
@testable import MirrorAct

/// The size touches are scaled by is that of the whole screen, as the video shows it, and not
/// that of the app in front: on an iPad an app can run in a window smaller than the screen.
final class IOSControlScreenSizeTests: XCTestCase {
    /// `GET /wda/screen` of the agent
    private func screen(_ width: Any, _ height: Any) -> [String: Any] {
        ["screenSize": ["width": width, "height": height], "statusBarSize": ["width": 0, "height": 0], "scale": 2]
    }

    /// `GET /window/size` of the agent
    private func window(_ width: Any, _ height: Any) -> [String: Any] {
        ["width": width, "height": height]
    }

    func testAnAppInAWindowDoesNotShrinkTheScreen() {
        // an 11" iPad in landscape, the app in front in a window of 700 × 500 points
        let size = IOSControl.screenPoints(screen: screen(1194.0, 834.0), window: window(700.0, 500.0))
        XCTAssertEqual(size, CGSize(width: 834, height: 1194))
    }

    func testTheSizeIsInPortraitWhateverTheOrientation() {
        XCTAssertEqual(IOSControl.screenPoints(screen: screen(834.0, 1194.0), window: nil),
                       CGSize(width: 834, height: 1194))
        XCTAssertEqual(IOSControl.screenPoints(screen: screen(1194.0, 834.0), window: nil),
                       CGSize(width: 834, height: 1194))
    }

    func testWholeNumbersOfTheAgentAreRead() {
        XCTAssertEqual(IOSControl.screenPoints(screen: screen(393, 852), window: nil),
                       CGSize(width: 393, height: 852))
    }

    /// An agent that does not report the screen (an older build, or an error in place of the
    /// answer) leaves the frame of the app in front, as before
    func testWithoutAScreenTheWindowOfTheAppIsUsed() {
        let window = window(390.0, 844.0)
        XCTAssertEqual(IOSControl.screenPoints(screen: nil, window: window), CGSize(width: 390, height: 844))
        XCTAssertEqual(IOSControl.screenPoints(screen: ["scale": 3], window: window),
                       CGSize(width: 390, height: 844))
        XCTAssertEqual(IOSControl.screenPoints(screen: "unknown error", window: window),
                       CGSize(width: 390, height: 844))
    }

    func testASizeThatIsNoSizeIsNotUsed() {
        let window = window(390.0, 844.0)
        for bad in [screen(0.0, 844.0), screen(390.0, -1.0), screen(Double.nan, 844.0),
                    screen(Double.infinity, 844.0), screen("390", "844")] {
            XCTAssertEqual(IOSControl.screenPoints(screen: bad, window: window), CGSize(width: 390, height: 844))
        }
        XCTAssertNil(IOSControl.screenPoints(screen: screen(0.0, 0.0), window: self.window(0.0, 0.0)))
        XCTAssertNil(IOSControl.screenPoints(screen: nil, window: nil))
    }
}
