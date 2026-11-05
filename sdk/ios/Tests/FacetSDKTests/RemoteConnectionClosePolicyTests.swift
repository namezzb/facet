import XCTest
@testable import FacetSDK

final class RemoteConnectionClosePolicyTests: XCTestCase {
    func testAuthenticationRejectionStopsReconnectAndClearsCredentials() {
        let code = RemoteConnectionClosePolicy.authenticationRejected

        XCTAssertFalse(RemoteConnectionClosePolicy.shouldReconnect(code: code))
        XCTAssertTrue(RemoteConnectionClosePolicy.shouldClearCredentials(code: code))
    }

    func testLocalPreferredStopsReconnectWithoutClearingCredentials() {
        let code = RemoteConnectionClosePolicy.localPreferred

        XCTAssertFalse(RemoteConnectionClosePolicy.shouldReconnect(code: code))
        XCTAssertFalse(RemoteConnectionClosePolicy.shouldClearCredentials(code: code))
    }

    func testUserDisconnectStopsReconnectAndClearsCredentials() {
        let code = RemoteConnectionClosePolicy.userDisconnected

        XCTAssertFalse(RemoteConnectionClosePolicy.shouldReconnect(code: code))
        XCTAssertTrue(RemoteConnectionClosePolicy.shouldClearCredentials(code: code))
    }

    func testTransientAndHandshakeTimeoutClosuresRemainRetryable() {
        XCTAssertTrue(RemoteConnectionClosePolicy.shouldReconnect(code: 1006))
        XCTAssertTrue(RemoteConnectionClosePolicy.shouldReconnect(code: 4004))
        XCTAssertFalse(RemoteConnectionClosePolicy.shouldClearCredentials(code: 1006))
        XCTAssertFalse(RemoteConnectionClosePolicy.shouldClearCredentials(code: 4004))
    }
}
