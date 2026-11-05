import Foundation

#if canImport(UIKit) && canImport(ObjectiveC)
import ObjectiveC
import UIKit

/**
 观察 App 收到的**全部**物理触摸，供 `DeviceTouchEmitter` 上报（planning/32 `sources.device`）。

 ## 为什么是 swizzle `UIApplication.sendEvent`，而不是别的两种做法

 1. **透明 UIWindow + 覆写 `sendEvent`（仓库里原有的 `InteractionMonitor` 做法）不工作。**
    那个窗口的 `hitTest` 返回 nil 以便触摸透传，而 `UIApplication.sendEvent` 是把事件投给
    **命中的那个窗口**——既然它永远不命中，它的 `sendEvent` 就永远不会因 App 的触摸触发。
    这大概也是那块代码在仓库里躺了很久却从没被实例化的原因：接上去也是空的。

 2. **往 App 的 window 上挂手势识别器**能收到事件，但**取决于挂的时候那个 window 在不在**。
    实测就是这么翻车的：同一份代码，一次跑出 `began/moved`，下一次一条都没有——SDK 在
    `didFinishLaunching` 里启动，那时主 window 常常还没建；`didBecomeVisibleNotification`
    补挂又赶不上所有时序，多 window（modal / alert 自带窗口）还会漏。

 `UIApplication.sendEvent` 是**所有** UIEvent 的必经之路，与 window 生命周期无关，一次装好
 全程有效。只读不改：先调原实现，再取 `event.allTouches`，不吞不改任何事件。
 */
enum AppTouchObserver {

    /**
     phase 为 began/moved/ended/cancelled。

     **两个坐标都给，因为两个用途的坐标系不同**：`windowPoint` 是 `UITouch` 原生的 window
     坐标，设备端画 overlay 要用它（overlay view 就挂在那个 window 上）；`screenPoint` 是
     投影到整屏之后的坐标，上报给 core 要用它（协议说的是「与 InputCommand 同一坐标系」）。

     App 全屏时两者相等，所以从前只传一个也没出事。一旦 App 不占满屏（iPhone Duo 展开后
     的兼容窗口、iPad 台前调度 / Split View），两者差一个窗口原点 —— 把 window 坐标当整屏
     坐标报上去，LiveView 就会把这一笔画到黑边上（见 `InterfaceOrientation.screenPoint`）。
     */
    static var onTouch: ((String, CGPoint, CGPoint) -> Void)?

    private static var installed = false

    static func install() {
        guard !installed else { return }
        installed = true

        let cls = UIApplication.self
        let original = #selector(UIApplication.sendEvent(_:))
        let replacement = #selector(UIApplication.facet_sendEvent(_:))
        guard let originalMethod = class_getInstanceMethod(cls, original),
              let replacementMethod = class_getInstanceMethod(cls, replacement) else {
            return
        }
        method_exchangeImplementations(originalMethod, replacementMethod)
    }

    /// 由 swizzle 后的实现回调。取主触摸点即可：轨迹是单指语义，多指同时按下时
    /// 画第一指已经足够说明「有人在摸这台设备」。
    static func handle(_ event: UIEvent) {
        guard event.type == .touches, let touches = event.allTouches else { return }
        guard let touch = touches.first else { return }
        let phase: String
        switch touch.phase {
        case .began: phase = "began"
        case .moved: phase = "moved"
        case .ended: phase = "ended"
        case .cancelled: phase = "cancelled"
        default: return   // stationary / regionEntered 等对轨迹没有信息量
        }
        let windowPoint = touch.location(in: nil)
        // 拿不到 window 就退回 window 坐标：全屏下它就是对的，非全屏下也好过整笔丢掉。
        let screenPoint = touch.window.map { InterfaceOrientation.screenPoint(windowPoint, in: $0) }
            ?? windowPoint
        onTouch?(phase, windowPoint, screenPoint)
    }
}

private extension UIApplication {
    /// 注意：swizzle 之后这个名字承载的是**原始实现**，所以下面那行不是递归。
    @objc func facet_sendEvent(_ event: UIEvent) {
        self.facet_sendEvent(event)
        AppTouchObserver.handle(event)
    }
}
#endif
