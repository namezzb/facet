#if canImport(UIKit)
import UIKit
import XCTest
@testable import FacetSDK

final class ViewControllerRootViewNamingTests: XCTestCase {
    func testControllerRootViewUsesControllerClassName() throws {
        let viewController = NamedRootViewController()
        viewController.loadViewIfNeeded()
        let rootView = try XCTUnwrap(viewController.viewIfLoaded)

        let item = try XCTUnwrap(displayItem(forLayer: rootView.layer, depth: 0))

        XCTAssertEqual(item.cls, "NamedRootView")
        XCTAssertEqual(item.displayName, "NamedRootViewController")
    }

    func testControllerChildViewKeepsViewClassName() throws {
        let viewController = NamedRootViewController()
        viewController.loadViewIfNeeded()
        let rootView = try XCTUnwrap(viewController.viewIfLoaded)
        let childView = NamedChildView()
        rootView.addSubview(childView)

        let item = try XCTUnwrap(displayItem(forLayer: childView.layer, depth: 0))

        XCTAssertEqual(item.cls, "NamedChildView")
        XCTAssertNil(item.displayName)
    }
}

/**
 * 私有层过滤的**两个方向**都要钉住。
 *
 * 判定放宽（从「模块名含 Facet」收到「模块名正好是 FacetSDK，或类型名以 Facet 等开头」）
 * 之后，容易只验"宿主的 view 不再被误滤"而忘了反向——名字确实是我们的那些还得继续滤掉，
 * 否则 SDK 注入的层会漏进被检视 App 的树里。
 */
final class InspectorPrivateLayerFilterTests: XCTestCase {
    func testHostViewsSurviveWhileOurOwnTypeNamesAreStillFiltered() throws {
        // 必须**持有** view：`X().layer` 里那个临时对象当场就被回收，`layer.delegate` 变 nil，
        // 取到的是一个裸 CALayer，宿主类名根本进不了判定（第一版就是这么写错的）。
        let host = PlainHostView()
        let ours = FacetFakeOverlayView()
        let tool = LookinFakeOverlayView()

        // 宿主 App 的普通 view（这里就是测试模块自己的）——必须出得来。
        XCTAssertNotNil(displayItem(forLayer: host.layer, depth: 0))
        // 名字以 Facet 开头的类型，不管在哪个模块，都当作我们自己注入的层滤掉。
        XCTAssertNil(displayItem(forLayer: ours.layer, depth: 0))
        // 调试工具的前缀同理。
        XCTAssertNil(displayItem(forLayer: tool.layer, depth: 0))
    }
}

private final class PlainHostView: UIView {}
private final class FacetFakeOverlayView: UIView {}
private final class LookinFakeOverlayView: UIView {}

private final class NamedRootViewController: UIViewController {
    override func loadView() {
        view = NamedRootView()
    }
}

private final class NamedRootView: UIView {}
private final class NamedChildView: UIView {}
#endif
