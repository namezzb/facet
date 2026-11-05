import XCTest
@testable import FacetSDK

#if canImport(UIKit)
import UIKit

final class AppScreenshotBoundsTests: XCTestCase {
    func testUsesWindowLocalSizeInsteadOfFullScreenCanvas() {
        let window = UIWindow(frame: CGRect(x: 411, y: 102, width: 375, height: 594))

        XCTAssertEqual(
            appScreenshotBounds(
                windows: [window],
                fallback: CGRect(x: 0, y: 0, width: 1366, height: 1024)
            ),
            CGRect(x: 0, y: 0, width: 375, height: 594)
        )
    }

    func testFallsBackToScreenBoundsWithoutWindows() {
        let fallback = CGRect(x: 0, y: 0, width: 1366, height: 1024)

        XCTAssertEqual(appScreenshotBounds(windows: [], fallback: fallback), fallback)
    }
}
#endif
