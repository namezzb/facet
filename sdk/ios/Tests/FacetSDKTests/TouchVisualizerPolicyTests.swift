import XCTest
@testable import FacetSDK

final class TouchVisualizerPolicyTests: XCTestCase {
    func testMissingModeDefaultsToWebOnly() {
        XCTAssertFalse(touchVisualizerUsesDeviceOverlay(["enabled": true]))
    }

    func testWebOverlayDoesNotDrawOnDevice() {
        XCTAssertFalse(touchVisualizerUsesDeviceOverlay([
            "enabled": true,
            "mode": "off",
        ]))
    }

    func testDisabledSDKOverlayDoesNotDrawOnDevice() {
        XCTAssertFalse(touchVisualizerUsesDeviceOverlay([
            "enabled": false,
            "mode": "sdk-overlay",
        ]))
    }

    func testEnabledSDKOverlayStillSupportsExplicitOptIn() {
        XCTAssertTrue(touchVisualizerUsesDeviceOverlay([
            "enabled": true,
            "mode": "sdk-overlay",
        ]))
    }
}
