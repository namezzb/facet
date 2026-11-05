#if canImport(UIKit)
import UIKit
import XCTest
@testable import FacetSDK

/// 深的树沿递归采集不能把主线程栈用完。原来节点的全部取值都在递归函数里算，Debug 构建下一层十几万字节，
/// 2026-10-21 iPad 优酷「短剧」页 7 层就栈溢出、App 崩溃；现在递归帧里只留引用与子节点数组。
final class HierarchyDepthTests: XCTestCase {
    /// 放进窗口：图层采集按屏幕坐标过滤，不在窗口里的节点量不出屏幕位置。
    private var window: UIWindow?

    override func tearDown() {
        window?.isHidden = true
        window = nil
        super.tearDown()
    }

    private func nestedViews(levels: Int) -> UIView {
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 300, height: 600))
        window.isHidden = false
        self.window = window
        let root = UIView(frame: window.bounds)
        window.addSubview(root)
        var parent = root
        for level in 1..<levels {
            let child = level == levels - 1 ? UILabel() : UIView()
            child.frame = parent.bounds.insetBy(dx: 1, dy: 1)
            (child as? UILabel)?.text = "最深一层"
            parent.addSubview(child)
            parent = child
        }
        return root
    }

    private func depth(of item: DisplayItem) -> Int {
        1 + (item.subitems.map(depth(of:)).max() ?? 0)
    }

    /// 在 1 MB 栈的线程上跑：真机主线程只有 1 MB，模拟器的大得多，直接在主线程跑测不出栈溢出。
    /// 只读已经建好的视图与图层。
    private func onDeviceSizedStack<T>(_ body: @escaping () -> T) -> T {
        var result: T?
        let done = DispatchSemaphore(value: 0)
        let thread = Thread { result = body(); done.signal() }
        thread.stackSize = 1 << 20
        thread.start()
        done.wait()
        return result!
    }

    func testLayerWalkReachesTheDepthLimitWithoutExhaustingTheStack() throws {
        let layer = nestedViews(levels: 50).layer
        let item = try XCTUnwrap(onDeviceSizedStack { displayItem(forLayer: layer, depth: 0) })
        XCTAssertEqual(depth(of: item), 49)
    }

    func testViewWalkReachesTheDepthLimitWithoutExhaustingTheStack() {
        let root = nestedViews(levels: 50)
        XCTAssertEqual(depth(of: onDeviceSizedStack { displayItem(for: root) }), 49)
    }
}
#endif
