import Foundation

#if canImport(UIKit)
import UIKit
#endif

/// planning/188 §4.4 — L1 信号层。
///
/// **信号在 app plane，执行在 device plane。** 系统弹窗跨进程：device plane 看得见却收不到
/// 通知；而弹窗会让 App **失活**，SDK 就在那个进程里，于是信号与执行天然分处两侧。
///
/// 这条补上了闸门（L2）覆盖不到的空窗期：LiveView 观察中、录制中、没有命令流时弹出的
/// 系统弹窗。有了它就**不需要任何定时轮询**。
///
/// 信号**宁滥勿缺**（§4.4.3）：`resignActive` 也会由控制中心、通知中心、来电、App Switcher
/// 触发。这不影响正确性——信号只负责触发一次确认，判别交给 device plane 拉视图树 + selector
/// 匹配。误报代价是一次多余的 dump（且只在信号触发时付），漏报代价是弹窗没人管。
public enum AlertSignalEmitter {

    /// 事件名。server 侧据此调 device plane 做一次确认。
    public static let suspectedTag = "facet.alert.systemAlertSuspected"

    /// 推给宿主机的 SDK 事件名（与 `EventStore` 的 tag 分开：一个是拉、一个是推）。
    public static let suspectedEventName = "alertSuspected"

    /// 推送出口：每个 transport 在 start 时注册、stop 时注销（见 `EventSenderRegistry`）。
    ///
    /// **必须推、不能只记 EventStore**：EventStore 是拉模型（`getEvents`），而 L1 要覆盖的
    /// 恰恰是「没有命令流」的空窗期——那时没有人会来拉。只记不推等于这条信号链是空转的。
    public static let senders = EventSenderRegistry()

    /// `willResignActive` 之后、判定「不是切后台」的等待窗口。
    ///
    /// 系统弹窗只让 App inactive，不会 background；而真正切后台会紧随
    /// `didEnterBackground`。等一小会儿再决定，可以把「切后台 / 划走」这类噪声滤掉，
    /// 又不至于把弹窗的处置拖太久。
    private static let backgroundGraceSeconds: TimeInterval = 0.6

    private static let lock = NSLock()
    private static var installed = false
    private static var enteredBackground = false
    private static var pendingWorkItem: DispatchWorkItem?

    #if canImport(UIKit)
    /// 挂到既有的生命周期观察点旁。幂等：重复调用不会重复注册。
    public static func install() {
        lock.lock()
        if installed {
            lock.unlock()
            return
        }
        installed = true
        lock.unlock()

        _ = NotificationCenter.default.addObserver(
            forName: UIScene.willDeactivateNotification,
            object: nil,
            queue: .main
        ) { _ in onWillResignActive() }

        _ = NotificationCenter.default.addObserver(
            forName: UIScene.didEnterBackgroundNotification,
            object: nil,
            queue: .main
        ) { _ in
            lock.lock()
            enteredBackground = true
            pendingWorkItem?.cancel()
            pendingWorkItem = nil
            lock.unlock()
        }

        _ = NotificationCenter.default.addObserver(
            forName: UIScene.didActivateNotification,
            object: nil,
            queue: .main
        ) { _ in
            lock.lock()
            enteredBackground = false
            lock.unlock()
        }
    }

    private static func onWillResignActive() {
        lock.lock()
        enteredBackground = false
        pendingWorkItem?.cancel()
        let work = DispatchWorkItem { emitIfStillInactive() }
        pendingWorkItem = work
        lock.unlock()
        DispatchQueue.main.asyncAfter(deadline: .now() + backgroundGraceSeconds, execute: work)
    }

    private static func emitIfStillInactive() {
        lock.lock()
        let wentBackground = enteredBackground
        pendingWorkItem = nil
        lock.unlock()

        // 切后台了就不是弹窗——那是用户主动离开，不该触发确认。
        guard !wentBackground else { return }
        guard facetSceneStateName() == "inactive" else { return }

        emit(reason: "resign-active-without-background")
    }
    #else
    public static func install() {}
    #endif

    /// 发一条「疑似系统弹窗」信号。也供权限 API hook 调用（§4.4.1 #2）。
    ///
    /// 两条路都走：`EventStore` 供事后诊断（「那会儿到底有没有发过信号」），
    /// `senders` 供实时驱动。
    public static func emit(reason: String) {
        let params: [String: Any] = [
            "reason": reason,
            // 明确告诉上层：确认与处置要走 device plane，app plane 看不见系统弹窗。
            "confirmVia": "device-plane",
        ]
        EventStore.shared.record(suspectedTag, params: params)
        senders.send(suspectedEventName, params)
    }
}
