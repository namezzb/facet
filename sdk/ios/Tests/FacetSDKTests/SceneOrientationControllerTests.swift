import XCTest
@testable import FacetSDK

final class SceneOrientationControllerTests: XCTestCase {
    func testParsesSupportedProtocolOrientationsCaseInsensitively() {
        XCTAssertEqual(RequestedSceneOrientation.parse("portrait"), .portrait)
        XCTAssertEqual(RequestedSceneOrientation.parse("LANDSCAPE"), .landscape)
    }

    func testRejectsMissingAndUnsupportedOrientations() {
        XCTAssertNil(RequestedSceneOrientation.parse(nil))
        XCTAssertNil(RequestedSceneOrientation.parse("portraitUpsideDown"))
        XCTAssertNil(RequestedSceneOrientation.parse(1))
    }
}
