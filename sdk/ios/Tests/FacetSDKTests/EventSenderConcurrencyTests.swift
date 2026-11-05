import XCTest
@testable import FacetSDK

final class EventSenderConcurrencyTests: XCTestCase {
    /// 回调里注销自己（换 transport 的形状）不能死锁，也不能影响本轮已取快照的发送。
    func testAlertSenderMayUnregisterItselfDuringEmission() {
        let owner = "test-\(#function)"
        defer { AlertSignalEmitter.senders.unregister(owner: owner) }
        var names: [String] = []

        AlertSignalEmitter.senders.register(owner: owner) { name, _ in
            names.append(name)
            AlertSignalEmitter.senders.unregister(owner: owner)
        }
        AlertSignalEmitter.emit(reason: "test")
        AlertSignalEmitter.emit(reason: "test")

        XCTAssertEqual(names, [AlertSignalEmitter.suspectedEventName])
    }

    /// 本地服务端与反连客户端同时在线：两条通道都要收到，后注册的不能顶掉先注册的。
    func testTwoTransportsBothReceiveEveryEvent() {
        let registry = EventSenderRegistry()
        var server: [String] = []
        var client: [String] = []
        registry.register(owner: "ws-server") { name, _ in server.append(name) }
        registry.register(owner: "ws-client") { name, _ in client.append(name) }

        registry.send("deviceTouch", [:])
        registry.unregister(owner: "ws-client")
        registry.send("deviceTouch", [:])

        XCTAssertEqual(server, ["deviceTouch", "deviceTouch"])
        XCTAssertEqual(client, ["deviceTouch"])
        XCTAssertEqual(registry.count, 1)
    }

    /// 反连客户端早先漏注册了 `DeviceTouchEmitter`：整组注册必须覆盖全部推送源，注销也整组注销。
    func testRegisterEventSendersCoversEveryPushSource() {
        let owner = "test-\(#function)"
        var received: [String] = []
        registerEventSenders(owner: owner) { name, _ in received.append(name) }

        DevicePluginRuntime.shared.senders.send("plugin", [:])
        AlertSignalEmitter.senders.send("alert", [:])
        DeviceTouchEmitter.senders.send("touch", [:])
        ViewTreeChangeEmitter.senders.send("tree", [:])
        unregisterEventSenders(owner: owner)
        DeviceTouchEmitter.senders.send("after-stop", [:])

        XCTAssertEqual(received, ["plugin", "alert", "touch", "tree"])
    }

    /// 反连客户端 start 时人手触点通道要接上（早先漏了这一行，反连模式下触点一条都推不出去），stop 时撤掉。
    func testRemoteClientRegistersDeviceTouchSenderUntilStopped() throws {
        let before = DeviceTouchEmitter.senders.count
        // 连一个没人在听的回环端口：start 只负责注册与发起连接，连不上不影响这里要验的东西。
        let client = try XCTUnwrap(WebSocketClient(host: "127.0.0.1", port: 9, pairCode: "TEST", relayToken: nil, sdkVersion: 1))
        client.start()
        XCTAssertEqual(DeviceTouchEmitter.senders.count, before + 1)
        XCTAssertEqual(AlertSignalEmitter.senders.count, DeviceTouchEmitter.senders.count)
        client.stop()
        XCTAssertEqual(DeviceTouchEmitter.senders.count, before)
    }
}
