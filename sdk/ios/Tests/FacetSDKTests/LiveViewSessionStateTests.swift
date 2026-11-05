import CoreGraphics
import XCTest

@testable import FacetSDK

/// `LiveViewSessionState` 的并发与语义单测（planning/201 §6）。
///
/// 这套测试能存在，正是把状态抽成独立类型的收益之一：`LiveViewSession` 本体被
/// `#if canImport(UIKit) && canImport(VideoToolbox)` 挡着，在 macOS 上根本不编译，
/// 而线程模型恰恰是最难靠真机复现的部分。状态类型不依赖 UIKit/VideoToolbox，
/// 于是 `swift test` 就能压它。
final class LiveViewSessionStateTests: XCTestCase {

    private func startedState(id: String = "s1") -> LiveViewSessionState {
        let state = LiveViewSessionState()
        state.beginSession(id: id)
        return state
    }

    // ─── 单帧在途语义 ────────────────────────────────────────────────────────

    func testAdmitCaptureRejectsWhileAnotherFrameIsInFlight() {
        let state = startedState()
        XCTAssertNotNil(state.admitCapture())
        XCTAssertNil(state.admitCapture(), "上一帧还在飞时不应再放行")
    }

    func testFinishCaptureReleasesTheInFlightSlot() {
        let state = startedState()
        guard let first = state.admitCapture() else { return XCTFail("首帧应放行") }
        state.finishCapture(token: first.token)
        XCTAssertNotNil(state.admitCapture(), "结算之后应能继续")
    }

    /// 过期的结算不能解锁当前这一代——否则一个迟到 2s 的兜底回调会把正在飞的帧顶掉。
    func testStaleFinishCaptureDoesNotReleaseCurrentFrame() {
        let state = startedState()
        guard let stale = state.admitCapture() else { return XCTFail("首帧应放行") }
        state.finishCapture(token: stale.token)
        guard state.admitCapture() != nil else { return XCTFail("第二帧应放行") }

        state.finishCapture(token: stale.token)   // 迟到的旧 token
        XCTAssertNil(state.admitCapture(), "旧 token 的结算不该解锁当前帧")
    }

    func testAdmitCaptureAllocatesMonotonicSeqAndToken() {
        let state = startedState()
        var seqs: [UInt32] = []
        var tokens: [UInt64] = []
        for _ in 0..<5 {
            guard let admission = state.admitCapture() else { return XCTFail("应放行") }
            seqs.append(admission.seq)
            tokens.append(admission.token)
            state.finishCapture(token: admission.token)
        }
        XCTAssertEqual(seqs, [0, 1, 2, 3, 4])
        XCTAssertEqual(tokens, tokens.sorted(), "token 必须单调递增")
    }

    // ─── forceKeyframe ──────────────────────────────────────────────────────

    func testForceKeyframeIsConsumedExactlyOnce() {
        let state = startedState()   // beginSession 起手就是 true
        guard let first = state.admitCapture() else { return XCTFail("应放行") }
        XCTAssertTrue(first.forceKeyframe)
        state.finishCapture(token: first.token)

        guard let second = state.admitCapture() else { return XCTFail("应放行") }
        XCTAssertFalse(second.forceKeyframe, "关键帧标记应当只被消费一次")
    }

    func testRequestKeyframeIsPickedUpByNextAdmission() {
        let state = startedState()
        guard let first = state.admitCapture() else { return XCTFail("应放行") }
        state.finishCapture(token: first.token)
        state.requestKeyframe()

        guard let second = state.admitCapture() else { return XCTFail("应放行") }
        XCTAssertTrue(second.forceKeyframe)
    }

    // ─── backend 切换 ───────────────────────────────────────────────────────

    func testAdmitCaptureRejectsWhenReplayKitIsActive() {
        let state = startedState()
        state.setActiveStreamBackend(LiveViewSessionState.replayKitBackend)
        XCTAssertNil(state.admitCapture(), "切到 ReplayKit 后 uikit-render tick 不应再抓")
        XCTAssertTrue(state.isReplayKitActive)
    }

    func testAdmitReplayKitFrameRejectsWhenBackendIsNotReplayKit() {
        let state = startedState()
        XCTAssertNil(state.admitReplayKitFrame(nowNs: 1_000_000_000, minIntervalNs: 0))
    }

    func testIsCaptureCurrentTurnsFalseAfterBackendSwitch() {
        let state = startedState()
        guard let admission = state.admitCapture() else { return XCTFail("应放行") }
        XCTAssertTrue(state.isCaptureCurrent(token: admission.token))

        state.setActiveStreamBackend(LiveViewSessionState.replayKitBackend)
        XCTAssertFalse(state.isCaptureCurrent(token: admission.token), "切 backend 后在途帧应作废")
    }

    // ─── ReplayKit 节流与 in-flight ─────────────────────────────────────────

    func testReplayKitFrameIsThrottledByMinInterval() {
        let state = startedState()
        state.setActiveStreamBackend(LiveViewSessionState.replayKitBackend)
        let interval: UInt64 = 33_000_000   // ~30fps

        guard let first = state.admitReplayKitFrame(nowNs: 1_000_000_000, minIntervalNs: interval) else {
            return XCTFail("首帧应放行")
        }
        state.finishReplayKitFrame()
        XCTAssertEqual(first.seq, 0)

        XCTAssertNil(
            state.admitReplayKitFrame(nowNs: 1_000_000_000 + interval / 2, minIntervalNs: interval),
            "间隔不足应丢帧"
        )
        XCTAssertNotNil(
            state.admitReplayKitFrame(nowNs: 1_000_000_000 + interval, minIntervalNs: interval),
            "达到间隔应放行"
        )
    }

    /// 丢帧优于排队：in-flight 期间一律拒绝，而不是攒进队列。
    func testReplayKitFrameIsDroppedWhileEncodeInFlight() {
        let state = startedState()
        state.setActiveStreamBackend(LiveViewSessionState.replayKitBackend)

        XCTAssertNotNil(state.admitReplayKitFrame(nowNs: 1_000, minIntervalNs: 0))
        XCTAssertNil(state.admitReplayKitFrame(nowNs: 2_000, minIntervalNs: 0), "上一帧还在编码时应丢弃")
        state.finishReplayKitFrame()
        XCTAssertNotNil(state.admitReplayKitFrame(nowNs: 3_000, minIntervalNs: 0))
    }

    /// 漏掉 `finishReplayKitFrame` 就再也不会有帧被放行——表现为「画面卡住但没报错」。
    /// 这条钉住那个失败形态，免得将来有人把 defer 改成条件调用。
    func testMissingFinishReplayKitFrameStarvesTheStream() {
        let state = startedState()
        state.setActiveStreamBackend(LiveViewSessionState.replayKitBackend)
        XCTAssertNotNil(state.admitReplayKitFrame(nowNs: 1_000, minIntervalNs: 0))
        for step in 2...10 {
            XCTAssertNil(state.admitReplayKitFrame(nowNs: UInt64(step) * 1_000, minIntervalNs: 0))
        }
    }

    // ─── 渲染尺寸 ────────────────────────────────────────────────────────────

    func testConsumePendingRenderSizeChangeReturnsChangeOnlyOnce() {
        let state = startedState()
        state.setRenderSize(CGSize(width: 100, height: 200))
        state.setPendingRenderSize(CGSize(width: 300, height: 400))

        guard let change = state.consumePendingRenderSizeChange() else {
            return XCTFail("应当报告一次变更")
        }
        XCTAssertEqual(change.from, CGSize(width: 100, height: 200))
        XCTAssertEqual(change.to, CGSize(width: 300, height: 400))
        XCTAssertEqual(state.renderSize, CGSize(width: 300, height: 400))

        XCTAssertNil(state.consumePendingRenderSizeChange(), "同一次变更不应被消费两次")
    }

    func testConsumePendingRenderSizeChangeIgnoresZeroAndNoop() {
        let state = startedState()
        state.setRenderSize(CGSize(width: 100, height: 200))
        XCTAssertNil(state.consumePendingRenderSizeChange(), "尺寸没变时不该重建")

        state.setPendingRenderSize(.zero)
        XCTAssertNil(state.consumePendingRenderSizeChange(), "拿不到尺寸时不该重建")
        XCTAssertEqual(state.renderSize, CGSize(width: 100, height: 200))
    }

    /// 尺寸变更要作废在途帧，否则那一帧会用旧尺寸的编码器编新尺寸的画面。
    func testRenderSizeChangeInvalidatesInFlightCapture() {
        let state = startedState()
        state.setRenderSize(CGSize(width: 100, height: 200))
        guard let admission = state.admitCapture() else { return XCTFail("应放行") }

        state.setPendingRenderSize(CGSize(width: 300, height: 400))
        XCTAssertNotNil(state.consumePendingRenderSizeChange())

        XCTAssertFalse(state.isCaptureCurrent(token: admission.token))
        XCTAssertNotNil(state.admitCapture(), "重建后应能立即抓下一帧")
    }

    // ─── 会话生命周期 ────────────────────────────────────────────────────────

    func testEndSessionInvalidatesEverything() {
        let state = startedState()
        guard let admission = state.admitCapture() else { return XCTFail("应放行") }
        state.endSession()

        XCTAssertNil(state.sessionId)
        XCTAssertFalse(state.isCaptureCurrent(token: admission.token))
        XCTAssertFalse(state.acceptEncodedFrame(token: admission.token), "会话已结束的帧不该发出去")
        XCTAssertNil(state.admitCapture())
    }

    func testBeginSessionResetsCounters() {
        let state = startedState()
        guard let admission = state.admitCapture() else { return XCTFail("应放行") }
        XCTAssertTrue(state.acceptEncodedFrame(token: admission.token))
        XCTAssertEqual(state.framesSent, 1)

        state.beginSession(id: "s2")
        XCTAssertEqual(state.framesSent, 0)
        XCTAssertEqual(state.activeStreamBackend, LiveViewSessionState.uikitRenderBackend)
        XCTAssertTrue(state.isCurrentSession("s2"))
        XCTAssertFalse(state.isCurrentSession("s1"))
    }

    // ─── 编码回调结算 ────────────────────────────────────────────────────────

    func testAcceptEncodedFrameRejectsStaleToken() {
        let state = startedState()
        guard let admission = state.admitCapture() else { return XCTFail("应放行") }
        state.invalidateCapture()
        XCTAssertFalse(state.acceptEncodedFrame(token: admission.token))
        XCTAssertEqual(state.framesSent, 0)
    }

    /// ReplayKit 帧带 `token == nil`：不参与单帧在途判定，但要计数。
    func testAcceptEncodedFrameWithoutTokenStillCounts() {
        let state = startedState()
        XCTAssertTrue(state.acceptEncodedFrame(token: nil))
        XCTAssertEqual(state.framesSent, 1)
    }

    // ─── 并发压测 ────────────────────────────────────────────────────────────

    /// 四个线程同时跑「采集 tick / 编码回调 / 结算 / backend 切换」，
    /// 断言 `framesSent` 与实际被接受的帧数一致——不丢也不重。
    func testConcurrentAdmitAndAcceptKeepsFramesSentExact() {
        let state = startedState()
        let accepted = NSCounter()
        let iterations = 2_000

        DispatchQueue.concurrentPerform(iterations: 4) { worker in
            for _ in 0..<iterations {
                if worker % 2 == 0 {
                    if let admission = state.admitCapture() {
                        if state.acceptEncodedFrame(token: admission.token) {
                            accepted.increment()
                        }
                        state.finishCapture(token: admission.token)
                    }
                } else {
                    if state.acceptEncodedFrame(token: nil) {
                        accepted.increment()
                    }
                }
            }
        }

        XCTAssertEqual(state.framesSent, accepted.value, "计数在并发下必须精确")
    }

    /// 一边不断 bump token（模拟重建编码器 / 挂起），一边不断采集与结算。
    /// 只断言不崩、不死锁、且计数守恒——竞争本身是被测对象。
    func testConcurrentInvalidateDoesNotCorruptCounters() {
        let state = startedState()
        let accepted = NSCounter()

        DispatchQueue.concurrentPerform(iterations: 4) { worker in
            for step in 0..<1_500 {
                switch worker {
                case 0:
                    if let admission = state.admitCapture() {
                        if state.acceptEncodedFrame(token: admission.token) { accepted.increment() }
                        state.finishCapture(token: admission.token)
                    }
                case 1:
                    state.invalidateCapture()
                case 2:
                    state.setActiveStreamBackend(
                        step % 2 == 0
                            ? LiveViewSessionState.uikitRenderBackend
                            : LiveViewSessionState.replayKitBackend
                    )
                default:
                    _ = state.isCaptureCurrent(token: UInt64(step))
                    _ = state.renderSize
                    state.requestKeyframe()
                }
            }
        }

        XCTAssertEqual(state.framesSent, accepted.value)
    }

    /// ReplayKit 的准入在并发下不能放行超过一帧同时在编。
    func testConcurrentReplayKitAdmissionNeverOverlaps() {
        let state = startedState()
        state.setActiveStreamBackend(LiveViewSessionState.replayKitBackend)
        let inFlight = NSCounter()
        let overlaps = NSCounter()

        DispatchQueue.concurrentPerform(iterations: 6) { worker in
            for step in 0..<800 {
                let now = UInt64(worker * 800 + step) * 1_000_000
                guard state.admitReplayKitFrame(nowNs: now, minIntervalNs: 0) != nil else { continue }
                if inFlight.increment() != 1 { overlaps.increment() }
                inFlight.decrement()
                state.finishReplayKitFrame()
            }
        }

        XCTAssertEqual(overlaps.value, 0, "同一时刻只能有一帧 ReplayKit 编码在途")
    }
}

/// 测试用的原子计数器。`OSAtomic` 已废弃，`Atomic` 在最低支持版本上不可用。
private final class NSCounter {
    private let lock = NSLock()
    private var storage = 0

    /// 自增并返回自增后的值。
    @discardableResult
    func increment() -> Int {
        lock.lock(); defer { lock.unlock() }
        storage += 1
        return storage
    }

    @discardableResult
    func decrement() -> Int {
        lock.lock(); defer { lock.unlock() }
        storage -= 1
        return storage
    }

    var value: Int {
        lock.lock(); defer { lock.unlock() }
        return storage
    }
}
