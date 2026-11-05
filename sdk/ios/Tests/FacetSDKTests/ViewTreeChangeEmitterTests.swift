import XCTest
@testable import FacetSDK

/// planning/335 P3 —— iOS 界面树变化信号：节流逻辑与多通道分发。
///
/// 布局 swizzle 与窗口通知需要宿主 App 才触发（测试 bundle 没有 scene），
/// 这里测的是两块纯逻辑；端到端在模拟器 + Demo 上验。
final class ViewTreeChangeEmitterTests: XCTestCase {

    // ── 节流：首沿立即推，窗口内合并成一条尾沿 ──

    func testFirstChangeEmitsImmediately() {
        var t = ViewTreeChangeEmitter.Throttle(windowSeconds: 0.1)
        XCTAssertEqual(t.onChange(now: 10.0), .emitNow)
    }

    func testChangesInsideWindowCoalesceIntoOneTrailing() {
        var t = ViewTreeChangeEmitter.Throttle(windowSeconds: 0.1)
        XCTAssertEqual(t.onChange(now: 10.00), .emitNow)
        guard case .scheduleTrailing(let after) = t.onChange(now: 10.03) else {
            return XCTFail("窗口内第二次变化应排一条尾沿")
        }
        XCTAssertEqual(after, 0.07, accuracy: 1e-9)
        // 尾沿排着时，后续变化一律合并，不再排第二条。
        XCTAssertEqual(t.onChange(now: 10.05), .coalesce)
        XCTAssertEqual(t.onChange(now: 10.08), .coalesce)
    }

    func testAfterTrailingFiresTheWindowRestartsFromIt() {
        var t = ViewTreeChangeEmitter.Throttle(windowSeconds: 0.1)
        _ = t.onChange(now: 10.00)
        _ = t.onChange(now: 10.03)
        t.onTrailingFired(now: 10.10)
        // 尾沿刚推过，紧接着的变化仍在窗口内 → 再排一条尾沿，不立即推。
        if case .scheduleTrailing = t.onChange(now: 10.12) {} else { XCTFail("应排尾沿") }
        t.onTrailingFired(now: 10.20)
        // 静下来超过一个窗口后，下一次变化又是首沿立即推。
        XCTAssertEqual(t.onChange(now: 10.50), .emitNow)
    }

    // ── 多通道分发：本地服务端与反连客户端同时在线时两边都收到 ──

    func testEmitReachesEveryRegisteredSenderWithMonotonicSeq() {
        var server: [[String: Any]] = []
        var client: [[String: Any]] = []
        ViewTreeChangeEmitter.senders.register(owner: "test-server") { name, payload in
            XCTAssertEqual(name, ViewTreeChangeEmitter.eventName)
            server.append(payload)
        }
        ViewTreeChangeEmitter.senders.register(owner: "test-client") { _, payload in client.append(payload) }
        defer {
            ViewTreeChangeEmitter.senders.unregister(owner: "test-server")
            ViewTreeChangeEmitter.senders.unregister(owner: "test-client")
        }

        ViewTreeChangeEmitter.emit(reason: "layout")
        ViewTreeChangeEmitter.emit(reason: "resumed")

        XCTAssertEqual(server.count, 2)
        XCTAssertEqual(client.count, 2)
        let seqs = server.compactMap { $0["seq"] as? Int }
        XCTAssertEqual(seqs.count, 2)
        XCTAssertGreaterThan(seqs[1], seqs[0])
        XCTAssertEqual(server.map { $0["reason"] as? String }, ["layout", "resumed"])
    }

    func testUnregisteredSenderStopsReceiving() {
        var got = 0
        ViewTreeChangeEmitter.senders.register(owner: "test-gone") { _, _ in got += 1 }
        ViewTreeChangeEmitter.emit(reason: "layout")
        ViewTreeChangeEmitter.senders.unregister(owner: "test-gone")
        ViewTreeChangeEmitter.emit(reason: "layout")
        XCTAssertEqual(got, 1)
    }

    func testSenderMayUnregisterItselfDuringEmission() {
        // 回调在锁外执行：发送器在回调里注销自己不能死锁（与 EventSenderConcurrencyTests 同一类坑）。
        var got = 0
        ViewTreeChangeEmitter.senders.register(owner: "test-self") { _, _ in
            got += 1
            ViewTreeChangeEmitter.senders.unregister(owner: "test-self")
        }
        ViewTreeChangeEmitter.emit(reason: "layout")
        ViewTreeChangeEmitter.emit(reason: "layout")
        XCTAssertEqual(got, 1)
    }
}
