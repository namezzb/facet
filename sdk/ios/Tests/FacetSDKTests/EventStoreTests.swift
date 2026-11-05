import Foundation
import CoreFoundation
import XCTest
@testable import FacetSDK

final class EventStoreTests: XCTestCase {
    func testFoundationNumbersZeroAndOneDoNotBecomeBooleans() throws {
        let value = JSONValue(["matrix": [NSNumber(value: 1.0), NSNumber(value: 0), NSNumber(value: 0.5)], "flag": NSNumber(value: true)])
        let decoded = try JSONSerialization.jsonObject(with: JSONEncoder().encode(value)) as! [String: Any]
        let matrix = decoded["matrix"] as! [NSNumber]
        XCTAssertEqual(matrix.map(\.doubleValue), [1, 0, 0.5])
        XCTAssertNotEqual(CFGetTypeID(matrix[0]), CFBooleanGetTypeID())
        XCTAssertNotEqual(CFGetTypeID(matrix[1]), CFBooleanGetTypeID())
        XCTAssertEqual(decoded["flag"] as? Bool, true)
        XCTAssertEqual(CFGetTypeID(decoded["flag"] as! NSNumber), CFBooleanGetTypeID())
    }
    func testFoundationNullRemainsJSONNullInsideCapturedFacts() throws {
        let value = JSONValue(["value": NSNull(), "nested": [NSNull()]])
        let decoded = try JSONSerialization.jsonObject(with: JSONEncoder().encode(value)) as! [String: Any]
        XCTAssertTrue(decoded["value"] is NSNull)
        XCTAssertTrue((decoded["nested"] as? [Any])?.first is NSNull)
    }
}
