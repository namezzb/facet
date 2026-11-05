import Foundation

#if canImport(UIKit)
import UIKit
#endif

#if canImport(ObjectiveC)
import ObjectiveC
#endif

/// planning/335 P3 —— 「界面树变了」信号（iOS）。与 Android `ViewTreeChangeEmitter` 同名同载荷。
///
/// 服务端 `/automation/wait` 原本每 300ms 抓一整帧，界面静止也照抓；有了这条信号，它在界面
/// **真的变了**的那一刻醒来重抓，静止时只按 1s 兜底。信号只表达「可能变了」，判定仍在服务端
/// selector 求值——误报是一次多余的抓帧，漏报由兜底定时收敛。
///
/// 看三件事：
/// - **布局**：swizzle `UIView.layoutSubviews`（UIView 自己实现了它，交换是安全的）。节点出现 /
///   消失、尺寸、文本换行几乎都会引起一次 layout；视频帧只改图层内容、不重新布局，所以视频页安静。
///   不挂 CADisplayLink：那要每帧遍历或签名整棵树，主线程成本不可接受。
/// - **窗口**：`UIWindow` 的可见 / 隐藏 / key 变化。UIAlertController 等窗口级弹出靠这个覆盖
///   （对位 Android 的窗口焦点监听）。
/// - **场景激活**：推一条 `resumed`，让服务端知道「这台设备会发」——从没收到过就一直按老的定时轮询。
///
/// **节流**：首沿立即推，100ms 窗口内的后续变化合并成一条尾沿（Android 第一版只有尾沿，
/// 那 100ms 原样加进检测延迟，真机从 404ms 拉到 713ms）。列表滚动时 layoutSubviews 按帧率来，
/// 节流把上限压在 10 条/秒。
///
/// **发送器按 owner 注册**（`EventSenderRegistry`）：本地服务端与反连客户端可能同时在线，两条通道各注册一份，同时发。
public enum ViewTreeChangeEmitter {

    /// 推给宿主机的 SDK 事件名（与 Android、服务端 `automation/view-change.ts` 一致）。
    public static let eventName = "viewTreeChanged"

    /// SDK 自己挂到 App 窗口上的浮层（触点标记、高亮、连接提示）打这个 tag，
    /// 它们自身的布局不算「App 界面变了」。
    public static let sdkOverlayTag = 0x0C0_0335

    // ── 发送器注册表 ──────────────────────────────────────────────────

    /// 由 transport 在 start 时注册、stop 时注销（见 `EventSenderRegistry`）。
    public static let senders = EventSenderRegistry()

    private static var seq: UInt64 = 0
    private static let seqLock = NSLock()

    /// 发一条。取出发送器快照后在锁外回调，避免 transport 回调里再注册时锁重入。
    static func emit(reason: String) {
        seqLock.lock()
        seq &+= 1
        let current = seq
        seqLock.unlock()
        senders.send(eventName, ["seq": Int(current), "reason": reason])
    }

    // ── 节流（纯逻辑，时钟可注入，便于单测） ─────────────────────────

    /// 首沿 + 尾沿节流。只在主线程用。
    struct Throttle {
        let windowSeconds: TimeInterval
        private(set) var lastEmitAt: TimeInterval = -.infinity
        private(set) var trailingScheduled = false

        init(windowSeconds: TimeInterval = 0.1) {
            self.windowSeconds = windowSeconds
        }

        enum Decision: Equatable {
            /// 立刻推（首沿）。
            case emitNow
            /// 已有尾沿排着，这次合并进去。
            case coalesce
            /// 排一条尾沿，延迟这么多秒后推。
            case scheduleTrailing(after: TimeInterval)
        }

        mutating func onChange(now: TimeInterval) -> Decision {
            if trailingScheduled { return .coalesce }
            let since = now - lastEmitAt
            if since >= windowSeconds {
                lastEmitAt = now
                return .emitNow
            }
            trailingScheduled = true
            return .scheduleTrailing(after: windowSeconds - since)
        }

        /// 尾沿到点推出时调用。
        mutating func onTrailingFired(now: TimeInterval) {
            trailingScheduled = false
            lastEmitAt = now
        }
    }

    /// planning/335 —— **自渲染框架的入口**。Flutter / SwiftUI / WebView 的内容变化不走 UIKit 的
    /// `layoutSubviews`，由各自的接入层（facet_flutter 插件、WebView DOM 脚本…）探测到变化后调这里，
    /// 与布局信号走同一套节流、同一条推送。任意线程可调，统一切回主线程。
    /// 签名留在 `#if` 外：调用方（Flutter 插件等）跨平台编译。
    public static func noteChange(source: String) {
        #if canImport(UIKit) && canImport(ObjectiveC)
        if Thread.isMainThread {
            noteChange(reason: source)
        } else {
            DispatchQueue.main.async { noteChange(reason: source) }
        }
        #endif
    }

    // ── 安装 ──────────────────────────────────────────────────────────

    /// 装上布局 / 窗口 / 场景监听。幂等；无 UIKit 的平台上是 no-op。
    /// 签名留在 `#if` 外：`Facet.start()` 跨平台编译（DeviceTouchEmitter 踩过同一个坑）。
    public static func install() {
        #if canImport(UIKit) && canImport(ObjectiveC)
        if Thread.isMainThread {
            installOnMain()
        } else {
            DispatchQueue.main.async { installOnMain() }
        }
        #endif
    }

    #if canImport(UIKit) && canImport(ObjectiveC)
    private static var installed = false
    private static var throttle = Throttle()
    private static var observers: [NSObjectProtocol] = []

    private static func installOnMain() {
        guard !installed else { return }
        installed = true
        swizzleLayoutSubviews()

        let center = NotificationCenter.default
        let windowNames: [Notification.Name] = [
            UIWindow.didBecomeVisibleNotification,
            UIWindow.didBecomeHiddenNotification,
            UIWindow.didBecomeKeyNotification,
            UIWindow.didResignKeyNotification,
        ]
        for name in windowNames {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { note in
                // SDK 自己的窗口（如果有）不算。
                if let window = note.object as? UIWindow, window.tag == sdkOverlayTag { return }
                noteChange(reason: "window")
            })
        }
        if #available(iOS 13.0, *) {
            observers.append(center.addObserver(forName: UIScene.didActivateNotification, object: nil, queue: .main) { _ in
                emit(reason: "resumed")
            })
        }
        // 装上即推一条：已经在前台的 App 不会再收到 didActivate。
        emit(reason: "resumed")
    }

    private static func swizzleLayoutSubviews() {
        let cls: AnyClass = UIView.self
        guard
            let original = class_getInstanceMethod(cls, #selector(UIView.layoutSubviews)),
            let replacement = class_getInstanceMethod(cls, #selector(UIView.facet_layoutSubviews))
        else { return }
        method_exchangeImplementations(original, replacement)
    }

    /// 布局回调走到这里。**热路径**：列表滚动时按帧率调，只做 O(1) 的判断，不分配。
    fileprivate static func noteLayout(of view: UIView) {
        guard installed, view.window != nil, view.tag != sdkOverlayTag else { return }
        noteChange(reason: "layout")
    }

    private static func noteChange(reason: String) {
        switch throttle.onChange(now: CACurrentMediaTime()) {
        case .emitNow:
            emit(reason: reason)
        case .coalesce:
            break
        case .scheduleTrailing(let after):
            DispatchQueue.main.asyncAfter(deadline: .now() + after) {
                throttle.onTrailingFired(now: CACurrentMediaTime())
                emit(reason: reason)
            }
        }
    }
    #endif
}

#if canImport(UIKit) && canImport(ObjectiveC)
private extension UIView {
    /// 与 `layoutSubviews` 交换过：这里调 `facet_layoutSubviews` 实际执行的是原实现。
    /// **先跑原实现、再观测**，不改变任何布局结果。
    @objc func facet_layoutSubviews() {
        facet_layoutSubviews()
        ViewTreeChangeEmitter.noteLayout(of: self)
    }
}
#endif
