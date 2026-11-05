import Foundation

/// SDK 主动推给宿主机的事件出口，**按 owner 注册**（每个 transport 实例一份）。
///
/// 本地服务端与反连客户端可能同时在线（`RemoteConnectionManager` 故意不停本地服务端）。
/// 早先每个推送源只有一个 `eventSender` 槽，两个 transport 都往里写，谁后启动谁赢；
/// `WebSocketClient` 还漏了 `DeviceTouchEmitter`，反连模式下人手触点一条都推不出去。
/// 现在两条通道各注册一份、同时发，stop 时各自注销，不再留下指向已停 transport 的回调。
public final class EventSenderRegistry {
    public typealias Sender = (_ eventName: String, _ payload: [String: Any]) -> Void

    private let lock = NSLock()
    private var senders: [String: Sender] = [:]

    public init() {}

    public func register(owner: String, sender: @escaping Sender) {
        lock.lock()
        senders[owner] = sender
        lock.unlock()
    }

    public func unregister(owner: String) {
        lock.lock()
        senders.removeValue(forKey: owner)
        lock.unlock()
    }

    /// 当前注册了几条通道（诊断与单测用）。
    public var count: Int {
        lock.lock()
        defer { lock.unlock() }
        return senders.count
    }

    /// 发给所有已注册的通道。先取快照再在锁外回调：回调里可能同步重入（换 transport、注销自己）。
    public func send(_ eventName: String, _ payload: [String: Any]) {
        lock.lock()
        let targets = Array(senders.values)
        lock.unlock()
        for target in targets { target(eventName, payload) }
    }
}

/// SDK 全部推送源。transport 在 start 时整组注册、stop 时整组注销 —— 新增推送源加在这里，
/// 两个 transport 自动都接上（早先就是在其中一个 transport 里漏写了一行）。
func allEventSenderRegistries() -> [EventSenderRegistry] {
    [
        DevicePluginRuntime.shared.senders,
        AlertSignalEmitter.senders,
        DeviceTouchEmitter.senders,
        ViewTreeChangeEmitter.senders,
    ]
}

func registerEventSenders(owner: String, _ sender: @escaping EventSenderRegistry.Sender) {
    for registry in allEventSenderRegistries() { registry.register(owner: owner, sender: sender) }
}

func unregisterEventSenders(owner: String) {
    for registry in allEventSenderRegistries() { registry.unregister(owner: owner) }
}
