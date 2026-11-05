import XCTest
@testable import FacetSDK

final class PopupShieldToastTests: XCTestCase {

    func testPermissionMessageNamesWhatWasBlocked() {
        let msg = PopupShieldToast.message(kind: PopupShieldToast.permissionKind)
        XCTAssertTrue(msg.contains("系统权限弹窗"))
        XCTAssertTrue(msg.contains("LiveView"))
        XCTAssertTrue(msg.contains("popup-shield set --enabled false"))
    }

    /**
     * 剪贴板必须有自己的文案。合并成一个开关后，打开它的人通常只想拦权限框，未必知道
     * 剪贴板也一起没了——而剪贴板被拦是静默的（读到 nil，不抛异常）。
     */
    func testPasteboardMessageNamesPasteboardNotPermissions() {
        let msg = PopupShieldToast.message(kind: PopupShieldToast.pasteboardKind)
        XCTAssertTrue(msg.contains("剪贴板读取"))
        XCTAssertFalse(msg.contains("系统权限弹窗"))
    }

    func testBothMessagesCarryTheSameRemedyAndShape() {
        for kind in [PopupShieldToast.permissionKind, PopupShieldToast.pasteboardKind] {
            let lines = PopupShieldToast.message(kind: kind).components(separatedBy: "\n")
            XCTAssertEqual(lines.count, 3, "kind=\(kind)")
            XCTAssertTrue(lines[2].contains("--enabled false"), "kind=\(kind)")
        }
    }

    /// 未知 kind 不能崩，也不能给出无意义的文案——降级到权限那一版。
    func testUnknownKindFallsBackToPermissionCopy() {
        XCTAssertEqual(PopupShieldToast.message(kind: "wat"),
                       PopupShieldToast.message(kind: PopupShieldToast.permissionKind))
    }
}
