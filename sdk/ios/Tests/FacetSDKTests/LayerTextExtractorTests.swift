import Foundation
import QuartzCore
import XCTest
#if canImport(UIKit)
import UIKit
#endif
@testable import FacetSDK

final class LayerTextExtractorTests: XCTestCase {
    func testExtractsNSStringFromCATextLayer() {
        let layer = CATextLayer()
        layer.string = "plain layer text" as NSString

        XCTAssertEqual(catTextLayerText(layer), "plain layer text")
    }

    func testExtractsStringFromAttributedCATextLayer() {
        let layer = CATextLayer()
        layer.string = NSAttributedString(
            string: "attributed layer text",
            attributes: [.kern: 1.5]
        )

        XCTAssertEqual(catTextLayerText(layer), "attributed layer text")
    }

    func testReturnsNilForNonTextLayerAndMissingString() {
        XCTAssertNil(catTextLayerText(CALayer()))
        XCTAssertNil(catTextLayerText(CATextLayer()))
    }

    #if canImport(UIKit)
    func testLayerHierarchyDisplayItemIncludesCATextLayerText() {
        let layer = CATextLayer()
        layer.frame = CGRect(x: 10, y: 20, width: 120, height: 30)
        layer.string = NSAttributedString(string: "snapshot layer text")

        let item = displayItem(forLayer: layer, depth: 0)

        XCTAssertEqual(item?.cls, "CATextLayer")
        XCTAssertEqual(item?.text, "snapshot layer text")
    }

    func testPlainCATextLayerReportsLayerFontSizeAndColor() throws {
        // 优酷剧集按钮的「VIP」角标：iconfont 字形画在 CATextLayer 里，字体给 UIFont、字号与颜色在图层上
        let layer = CATextLayer()
        layer.frame = CGRect(x: 0, y: 0, width: 20, height: 10.5)
        layer.string = "\u{e784}" as NSString
        layer.font = UIFont.systemFont(ofSize: 30)
        layer.fontSize = 9
        layer.foregroundColor = UIColor(red: 1, green: 221 / 255, blue: 154 / 255, alpha: 1).cgColor

        let item = try XCTUnwrap(displayItem(forLayer: layer, depth: 0))
        XCTAssertEqual(item.textSize, 9)
        XCTAssertEqual(item.textColor, "#FFFFDD9A")
        XCTAssertEqual(item.textMaxLines, 1)

        let named = CATextLayer()
        named.string = "x" as NSString
        named.font = "Helvetica-Bold" as NSString
        named.fontSize = 13
        XCTAssertEqual(catTextLayerStyle(named)?.font?.fontName, "Helvetica-Bold")
        XCTAssertEqual(catTextLayerStyle(named)?.font?.pointSize, 13)
    }

    func testPlainCATextLayerDefaultsAreHelvetica36White() {
        let layer = CATextLayer()
        layer.string = "x" as NSString
        let style = catTextLayerStyle(layer)
        XCTAssertEqual(style?.font?.pointSize, 36)
        XCTAssertEqual(style?.color.flatMap { colorToHex($0) }, "#FFFFFFFF")
    }

    func testAttributedCATextLayerUsesFirstRunAndIgnoresLayerProperties() {
        let layer = CATextLayer()
        layer.fontSize = 30
        layer.foregroundColor = UIColor.white.cgColor
        layer.string = NSAttributedString(string: "会员", attributes: [.font: UIFont.systemFont(ofSize: 11), .foregroundColor: UIColor.red])
        XCTAssertEqual(catTextLayerStyle(layer)?.font?.pointSize, 11)
        XCTAssertEqual(catTextLayerStyle(layer)?.color.flatMap { colorToHex($0) }, "#FFFF0000")

        // 没写属性的富文本按 CoreText 缺省：12 号、黑色
        layer.string = NSAttributedString(string: "会员")
        XCTAssertEqual(catTextLayerStyle(layer)?.font?.pointSize, 12)
        XCTAssertEqual(catTextLayerStyle(layer)?.color.flatMap { colorToHex($0) }, "#FF000000")
    }

    func testNoStyleWithoutStringOrForPlainLayers() {
        XCTAssertNil(catTextLayerStyle(CATextLayer()))
        XCTAssertNil(catTextLayerStyle(CALayer()))
        XCTAssertNil(catTextLayerStyle(nil))
    }

    func testLayerHierarchySkipsInvalidGeometryWithoutPoisoningSiblings() throws {
        let root = CALayer()
        root.frame = CGRect(x: 0, y: 0, width: 200, height: 100)

        let invalid = CALayer()
        invalid.frame = CGRect(x: CGFloat.infinity, y: 0, width: 10, height: 10)
        root.addSublayer(invalid)

        let valid = CATextLayer()
        valid.frame = CGRect(x: 10, y: 20, width: 120, height: 30)
        valid.string = "surviving sibling"
        root.addSublayer(valid)

        let item = try XCTUnwrap(displayItem(forLayer: root, depth: 0))

        XCTAssertEqual(item.subitems.count, 1)
        XCTAssertEqual(item.subitems.first?.text, "surviving sibling")
        XCTAssertNoThrow(try JSONEncoder().encode(item))
    }

    func testFindLayerResolvesPureLayerOidForDetail() {
        let root = CALayer()
        let textLayer = CATextLayer()
        root.addSublayer(textLayer)
        let oid = objectOid(textLayer)

        XCTAssertTrue(findLayer(oid: oid, in: root) === textLayer)
    }
    #endif
}
