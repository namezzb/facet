#if canImport(UIKit)
import UIKit
import XCTest
@testable import FacetSDK

/// YYLabel 之类不继承 UILabel、自己画字的 View：文字样式按属性探测（CWExtractTextStyleSafely）。
final class CustomTextStyleTests: XCTestCase {
    func testReadsFirstRunAttributesAndLayoutOfASelfDrawingLabel() {
        let view = FakeRichLabel(frame: CGRect(x: 0, y: 0, width: 200, height: 60))
        let paragraph = NSMutableParagraphStyle()
        paragraph.minimumLineHeight = 22
        paragraph.lineSpacing = 4
        view.attributedText = NSAttributedString(string: "标题", attributes: [
            .font: UIFont.systemFont(ofSize: 17, weight: .semibold),
            .foregroundColor: UIColor(red: 1, green: 0, blue: 0, alpha: 1),
            .paragraphStyle: paragraph,
        ])
        view.numberOfLines = 2
        view.textAlignment = .center
        view.textVerticalAlignment = 1
        view.textLayout = FakeTextLayout(rowCount: 2, truncated: true, rect: CGRect(x: 10, y: 0, width: 120, height: 40))

        let style = customTextStyle(view)

        XCTAssertEqual(style?.font?.pointSize, 17)
        XCTAssertEqual(style?.color, UIColor(red: 1, green: 0, blue: 0, alpha: 1))
        XCTAssertEqual(style?.lineHeight, 22)
        XCTAssertEqual(style?.lineSpacing, 4)
        XCTAssertEqual(style?.maxLines, 2)
        XCTAssertEqual(style?.alignment, .center)
        XCTAssertEqual(style?.lineCount, 2)
        XCTAssertEqual(style?.truncated, true)
        // 垂直居中：(60 - 40) / 2 = 10
        XCTAssertEqual(style?.innerBounds?.y, 10)
        XCTAssertEqual(style?.innerBounds?.h, 40)
    }

    func testLayoutWithoutRowsIsNotReported() {
        let view = FakeRichLabel(frame: CGRect(x: 0, y: 0, width: 100, height: 20))
        view.font = UIFont.systemFont(ofSize: 14)
        view.textLayout = FakeTextLayout(rowCount: 0, truncated: false, rect: CGRect(x: 0, y: 0, width: 50, height: 17))
        let style = customTextStyle(view)
        XCTAssertEqual(style?.font?.pointSize, 14)
        XCTAssertNil(style?.lineCount)
        XCTAssertNil(style?.truncated)
        XCTAssertNil(style?.innerBounds)
    }

    func testFallsBackToFontAndTextColorProperties() {
        let view = FakeRichLabel(frame: .zero)
        view.font = UIFont.systemFont(ofSize: 13)
        view.textColor = .blue
        let style = customTextStyle(view)
        XCTAssertEqual(style?.font?.pointSize, 13)
        XCTAssertEqual(style?.color, .blue)
        XCTAssertNil(style?.lineCount)
    }

    func testStandardLabelsAndPlainViewsAreLeftToTheExistingPath() {
        XCTAssertNil(customTextStyle(UILabel()))
        XCTAssertNil(customTextStyle(UIView()))
    }
}

@objc private final class FakeTextLayout: NSObject {
    @objc let rowCount: UInt
    @objc let truncatedLine: NSObject?
    @objc let textBoundingRect: CGRect
    @objc let textBoundingSize: CGSize

    init(rowCount: UInt, truncated: Bool, rect: CGRect) {
        self.rowCount = rowCount
        self.truncatedLine = truncated ? NSObject() : nil
        self.textBoundingRect = rect
        self.textBoundingSize = rect.size
    }
}

@objc private final class FakeRichLabel: UIView {
    @objc var attributedText: NSAttributedString?
    @objc var font: UIFont?
    @objc var textColor: UIColor?
    @objc var numberOfLines: UInt = 1
    @objc var textAlignment: NSTextAlignment = .natural
    @objc var textVerticalAlignment: Int = 0
    @objc var textLayout: FakeTextLayout?
}
#endif
