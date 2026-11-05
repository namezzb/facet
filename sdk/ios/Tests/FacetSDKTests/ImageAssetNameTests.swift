#if canImport(UIKit)
import UIKit
import XCTest
@testable import FacetSDK

final class ImageAssetNameTests: XCTestCase {
    func testNamedImageReportsAssetName() {
        let view = UIImageView(image: UIImage(systemName: "star.fill"))
        XCTAssertEqual(imageAssetName(view), "star.fill")
        XCTAssertEqual(displayItem(for: view).imgName, "star.fill")
    }

    func testDrawnImageAndNonImageViewsReportNothing() {
        let drawn = UIGraphicsImageRenderer(size: CGSize(width: 4, height: 4)).image { ctx in
            UIColor.red.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: 4, height: 4))
        }
        // 绘制出来的图系统给的 asset 名是随机 UUID，不当图片名
        XCTAssertNil(imageAssetName(UIImageView(image: drawn)))
        XCTAssertNil(imageAssetName(UIImageView(image: UIImage(data: drawn.pngData()!))))
        XCTAssertNil(imageAssetName(UIImageView()))
        XCTAssertNil(imageAssetName(UIView()))
        XCTAssertNil(displayItem(for: UIImageView(image: drawn)).imgName)
    }
}
#endif
