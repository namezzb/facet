import Foundation

#if canImport(UIKit)
import UIKit

/// 真实触摸注入（`operate tap` 用的同一条路）。见 `activate(_:)` 的说明：
/// 手势不能靠改 recognizer.state 触发，只能真的点一下。
@_silgen_name("FacetInputTapAtPoint")
private func FacetInputTapAtPoint(_ x: CGFloat, _ y: CGFloat, _ window: UIWindow) -> Int32
#endif

/// planning/188 Phase 3 — app plane 弹窗 watcher。
///
/// 与 device plane 的分工：系统弹窗跨进程、只有 DeviceKit 能点；**自绘弹层只有这里看得清**
/// （进程内直接遍历自己的视图树，语义与 a11y 属性齐全）。iOS / Android 在这一层是对称的。
///
/// 触发时机与 device plane 一致：**只在请求闸门**，没有定时轮询。

public struct AppAlertRule {
    public let name: String
    public let priority: Int
    public let enabled: Bool
    public let watch: [String: Any]
    public let tap: [String: Any]
    public let allowTextOnlyMatch: Bool

    static func parse(_ raw: [String: Any]) throws -> AppAlertRule {
        guard let name = raw["name"] as? String, !name.isEmpty else {
            throw WatcherSelectorError.invalid("rule name must be a non-empty string")
        }
        guard let watch = raw["watch"] as? [String: Any] else {
            throw WatcherSelectorError.invalid("rule \(name): watch is required")
        }
        guard let action = raw["action"] as? [String: Any],
              let tap = action["tap"] as? [String: Any] else {
            throw WatcherSelectorError.invalid("rule \(name): action.tap is required")
        }
        let allowTextOnly = (raw["allowTextOnlyMatch"] as? Bool) ?? false
        if !allowTextOnly {
            let textOnly: Set<String> = ["label", "text"]
            let dims = [WatcherSelector.primaryMatchBy(watch), WatcherSelector.primaryMatchBy(tap)]
            if dims.allSatisfy({ textOnly.contains($0) }) {
                throw WatcherSelectorError.invalid(
                    "rule \(name): matches only on label/text, which drifts with locale and copy. "
                    + "Prefer testId / accessibilityName, or set allowTextOnlyMatch: true."
                )
            }
        }
        return AppAlertRule(
            name: name,
            priority: (raw["priority"] as? Int) ?? 0,
            enabled: (raw["enabled"] as? Bool) ?? true,
            watch: watch,
            tap: tap,
            allowTextOnlyMatch: allowTextOnly
        )
    }
}

public struct AppAlertHandledRecord {
    public let ruleName: String
    public let matchedBy: String
    public let alertLabel: String
    public let actionTaken: String
    public let at: String
    /// 188 —— 哪一层触发的。**只有闸门（L2）由设备侧自报**：它是进程内自发的，
    /// server 无从知道。主动清场 / 信号确认走 RPC 进来，由发起方在 server 侧盖章。
    public let trigger: String?

    public var asDictionary: [String: Any] {
        var dict: [String: Any] = [
            "ruleName": ruleName,
            // 与 device plane 的记录同构，`plane` 让「弹窗被谁处置的」不再含糊。
            "plane": "app",
            "matchedBy": matchedBy,
            "alertLabel": alertLabel,
            "actionTaken": actionTaken,
            "at": at,
        ]
        if let trigger { dict["trigger"] = trigger }
        return dict
    }
}

public struct AppAlertWatcherConfig {
    public let enabled: Bool
    public let rules: [AppAlertRule]
    public let gateOnCommand: Bool
    public let raw: [String: Any]

    static let disabled = AppAlertWatcherConfig(
        enabled: false, rules: [], gateOnCommand: true,
        raw: ["enabled": false, "rules": [], "gateOnCommand": true]
    )

    static func parse(_ raw: [String: Any]) throws -> AppAlertWatcherConfig {
        var rules: [AppAlertRule] = []
        var seen = Set<String>()
        for item in (raw["rules"] as? [[String: Any]]) ?? [] {
            let rule = try AppAlertRule.parse(item)
            guard !seen.contains(rule.name) else {
                throw WatcherSelectorError.invalid("duplicate rule name: \(rule.name)")
            }
            seen.insert(rule.name)
            rules.append(rule)
        }
        return AppAlertWatcherConfig(
            enabled: (raw["enabled"] as? Bool) ?? false,
            rules: rules,
            gateOnCommand: (raw["gateOnCommand"] as? Bool) ?? true,
            raw: raw
        )
    }

    /// priority 降序 → name 字典序；首个命中生效。与其余三端同序。
    var evaluationOrder: [AppAlertRule] {
        rules.filter(\.enabled).sorted { lhs, rhs in
            lhs.priority != rhs.priority ? lhs.priority > rhs.priority : lhs.name < rhs.name
        }
    }
}

public final class AppAlertWatcher {
    public static let shared = AppAlertWatcher()

    /// 只闸「会被弹层干扰」的方法。截图不闸——截图本就该拍到弹层。
    private static let gatedMethods: Set<String> = [
        "getHierarchySnapshot",
        "inputCommand",
        "selectView",
        "getViewDetail",
    ]

    private static let maxHandledLog = 20

    private let lock = NSLock()
    private var storedConfig: AppAlertWatcherConfig = .disabled
    private var handledLog: [AppAlertHandledRecord] = []
    private let timestampFormatter = ISO8601DateFormatter()

    private init() {}

    public var config: AppAlertWatcherConfig {
        if let override = DebugLeases.watcherOverride() { return override }
        lock.lock(); defer { lock.unlock() }
        return storedConfig
    }

    public var lastHandled: [AppAlertHandledRecord] {
        lock.lock(); defer { lock.unlock() }
        return handledLog
    }

    public func update(_ next: AppAlertWatcherConfig) {
        lock.lock(); defer { lock.unlock() }
        storedConfig = next
    }

    public func shouldGate(method: String) -> Bool {
        let current = config
        guard current.enabled, current.gateOnCommand, !current.rules.isEmpty else { return false }
        return Self.gatedMethods.contains(method)
    }

    /// 处置一次；返回记录。没有递归——app plane 的弹层不像系统弹窗那样连环，
    /// 若确有连环，下一条命令的闸门会接着处置。
    ///
    /// **必须在主线程执行**：遍历视图树、`sendActions` 都是 UIKit 调用，而调用方是
    /// transport 的网络队列。曾经直接在网络队列上跑，点到按钮触发 `removeFromSuperview`
    /// 时 CoreAutoLayout 直接抛异常把被测 App 打崩——弹窗处置把 App 弄挂，比不处置还糟。
    ///
    /// 用同步派发而不是 async：闸门的语义是「这条命令执行前弹层已经没了」，异步派发会让
    /// 命令抢在处置之前跑掉，闸门就白设了。
    @discardableResult
    public func handleIfNeeded(trigger: String? = nil, requiredHolder: String? = nil) -> [AppAlertHandledRecord] {
        let current = config
        guard current.enabled, !current.rules.isEmpty else { return [] }

        #if canImport(UIKit)
        if !Thread.isMainThread {
            return DispatchQueue.main.sync { self.handleOnMainThread(self.config, trigger: trigger, requiredHolder: requiredHolder) }
        }
        return handleOnMainThread(current, trigger: trigger, requiredHolder: requiredHolder)
        #else
        return []
        #endif
    }

    #if canImport(UIKit)
    private func handleOnMainThread(_ current: AppAlertWatcherConfig, trigger: String?, requiredHolder: String?) -> [AppAlertHandledRecord] {
        guard current.enabled, let scope = Self.overlayScope() else { return [] }
        for rule in current.evaluationOrder {
            do {
                let watched = try WatcherSelector.evaluate(rule.watch, in: scope.node)
                guard !watched.isEmpty else { continue }
                let targets = try WatcherSelector.evaluate(rule.tap, in: scope.node)
                guard !targets.isEmpty else { continue }
                // strict：多命中拒绝动手。自绘弹层误点的代价远大于系统弹窗（可能点到「确认支付」）。
                guard targets.count == 1 else { continue }
                guard let view = scope.views[targets[0].id] else { continue }
                if let holder = requiredHolder, !DebugLeases.owned("watcher", holder: holder) { return [] }
                guard NSDictionary(dictionary: config.raw).isEqual(to: current.raw) else { return [] }
                guard Self.activate(view) else { continue }

                let record = AppAlertHandledRecord(
                    ruleName: rule.name,
                    matchedBy: WatcherSelector.primaryMatchBy(rule.watch),
                    alertLabel: watched[0].label ?? watched[0].text ?? "",
                    actionTaken: "tap(\(targets[0].testId ?? targets[0].label ?? targets[0].id))",
                    at: timestampFormatter.string(from: Date()),
                    trigger: trigger
                )
                append(record)
                return [record]
            } catch {
                // 规则非法：跳过并留痕，不静默
                EventStore.shared.record("facet.alertWatcher.ruleRejected", params: [
                    "rule": rule.name,
                    "error": (error as? WatcherSelectorError)?.message ?? String(describing: error),
                ])
                continue
            }
        }
        return []
    }
    #endif

    private func append(_ record: AppAlertHandledRecord) {
        lock.lock(); defer { lock.unlock() }
        handledLog.append(record)
        if handledLog.count > Self.maxHandledLog {
            handledLog.removeFirst(handledLog.count - Self.maxHandledLog)
        }
    }
}

#if canImport(UIKit)
extension AppAlertWatcher {
    struct OverlayScope {
        let node: WatcherNode
        /// 归一化节点 id → 真实 view，用于点击。
        let views: [String: UIView]
    }

    /// 188 §4.3 — **只取顶层弹层候选子树，不扫全树**。
    ///
    /// 候选定义：最上层 window 里最后加入的那个 root subview（弹层的典型形态：覆盖在
    /// 内容之上、最后被 addSubview 的容器），以及当前 presented view controller 的 view。
    /// 候选为空即短路。
    static func overlayScope() -> OverlayScope? {
        guard let window = topmostWindow() else { return nil }

        var root: UIView?
        if let presented = topPresentedViewController(from: window.rootViewController) {
            root = presented.view
        }
        if root == nil {
            root = window.subviews.last
        }
        guard let scopeRoot = root else { return nil }

        var views: [String: UIView] = [:]
        var counter = 0
        func walk(_ view: UIView) -> WatcherNode {
            counter += 1
            let id = "v\(counter)"
            views[id] = view
            let identifier = view.accessibilityIdentifier.flatMap { $0.isEmpty ? nil : $0 }
            let a11y = view.accessibilityLabel.flatMap { $0.isEmpty ? nil : $0 }
            let title = (view as? UIButton)?.title(for: .normal)
                ?? (view as? UILabel)?.text
            return WatcherNode(
                id: id,
                type: normalizedType(view),
                testId: identifier,
                a11yName: a11y,
                label: a11y ?? title,
                text: title ?? a11y,
                children: view.subviews.map(walk)
            )
        }
        return OverlayScope(node: walk(scopeRoot), views: views)
    }

    private static func topmostWindow() -> UIWindow? {
        return activeWindows()
            .filter { !$0.isHidden && $0.alpha > 0 }
            .max(by: { $0.windowLevel < $1.windowLevel })
    }

    private static func topPresentedViewController(from root: UIViewController?) -> UIViewController? {
        var current = root
        var presented: UIViewController?
        while let next = current?.presentedViewController {
            presented = next
            current = next
        }
        return presented
    }

    /// 归一化控件类型，与其余三端对齐。
    static func normalizedType(_ view: UIView) -> String {
        if view is UIButton { return "button" }
        if view is UILabel { return "statictext" }
        if view is UITextField || view is UITextView { return "textfield" }
        if view is UIImageView { return "image" }
        if view is UISwitch { return "switch" }
        let name = String(describing: type(of: view)).lowercased()
        if name.contains("alert") { return "alert" }
        if name.contains("sheet") { return "sheet" }
        if name.contains("dialog") { return "dialog" }
        return "other"
    }

    /**
     * 触发一个 view 的点击。

     * `UIControl` 走 `sendActions`——那是公开且确定的路径。
     *
     * **手势不能靠改 `recognizer.state` 触发。** discrete recognizer（tap）的状态机要求从
     * `.possible` 正常流转，直接赋 `.ended` 在多数情况下不会调用 target-action：于是
     * 「记录说处置了、弹层其实还在」，比不处置更糟——strict 的全部意义就是不误报。
     *
     * 非 `UIControl` 一律**注入一次真实触摸**：SDK 已有 `FacetInputTapAtPoint`，
     * 就是 `operate tap` 走的同一条路。选它而不是反射 recognizer 的 target-action，
     * 是因为后者只看得见 `view.gestureRecognizers`——而弹层的手势**通常挂在容器上**，
     * 命中的却是里面的 label，逐个 view 找 recognizer 会直接漏掉。真实触摸经正常事件
     * 分发，手势挂在哪一层、`UIControl`、hit-test 拦截全按系统规则走，不必逐类猜测；
     * 且与 `operate tap` 同路，行为与产品其它入口一致。
     *
     * 被遮挡时触摸会落在遮挡物上从而失败——这是**想要的**：够不到就不该报处置。
     * 拿不到 window 或注入失败同样如实返回 false，让上层记为「未处置」。
     */
    static func activate(_ view: UIView) -> Bool {
        if let control = view as? UIControl, control.isEnabled {
            control.sendActions(for: .touchUpInside)
            return true
        }
        guard view.isUserInteractionEnabled, let window = view.window else { return false }
        let center = view.convert(CGPoint(x: view.bounds.midX, y: view.bounds.midY), to: window)
        guard center.x.isFinite, center.y.isFinite else { return false }
        return FacetInputTapAtPoint(center.x, center.y, window) == 1
    }
}
#endif

extension AppAlertWatcher {
    /// `getAlertWatcher` / `setAlertWatcher` 的响应载荷。
    static func statePayload() -> [String: Any] {
        [
            "config": shared.config.raw,
            "lastHandled": shared.lastHandled.map(\.asDictionary),
        ]
    }
}
