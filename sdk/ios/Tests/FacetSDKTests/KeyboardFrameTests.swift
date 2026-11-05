import CoreGraphics
import XCTest
@testable import FacetSDK

/// 软键盘占位的 frame 判定。
///
/// 历史症状：LiveView 画面被一块铺满整屏的「⌨ 软键盘 keyboard」占位盖住，而且键盘明明
/// 没有弹出，占位却一直在。
///
/// 根因：键盘窗口层级是 `UIRemoteKeyboardWindow → UIInputSetContainerView → UIInputSetHostView`。
/// 只有 HostView 随键盘升降（收起时整体移到屏幕下方），ContainerView 恒定铺满整屏且不随键盘动。
/// 旧的 `findKeyboardContainer` 是先序 DFS + "任一类名命中即返回"，于是总是先撞上外层的
/// ContainerView 就返回了，永远轮不到 HostView：占位铺满整屏；键盘收起后那个窗口仍在，
/// 于是继续铺着。
///
/// 按可见候选和宿主窗口几何判定，避免小窗里的整窗容器被当成键盘。
final class KeyboardFrameTests: XCTestCase {
    private let screen = CGRect(x: 0, y: 0, width: 390, height: 844)

    func testAcceptsRealKeyboardFrameAtBottom() {
        // iPhone 13 竖屏中文键盘约 336pt 高，贴着屏幕底部。
        let keyboard = CGRect(x: 0, y: 508, width: 390, height: 336)
        XCTAssertTrue(isPlausibleKeyboardFrame(keyboard, viewport: screen))
    }

    func testRejectsFullScreenContainer() {
        // 这条是本次 bug 的正脸：UIInputSetContainerView 铺满整屏。
        XCTAssertFalse(isPlausibleKeyboardFrame(screen, viewport: screen))
    }

    func testRejectsNearlyFullScreenContainer() {
        // 别让"差几个点"的容器溜进来（安全区/状态栏差异）。
        let almostFull = CGRect(x: 0, y: 0, width: 390, height: 800)
        XCTAssertFalse(isPlausibleKeyboardFrame(almostFull, viewport: screen))
    }

    func testRejectsDismissedKeyboardBelowScreen() {
        // 收起态：HostView 整体移到屏幕下方。
        let dismissed = CGRect(x: 0, y: 844, width: 390, height: 336)
        XCTAssertFalse(isPlausibleKeyboardFrame(dismissed, viewport: screen))
    }

    func testRejectsZeroHeightShell() {
        let shell = CGRect(x: 0, y: 508, width: 390, height: 0)
        XCTAssertFalse(isPlausibleKeyboardFrame(shell, viewport: screen))
    }

    func testRejectsFrameFloatingInUpperHalf() {
        // 键盘总是贴着屏幕底部；悬在上半屏的不是键盘。
        let floating = CGRect(x: 0, y: 40, width: 390, height: 200)
        XCTAssertFalse(isPlausibleKeyboardFrame(floating, viewport: screen))
    }

    func testAcceptsLandscapeKeyboard() {
        // 横屏时键盘占比更高，但仍远不到满屏——不能被 0.9 那条误杀。
        let landscape = CGRect(x: 0, y: 0, width: 844, height: 390)
        let keyboard = CGRect(x: 0, y: 155, width: 844, height: 235)
        XCTAssertTrue(isPlausibleKeyboardFrame(keyboard, viewport: landscape))
    }

    // MARK: - 候选选择（类名只是粗筛，几何才是判据）

    func testPicksKeyboardNotFullScreenContainerWhenBothMatchByName() {
        // 本次 bug 的原貌：ContainerView(全屏) 和 HostView(键盘) 类名都命中。
        let container = screen
        let host = CGRect(x: 0, y: 508, width: 390, height: 336)
        let picked = selectKeyboardFrame(named: [container, host], fallback: [], viewport: screen)
        XCTAssertEqual(picked, host)
    }

    func testPicksTallestAmongNestedKeyboardParts() {
        // 键盘整体 vs 其内部的候选栏——取整体。
        let host = CGRect(x: 0, y: 508, width: 390, height: 336)
        let suggestionBar = CGRect(x: 0, y: 508, width: 390, height: 44)
        let picked = selectKeyboardFrame(named: [suggestionBar, host], fallback: [], viewport: screen)
        XCTAssertEqual(picked, host)
    }

    func testFallsBackToGeometryWhenNoClassNameMatches() {
        // 将来 UIKit 换了内部类名：named 为空，仍能从窗口里挑出键盘那块。
        let host = CGRect(x: 0, y: 508, width: 390, height: 336)
        let picked = selectKeyboardFrame(named: [], fallback: [screen, host], viewport: screen)
        XCTAssertEqual(picked, host)
    }

    func testNamedMatchesThatFailGeometryDoNotBlockFallback() {
        // 类名命中的只有全屏容器（几何不合格）→ 不能就此返回 nil，要继续用兜底组。
        let host = CGRect(x: 0, y: 508, width: 390, height: 336)
        let picked = selectKeyboardFrame(named: [screen], fallback: [screen, host], viewport: screen)
        XCTAssertEqual(picked, host)
    }

    func testReturnsNilWhenNothingLooksLikeAKeyboard() {
        // 键盘收起：窗口还在，但里面没有任何一块符合几何判据。
        let dismissed = CGRect(x: 0, y: 844, width: 390, height: 336)
        let picked = selectKeyboardFrame(named: [screen, dismissed], fallback: [screen, dismissed], viewport: screen)
        XCTAssertNil(picked)
    }

    func testWindowedIPadContainerDoesNotBecomeKeyboard() {
        // snapshot 77e6bb3e: 920 < 1024 * 0.9，旧的物理屏幕阈值会放过整窗容器。
        let viewport = CGRect(x: 158, y: 52, width: 1049.5, height: 920)
        XCTAssertNil(selectKeyboardFrame(named: [viewport], fallback: [viewport], viewport: viewport))
        let keyboard = CGRect(x: 158, y: 652, width: 1049.5, height: 320)
        XCTAssertEqual(selectKeyboardFrame(named: [viewport, keyboard], fallback: [], viewport: viewport), keyboard)
        XCTAssertEqual(selectKeyboardFrame(named: [viewport], fallback: [viewport, keyboard], viewport: viewport), keyboard)
    }

    func testOffsetViewportUsesItsOwnBottomAndMidpoint() {
        let viewport = CGRect(x: 158, y: 600, width: 600, height: 400)
        let keyboard = CGRect(x: 158, y: 800, width: 600, height: 200)
        XCTAssertTrue(isPlausibleKeyboardFrame(keyboard, viewport: viewport))
        XCTAssertFalse(isPlausibleKeyboardFrame(CGRect(x: 158, y: 600, width: 600, height: 100), viewport: viewport))
        XCTAssertFalse(isPlausibleKeyboardFrame(CGRect(x: 158, y: 1000, width: 600, height: 200), viewport: viewport))
        XCTAssertFalse(isPlausibleKeyboardFrame(CGRect(x: 800, y: 800, width: 300, height: 200), viewport: viewport))
    }

}

#if canImport(UIKit)
import UIKit

private final class KeyboardItemContainerProbe: UIView {}

final class KeyboardWindowTests: XCTestCase {
    @MainActor
    func testWindowedContainerAndKeyboardVisibility() {
        let window = UIWindow(frame: CGRect(x: 158, y: 52, width: 1049.5, height: 920))
        window.isHidden = false
        defer { window.isHidden = true }
        let container = KeyboardItemContainerProbe(frame: window.bounds)
        window.addSubview(container)
        XCTAssertNil(keyboardFrame(in: window)?.frame, "整窗容器不能成为 SoftKeyboard")

        let keyboard = KeyboardItemContainerProbe(frame: CGRect(x: 0, y: 600, width: 1049.5, height: 320))
        container.addSubview(keyboard)
        let expected = window.convert(keyboard.frame, to: window.screen.coordinateSpace)
        XCTAssertEqual(keyboardFrame(in: window)?.frame, expected, "实际键盘仍应保留屏幕坐标")
        keyboard.isHidden = true
        XCTAssertNil(keyboardFrame(in: window)?.frame)
        keyboard.isHidden = false
        container.alpha = 0
        XCTAssertNil(keyboardFrame(in: window)?.frame, "隐藏祖先的子树不能形成遮挡")
        container.alpha = 1
        keyboard.frame.origin.y = window.bounds.maxY
        XCTAssertNil(keyboardFrame(in: window)?.frame, "移到窗口外的收起态键盘不能形成遮挡")
        keyboard.frame.origin.y = 600
        window.isHidden = true
        XCTAssertNil(keyboardFrame(in: window)?.frame)
    }

    /// 通知拿得到时用系统给的答案，并把出处标成 known；拿不到才退回扫描。
    func testNotificationFrameWinsAndIsLabelled() {
        let window = UIWindow(frame: CGRect(x: 158, y: 52, width: 1049.5, height: 920))
        window.isHidden = false
        defer { window.isHidden = true; KeyboardFrameNotification.setObservedForTesting(nil) }
        let container = KeyboardItemContainerProbe(frame: window.bounds)
        window.addSubview(container)
        let scanned = KeyboardItemContainerProbe(frame: CGRect(x: 0, y: 600, width: 1049.5, height: 320))
        container.addSubview(scanned)

        KeyboardFrameNotification.setObservedForTesting(nil)
        let fallback = keyboardFrame(in: window)
        XCTAssertEqual(fallback?.source, .windowScan, "没有通知时走扫描，并如实标成重建")

        // 系统给的那份与扫描结果不同：通知优先，因为它就是答案本身。
        let authoritative = CGRect(x: 158, y: 569, width: 1049.5, height: 403)
        KeyboardFrameNotification.setObservedForTesting(authoritative)
        let observed = keyboardFrame(in: window)
        XCTAssertEqual(observed?.frame, authoritative)
        XCTAssertEqual(observed?.source, .notification)
    }

    /// 陈旧/跨 scene 的通知值不能盖过扫描：它要过同一道几何判据。
    func testImplausibleNotificationFrameFallsBackToScan() {
        let window = UIWindow(frame: CGRect(x: 158, y: 52, width: 1049.5, height: 920))
        window.isHidden = false
        defer { window.isHidden = true; KeyboardFrameNotification.setObservedForTesting(nil) }
        let container = KeyboardItemContainerProbe(frame: window.bounds)
        window.addSubview(container)
        let scanned = KeyboardItemContainerProbe(frame: CGRect(x: 0, y: 600, width: 1049.5, height: 320))
        container.addSubview(scanned)

        // 整窗大小 —— 正是 77e6bb3e 那个反例的形状，通知给了也不能认。
        KeyboardFrameNotification.setObservedForTesting(window.frame)
        let result = keyboardFrame(in: window)
        XCTAssertEqual(result?.source, .windowScan, "不合几何判据的通知值要退回扫描")
        XCTAssertNotEqual(result?.frame, window.frame)
    }
}
#endif
