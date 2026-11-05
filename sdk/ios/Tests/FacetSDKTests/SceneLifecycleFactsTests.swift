import XCTest
#if canImport(UIKit)
import UIKit
#endif
@testable import FacetSDK

/// 台前调度下 `UIScene.activationState` 会说谎。2026-09-18 iPad Air 5 / iPadOS 26.6.1
/// 真机实测（DemoFacet 单 scene、截图对照）：按 Home 把 App 收进侧栏后
/// `didEnterBackgroundNotification` **触发了**，但 `activationState` 稳定停在
/// `.foregroundActive`（连读三次一致，不是抖动）。于是同一个 SDK 的两条上报路径互相矛盾：
/// 事件驱动的 lifecycle 报 background（与屏幕一致），实时读 activationState 的报
/// foregroundActive（与屏幕矛盾）。
///
/// 这组用例钉住「事件事实否决 activationState」这条纠正及其边界。
/// 判据写成纯函数是刻意的：测试 bundle 没有宿主 App，`connectedScenes` 恒为空，
/// 造不出 UIScene。
final class SceneLifecycleFactsTests: XCTestCase {
    #if canImport(UIKit)
    override func tearDown() {
        FacetSceneLifecycleFacts.resetForTests()
        super.tearDown()
    }

    /// 只做减法：没有事件事实时必须原样透传，不能凭空把前台判成后台。
    func testPassesThroughWithoutFacts() {
        for raw in [UIScene.ActivationState.foregroundActive, .foregroundInactive, .background, .unattached] {
            XCTAssertEqual(facetEffectiveActivationState(raw, shelved: false), raw)
        }
    }

    /// 核心：事件说进过后台，就按后台算，不管 activationState 说什么。
    func testShelvedOverridesForegroundActive() {
        XCTAssertEqual(facetEffectiveActivationState(.foregroundActive, shelved: true), .background)
        XCTAssertEqual(facetEffectiveActivationState(.foregroundInactive, shelved: true), .background)
    }

    /// 纠正后三处判据必须一起改口，否则「取窗口 / 取树 / 报状态」会错到不同 scene 上。
    func testDerivedPredicatesFollowTheCorrection() {
        let uncorrected = [UIScene.ActivationState.foregroundActive]
        XCTAssertEqual(facetSceneStateName(from: uncorrected), "active")
        XCTAssertTrue(facetHasForegroundScene(from: uncorrected))

        let corrected = uncorrected.map { facetEffectiveActivationState($0, shelved: true) }
        XCTAssertEqual(facetSceneStateName(from: corrected), "background")
        XCTAssertFalse(facetHasForegroundScene(from: corrected))
    }

    /// 多窗口：按 scene 记，不能一刀切——一个在侧栏、另一个还在主舞台时，活着的那个要留住。
    func testMultiSceneKeepsTheStillActiveOne() {
        let states: [UIScene.ActivationState] = [
            facetEffectiveActivationState(.foregroundActive, shelved: true),
            facetEffectiveActivationState(.foregroundActive, shelved: false),
        ]
        XCTAssertEqual(facetSceneStateName(from: states), "active")
        XCTAssertTrue(facetHasForegroundScene(from: states))
    }

    /// 事实表的读写与清除（回到前台的两个入口都会走 markShelved(_, false)）。
    func testFactStoreSetAndClear() {
        let token = NSObject()
        let id = ObjectIdentifier(token)
        XCTAssertFalse(FacetSceneLifecycleFacts.isShelved(id))

        FacetSceneLifecycleFacts.markShelved(id, true)
        XCTAssertTrue(FacetSceneLifecycleFacts.isShelved(id))

        FacetSceneLifecycleFacts.markShelved(id, false)
        XCTAssertFalse(FacetSceneLifecycleFacts.isShelved(id))
    }

    /// 重复安装不该重复注册观察者，也不该动已有事实。
    func testInstallIsIdempotentAndDoesNotDisturbFacts() {
        let id = ObjectIdentifier(NSObject())
        FacetSceneLifecycleFacts.markShelved(id, true)

        FacetSceneLifecycleFacts.install()
        FacetSceneLifecycleFacts.install()

        XCTAssertTrue(FacetSceneLifecycleFacts.isShelved(id))
    }
    #endif
}
