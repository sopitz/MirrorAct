// SPDX-License-Identifier: GPL-3.0-or-later
import XCTest
@testable import MirrorAct

/// What `ui_tree` makes of the hierarchies the devices send: WebDriverAgent's JSON on iOS and
/// the XML of `uiautomator dump` on Android, small but shaped like real ones
final class RemoteUITreeTests: XCTestCase {
    // MARK: iOS

    /// Settings on an iPhone (390 × 844 points): a button whose title is a static text of its
    /// own, a search field with a placeholder, a switch, a hidden cell and plain containers
    private let agentSource = """
        {"type":"Application","rawIdentifier":null,"name":"Settings","label":"Settings","value":null,
         "rect":{"x":0,"y":0,"width":390,"height":844},"isEnabled":"1","isVisible":"1","isFocused":"0",
         "traits":"","children":[
          {"type":"Window","rawIdentifier":null,"label":null,"value":null,
           "rect":{"x":0,"y":0,"width":390,"height":844},"isEnabled":"1","isVisible":"1","children":[
            {"type":"Other","label":null,"value":null,"rect":{"x":0,"y":0,"width":390,"height":844},
             "isEnabled":"1","isVisible":"1","children":[
              {"type":"Button","rawIdentifier":"BackButton","label":"Back","value":null,
               "rect":{"x":8,"y":50,"width":80,"height":44},"isEnabled":"1","isVisible":"1","traits":"Button",
               "children":[
                {"type":"StaticText","label":"Back","value":null,"rect":{"x":30,"y":60,"width":40,"height":22},
                 "isEnabled":"1","isVisible":"1"}]},
              {"type":"SearchField","rawIdentifier":null,"label":"Search","value":null,"placeholderValue":"Search",
               "rect":{"x":16,"y":110,"width":358,"height":36},"isEnabled":"1","isVisible":"1","isFocused":"1"},
              {"type":"Switch","rawIdentifier":"airplane","label":"Airplane Mode","value":"0",
               "rect":{"x":320,"y":200,"width":51,"height":31},"isEnabled":"0","isVisible":"1"},
              {"type":"Cell","label":"Hidden","value":null,"rect":{"x":0,"y":900,"width":390,"height":44},
               "isEnabled":"1","isVisible":"0"},
              {"type":"StaticText","label":"General","value":null,"rect":{"x":60,"y":300,"width":80,"height":22},
               "isEnabled":"1","isVisible":"1"}]}]}]}
        """

    private func agentElements(screenPoints: CGSize = CGSize(width: 390, height: 844)) throws -> [RemoteUIElement] {
        let tree = try JSONValue.parse(Data(agentSource.utf8))
        return AgentAccessibilityTree.elements(tree, screenPoints: screenPoints)
    }

    func testTheAgentsTreeBecomesAFlatListWithParents() throws {
        let elements = try agentElements()
        XCTAssertEqual(elements.map(\.type), ["Application", "Window", "Other", "Button", "StaticText", "SearchField",
                                              "Switch", "Cell", "StaticText"])
        XCTAssertEqual(elements.map(\.depth), [0, 1, 2, 3, 4, 3, 3, 3, 3])
        XCTAssertEqual(elements[4].parent, 3)
        XCTAssertEqual(elements[3].parent, 2)
        let back = elements[3]
        XCTAssertEqual(back.label, "Back")
        XCTAssertEqual(back.identifier, "BackButton")
        XCTAssertTrue(back.tappable)
        XCTAssertEqual(back.frame.minX, 8.0 / 390, accuracy: 1e-9)
        XCTAssertEqual(back.frame.height, 44.0 / 844, accuracy: 1e-9)
        let search = elements[5]
        XCTAssertTrue(search.focused)
        XCTAssertEqual(search.placeholder, "Search")
        let airplane = elements[6]
        XCTAssertEqual(airplane.value, "0")
        XCTAssertFalse(airplane.enabled)
        XCTAssertFalse(elements[7].visible)
        XCTAssertFalse(elements[8].tappable)
    }

    func testByDefaultOnlyElementsThatMatterAreListed() throws {
        let selection = RemoteUIList.select(try agentElements(), all: false)
        // the application has a label; the window and the container have nothing to say; the
        // button's title repeats the button; the hidden cell is not on the screen
        XCTAssertEqual(selection.elements.map(\.type), ["Application", "Button", "SearchField", "Switch", "StaticText"])
        XCTAssertEqual(selection.elements.map(\.parent), [nil, 0, 0, 0, 0])
        XCTAssertEqual(selection.elements.map(\.depth), [0, 1, 1, 1, 1])
        XCTAssertFalse(selection.truncated)

        let all = RemoteUIList.select(try agentElements(), all: true)
        XCTAssertEqual(all.elements.count, 9)
        XCTAssertEqual(all.elements[4].parent, 3)
    }

    func testTheListIsInPixelsOfTheScreenSpace() throws {
        let selection = RemoteUIList.select(try agentElements(), all: false)
        // a 1170 × 2532 video: the screen space is about 0.62 of it, 724 × 1568
        let space = RemoteScreenSpace(video: CGSize(width: 1170, height: 2532))
        let json = RemoteUIList.json(selection, in: space)
        let back = json[1]
        XCTAssertEqual(back["label"], "Back")
        XCTAssertEqual(back["identifier"], "BackButton")
        XCTAssertEqual(back["tappable"], true)
        XCTAssertEqual(back["x"]?.doubleValue ?? 0, (8.0 / 390 * space.size.width).rounded(), accuracy: 1)
        XCTAssertEqual(back["y"]?.doubleValue ?? 0, (50.0 / 844 * space.size.height).rounded(), accuracy: 1)
        XCTAssertEqual(back["parent"], 0)
        XCTAssertEqual(json[3]["enabled"], false)
        XCTAssertEqual(json[2]["focused"], true)

        let lines = RemoteUIList.text(selection, in: space)
        XCTAssertEqual(lines.count, 5)
        XCTAssertTrue(lines[1].hasPrefix(" Button \"Back\" id=BackButton ("), lines[1])
        XCTAssertTrue(lines[2].contains("focused"), lines[2])
        XCTAssertTrue(lines[3].contains("value=\"0\"") && lines[3].contains("disabled"), lines[3])
    }

    /// The agent's rectangles follow the app's orientation; so does the screen in points
    func testALandscapeTreeMapsToTheLandscapeScreen() throws {
        let tree: JSONValue = ["type": "Button", "label": "Play", "isVisible": "1",
                               "rect": ["x": 422, "y": 195, "width": 211, "height": 97.5]]
        let elements = AgentAccessibilityTree.elements(tree, screenPoints: CGSize(width: 844, height: 390))
        XCTAssertEqual(elements.first?.frame.minX ?? 0, 0.5, accuracy: 1e-9)
        XCTAssertEqual(elements.first?.frame.minY ?? 0, 0.5, accuracy: 1e-9)
        XCTAssertEqual(elements.first?.frame.width ?? 0, 0.25, accuracy: 1e-9)
        XCTAssertEqual(elements.first?.frame.height ?? 0, 0.25, accuracy: 1e-9)
    }

    func testAgentValuesOfEveryKindAreRead() {
        XCTAssertEqual(AgentAccessibilityTree.text(.number(1)), "1")
        XCTAssertEqual(AgentAccessibilityTree.text(.number(0.5)), "0.5")
        XCTAssertEqual(AgentAccessibilityTree.text("  "), nil)
        XCTAssertEqual(AgentAccessibilityTree.text(nil), nil)
        XCTAssertEqual(AgentAccessibilityTree.flag("1"), true)
        XCTAssertEqual(AgentAccessibilityTree.flag("0"), false)
        XCTAssertEqual(AgentAccessibilityTree.flag(true), true)
        XCTAssertNil(AgentAccessibilityTree.flag(nil))
    }

    // MARK: Android

    /// A login screen of a 1080 × 2400 phone, as `exec-out uiautomator dump /dev/tty` prints it
    private let dump = """
        <?xml version='1.0' encoding='UTF-8' standalone='yes' ?><hierarchy rotation="0">\
        <node index="0" text="" resource-id="" class="android.widget.FrameLayout" package="com.example" \
        content-desc="" checkable="false" checked="false" clickable="false" enabled="true" focusable="false" \
        focused="false" scrollable="false" long-clickable="false" password="false" selected="false" \
        bounds="[0,0][1080,2400]">\
        <node index="0" text="Sign in" resource-id="com.example:id/title" class="android.widget.TextView" \
        package="com.example" content-desc="" checkable="false" checked="false" clickable="false" enabled="true" \
        focusable="false" focused="false" scrollable="false" long-clickable="false" password="false" \
        selected="false" bounds="[60,200][1020,300]" />\
        <node index="1" text="me@example.com" resource-id="com.example:id/email" class="android.widget.EditText" \
        package="com.example" content-desc="Email" checkable="false" checked="false" clickable="true" \
        enabled="true" focusable="true" focused="true" scrollable="false" long-clickable="true" password="false" \
        selected="false" bounds="[60,400][1020,520]" />\
        <node index="2" text="Remember me" resource-id="com.example:id/remember" \
        class="android.widget.CheckBox" package="com.example" content-desc="" checkable="true" checked="true" \
        clickable="true" enabled="true" focusable="true" focused="false" scrollable="false" \
        long-clickable="false" password="false" selected="false" bounds="[60,560][540,640]" />\
        <node index="3" text="" resource-id="" class="android.widget.LinearLayout" package="com.example" \
        content-desc="" checkable="false" checked="false" clickable="false" enabled="true" focusable="false" \
        focused="false" scrollable="false" long-clickable="false" password="false" selected="false" \
        bounds="[0,700][1080,900]">\
        <node index="0" text="Continue" resource-id="com.example:id/go" class="android.widget.Button" \
        package="com.example" content-desc="" checkable="false" checked="false" clickable="false" \
        enabled="false" focusable="true" focused="false" scrollable="false" long-clickable="false" \
        password="false" selected="false" bounds="[540,720][1020,880]" />\
        </node></node></hierarchy>
        UI hierchary dumped to: /dev/tty
        """

    func testTheDumpIsFoundInAdbsOutput() throws {
        let xml = try XCTUnwrap(UIAutomatorDump.xml(in: dump))
        let text = String(decoding: xml, as: UTF8.self)
        XCTAssertTrue(text.hasPrefix("<?xml"))
        XCTAssertTrue(text.hasSuffix("</hierarchy>"))
        XCTAssertNil(UIAutomatorDump.xml(in: "ERROR: could not get idle state."))
    }

    func testTheDumpBecomesElements() throws {
        let parsed = try UIAutomatorDump.parse(try XCTUnwrap(UIAutomatorDump.xml(in: dump)))
        XCTAssertEqual(parsed.rotation, 0)
        let elements = parsed.elements
        XCTAssertEqual(elements.map(\.type), ["FrameLayout", "TextView", "EditText", "CheckBox", "LinearLayout", "Button"])
        XCTAssertEqual(elements.map(\.depth), [0, 1, 1, 1, 1, 2])
        XCTAssertEqual(elements.map(\.parent), [nil, 0, 0, 0, 0, 4])
        let title = elements[1]
        XCTAssertEqual(title.label, "Sign in")
        XCTAssertNil(title.value)
        XCTAssertEqual(title.identifier, "com.example:id/title")
        XCTAssertFalse(title.tappable)
        XCTAssertEqual(title.frame, CGRect(x: 60, y: 200, width: 960, height: 100))
        // the description is the label, the text then is its value
        let email = elements[2]
        XCTAssertEqual(email.label, "Email")
        XCTAssertEqual(email.value, "me@example.com")
        XCTAssertTrue(email.focused)
        XCTAssertTrue(email.tappable)
        XCTAssertEqual(elements[3].checked, true)
        XCTAssertNil(elements[1].checked)
        XCTAssertFalse(elements[5].enabled)
    }

    func testBoundsAreDisplayPixelsOfTheCurrentRotation() throws {
        let parsed = try UIAutomatorDump.parse(try XCTUnwrap(UIAutomatorDump.xml(in: dump)))
        let unit = UIAutomatorDump.unit(parsed.elements, display: CGSize(width: 1080, height: 2400))
        XCTAssertEqual(unit[0].frame, CGRect(x: 0, y: 0, width: 1, height: 1))
        XCTAssertEqual(unit[5].frame.minX, 0.5, accuracy: 1e-9)
        XCTAssertEqual(unit[5].frame.minY, 0.3, accuracy: 1e-9)
        // the screen space of a video scaled to 540 × 1200 still puts it at half the width
        let json = RemoteUIList.json(RemoteUIList.select(unit, all: true), in: RemoteScreenSpace(video: CGSize(width: 540, height: 1200)))
        XCTAssertEqual(json[5]["x"], 270)
        XCTAssertEqual(json[5]["y"], 360)
        XCTAssertEqual(json[5]["width"], 240)

        XCTAssertEqual(UIAutomatorDump.bounds("[0,0][1080,2400]"), CGRect(x: 0, y: 0, width: 1080, height: 2400))
        XCTAssertNil(UIAutomatorDump.bounds("[0,0]"))
    }

    func testByDefaultTheAndroidListLeavesOutEmptyLayouts() throws {
        let parsed = try UIAutomatorDump.parse(try XCTUnwrap(UIAutomatorDump.xml(in: dump)))
        let unit = UIAutomatorDump.unit(parsed.elements, display: CGSize(width: 1080, height: 2400))
        let selection = RemoteUIList.select(unit, all: false)
        XCTAssertEqual(selection.elements.map(\.type), ["TextView", "EditText", "CheckBox", "Button"])
        XCTAssertEqual(selection.elements.map(\.parent), [nil, nil, nil, nil])
        let lines = RemoteUIList.text(selection, in: RemoteScreenSpace(video: CGSize(width: 1080, height: 2400)))
        XCTAssertTrue(lines[2].contains("checked"), lines[2])
        XCTAssertTrue(lines[3].contains("disabled"), lines[3])
    }

    func testABrokenDumpIsAnError() {
        XCTAssertThrowsError(try UIAutomatorDump.parse(Data("<hierarchy><node".utf8)))
        XCTAssertThrowsError(try UIAutomatorDump.parse(Data("<other/>".utf8)))
    }

    // MARK: Size

    func testALongListIsCutAndSaysSo() {
        let many = (0..<500).map { index in
            RemoteUIElement(type: "Cell", label: "Row \(index)", frame: CGRect(x: 0, y: 0.001 * Double(index), width: 1, height: 0.001),
                            parent: nil, depth: 0)
        }
        let selection = RemoteUIList.select(many, all: false)
        XCTAssertEqual(selection.elements.count, RemoteUIList.limit)
        XCTAssertEqual(selection.matching, 500)
        XCTAssertTrue(selection.truncated)

        let long = RemoteUIElement(type: "StaticText", label: String(repeating: "a", count: 1000),
                                   frame: CGRect(x: 0, y: 0, width: 1, height: 0.1), parent: nil, depth: 0)
        XCTAssertEqual(RemoteUIList.select([long], all: false).elements.first?.label?.count, RemoteUIList.longestText)
    }
}

/// How the screen space, the arguments and Android's text work, without a session
final class RemoteScreenSpaceTests: XCTestCase {
    /// The sizes a language model sees: within Claude's limits, never a pixel short of them
    func testTheScreenSpaceKeepsTheWholeLongSide() {
        // Samsung A27: 1568/2340 times 2340 came out as 1567 before
        XCTAssertEqual(RemoteToolCatalog.screenSize(forVideo: CGSize(width: 1080, height: 2340)),
                       CGSize(width: 723, height: 1568))
        XCTAssertEqual(RemoteToolCatalog.screenSize(forVideo: CGSize(width: 1170, height: 2532)),
                       CGSize(width: 724, height: 1568))
        XCTAssertEqual(RemoteToolCatalog.screenSize(forVideo: CGSize(width: 2340, height: 1080)),
                       CGSize(width: 1568, height: 723))
        // an iPad: the number of pixels is the tighter limit
        let pad = RemoteToolCatalog.screenSize(forVideo: CGSize(width: 2048, height: 2732))
        XCTAssertLessThanOrEqual(pad.width * pad.height, RemoteToolCatalog.maxPixels)
        XCTAssertEqual(RemoteToolCatalog.screenSize(forVideo: CGSize(width: 640, height: 480)),
                       CGSize(width: 640, height: 480), "never scaled up")
    }

    func testPixelsAndFractionsConvertBothWays() throws {
        let space = RemoteScreenSpace(video: CGSize(width: 600, height: 1200))
        XCTAssertEqual(space.size, CGSize(width: 600, height: 1200))
        XCTAssertEqual(space.orientation, "portrait")
        XCTAssertEqual(try space.unitPoint(x: 300, y: 300, normalized: false), CGPoint(x: 0.5, y: 0.25))
        XCTAssertEqual(try space.unitPoint(x: 0.3, y: 0.7, normalized: true), CGPoint(x: 0.3, y: 0.7))
        XCTAssertEqual(try space.unitPoint(x: 0, y: 1200, normalized: false), CGPoint(x: 0, y: 1))
        XCTAssertEqual(space.pixels(CGPoint(x: 0.5, y: 0.25)), CGPoint(x: 300, y: 300))
        XCTAssertEqual(space.pixelRect(CGRect(x: 0.1, y: 0.1, width: 0.2, height: 0.05)),
                       RemoteScreenSpace.PixelRect(x: 60, y: 120, width: 120, height: 60))
        XCTAssertThrowsError(try space.unitPoint(x: 600.5, y: 0, normalized: false)) { error in
            XCTAssertEqual((error as? RemoteToolError)?.kind, .invalidArguments)
            XCTAssertTrue((error as? RemoteToolError)?.message.contains("600×1200") == true)
        }
        XCTAssertThrowsError(try space.unitPoint(x: 0.5, y: -0.1, normalized: true))

        let wide = RemoteScreenSpace(video: CGSize(width: 2532, height: 1170))
        XCTAssertEqual(wide.size, RemoteToolCatalog.screenSize(forVideo: CGSize(width: 2532, height: 1170)))
        XCTAssertEqual(wide.orientation, "landscape")
        XCTAssertLessThanOrEqual(wide.size.width, RemoteToolCatalog.maxLongSide)
    }

    func testDefaultsComeFromTheSchema() throws {
        let tap = try RemoteArguments(["x": 1, "y": 2], for: RemoteToolCatalog.tap)
        XCTAssertEqual(tap.number("duration"), 0.05)
        XCTAssertFalse(tap.bool("normalized"))
        XCTAssertFalse(tap.has("duration"))
        XCTAssertTrue(tap.has("x"))
        let key = try RemoteArguments(["key": "tab", "count": 4], for: RemoteToolCatalog.pressKey)
        XCTAssertEqual(key.integer("count"), 4)
        let shot = try RemoteArguments(["device": nil], for: RemoteToolCatalog.screenshot)
        XCTAssertFalse(shot.has("device"))
        XCTAssertEqual(shot.string("format"), "jpeg")
    }

    func testAndroidTypesWhatItCanAndPastesTheRest() {
        XCTAssertEqual(AndroidControl.textSteps("hello world"), [.type("hello world")])
        XCTAssertEqual(AndroidControl.textSteps("a\nb\tc"), [.type("a"), .key(66), .type("b"), .key(61), .type("c")])
        XCTAssertEqual(AndroidControl.textSteps("x\r\ny"), [.type("x"), .key(66), .type("y")])
        XCTAssertEqual(AndroidControl.textSteps("Grüsse\nok"), [.paste("Grüsse"), .key(66), .type("ok")])
        XCTAssertEqual(AndroidControl.textSteps("👍"), [.paste("👍")])
        XCTAssertEqual(AndroidControl.textSteps("\n"), [.key(66)])
        XCTAssertEqual(AndroidControl.textSteps(""), [])
        let long = String(repeating: "abcde", count: 130)
        XCTAssertEqual(AndroidControl.textSteps(long).map { if case let .type(part) = $0 { part.count } else { 0 } },
                       [300, 300, 50])
        XCTAssertEqual(DeviceKey.allCases.map(AndroidControl.keycode(for:)), [66, 67, 112, 61])
    }
}
