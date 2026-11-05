import XCTest
@testable import FacetSDK

final class WebSocketListenerRestartPolicyTests: XCTestCase {
    func testRestartsWhenForegroundResumeWinsTheListenerCancellationRace() {
        XCTAssertTrue(
            WebSocketServer.WebSocketListenerRestartPolicy.shouldRestartAfterCancellation(
                stopped: false,
                backgrounded: false
            )
        )
    }

    func testDoesNotRestartWhileStillBackgroundedOrAfterStop() {
        XCTAssertFalse(
            WebSocketServer.WebSocketListenerRestartPolicy.shouldRestartAfterCancellation(
                stopped: false,
                backgrounded: true
            )
        )
        XCTAssertFalse(
            WebSocketServer.WebSocketListenerRestartPolicy.shouldRestartAfterCancellation(
                stopped: true,
                backgrounded: false
            )
        )
    }
}
