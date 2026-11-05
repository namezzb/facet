#if canImport(UIKit) && canImport(WebKit)
import XCTest
@testable import FacetSDK

final class WebViewInputStateTests: XCTestCase {
    func testNativeZoomScalesRectsBeforeAddingSafeAreaInset() throws {
        let node: [String: Any] = ["id": 1, "tag": "button", "x": 23, "y": 290, "w": 105, "h": 25, "children": []]
        let raw: [String: Any] = ["dpr": 3, "root": node]
        let item = try XCTUnwrap(WebViewTreeCollector.parseTree(raw, scale: 3, insetTop: 62, zoomScale: 1.25)?.first)
        XCTAssertEqual(item.frame.x, 28.75, accuracy: 0.001)
        XCTAssertEqual(item.frame.y, 424.5, accuracy: 0.001)
        XCTAssertEqual(item.frame.width, 131.25, accuracy: 0.001)
        XCTAssertEqual(item.frame.height, 31.25, accuracy: 0.001)
        XCTAssertNil(WebViewTreeCollector.parseTree(raw, scale: 3, zoomScale: .nan))
        XCTAssertNil(WebViewTreeCollector.parseTree(raw, scale: 3, zoomScale: 0))
    }

    func testCSSHiddenBoxPreservesSelfOnlyScopeThroughRootDiagnostics() throws {
        let item = try parse(["visibility": "hidden"])
        XCTAssertTrue(item.isHidden)
        XCTAssertEqual(item.visibilityScope, "self")
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(item)) as? [String: Any])
        XCTAssertEqual(json["visibilityScope"] as? String, "self")
    }

    func testExplicitFalseAndReadonlySurviveDOMParsingAndEncoding() throws {
        let item = try parse(["foc": false, "focusable": true, "editable": false])
        XCTAssertEqual(item.focused, false)
        XCTAssertEqual(item.focusable, true)
        XCTAssertEqual(item.editable, false)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(item)) as? [String: Any])
        XCTAssertEqual(json["focused"] as? Bool, false)
        XCTAssertEqual(json["editable"] as? Bool, false)
    }

    func testMissingStateRemainsUnknownAcrossTheWire() throws {
        let item = try parse([:])
        XCTAssertNil(item.focused)
        XCTAssertNil(item.focusable)
        XCTAssertNil(item.editable)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(item)) as? [String: Any])
        XCTAssertNil(json["focused"])
        XCTAssertNil(json["focusable"])
        XCTAssertNil(json["editable"])
    }

    private func parse(_ state: [String: Any]) throws -> DisplayItem {
        var node: [String: Any] = ["id": 1, "tag": "input", "x": 0, "y": 0, "w": 100, "h": 40, "children": []]
        node.merge(state) { _, new in new }
        return try XCTUnwrap(WebViewTreeCollector.parseTree(["dpr": 1, "root": node], scale: 1)?.first)
    }
}
#endif
