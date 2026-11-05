import QuartzCore
import XCTest

@testable import FacetSDK

/// `LayerVisibility` 的几何单测。
///
/// 用纯 `CALayer` 搭树，不碰 UIKit，所以在 macOS 上 `swift test` 就能跑——
/// 而这条判据要防的恰恰是「滚出屏幕仍被当成可见」这种只在真机上才看得出来的问题。
final class LayerVisibilityTests: XCTestCase {

    /// 模拟 window（390×844）+ 一个裁剪的滚动容器 + 容器里的播放器图层。
    private func makeTree(
        scrollFrame: CGRect = CGRect(x: 0, y: 91, width: 390, height: 670),
        playerFrameInScroll: CGRect = CGRect(x: 16, y: 60, width: 358, height: 201),
        masksToBounds: Bool = true
    ) -> (root: CALayer, scroll: CALayer, player: CALayer) {
        let root = CALayer()
        root.frame = CGRect(x: 0, y: 0, width: 390, height: 844)

        let scroll = CALayer()
        scroll.frame = scrollFrame
        scroll.masksToBounds = masksToBounds
        root.addSublayer(scroll)

        let player = CALayer()
        player.frame = playerFrameInScroll
        scroll.addSublayer(player)

        return (root, scroll, player)
    }

    func testPlayerInsideViewportIsVisible() {
        let tree = makeTree()
        XCTAssertTrue(LayerVisibility.intersectsVisibleArea(of: tree.player, in: tree.root))
    }

    /// 这是本次改判据的核心场景：内容向上滚动，播放器被滚出容器上沿。
    func testPlayerScrolledOutOfClippingAncestorIsNotVisible() {
        let tree = makeTree()
        // 模拟滚动：容器 bounds.origin 下移 = 内容上移。播放器整体移出容器上方。
        tree.scroll.bounds = CGRect(x: 0, y: 400, width: 390, height: 670)
        XCTAssertFalse(
            LayerVisibility.intersectsVisibleArea(of: tree.player, in: tree.root),
            "滚出裁剪容器的播放器不该再被当作可见"
        )
    }

    /// 只判「与 window.bounds 相交」是不够的：容器很小、播放器溢出容器时，
    /// 播放器的 window 矩形仍与 window.bounds 相交，但它被容器裁没了。
    func testOverflowingChildOfSmallClippingAncestorIsNotVisible() {
        let tree = makeTree(
            scrollFrame: CGRect(x: 0, y: 0, width: 390, height: 100),
            playerFrameInScroll: CGRect(x: 16, y: 300, width: 358, height: 201)
        )
        // 播放器在 window 里的矩形是 y=300..501，确实落在 window.bounds 内，
        // 但容器只有 0..100 且开了 masksToBounds。
        XCTAssertTrue(tree.player.convert(tree.player.bounds, to: tree.root).intersects(tree.root.bounds))
        XCTAssertFalse(LayerVisibility.intersectsVisibleArea(of: tree.player, in: tree.root))
    }

    /// 祖先没开 masksToBounds 时不裁剪，溢出部分照样画得出来。
    func testOverflowingChildOfNonClippingAncestorStaysVisible() {
        let tree = makeTree(
            scrollFrame: CGRect(x: 0, y: 0, width: 390, height: 100),
            playerFrameInScroll: CGRect(x: 16, y: 300, width: 358, height: 201),
            masksToBounds: false
        )
        XCTAssertTrue(LayerVisibility.intersectsVisibleArea(of: tree.player, in: tree.root))
    }

    func testPartiallyVisiblePlayerCountsAsVisible() {
        let tree = makeTree()
        // 只露出底部一小条。
        tree.scroll.bounds = CGRect(x: 0, y: 250, width: 390, height: 670)
        let rect = LayerVisibility.visibleRect(of: tree.player, in: tree.root)
        XCTAssertFalse(rect.isNull)
        XCTAssertGreaterThan(rect.height, 0)
        XCTAssertLessThan(rect.height, 201, "只应有一部分可见")
    }

    func testPlayerBelowWindowBottomIsNotVisible() {
        let tree = makeTree(
            scrollFrame: CGRect(x: 0, y: 0, width: 390, height: 844),
            playerFrameInScroll: CGRect(x: 16, y: 900, width: 358, height: 201),
            masksToBounds: false
        )
        XCTAssertFalse(LayerVisibility.intersectsVisibleArea(of: tree.player, in: tree.root))
    }

    func testZeroSizedLayerIsNotVisible() {
        let tree = makeTree(playerFrameInScroll: CGRect(x: 16, y: 60, width: 0, height: 0))
        XCTAssertFalse(LayerVisibility.intersectsVisibleArea(of: tree.player, in: tree.root))
    }

    /// 不在同一棵树上时拿不到有意义的几何关系，一律当不可见——
    /// 不要靠 `convert` 在跨树情况下的未定义结果去猜。
    func testDetachedLayerIsNotVisible() {
        let tree = makeTree()
        let orphan = CALayer()
        orphan.frame = CGRect(x: 0, y: 0, width: 100, height: 100)
        XCTAssertFalse(LayerVisibility.intersectsVisibleArea(of: orphan, in: tree.root))
    }

    func testRootItselfIsVisible() {
        let tree = makeTree()
        XCTAssertTrue(LayerVisibility.intersectsVisibleArea(of: tree.root, in: tree.root))
    }
}
