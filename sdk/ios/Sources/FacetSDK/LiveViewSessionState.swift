import CoreGraphics
import Foundation

/// LiveView 会话里被多线程共享的那部分状态（planning/201 §4.1 / §4.5）。
///
/// 这些字段有四个读写方：主线程（`start`/`stop`/`update` 入口与采集 tick）、
/// `captureQueue`（渲染与编码）、VideoToolbox 的输出回调线程、ReplayKit 的 sample
/// handler。此前靠「所有读写都发生在主线程」互斥，跨线程访问统一经 `runOnMain`
/// —— 它在非主线程上是 `DispatchQueue.main.sync`，于是**每一帧编码回调都要抢一次
/// 主线程**：主线程一忙帧交付就被拖住，而且只要有人再在主线程上等编码器，
/// 「主线程等回调、回调等主线程」的环立刻重新闭合（commit `f5aea282` 修的正是这个环）。
///
/// 换成一把锁有两个直接好处：
///
/// 1. 临界区集中在这一个类型里。字段全是 `private`，外面拿不到未加锁的引用，
///    「某处漏加锁」这种错误在 review 时看得见，而不是散在六个函数里。
/// 2. 不依赖 UIKit / VideoToolbox，因此能在 macOS 上跑并发单测
///    （`LiveViewSessionStateTests`）——`LiveViewSession` 本体被 `#if canImport(UIKit)`
///    挡着，在 macOS 上根本不编译，测不到。
///
/// **锁的层次必须单一**：本类型的方法内绝不调用会再取其他锁、或会 `sync` 到别的
/// 队列的代码（尤其 `sendState` / `EventStore.record`——后者自带锁）。调用方一律
/// 「先拿到结果、解锁之后再发事件」。
final class LiveViewSessionState {

    /// 一次 uikit-render 采集的准入结果。
    ///
    /// 打包返回而不是让调用方逐个读字段：`token` / `seq` / `forceKeyframe` 必须在
    /// **同一个临界区**里分配，否则另一个线程可能在中间换掉 backend 或 bump token，
    /// 于是这一帧带着上一代的 token 被编码出去。
    struct CaptureAdmission {
        let token: UInt64
        let seq: UInt32
        let forceKeyframe: Bool
        let renderSize: CGSize
    }

    /// 一次 ReplayKit 帧的准入结果。`nil` 表示丢帧。
    struct ReplayKitAdmission {
        let seq: UInt32
        let forceKeyframe: Bool
    }

    /// 渲染尺寸变更，`from` 只用于诊断事件。
    struct RenderSizeChange {
        let from: CGSize
        let to: CGSize
    }

    private let lock = NSLock()

    private var storedSessionId: String?
    private var storedCaptureToken: UInt64 = 0
    private var storedIsCapturing = false
    private var storedFramesSent = 0
    private var storedFrameSeq: UInt32 = 0
    private var storedForceKeyframe = true
    private var storedActiveStreamBackend = LiveViewSessionState.uikitRenderBackend
    private var storedLastReplayKitEncodeNs: UInt64 = 0
    private var storedReplayKitEncodeInFlight = false
    /// 目标帧率。归这里而不是主线程：ReplayKit 的 sample handler 要拿它算节流间隔，
    /// 而写入方在主线程（`update`）——这正是「其余写入方都在主线程」那类隐式约定
    /// 会漏掉的字段。
    private var storedTargetFps = 30
    private var storedRenderSize = CGSize.zero
    /// 主线程算出来的目标尺寸；`captureQueue` 消费它来决定要不要重建编码器。
    private var storedPendingRenderSize = CGSize.zero

    static let uikitRenderBackend = "uikit-render"
    static let replayKitBackend = "replaykit"

    // ─── 只读快照 ────────────────────────────────────────────────────────────

    var sessionId: String? {
        lock.lock(); defer { lock.unlock() }
        return storedSessionId
    }

    var activeStreamBackend: String {
        lock.lock(); defer { lock.unlock() }
        return storedActiveStreamBackend
    }

    var renderSize: CGSize {
        lock.lock(); defer { lock.unlock() }
        return storedRenderSize
    }

    var framesSent: Int {
        lock.lock(); defer { lock.unlock() }
        return storedFramesSent
    }

    /// 只用于采集 tick 的节流预判（节流本身只读主线程独占字段，不能进锁）。
    ///
    /// peek 与随后的 `admitCapture()` 之间存在窗口：期间别的线程可能把它置回 true。
    /// 这个竞争是良性的，且方向安全——`forceKeyframe == true` 本来就绕过节流，
    /// 最坏结果是多编一个关键帧，不会漏帧也不会用错 token。
    var forceKeyframePending: Bool {
        lock.lock(); defer { lock.unlock() }
        return storedForceKeyframe
    }

    var isReplayKitActive: Bool {
        lock.lock(); defer { lock.unlock() }
        return storedActiveStreamBackend == LiveViewSessionState.replayKitBackend
    }

    /// 目标帧率，恒 ≥ 1（除法安全）。
    var targetFps: Int {
        get {
            lock.lock(); defer { lock.unlock() }
            return storedTargetFps
        }
        set {
            lock.lock(); defer { lock.unlock() }
            storedTargetFps = max(1, newValue)
        }
    }

    // ─── 会话生命周期 ────────────────────────────────────────────────────────

    func beginSession(id: String) {
        lock.lock(); defer { lock.unlock() }
        storedSessionId = id
        storedFrameSeq = 0
        storedFramesSent = 0
        storedForceKeyframe = true
        storedActiveStreamBackend = LiveViewSessionState.uikitRenderBackend
        storedLastReplayKitEncodeNs = 0
        storedReplayKitEncodeInFlight = false
    }

    /// 结束会话。同时 bump token，让所有在途的采集/编码结果作废。
    func endSession() {
        lock.lock(); defer { lock.unlock() }
        storedSessionId = nil
        storedIsCapturing = false
        storedCaptureToken &+= 1
    }

    /// 会话是否仍是当初那个（ReplayKit 回调用来判断自己是不是过期回调）。
    func isCurrentSession(_ id: String) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return storedSessionId == id
    }

    func setActiveStreamBackend(_ backend: String) {
        lock.lock(); defer { lock.unlock() }
        storedActiveStreamBackend = backend
    }

    func requestKeyframe() {
        lock.lock(); defer { lock.unlock() }
        storedForceKeyframe = true
    }

    /// 让在途的采集作废并解除 `isCapturing`。编码器重建、挂起、停止都要调。
    @discardableResult
    func invalidateCapture() -> UInt64 {
        lock.lock(); defer { lock.unlock() }
        storedCaptureToken &+= 1
        storedIsCapturing = false
        return storedCaptureToken
    }

    // ─── 渲染尺寸 ────────────────────────────────────────────────────────────

    /// 直接落定尺寸（`start` / `update` / `resume` 这类主线程上已经同步改好编码器的路径）。
    func setRenderSize(_ size: CGSize) {
        lock.lock(); defer { lock.unlock() }
        storedRenderSize = size
        storedPendingRenderSize = size
    }

    /// 主线程记下目标尺寸。**只有主线程能算它**（要读 `UIScreen`），
    /// 但消费它的是 `captureQueue`——编码器重建必须和其它 VT 调用同域。
    func setPendingRenderSize(_ size: CGSize) {
        lock.lock(); defer { lock.unlock() }
        storedPendingRenderSize = size
    }

    /// 只问「有没有待处理的尺寸变更」，不消费。
    ///
    /// 给采集 tick 用来决定要不要往 `captureQueue` 派一个重建块——绝大多数 tick
    /// 没有变更，无脑派会在 30fps 的热路径上白白造 30 次/秒的闭包与队列往返。
    var hasPendingRenderSizeChange: Bool {
        lock.lock(); defer { lock.unlock() }
        guard storedPendingRenderSize.width > 0, storedPendingRenderSize.height > 0 else { return false }
        return Int(storedPendingRenderSize.width) != Int(storedRenderSize.width)
            || Int(storedPendingRenderSize.height) != Int(storedRenderSize.height)
    }

    /// `captureQueue` 消费一次尺寸变更；没有变更返回 nil。
    ///
    /// 采纳与 bump token 在同一临界区完成：分开做的话，两个线程会各自看到
    /// 「需要重建」而重建两次。
    func consumePendingRenderSizeChange() -> RenderSizeChange? {
        lock.lock(); defer { lock.unlock() }
        let pending = storedPendingRenderSize
        guard pending.width > 0, pending.height > 0 else { return nil }
        let current = storedRenderSize
        guard Int(pending.width) != Int(current.width) || Int(pending.height) != Int(current.height) else {
            return nil
        }
        storedRenderSize = pending
        storedCaptureToken &+= 1
        storedIsCapturing = false
        storedForceKeyframe = true
        return RenderSizeChange(from: current, to: pending)
    }

    // ─── uikit-render 采集 ───────────────────────────────────────────────────

    /// 采集 tick 的准入。返回 nil = 这一拍不抓（没会话 / 已切 ReplayKit / 上一帧还在飞）。
    func admitCapture() -> CaptureAdmission? {
        lock.lock(); defer { lock.unlock() }
        guard storedSessionId != nil else { return nil }
        guard storedActiveStreamBackend != LiveViewSessionState.replayKitBackend else { return nil }
        guard !storedIsCapturing else { return nil }
        storedIsCapturing = true
        storedCaptureToken &+= 1
        let seq = storedFrameSeq
        storedFrameSeq &+= 1
        let force = storedForceKeyframe
        storedForceKeyframe = false
        return CaptureAdmission(
            token: storedCaptureToken,
            seq: seq,
            forceKeyframe: force,
            renderSize: storedRenderSize
        )
    }

    /// 采集结束（成功或失败都要调）。token 不匹配说明这帧已被作废，不动状态。
    func finishCapture(token: UInt64) {
        lock.lock(); defer { lock.unlock() }
        guard storedCaptureToken == token else { return }
        storedIsCapturing = false
    }

    /// 这一帧是否还属于当前这代采集。
    func isCaptureCurrent(token: UInt64) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return storedSessionId != nil
            && storedCaptureToken == token
            && storedActiveStreamBackend != LiveViewSessionState.replayKitBackend
    }

    // ─── ReplayKit 采集 ──────────────────────────────────────────────────────

    /// ReplayKit sample handler 线程的准入：节流 + in-flight 判定 + 分配 seq，一次锁内做完。
    ///
    /// 返回 nil 就是**丢这一帧**。ReplayKit 可能以远高于目标 fps 的频率回调，而编码
    /// 在 `captureQueue` 上异步进行——排队会让画面延迟越积越大，而 LiveView 要的是
    /// 「现在的画面」。所以 in-flight 期间一律丢，不入队。
    func admitReplayKitFrame(nowNs: UInt64, minIntervalNs: UInt64) -> ReplayKitAdmission? {
        lock.lock(); defer { lock.unlock() }
        guard storedSessionId != nil else { return nil }
        guard storedActiveStreamBackend == LiveViewSessionState.replayKitBackend else { return nil }
        guard !storedReplayKitEncodeInFlight else { return nil }
        if storedLastReplayKitEncodeNs > 0, nowNs &- storedLastReplayKitEncodeNs < minIntervalNs {
            return nil
        }
        storedLastReplayKitEncodeNs = nowNs
        storedReplayKitEncodeInFlight = true
        let seq = storedFrameSeq
        storedFrameSeq &+= 1
        let force = storedForceKeyframe
        storedForceKeyframe = false
        return ReplayKitAdmission(seq: seq, forceKeyframe: force)
    }

    /// 解除 in-flight。**必须在 `captureQueue` 的编码路径上无条件调用**（用 defer），
    /// 漏一次就再也不会有 ReplayKit 帧被放行，表现为「画面卡住但没报错」。
    func finishReplayKitFrame() {
        lock.lock(); defer { lock.unlock() }
        storedReplayKitEncodeInFlight = false
    }

    // ─── 编码回调 ────────────────────────────────────────────────────────────

    /// 编码回调线程调用：这一帧还要不要发出去，顺带结算计数。
    ///
    /// 这是改造前**每帧一次 `DispatchQueue.main.sync`** 的那一处（planning/201 §1.1）。
    /// `token == nil` 是 ReplayKit 帧——它不参与 `isCapturing` 那套单帧在途判定。
    func acceptEncodedFrame(token: UInt64?) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard storedSessionId != nil else { return false }
        if let token {
            guard storedCaptureToken == token else { return false }
            storedIsCapturing = false
        }
        storedFramesSent += 1
        return true
    }
}
