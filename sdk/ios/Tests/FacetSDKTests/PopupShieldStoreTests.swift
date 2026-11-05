import XCTest
@testable import FacetSDK

final class PopupShieldStoreTests: XCTestCase {
    private let enabledKey = "com.facet.sdk.popupShield.enabled"

    override func setUp() {
        super.setUp()
        clearDefaults()
    }

    override func tearDown() {
        clearDefaults()
        super.tearDown()
    }

    /// planning/187 §1.5.4：缺省 passthrough（不拦），不再默认拦截。
    func testDefaultsOff() {
        XCTAssertEqual(PopupShieldStore.get(), PopupShieldConfig(enabled: false))
    }

    func testSetPersistsBothDirections() {
        XCTAssertEqual(PopupShieldStore.set(["enabled": true]), PopupShieldConfig(enabled: true))
        XCTAssertEqual(PopupShieldStore.get(), PopupShieldConfig(enabled: true))

        XCTAssertEqual(PopupShieldStore.set(["enabled": false]), PopupShieldConfig(enabled: false))
        XCTAssertEqual(PopupShieldStore.get(), PopupShieldConfig(enabled: false))
    }

    /// 无关字段不改变现状——包括合并前的两个旧字段名，它们已经没有意义。
    func testIgnoresUnknownFields() {
        _ = PopupShieldStore.set(["enabled": true])
        XCTAssertEqual(PopupShieldStore.set(["pasteboard": false, "permissionPrompts": false]),
                       PopupShieldConfig(enabled: true))
    }

    private func clearDefaults() {
        UserDefaults.standard.removeObject(forKey: enabledKey)
    }
}

#if canImport(FacetSDKObjC)
import FacetSDKObjC

/**
 * planning/45 + 188 —— Swift 与 ObjC 两侧对同一份 UserDefaults 的解释必须一致。
 *
 * 这条测试的由来：Swift 侧默认翻成 passthrough 时，ObjC 的取值函数仍然「键不存在就
 * 返回 YES」。于是 `getPopupShield` 报「没拦截」而运行时在拦——权限弹窗根本不呈现，
 * watcher 的同意类规则永远等不到目标，且 alert-policy 的冲突检测读的正是 Swift 那个值，
 * 判不出矛盾。分歧只在真机跑系统权限弹窗时才暴露，所以钉在单测里。
 *
 * 断言的是**取值规则**而非运行时开关：后者住在 iOS-only 分支，macOS 上是桩，
 * 而上一次分歧恰恰是因为规则藏在那条分支里没人测得到。
 */
final class PopupShieldCrossLanguageDefaultTests: XCTestCase {
    private let enabledKey = "com.facet.sdk.popupShield.enabled"

    override func setUp() {
        super.setUp()
        clear()
    }

    override func tearDown() {
        clear()
        super.tearDown()
    }

    func testUnsetKeyMeansPassthroughOnBothSides() {
        XCTAssertFalse(PopupShieldStore.get().enabled)
        XCTAssertEqual(PopupShieldStore.get().enabled, FacetPopupShieldStoredFlag(enabledKey),
                       "键不存在必须放行，否则权限弹窗永远不呈现，watcher 的同意规则等不到目标")
    }

    func testExplicitValuesAgreeOnBothSides() {
        for enabled in [true, false] {
            _ = PopupShieldStore.set(["enabled": enabled])
            XCTAssertEqual(PopupShieldStore.get().enabled, FacetPopupShieldStoredFlag(enabledKey))
        }
    }

    /// 两侧必须读**同一个 key**。写死字面量而不是引用常量：常量改名时两边一起改就测不出漂移。
    func testBothSidesUseTheSameKey() {
        XCTAssertEqual(PopupShieldStore.enabledKey, "com.facet.sdk.popupShield.enabled")
        _ = PopupShieldStore.set(["enabled": true])
        XCTAssertTrue(FacetPopupShieldStoredFlag("com.facet.sdk.popupShield.enabled"))
    }

    private func clear() {
        UserDefaults.standard.removeObject(forKey: enabledKey)
    }
}
#endif
