import XCTest
@testable import FacetSDK

final class AppStateContextBridgeTests: XCTestCase {
    func testAddsTopViewControllerWithoutDroppingExistingHints() {
        let result = addingTopViewControllerHint(
            ["businessStateHints": .object(["experiment": .string("enabled")])],
            topViewController: " FeedViewController "
        )

        XCTAssertEqual(result["businessStateHints"], .object([
            "experiment": .string("enabled"),
            "topViewController": .string("FeedViewController")
        ]))
    }

    func testPreservesBusinessProvidedTopViewController() {
        let result = addingTopViewControllerHint(
            ["businessStateHints": .object(["topViewController": .string("BusinessRouteController")])],
            topViewController: "FallbackController"
        )

        XCTAssertEqual(result["businessStateHints"], .object([
            "topViewController": .string("BusinessRouteController")
        ]))
    }
}
