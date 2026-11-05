import Foundation
import QuartzCore
import XCTest
@testable import FacetSDK

#if canImport(UIKit)
import UIKit

/// planning/168 Phase 1 — `isAnimationInternalLayer` 只裁「动画容器之下、无宿主 UIView」的逐帧
/// 渲染中间层(Lottie 的 MainThreadAnimationLayer / ImageCompositionLayer 等),绝不误删业务
/// 直接用 CALayer 渲染的内容(CATextLayer 文字 / CAShapeLayer 图标 / CAGradientLayer 视觉)。
final class AnimationInternalLayerFilterTests: XCTestCase {
    // 类名后缀命中容器判据(*AnimationLayer / *CompositionLayer),模拟 Lottie 私有层命名。
    final class TestMainThreadAnimationLayer: CALayer {}
    final class TestImageCompositionLayer: CALayer {}
    // 业务自定义、后缀不命中的普通容器。
    final class BusinessCardLayer: CALayer {}

    // ── 裁剪侧 ──

    func testPrunesCompositionLayerUnderAnimationContainer() {
        let container = TestMainThreadAnimationLayer()
        let comp = TestImageCompositionLayer()
        container.addSublayer(comp)
        XCTAssertTrue(isAnimationInternalLayer(comp))
    }

    func testPrunesDeeplyNestedCompositionLayer() {
        let container = TestMainThreadAnimationLayer()
        let outer = TestImageCompositionLayer()
        let inner = CALayer() // 普通 CALayer,但祖先是动画容器
        container.addSublayer(outer)
        outer.addSublayer(inner)
        XCTAssertTrue(isAnimationInternalLayer(inner))
    }

    // ── 保留侧(用户关心的「直接 CALayer 渲染」内容) ──

    func testKeepsCATextLayerNotUnderAnimation() {
        // 业务用 CATextLayer 直接渲染文字,挂在普通容器下 → 不裁。
        let card = BusinessCardLayer()
        let text = CATextLayer()
        text.string = "标题"
        card.addSublayer(text)
        XCTAssertFalse(isAnimationInternalLayer(text))
    }

    func testKeepsCAShapeLayerNotUnderAnimation() {
        let card = BusinessCardLayer()
        let shape = CAShapeLayer()
        card.addSublayer(shape)
        XCTAssertFalse(isAnimationInternalLayer(shape))
    }

    func testKeepsCAGradientLayerNotUnderAnimation() {
        let card = BusinessCardLayer()
        let gradient = CAGradientLayer()
        card.addSublayer(gradient)
        XCTAssertFalse(isAnimationInternalLayer(gradient))
    }

    func testKeepsUIViewBackedLayerEvenUnderAnimationContainer() {
        // 动画容器之下但有宿主 UIView(业务视图) → 保留。
        let container = TestMainThreadAnimationLayer()
        let host = UIView()
        container.addSublayer(host.layer)
        XCTAssertFalse(isAnimationInternalLayer(host.layer))
    }

    func testKeepsAnimationContainerItselfWhenNotUnderAnotherContainer() {
        // 容器自身(祖先不是动画容器)不被裁,作为「这里有动画」的标记节点。
        let card = BusinessCardLayer()
        let container = TestMainThreadAnimationLayer()
        card.addSublayer(container)
        XCTAssertFalse(isAnimationInternalLayer(container))
    }

    func testKeepsPlainLayerWithNoAnimationAncestor() {
        let root = BusinessCardLayer()
        let child = CALayer()
        root.addSublayer(child)
        XCTAssertFalse(isAnimationInternalLayer(child))
    }

    // ── 动画容器**之下**的真实文字(业务自定义 *AnimationLayer 场景) ──

    func testKeepsCATextLayerWithStringUnderAnimationContainer() {
        // 业务自定义 CountdownAnimationLayer(后缀命中)里嵌 CATextLayer 倒计时文字 → 文字保留。
        let container = TestMainThreadAnimationLayer()
        let text = CATextLayer()
        text.string = "05:00"
        container.addSublayer(text)
        XCTAssertFalse(isAnimationInternalLayer(text))
    }

    func testKeepsGroupBranchContainingTextUnderAnimationContainer() {
        // 中间 group 无宿主 view,但子树含文字 → 整条分支保留(group 不裁,文字可达)。
        let container = TestMainThreadAnimationLayer()
        let group = CALayer()
        let text = CATextLayer()
        text.string = "角标"
        container.addSublayer(group)
        group.addSublayer(text)
        XCTAssertFalse(isAnimationInternalLayer(group))
        XCTAssertFalse(isAnimationInternalLayer(text))
    }

    func testStillPrunesTextlessSiblingNextToTextBranch() {
        // 同容器下无文字的兄弟中间层仍被裁——文字救援只保住含文字的分支。
        let container = TestMainThreadAnimationLayer()
        let textGroup = CALayer()
        let text = CATextLayer()
        text.string = "x"
        let shapeGroup = CALayer()
        let shape = CAShapeLayer()
        container.addSublayer(textGroup)
        textGroup.addSublayer(text)
        container.addSublayer(shapeGroup)
        shapeGroup.addSublayer(shape)
        XCTAssertFalse(isAnimationInternalLayer(textGroup))
        XCTAssertTrue(isAnimationInternalLayer(shapeGroup))
    }

    func testStillPrunesEmptyStringTextLayerUnderAnimationContainer() {
        // 空字符串不算真实文字(Lottie 中间层可能带空壳 CATextLayer)。
        let container = TestMainThreadAnimationLayer()
        let text = CATextLayer()
        text.string = ""
        container.addSublayer(text)
        XCTAssertTrue(isAnimationInternalLayer(text))
    }
}
#endif
