#if canImport(UIKit)
import UIKit
import XCTest
@testable import FacetSDK

/// 颜色分量按四舍五入编码：设计 Token 的取值是四舍五入的，截断会把 10% / 30% 的透明度和带浮点误差的分量报小 1。
final class ColorHexTests: XCTestCase {
    func testRoundsFractionalAlphaLikeTheDesignTokens() {
        XCTAssertEqual(colorToHex(UIColor(white: 1, alpha: 0.1)), "#1AFFFFFF")
        XCTAssertEqual(colorToHex(UIColor(white: 1, alpha: 0.3)), "#4DFFFFFF")
    }

    func testRoundsChannelsThatFloatErrorPushesBelowTheByte() {
        let gold = UIColor(red: 1, green: CGFloat(0xDD) / 255, blue: CGFloat(0x9A) / 255, alpha: 1)
        XCTAssertEqual(colorToHex(gold), "#FFFFDD9A")
    }

    func testTranslucentNeverEncodesAsOpaqueAndClearIsDropped() {
        XCTAssertEqual(colorToHex(UIColor(white: 0, alpha: 0.999)), "#FE000000")
        XCTAssertEqual(colorToHex(UIColor(white: 0, alpha: 1)), "#FF000000")
        XCTAssertNil(colorToHex(UIColor(white: 0, alpha: 0)))
    }
}
#endif
