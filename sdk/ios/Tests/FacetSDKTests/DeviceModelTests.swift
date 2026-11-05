import XCTest
@testable import FacetSDK

final class DeviceModelTests: XCTestCase {
    func testMapsIPhone13IdentifierToMarketingName() {
        XCTAssertEqual(
            DeviceModel.displayName(identifier: "iPhone14,5", fallback: "iPhone"),
            "iPhone 13"
        )
    }

    func testMapsIPhone17IdentifiersToMarketingNames() {
        XCTAssertEqual(
            DeviceModel.displayName(identifier: "iPhone18,2", fallback: "iPhone"),
            "iPhone 17 Pro Max"
        )
        XCTAssertEqual(
            DeviceModel.displayName(identifier: "iPhone18,5", fallback: "iPhone"),
            "iPhone 17e"
        )
    }

    func testMapsIPhone18AndDuoIdentifiersToMarketingNames() {
        XCTAssertEqual(
            DeviceModel.displayName(identifier: "iPhone19,2", fallback: "iPhone"),
            "iPhone 18 Pro"
        )
        XCTAssertEqual(
            DeviceModel.displayName(identifier: "iPhone19,7", fallback: "iPhone"),
            "iPhone 18 Pro Max"
        )
        XCTAssertEqual(
            DeviceModel.displayName(identifier: "iPhone19,4", fallback: "iPhone"),
            "iPhone Duo"
        )
    }

    func testMapsIPadIdentifiersToMarketingNames() {
        XCTAssertEqual(
            DeviceModel.displayName(identifier: "iPad15,7", fallback: "iPad"),
            "iPad (A16)"
        )
        XCTAssertEqual(
            DeviceModel.displayName(identifier: "iPad16,10", fallback: "iPad"),
            "iPad Air 13-inch (M4)"
        )
        XCTAssertEqual(
            DeviceModel.displayName(identifier: "iPad17,1", fallback: "iPad"),
            "iPad Pro 11-inch (M5)"
        )
        XCTAssertEqual(
            DeviceModel.displayName(identifier: "iPad19,1", fallback: "iPad"),
            "iPad mini (A20 Pro)"
        )
    }

    func testUnknownIdentifierFallsBackToIdentifierWhenGeneric() {
        XCTAssertEqual(
            DeviceModel.displayName(identifier: "iPhone99,9", fallback: "iPhone"),
            "iPhone99,9"
        )
    }
}
