import Foundation

#if canImport(UIKit)
import UIKit
#endif

/// planning/32 `sources.device` —— **人手直接摸设备屏幕**产生的触点流。
///
/// 方向与 `inputCommand` 相反：那条是「让设备动」，这条是「设备被人碰了」。
/// 在此之前，触点绘制的唯一触发点是收到 `inputCommand`，手指直接摸屏幕不产生任何指令，
/// 于是远端看 LiveView 的人**完全看不见真机旁边的人在干什么**。
///
/// 与 `AlertSignalEmitter` 同款：纯推送，没有对应的请求，所以不能只记 `EventStore`
/// （那是拉模型，没人会来拉）。
///
/// **画在 Web，不画在设备上**：手拿着真机的人本来就看得见自己的手指，画到设备屏幕上
/// 既多余又会烤进录屏。所以 SDK 这侧只负责上报坐标，不碰任何 overlay。
public enum DeviceTouchEmitter {

    /// 推给宿主机的 SDK 事件名（server/gateway 两侧同名）。
    public static let eventName = "deviceTouch"

    /// 推送出口：每个 transport 在 start 时注册、stop 时注销（见 `EventSenderRegistry`）。
    public static let senders = EventSenderRegistry()

    /**
     注入回声静音：接下来这段时间内的物理触点不画、也不上报。

     server 在注入**之前**调这个（`setDeviceTouchMute`）。因为从 LiveView 注入的输入
     在 OS 层产生的就是真实触摸，这里根本分不清「是人手还是我们自己注入的」——
     不打招呼的话，用户在 LiveView 上拖一下，设备端会把它当人手再画一遍，
     屏幕上就多出一条慢半拍的回声。

     按收到的时刻起算，不用绝对时间：两端时钟不同源，传截止时刻还得先对表。

     签名与 `install()` 同理必须留在 `#if canImport(UIKit)` 外面：调用方
     `RequestHandler` 是跨平台编译的（见 install 的注释，同一个坑踩过一次）。
     */
    public static func mute(forMilliseconds ms: Double) {
        #if canImport(UIKit)
        guard ms > 0 else { return }
        lock.lock()
        mutedUntil = Date().timeIntervalSince1970 + ms / 1000
        lock.unlock()
        #endif
    }

    /// 装上物理触摸监听。幂等；无 UIKit 的平台上是 no-op。
    ///
    /// **签名必须留在 `#if` 外面**：调用方 `Facet.start()` 是跨平台编译的，
    /// 把整个方法塞进 UIKit 分支会让 macOS 构建直接挂在「no member 'install'」上。
    /// 这条 iOS 目标编译不出来 —— `xcodebuild -destination 'generic/platform=iOS Simulator'`
    /// 全绿，`swift build` 才报。两个都得跑。
    public static func install() {
        #if canImport(UIKit)
        installUIKitMonitor()
        #endif
    }

    #if canImport(UIKit)
    private static let lock = NSLock()
    private static var installed = false

    /// 采样最小位移（pt）。与两端已定稿的轨迹一致。
    ///
    /// 手指静止时 `sendEvent` 照样按触摸采样率来（60~120Hz），逐条上报只会把 WS 塞满，
    /// 而且没有任何信息量。`began`/`ended` 无条件发，否则短按会整笔消失。
    private static let minMoveDelta: CGFloat = 2

    /// 静音窗口的截止时刻（本机 epoch 秒）。见 `mute(forMilliseconds:)`。
    private static var mutedUntil: TimeInterval = 0
    private static var currentTouchId: String?
    private static var seq: UInt64 = 0
    private static var lastSent: CGPoint?

    /// **`InteractionMonitor` 本来就在仓库里躺着，但从来没有人实例化它** —— 它的文档注释
    /// 写着「WebSocketServer 会把它接到 sendEvent」，那条接线从未存在过，整块是死代码。
    /// 这里补上。
    private static func installUIKitMonitor() {
        lock.lock()
        if installed {
            lock.unlock()
            return
        }
        installed = true
        lock.unlock()

        AppTouchObserver.onTouch = { phase, windowPoint, screenPoint in
            emit(phase: phase, windowPoint: windowPoint, screenPoint: screenPoint)
        }
        AppTouchObserver.install()
    }

    /**
     `windowPoint` 画，`screenPoint` 报 —— 两个坐标系不能混（见 `AppTouchObserver.onTouch`）。

     画：overlay view 挂在触摸所属的 window 上，用的就是 window 坐标。
     报：协议要的是整屏逻辑坐标（`DeviceTouchEvent` 的注释：与 InputCommand 同一坐标系），
     Web 那边按设备屏幕归一化后画。App 非全屏时两者差一个窗口原点。
     */
    private static func emit(phase: String, windowPoint point: CGPoint, screenPoint: CGPoint) {
        lock.lock()
        if Date().timeIntervalSince1970 < mutedUntil {
            // 静音窗口内：整笔都当没发生。注意连 currentTouchId 也不建——
            // 否则窗口结束时会拿一个"没有 began 的半截"继续画。
            lock.unlock()
            return
        }
        if phase == "began" {
            seq &+= 1
            currentTouchId = "dev-\(UInt64(Date().timeIntervalSince1970 * 1000))-\(seq)"
            lastSent = nil
        }
        guard let touchId = currentTouchId else {
            // 没见过 began 的 moved/ended（手势被系统劫走等）：丢，别画出没有起点的半截。
            lock.unlock()
            return
        }
        if phase == "moved", let last = lastSent,
           abs(point.x - last.x) < minMoveDelta, abs(point.y - last.y) < minMoveDelta {
            lock.unlock()
            return
        }
        lastSent = point
        if phase == "ended" || phase == "cancelled" {
            currentTouchId = nil
            lastSent = nil
        }
        lock.unlock()

        // 设备端自己画：`showTouchVisualizer` 里的 `touchVisualizerCanDraw(source:)` 已经
        // 卡了 `mode == "sdk-overlay"` + `sources.device.show`，所以这里无条件调，
        // 由配置决定画不画 —— 与 agent 触点完全同一套判据。
        //
        // **设备端画了就不该 Web 再画**：设备那份要绕 注入→渲染→编码→解码 一圈才到
        // LiveView，Web 那份是即时的，两个同时出现就是一条追着手指跑的重影。
        // 这个「二选一」由 server 侧按 mode 决定要不要往 SSE 推（见 notifyDeviceTouch）。
        let drawKind = phase == "began" ? "touchBegan"
            : phase == "moved" ? "touchMoved"
            : "touchEnded"   // ended / cancelled 都按抬手收尾
        let drawCommand: [String: Any] = ["touchId": touchId, "x": Double(point.x), "y": Double(point.y)]
        // 直接调，不再往主队列丢一次：`UIApplication.sendEvent` 本来就在主线程上，
        // 多一次 dispatch 只会让触点比手指更晚（planning/201 在意的正是主线程上的额外往返）。
        //
        // `drawn` 如实上报：server 靠它决定要不要再推给 Web，而**不是**按 mode 推断
        // （见 protocol 的 DeviceTouchEvent.drawn）。所以这里必须用与实际绘制**同一个**
        // 判据取值，不能另写一份——两份判据早晚会漂。
        let drawn = touchVisualizerCanDraw(source: "device")
        if drawn {
            showTouchVisualizer(kind: drawKind, command: drawCommand, source: "device")
        }

        senders.send(eventName, [
            "touchId": touchId,
            "phase": phase,
            "x": Double(screenPoint.x),
            "y": Double(screenPoint.y),
            "drawn": drawn,
            "t": Int(Date().timeIntervalSince1970 * 1000)
        ])
    }
    #endif
}
