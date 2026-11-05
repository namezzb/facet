#if canImport(UIKit)
import UIKit
import XCTest
@testable import FacetSDK

/// 焦点引擎认、键盘焦点不认 —— 真机上 `UICollectionViewCell` 在 collection view 上下文里的组合。
private final class FocusEngineOnlyView: UIView {
    override var canBecomeFocused: Bool { true }
    override var canBecomeFirstResponder: Bool { false }
}

/// 反过来的组合，确保新语义不是简单地把所有节点都报成 false。
private final class KeyboardFocusableView: UIView {
    override var canBecomeFocused: Bool { false }
    override var canBecomeFirstResponder: Bool { true }
}

final class InputStateProjectionTests: XCTestCase {
    func testTextFieldProjectsInactiveInputAndPlaceholderThroughBothCollectors() throws {
        let field = UITextField(frame: CGRect(x: 0, y: 0, width: 200, height: 40))
        field.placeholder = "搜索"
        let items = [displayItem(for: field), try XCTUnwrap(displayItem(forLayer: field.layer, depth: 0))]
        for item in items {
            XCTAssertEqual(item.focused, false)
            XCTAssertEqual(item.editable, true)
            XCTAssertEqual(item.editing, false)
            XCTAssertEqual(item.placeholder, "搜索")
            let json = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(item)) as? [String: Any])
            XCTAssertEqual(json["editable"] as? Bool, true)
            XCTAssertEqual(json["focused"] as? Bool, false)
        }
    }

    func testReadOnlyTextViewReportsFalseInsteadOfClaimingItIsEditable() throws {
        let view = UITextView(frame: CGRect(x: 0, y: 0, width: 200, height: 80))
        view.isEditable = false
        XCTAssertEqual(displayItem(for: view).editable, false)
        XCTAssertEqual(try XCTUnwrap(displayItem(forLayer: view.layer, depth: 0)).editable, false)
    }

    /// planning/314 §3.5、裁决 2 —— `focusable` 量的是**能否接收焦点**，不是「是不是 cell」。
    ///
    /// 改之前这里按控件类型分叉：文本控件读 `canBecomeFirstResponder`、其余读
    /// `canBecomeFocused`。后者在 iPhone 上对 `UICollectionViewCell` 默认 true、对 `UIButton`
    /// 返回 false —— 一份优酷真机快照里 67 个 `focusable=true` 全是 cell 子类，18 个 UIButton
    /// 一个都没有。它还进 ref-map 的折叠判据，所以那些假 true 同时把本该折叠的 wrapper 留住了。
    func testFocusableFollowsKeyboardFocusNotTheFocusEngine() throws {
        // 焦点引擎说「可聚焦」、键盘焦点说「不可」—— 旧实现对非文本控件读前者，会报 true。
        // 真机上给出这个组合的就是 UICollectionViewCell 子类（在真实 collection view 上下文里
        // canBecomeFocused 才为 true，裸实例不行，所以这里用显式 override 来表达那个组合）。
        let focusEngineOnly = FocusEngineOnlyView(frame: CGRect(x: 0, y: 0, width: 80, height: 80))
        XCTAssertEqual(displayItem(for: focusEngineOnly).focusable, false)
        XCTAssertEqual(try XCTUnwrap(displayItem(forLayer: focusEngineOnly.layer, depth: 0)).focusable, false)

        // 反过来：键盘焦点可用、焦点引擎不认的，必须报 true。
        let keyboardFocusable = KeyboardFocusableView(frame: CGRect(x: 0, y: 0, width: 80, height: 80))
        XCTAssertEqual(displayItem(for: keyboardFocusable).focusable, true)
        XCTAssertEqual(try XCTUnwrap(displayItem(forLayer: keyboardFocusable.layer, depth: 0)).focusable, true)

        // 输入控件仍然是 focusable —— 这才是这个字段该有的语义。
        let field = UITextField(frame: CGRect(x: 0, y: 0, width: 200, height: 40))
        XCTAssertEqual(displayItem(for: field).focusable, true)
        XCTAssertEqual(try XCTUnwrap(displayItem(forLayer: field.layer, depth: 0)).focusable, true)

        // 纯展示节点不是 focusable，且两条采集路径（view / layer）必须给同一个答案。
        let label = UILabel(frame: CGRect(x: 0, y: 0, width: 100, height: 20))
        XCTAssertEqual(displayItem(for: label).focusable, false)
        XCTAssertEqual(try XCTUnwrap(displayItem(forLayer: label.layer, depth: 0)).focusable, false)
    }

    /// planning/314 §3.1 —— 软键盘是跨进程的，我们观测不到它的按键。
    /// 此前合成节点把 click/longClick/enabled/selected/focused/scrollable 全写成 `false`，
    /// 等于向下游断言「键盘明确不可点击」；正确的事实是「未采集」，即键缺席。
    func testSoftKeyboardSynthesizedNodeReportsUnknownRatherThanFalse() throws {
        let item = DisplayItem.softKeyboard(
            frame: RectPayload(x: 0, y: 400, width: 390, height: 300),
            oid: 9001,
            frameSource: .notification
        )
        XCTAssertNil(item.click)
        XCTAssertNil(item.enabled)
        XCTAssertNil(item.focused)
        XCTAssertNil(item.scrollable)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(item)) as? [String: Any])
        for key in ["click", "longClick", "enabled", "selected", "focused", "scrollable"] {
            XCTAssertNil(json[key], "\(key) 不应出现在 wire 上")
        }
    }
}
#endif
