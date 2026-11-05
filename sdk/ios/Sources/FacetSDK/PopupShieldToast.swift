import Foundation

#if canImport(UIKit)
import UIKit
#endif

enum PopupShieldToast {
    private static let lock = NSLock()
    private static var lastToastTime: [String: TimeInterval] = [:]
    private static let cooldown: TimeInterval = 60

    static let permissionKind = "permission"
    static let pasteboardKind = "pasteboard"

    /**
     * 文案按类别分。合并成一个开关之后，打开它的人通常只想要「别弹权限框」，未必意识到
     * 剪贴板读取也一起没了——而剪贴板被拦是静默的（读到 nil，不抛异常），不说清楚就只剩
     * 「代码好好的，怎么读不到口令」这一种现场。
     */
    static func message(kind: String) -> String {
        let what = kind == pasteboardKind ? "剪贴板读取" : "系统权限弹窗"
        return """
        Facet 已拦截\(what)
        如需关闭：LiveView 设置 → 取消勾选「弹窗拦截」
        或 CLI: facet-cli popup-shield set --enabled false
        """
    }

    /**
     * 冷却**按类别独立**。共用一个冷却的话，权限拦截先打了 toast，之后 60 秒内剪贴板被吞
     * 就完全无声——恰好漏掉上面那句最需要被看见的话。
     */
    static func handleInterception(kind: String) {
        let now = Date().timeIntervalSinceReferenceDate
        lock.lock()
        let last = lastToastTime[kind] ?? 0
        let shouldToast = (now - last) >= cooldown
        if shouldToast {
            lastToastTime[kind] = now
        }
        lock.unlock()

        guard shouldToast else { return }

        #if canImport(UIKit)
        // 单一 tag：两类先后触发时后者替换前者，而不是叠成两块浮层。
        ConnectionToast.present(message(kind: kind), tag: toastTag)
        #endif
    }

    /// 测试用：清掉冷却，避免用例之间互相影响。
    static func resetCooldownForTests() {
        lock.lock()
        lastToastTime.removeAll()
        lock.unlock()
    }

    #if canImport(UIKit)
    private static let toastTag = 0xC005F
    #endif
}
