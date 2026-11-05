import XCTest
@testable import FacetSDK

final class WindowSceneSelectionTests: XCTestCase {
    func testPrefersForegroundActiveScenes() {
        XCTAssertEqual(
            preferredWindowSceneSelection(hasForegroundActive: true, hasForegroundInactive: true),
            .foregroundActive
        )
    }

    func testFallsBackToForegroundInactiveScenes() {
        XCTAssertEqual(
            preferredWindowSceneSelection(hasForegroundActive: false, hasForegroundInactive: true),
            .foregroundInactive
        )
    }

    func testKeepsAllScenesWhenNoForegroundSceneExists() {
        XCTAssertEqual(
            preferredWindowSceneSelection(hasForegroundActive: false, hasForegroundInactive: false),
            .all
        )
    }

}
