import XCTest
@testable import FacetSDK

final class LocalConfigurationStateTests: XCTestCase {
    func testDefaultsToStandardLocalConfiguration() {
        let configuration = LocalConfigurationState().current

        XCTAssertEqual(configuration.portRange, FacetPorts.defaultRange)
        XCTAssertEqual(configuration.sdkVersion, 1)
    }

    func testKeepsMostRecentlyRequestedLocalConfiguration() {
        var state = LocalConfigurationState()
        let custom = FacetConfiguration(
            portRange: 48_000...48_009,
            sdkVersion: 7,
            applicationDeviceId: " UTDID-IOS-1 "
        )

        state.record(custom)

        XCTAssertEqual(state.current.portRange, custom.portRange)
        XCTAssertEqual(state.current.sdkVersion, custom.sdkVersion)
        XCTAssertEqual(state.current.applicationDeviceId, "UTDID-IOS-1")
    }
}
