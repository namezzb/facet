import Foundation

/// 本地 WebSocket 服务的起停记进 `EventStore`（`getEvents` 取得到），与 Android SDK 同一套事件名与字段。
///
/// 回前台服务没起来时，事后靠这几条判断卡在哪一步：恢复时还在等旧 listener 取消、
/// 所有端口都绑不上、还是 listener 被取消后没有重起。iOS 上「accept 循环退出」对应 NWListener 被取消。
enum ServerLifecycleEvents {
    static let listening = "facet.server.listening"
    static let bindFailed = "facet.server.bindFailed"
    static let acceptLoopExited = "facet.server.acceptLoopExited"
    static let suspended = "facet.server.suspended"
    static let resume = "facet.server.resume"
    static let startSkipped = "facet.server.startSkipped"

    static func recordListening(port: UInt16) {
        EventStore.shared.record(listening, params: ["port": Int(port)])
    }

    /// 一个端口没绑上。iOS 逐个端口试，每个失败的端口记一条（`portStart` = `portEnd` = 这个端口）；
    /// 带 `nextPort` 说明接着去试下一个，没带就是整段都绑不上。
    static func recordBindFailed(port: UInt16, nextPort: UInt16?, error: Error) {
        var params: [String: Any] = [
            "portStart": Int(port),
            "portEnd": Int(port),
            "error": "\(error)",
        ]
        if let nextPort { params["nextPort"] = Int(nextPort) }
        EventStore.shared.record(bindFailed, params: params)
    }

    /// listener 不再听了：被取消（回后台、stop 或换端口），或 ready 之后出错（带 `error`）。
    /// `restarting` 为 true 表示紧接着会重起。
    static func recordAcceptLoopExited(port: UInt16, stopped: Bool, backgrounded: Bool, restarting: Bool, error: Error? = nil) {
        var params: [String: Any] = [
            "port": Int(port),
            "stopped": stopped,
            "socketClosed": true,
            "backgrounded": backgrounded,
            "restarting": restarting,
        ]
        if let error { params["error"] = "\(error)" }
        EventStore.shared.record(acceptLoopExited, params: params)
    }

    static func recordSuspended(port: UInt16?) {
        var params: [String: Any] = ["hadSocket": port != nil]
        if let port { params["port"] = Int(port) }
        EventStore.shared.record(suspended, params: params)
    }

    /// 回前台的恢复：`starting` 是立即重起；`waitingForCancel` 是旧 listener 还在取消，等它的 `.cancelled` 回调重起
    /// —— 回调一直不来，就是恢复不起来的原因。
    static func recordResume(starting: Bool, pendingPort: UInt16?) {
        var params: [String: Any] = ["action": starting ? "starting" : "waitingForCancel"]
        if let pendingPort { params["port"] = Int(pendingPort) }
        EventStore.shared.record(resume, params: params)
    }

    static func recordStartSkipped(reason: String) {
        EventStore.shared.record(startSkipped, params: ["reason": reason])
    }
}
