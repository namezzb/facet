import Foundation

#if canImport(UIKit) && canImport(VideoToolbox)
import CoreMedia
import CoreVideo
import UIKit
import VideoToolbox

final class LiveViewSession {
    private static let patchedVideoActiveTtl: CFTimeInterval = 1.0
    private static let patchedVideoMaxFps = 5

    fileprivate final class FrameContext {
        let token: UInt64?
        let seq: UInt32
        let captureWallTsUs: UInt64

        init(token: UInt64?, seq: UInt32, captureWallTsUs: UInt64) {
            self.token = token
            self.seq = seq
            self.captureWallTsUs = captureWallTsUs
        }
    }

    private let sendBinary: (Data) -> Void
    private let sendState: (LiveViewStateEvent) -> Void
    private let captureQueue = DispatchQueue(label: "facet.liveview.capture", qos: .userInitiated)
    private let tickLock = NSLock()
    private var bitrate: Int
    private let keyframeInterval: Int
    private var maxSize: Int
    private var wantsReplayKit: Bool
    var timestampOverlayEnabled: Bool = false
    var timestampPrecision: String = "ms"

    /// 跨线程共享状态（`sessionId` / `captureToken` / `isCapturing` / `framesSent` /
    /// `frameSeq` / `forceKeyframe` / `activeStreamBackend` / ReplayKit 节流 / 渲染尺寸）。
    /// 归属与理由见 `LiveViewSessionState` 与 planning/201 §4.1。
    private let state = LiveViewSessionState()

    /// 编码器引用本身由 `encoderLock` 保护；**对某个 session 的 VT 调用一律在
    /// `captureQueue` 上**（planning/201 §4.1）。
    ///
    /// 两条合起来才消除 §1.2 的 use-after-invalidate：`captureQueue` 是串行的，
    /// 所以 `teardownEncoder` 派进去的 `Invalidate` 必然排在任何已入队的 encode
    /// 之后；而 `encoderLock` 只保证「读到的引用不是撕裂的」。
    ///
    /// **`encoderLock` 内绝不调用任何 VT 函数、绝不 dispatch、绝不再取 `state` 的锁**
    /// ——它只保护一次引用读写，持锁时间是常数级。
    private let encoderLock = NSLock()
    private var compressionSession: VTCompressionSession?

    // ─── 以下字段归主线程：只在入口（start/stop/update）与生命周期回调里动 ───
    private var timer: DispatchSourceTimer?
    private var tickDispatchPending = false          // 由 tickLock 保护，不进 state
    private var scale: CGFloat = 1
    private var capturePermission = "not-requested"
    private var replayKitStarted = false
    private var replayKitStopInFlight = false
    private var replayKitAttemptId: UInt64 = 0
    private var patchedVideoActiveUntil: CFTimeInterval = 0
    private var lastPatchedVideoCaptureTime: CFTimeInterval = 0
    private var liveViewSuspended = false
    private var willResignObserver: NSObjectProtocol?
    private var didBecomeActiveObserver: NSObjectProtocol?

    private struct CaptureJob {
        let token: UInt64
        let seq: UInt32
        let captureWallTsUs: UInt64
        let pts: CMTime
        let forceKeyframe: Bool
        let renderSize: CGSize
        let timestampOverlayEnabled: Bool
        let timestampPrecision: String
        let compressionSession: VTCompressionSession
    }

    init(
        fps: Int,
        bitrate: Int,
        keyframeInterval: Int,
        maxSize: Int,
        enableReplayKit: Bool,
        sendBinary: @escaping (Data) -> Void,
        sendState: @escaping (LiveViewStateEvent) -> Void
    ) {
        self.state.targetFps = max(1, min(fps, 60))
        self.bitrate = max(250_000, bitrate)
        self.keyframeInterval = max(1, keyframeInterval)
        self.maxSize = max(0, maxSize)
        self.wantsReplayKit = enableReplayKit
        self.sendBinary = sendBinary
        self.sendState = sendState
    }

    func start(sessionId: String) -> Bool {
        runOnMain {
            self.stopLocked()
            self.state.beginSession(id: sessionId)
            self.capturePermission = "not-requested"
            self.wantsReplayKit = self.wantsReplayKit || self.capturePermission == "pending"
            self.liveViewSuspended = false
            self.replayKitStarted = false
            self.replayKitStopInFlight = false
            self.replayKitAttemptId &+= 1
            self.patchedVideoActiveUntil = 0
            self.lastPatchedVideoCaptureTime = 0

            let screen = UIScreen.main
            self.scale = screen.scale
            guard let dimensions = Self.currentRenderDimensions(maxSize: self.maxSize) else {
                self.stopLocked()
                return false
            }
            let width = dimensions.width
            let height = dimensions.height
            self.state.setRenderSize(CGSize(width: width, height: height))

            guard self.installEncoder(width: width, height: height) else {
                self.stopLocked()
                return false
            }

            self.startTimerLocked()
            self.installLifecycleObserversLocked()

            self.sendState(LiveViewStateEvent(
                sessionId: sessionId,
                actualFps: self.state.targetFps,
                streamBackend: LiveViewSessionState.uikitRenderBackend,
                codec: "h264",
                reason: "started",
                capturePermission: self.wantsReplayKit ? self.capturePermission : nil,
                width: width,
                height: height
            ))
            if self.wantsReplayKit {
                self.startReplayKitLocked(sessionId: sessionId)
            }
            return true
        }
    }

    func stop() -> Int {
        runOnMain {
            let sent = self.state.framesSent
            self.stopLocked()
            return sent
        }
    }

    func requestKeyframe() {
        DispatchQueue.main.async { [weak self] in
            guard let self, self.state.sessionId != nil else { return }
            self.state.requestKeyframe()
            if !self.state.isReplayKitActive {
                self.captureTick()
            }
        }
    }

    private static func applyMaxSize(physW: Int, physH: Int, maxSize: Int) -> (Int, Int) {
        let longSide = max(physW, physH)
        if maxSize > 0, longSide > maxSize {
            let ratio = Double(maxSize) / Double(longSide)
            return (even(Int(Double(physW) * ratio)), even(Int(Double(physH) * ratio)))
        }
        return (even(physW), even(physH))
    }

    private static func currentRenderDimensions(maxSize: Int) -> (width: Int, height: Int)? {
        let screen = UIScreen.main
        let bounds = screen.bounds
        guard bounds.width > 0, bounds.height > 0, screen.scale > 0 else { return nil }
        let physW = Int(bounds.width * screen.scale)
        let physH = Int(bounds.height * screen.scale)
        let (width, height) = applyMaxSize(physW: physW, physH: physH, maxSize: maxSize)
        guard width > 0, height > 0 else { return nil }
        return (width, height)
    }

    func update(fps nextFps: Int?, enableReplayKit nextEnableReplayKit: Bool?, maxSize nextMaxSize: Int? = nil, bitrate nextBitrate: Int? = nil, overlay nextOverlay: [String: Any]? = nil) -> Bool {
        runOnMain {
            guard let sessionId = self.state.sessionId else { return false }
            var didUpdateFps = false
            var didUpdateQuality = false
            if let nextOverlay {
                let tsObj = nextOverlay["timestamp"] as? [String: Any]
                self.timestampOverlayEnabled = (tsObj?["enabled"] as? Bool) ?? false
                self.timestampPrecision = (tsObj?["precision"] as? String) ?? "ms"
            }
            if let nextFps {
                let clamped = max(1, min(nextFps, 60))
                self.state.targetFps = clamped
                self.setEncoderProperty(kVTCompressionPropertyKey_ExpectedFrameRate, clamped as CFTypeRef)
                self.startTimerLocked()
                didUpdateFps = true
            }
            if let nextBitrate {
                let clamped = max(250_000, min(nextBitrate, 20_000_000))
                self.bitrate = clamped
                self.setEncoderProperty(kVTCompressionPropertyKey_AverageBitRate, max(125_000, clamped / 2) as CFTypeRef)
                didUpdateQuality = true
            }
            if let nextMaxSize {
                let clamped = max(0, nextMaxSize)
                if clamped != self.maxSize {
                    self.maxSize = clamped
                    guard let dimensions = Self.currentRenderDimensions(maxSize: clamped) else { return false }
                    let newW = dimensions.width
                    let newH = dimensions.height
                    let oldSize = self.state.renderSize
                    if Int(oldSize.width) != newW || Int(oldSize.height) != newH {
                        self.state.setRenderSize(CGSize(width: newW, height: newH))
                        _ = self.installEncoder(width: newW, height: newH)
                        self.state.requestKeyframe()
                    } else {
                        self.state.setRenderSize(CGSize(width: newW, height: newH))
                    }
                    didUpdateQuality = true
                }
            }
            if let nextEnableReplayKit {
                self.wantsReplayKit = nextEnableReplayKit
            }
            if nextEnableReplayKit == true,
               !self.replayKitStarted,
               !self.replayKitStopInFlight,
               !self.liveViewSuspended,
               self.capturePermission != "pending" {
                self.startReplayKitLocked(sessionId: sessionId)
            } else if nextEnableReplayKit == false, self.replayKitStarted {
                #if canImport(ReplayKit)
                self.replayKitStopInFlight = true
                ReplayKitCapture.shared.stopCaptureOnly { [weak self] in
                    self?.replayKitStopInFlight = false
                }
                #endif
                self.replayKitStarted = false
                self.replayKitAttemptId &+= 1
                self.state.setActiveStreamBackend(LiveViewSessionState.uikitRenderBackend)
                self.capturePermission = "not-requested"
                let size = self.state.renderSize
                self.sendState(LiveViewStateEvent(
                    sessionId: sessionId,
                    actualFps: self.state.targetFps,
                    streamBackend: LiveViewSessionState.uikitRenderBackend,
                    codec: "h264",
                    reason: "replaykit-cancelled",
                    capturePermission: self.capturePermission,
                    width: Int(size.width),
                    height: Int(size.height)
                ))
            }
            if didUpdateFps || didUpdateQuality {
                let size = self.state.renderSize
                self.sendState(LiveViewStateEvent(
                    sessionId: sessionId,
                    actualFps: self.state.targetFps,
                    streamBackend: self.state.activeStreamBackend,
                    codec: "h264",
                    reason: "manual",
                    capturePermission: self.capturePermission,
                    width: Int(size.width),
                    height: Int(size.height)
                ))
            }
            return true
        }
    }

    private func stopLocked() {
        dispatchPrecondition(condition: .onQueue(.main))
        removeLifecycleObserversLocked()
        timer?.cancel()
        timer = nil
        if replayKitStarted {
            #if canImport(ReplayKit)
            ReplayKitCapture.shared.stopCaptureOnly()
            #endif
            replayKitStarted = false
        }
        replayKitStopInFlight = false
        replayKitAttemptId &+= 1
        if let previous = swapEncoder(nil) {
            teardownEncoder(previous)
        }
        liveViewSuspended = false
        // endSession 顺带 bump token，让在途的采集/编码结果全部作废。
        state.endSession()
    }

    private func startTimerLocked() {
        dispatchPrecondition(condition: .onQueue(.main))
        timer?.cancel()
        let source = DispatchSource.makeTimerSource(queue: captureQueue)
        let interval = DispatchTimeInterval.milliseconds(max(1, Int(round(1000.0 / Double(state.targetFps)))))
        source.schedule(deadline: .now(), repeating: interval)
        source.setEventHandler { [weak self] in
            self?.captureTick()
        }
        timer = source
        source.resume()
    }

    private func dispatchCaptureTickToMain() {
        tickLock.lock()
        if tickDispatchPending {
            tickLock.unlock()
            return
        }
        tickDispatchPending = true
        tickLock.unlock()

        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.tickLock.lock()
            self.tickDispatchPending = false
            self.tickLock.unlock()
            self.captureTickOnMain()
        }
    }

    private func startReplayKitLocked(sessionId: String) {
        #if canImport(ReplayKit)
        replayKitStarted = true
        replayKitAttemptId &+= 1
        let attemptId = replayKitAttemptId
        capturePermission = "pending"
        EventStore.shared.record("facet.replaykit.start", params: [
            "sessionId": sessionId,
            "applicationState": applicationStateName(),
            "isAvailable": ReplayKitCapture.shared.isAvailable
        ])
        sendState(LiveViewStateEvent(
            sessionId: sessionId,
            actualFps: state.targetFps,
            streamBackend: state.activeStreamBackend,
            codec: "h264",
            reason: "replaykit-pending",
            capturePermission: capturePermission,
            width: Int(state.renderSize.width),
            height: Int(state.renderSize.height)
        ))
        DispatchQueue.main.asyncAfter(deadline: .now() + .seconds(12)) { [weak self] in
            guard
                let self,
                self.state.isCurrentSession(sessionId),
                self.replayKitAttemptId == attemptId,
                self.replayKitStarted,
                !self.state.isReplayKitActive,
                self.capturePermission == "pending"
            else { return }
            let message = "ReplayKit did not produce frames within 12s; keep the app foreground and approve the system prompt"
            EventStore.shared.record("facet.replaykit.timeout", params: [
                "sessionId": sessionId,
                "applicationState": applicationStateName()
            ])
            self.replayKitStopInFlight = true
            ReplayKitCapture.shared.stopCaptureOnly { [weak self] in
                self?.replayKitStopInFlight = false
            }
            self.replayKitStarted = false
            self.replayKitAttemptId &+= 1
            self.state.setActiveStreamBackend(LiveViewSessionState.uikitRenderBackend)
            self.capturePermission = "denied"
            let size = self.state.renderSize
            self.sendState(LiveViewStateEvent(
                sessionId: sessionId,
                actualFps: self.state.targetFps,
                streamBackend: LiveViewSessionState.uikitRenderBackend,
                codec: "h264",
                reason: "replaykit-denied",
                capturePermission: self.capturePermission,
                captureError: message,
                width: Int(size.width),
                height: Int(size.height)
            ))
        }
        // onFirstFrame / onStop 由 ReplayKit 在**非主线程**回调。backend 归 `state`
        // （带锁，任何线程可写）所以就地写——推迟到主线程会让这中间到达的帧因为
        // 「backend 还不是 replaykit」被白白丢掉。其余字段归主线程，统一 hop 过去，
        // 这样「主线程独占」这条归属才是真的（planning/201 §4.1）。
        ReplayKitCapture.shared.start(
            onFrame: { [weak self] pixelBuffer, pts in
                self?.handleReplayKitFrame(pixelBuffer, pts: pts)
            },
            onFirstFrame: { [weak self] in
                guard let self, self.state.isCurrentSession(sessionId) else { return }
                self.state.setActiveStreamBackend(LiveViewSessionState.replayKitBackend)
                self.state.invalidateCapture()
                DispatchQueue.main.async {
                    guard self.state.isCurrentSession(sessionId), self.replayKitAttemptId == attemptId else { return }
                    EventStore.shared.record("facet.replaykit.firstFrame", params: ["sessionId": sessionId])
                    self.capturePermission = "granted"
                    let size = self.state.renderSize
                    self.sendState(LiveViewStateEvent(
                        sessionId: sessionId,
                        actualFps: self.state.targetFps,
                        streamBackend: LiveViewSessionState.replayKitBackend,
                        codec: "h264",
                        reason: "replaykit-granted",
                        capturePermission: self.capturePermission,
                        width: Int(size.width),
                        height: Int(size.height)
                    ))
                }
            },
            onStop: { [weak self] error in
                guard let self, self.state.isCurrentSession(sessionId) else { return }
                self.state.setActiveStreamBackend(LiveViewSessionState.uikitRenderBackend)
                DispatchQueue.main.async {
                    guard self.state.isCurrentSession(sessionId), self.replayKitAttemptId == attemptId else { return }
                    EventStore.shared.record("facet.replaykit.stop", params: [
                        "sessionId": sessionId,
                        "error": error?.localizedDescription ?? ""
                    ])
                    self.replayKitStarted = false
                    let size = self.state.renderSize
                    self.sendState(LiveViewStateEvent(
                        sessionId: sessionId,
                        actualFps: self.state.targetFps,
                        streamBackend: LiveViewSessionState.uikitRenderBackend,
                        codec: "h264",
                        reason: "system-stopped",
                        capturePermission: self.capturePermission,
                        captureError: error?.localizedDescription,
                        width: Int(size.width),
                        height: Int(size.height)
                    ))
                }
            },
            completion: { [weak self] error in
                DispatchQueue.main.async {
                    guard let self, self.state.isCurrentSession(sessionId), self.replayKitAttemptId == attemptId else { return }
                    EventStore.shared.record("facet.replaykit.completion", params: [
                        "sessionId": sessionId,
                        "error": error?.localizedDescription ?? "",
                        "applicationState": applicationStateName()
                    ])
                    if let error {
                        self.capturePermission = "denied"
                        self.state.setActiveStreamBackend(LiveViewSessionState.uikitRenderBackend)
                        self.replayKitStarted = false
                        self.replayKitAttemptId &+= 1
                        let size = self.state.renderSize
                        self.sendState(LiveViewStateEvent(
                            sessionId: sessionId,
                            actualFps: self.state.targetFps,
                            streamBackend: LiveViewSessionState.uikitRenderBackend,
                            codec: "h264",
                            reason: "replaykit-denied",
                            capturePermission: self.capturePermission,
                            captureError: error.localizedDescription,
                            width: Int(size.width),
                            height: Int(size.height)
                        ))
                    }
                }
            }
        )
        #else
        capturePermission = "denied"
        sendState(LiveViewStateEvent(
            sessionId: sessionId,
            actualFps: state.targetFps,
            streamBackend: LiveViewSessionState.uikitRenderBackend,
            codec: "h264",
            reason: "replaykit-denied",
            capturePermission: capturePermission,
            captureError: "ReplayKit is not available in this build",
            width: Int(state.renderSize.width),
            height: Int(state.renderSize.height)
        ))
        #endif
    }

    private func installLifecycleObserversLocked() {
        guard willResignObserver == nil, didBecomeActiveObserver == nil else { return }
        willResignObserver = NotificationCenter.default.addObserver(
            forName: UIScene.willDeactivateNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.suspendLiveViewForInactive()
        }
        didBecomeActiveObserver = NotificationCenter.default.addObserver(
            forName: UIScene.didActivateNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.resumeLiveViewIfNeeded()
        }
    }

    private func removeLifecycleObserversLocked() {
        if let willResignObserver {
            NotificationCenter.default.removeObserver(willResignObserver)
            self.willResignObserver = nil
        }
        if let didBecomeActiveObserver {
            NotificationCenter.default.removeObserver(didBecomeActiveObserver)
            self.didBecomeActiveObserver = nil
        }
    }

    private func suspendLiveViewForInactive() {
        dispatchPrecondition(condition: .onQueue(.main))
        guard let sessionId = state.sessionId, !liveViewSuspended else { return }
        liveViewSuspended = true
        EventStore.shared.record("facet.liveView.lifecycle", params: [
            "sessionId": sessionId,
            "phase": "backgrounded",
            "applicationState": applicationStateName()
        ])
        let suspendSize = state.renderSize
        sendState(LiveViewStateEvent(
            sessionId: sessionId,
            actualFps: state.targetFps,
            streamBackend: state.activeStreamBackend,
            codec: "h264",
            reason: "backgrounded",
            capturePermission: wantsReplayKit ? capturePermission : nil,
            width: Int(suspendSize.width),
            height: Int(suspendSize.height)
        ))

        timer?.cancel()
        timer = nil
        let keepPendingReplayKit = replayKitStarted && capturePermission == "pending" && !state.isReplayKitActive
        if replayKitStarted && !keepPendingReplayKit {
            #if canImport(ReplayKit)
            replayKitStopInFlight = true
            ReplayKitCapture.shared.stopCaptureOnly { [weak self] in
                guard let self, self.state.isCurrentSession(sessionId) else { return }
                self.replayKitStopInFlight = false
                if !self.liveViewSuspended, self.wantsReplayKit, self.capturePermission == "pending" {
                    self.startReplayKitLocked(sessionId: sessionId)
                }
            }
            #endif
            replayKitStarted = false
            replayKitAttemptId &+= 1
        } else if keepPendingReplayKit {
            EventStore.shared.record("facet.replaykit.keepPending", params: [
                "sessionId": sessionId,
                "applicationState": applicationStateName()
            ])
        }
        if let previous = swapEncoder(nil) {
            teardownEncoder(previous)
        }
        state.setActiveStreamBackend(LiveViewSessionState.uikitRenderBackend)
        state.invalidateCapture()
    }

    private func resumeLiveViewIfNeeded() {
        dispatchPrecondition(condition: .onQueue(.main))
        guard liveViewSuspended, let sessionId = state.sessionId else { return }
        liveViewSuspended = false
        EventStore.shared.record("facet.liveView.lifecycle", params: [
            "sessionId": sessionId,
            "phase": "resumed",
            "applicationState": applicationStateName()
        ])

        if !hasEncoder {
            if let dimensions = Self.currentRenderDimensions(maxSize: maxSize) {
                state.setRenderSize(CGSize(width: dimensions.width, height: dimensions.height))
                _ = installEncoder(width: dimensions.width, height: dimensions.height)
            } else {
                let size = state.renderSize
                let width = Int(size.width)
                let height = Int(size.height)
                if width > 0, height > 0 {
                    _ = installEncoder(width: width, height: height)
                }
            }
        }
        state.requestKeyframe()
        startTimerLocked()
        if wantsReplayKit, capturePermission != "granted" {
            capturePermission = "pending"
        } else if !wantsReplayKit {
            capturePermission = "not-requested"
        }
        let resumeSize = state.renderSize
        sendState(LiveViewStateEvent(
            sessionId: sessionId,
            actualFps: state.targetFps,
            streamBackend: state.activeStreamBackend,
            codec: "h264",
            reason: "resumed",
            capturePermission: wantsReplayKit ? capturePermission : nil,
            width: Int(resumeSize.width),
            height: Int(resumeSize.height)
        ))
        if wantsReplayKit, !replayKitStarted, !replayKitStopInFlight {
            startReplayKitLocked(sessionId: sessionId)
        }
    }

    /// 取当前编码器**准备对它做 VT 调用**。只允许在 `captureQueue` 上调用：串行队列
    /// 保证 `teardownEncoder` 派进来的 `Invalidate` 排在本次使用之后，这才是
    /// use-after-invalidate 真正被消除的地方，`encoderLock` 只管引用本身不撕裂。
    ///
    /// 断言把这条归属钉死在 Debug 构建里——它在真机可用，而 TSan 不行
    /// （Xcode 的 TSan 不支持 iOS 真机，恰好盖不到 ReplayKit 那条路，planning/201 §0.4）。
    private func currentEncoder() -> VTCompressionSession? {
        dispatchPrecondition(condition: .onQueue(captureQueue))
        encoderLock.lock(); defer { encoderLock.unlock() }
        return compressionSession
    }

    /// 只问「现在有没有编码器」，不交出引用，因此任何线程都能调。
    /// `resume` 用它决定要不要重建——那是主线程，不该被 `currentEncoder` 的断言拦下。
    private var hasEncoder: Bool {
        encoderLock.lock(); defer { encoderLock.unlock() }
        return compressionSession != nil
    }

    /// 换上新编码器，返回被替换下来的那个——调用方负责 `teardownEncoder`。
    private func swapEncoder(_ next: VTCompressionSession?) -> VTCompressionSession? {
        encoderLock.lock(); defer { encoderLock.unlock() }
        let previous = compressionSession
        compressionSession = next
        return previous
    }

    /// 改编码器属性。派到 `captureQueue`，与 encode/flush 同域——`update` 在主线程上
    /// 直接调 `VTSessionSetProperty` 会和正在跑的 encode 撞上。
    private func setEncoderProperty(_ key: CFString, _ value: CFTypeRef) {
        captureQueue.async { [self] in
            guard let session = currentEncoder() else { return }
            VTSessionSetProperty(session, key: key, value: value)
        }
    }

    /// 建一个新编码器并换上去，旧的异步销毁。
    ///
    /// 创建发生在调用线程（通常是主线程）而不是 `captureQueue`：新建的 session 在
    /// `swapEncoder` 之前**没有第二个持有者**，不可能与谁竞争；而为了它 `sync` 到
    /// `captureQueue` 反倒会让主线程等在可能正在 flush 的队列后面——那正是本项要消除的东西。
    @discardableResult
    private func installEncoder(width: Int, height: Int) -> Bool {
        guard let session = makeEncoder(width: width, height: height) else { return false }
        if let previous = swapEncoder(session) {
            teardownEncoder(previous)
        }
        return true
    }

    private func makeEncoder(width: Int, height: Int) -> VTCompressionSession? {
        var session: VTCompressionSession?
        let status = VTCompressionSessionCreate(
            allocator: kCFAllocatorDefault,
            width: Int32(width),
            height: Int32(height),
            codecType: kCMVideoCodecType_H264,
            encoderSpecification: nil,
            imageBufferAttributes: nil,
            compressedDataAllocator: nil,
            outputCallback: liveViewCompressionCallback,
            refcon: Unmanaged.passUnretained(self).toOpaque(),
            compressionSessionOut: &session
        )
        guard status == noErr, let session else {
            return nil
        }

        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_RealTime, value: kCFBooleanTrue)
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_ProfileLevel, value: kVTProfileLevel_H264_Main_AutoLevel)
        // VideoToolbox ABR 对静态内容的比特分配比 Android MediaCodec 高约 2×,
        // 降到 50% 使两端实际带宽对齐。
        let adjustedBitrate = max(125_000, bitrate / 2)
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_AverageBitRate, value: adjustedBitrate as CFTypeRef)
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_MaxKeyFrameInterval, value: keyframeInterval as CFTypeRef)
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_ExpectedFrameRate, value: state.targetFps as CFTypeRef)
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_AllowFrameReordering, value: kCFBooleanFalse)
        VTCompressionSessionPrepareToEncodeFrames(session)
        return session
    }

    /// Drain and dispose of an encoder off the main thread.
    ///
    /// `VTCompressionSessionCompleteFrames` blocks until every in-flight frame has been
    /// handed to `liveViewCompressionCallback`. Before planning/201 that callback funnelled
    /// through `acceptEncodedFrame` -> `runOnMain` -> `DispatchQueue.main.sync`, so flushing
    /// from the main thread waited on callbacks that were themselves waiting on the main
    /// thread — the app froze in the foreground until the watchdog killed it (0x8badf00d).
    /// The callback no longer touches the main thread at all (it takes `state`'s lock
    /// instead), which removes that half of the cycle structurally rather than by convention.
    ///
    /// Draining still happens here on `captureQueue`: it is serial, so this lands after any
    /// already-queued capture or ReplayKit encode that still holds this session — that
    /// ordering is what rules out use-after-invalidate.
    private func teardownEncoder(_ session: VTCompressionSession) {
        captureQueue.async { [self] in
            VTCompressionSessionCompleteFrames(session, untilPresentationTimeStamp: .invalid)
            VTCompressionSessionInvalidate(session)
            // The output callback reaches us through an unretained refcon, so stay alive
            // until the drain has finished.
            withExtendedLifetime(self) {}
        }
    }

    private func captureTick() {
        if Thread.isMainThread {
            captureTickOnMain()
        } else {
            dispatchCaptureTickToMain()
        }
    }

    private func captureTickOnMain() {
        dispatchPrecondition(condition: .onQueue(.main))
        guard state.sessionId != nil else { return }

        // 目标渲染尺寸**只能在主线程算**（`currentRenderDimensions` 读 `UIScreen`）。
        // 放在 ReplayKit 分支之前：ReplayKit 模式下没有别的主线程时机能算它，而
        // 改造前是 ReplayKit 的 sample handler 线程自己去读 UIScreen —— 那是主线程
        // API 违规（planning/201 §0.3）。真正的重建由 `captureQueue` 消费。
        if let dimensions = Self.currentRenderDimensions(maxSize: maxSize) {
            state.setPendingRenderSize(CGSize(width: dimensions.width, height: dimensions.height))
        }
        // 只有真的变了才往 captureQueue 派重建——30fps 的热路径上不做无谓的入队。
        if state.hasPendingRenderSizeChange {
            reconfigureEncoderIfNeeded(reason: "orientation")
        }
        // ReplayKit 模式下这条 tick 只负责喂尺寸，画面由 sample handler 那条路走。
        guard !state.isReplayKitActive else { return }

        // 先 peek 一次 forceKeyframe 做节流预判：节流只读主线程独占字段，不能进锁。
        // peek 与 admitCapture 之间的窗口是良性的，理由见 `forceKeyframePending`。
        if shouldThrottlePatchedVideoCapture(forceKeyframe: state.forceKeyframePending) {
            return
        }
        guard let admission = state.admitCapture() else { return }
        let token = admission.token
        let captureWallTsUs = UInt64(Date().timeIntervalSince1970 * 1_000_000)
        let ptsUs = CMTimeValue(CACurrentMediaTime() * 1_000_000)
        let pts = CMTime(value: ptsUs, timescale: 1_000_000)
        DispatchQueue.main.asyncAfter(deadline: .now() + .seconds(2)) { [weak self] in
            self?.state.finishCapture(token: token)
        }

        // overlay 两个字段归主线程，在这里读好带走，不要在 captureQueue 上回头读 self。
        let overlayEnabled = timestampOverlayEnabled
        let overlayPrecision = timestampPrecision

        // 编码器在 `captureQueue` 上取，连同这一帧的 job 一起用：主线程不碰 VT。
        // 这个 async 排在上面 `reconfigureEncoderIfNeeded` 派进去的重建之后（串行队列），
        // 所以尺寸刚变过时这一帧会因为 token 已被 bump 而被丢掉，不会用错尺寸编码。
        captureQueue.async { [weak self] in
            guard let self else { return }
            guard let session = self.currentEncoder() else {
                self.state.finishCapture(token: token)
                return
            }
            self.performCapture(CaptureJob(
                token: token,
                seq: admission.seq,
                captureWallTsUs: captureWallTsUs,
                pts: pts,
                forceKeyframe: admission.forceKeyframe,
                renderSize: admission.renderSize,
                timestampOverlayEnabled: overlayEnabled,
                timestampPrecision: overlayPrecision,
                compressionSession: session
            ))
        }
    }

    private func shouldThrottlePatchedVideoCapture(forceKeyframe: Bool) -> Bool {
        dispatchPrecondition(condition: .onQueue(.main))
        guard !forceKeyframe else { return false }
        let now = CACurrentMediaTime()
        guard now < patchedVideoActiveUntil else { return false }
        let effectiveFps = min(state.targetFps, Self.patchedVideoMaxFps)
        let minInterval = 1.0 / Double(effectiveFps)
        return now - lastPatchedVideoCaptureTime < minInterval
    }

    private func markPatchedVideoFrameRendered() {
        dispatchPrecondition(condition: .onQueue(.main))
        let now = CACurrentMediaTime()
        patchedVideoActiveUntil = now + Self.patchedVideoActiveTtl
        lastPatchedVideoCaptureTime = now
    }

    private func performCapture(_ job: CaptureJob) {
        dispatchPrecondition(condition: .onQueue(captureQueue))
        guard let pixelBuffer = makePixelBuffer(job: job), state.isCaptureCurrent(token: job.token) else {
            state.finishCapture(token: job.token)
            return
        }
        guard encodePixelBuffer(
            pixelBuffer,
            in: job.compressionSession,
            pts: job.pts,
            token: job.token,
            seq: job.seq,
            captureWallTsUs: job.captureWallTsUs,
            forceKeyframe: job.forceKeyframe
        ) else {
            state.finishCapture(token: job.token)
            return
        }
        VTCompressionSessionCompleteFrames(job.compressionSession, untilPresentationTimeStamp: job.pts)
    }

    /// 消费一次渲染尺寸变更并重建编码器。
    ///
    /// 这是原 `refreshRenderSizeIfNeededLocked` 拆出来的第三段——那个名字里的
    /// `Locked` 名不副实（它既没有锁，也同时干了三件不同归属的事）。现在：
    /// **算尺寸在主线程**（读 UIScreen）、**判断在锁下**、**重建在 `captureQueue`**。
    ///
    /// 重建必须和 encode/flush 同域，否则「主线程置 nil 并异步销毁」与「采集线程
    /// 正拿着它 encode」会撞上（planning/201 §1.2）。
    private func reconfigureEncoderIfNeeded(reason: String) {
        captureQueue.async { [weak self] in
            self?.reconfigureEncoderIfNeededOnCaptureQueue(reason: reason)
        }
    }

    /// `reconfigureEncoderIfNeeded` 的同步体。已经在 `captureQueue` 上的调用方
    /// （ReplayKit 编码块）必须走这个——再 `async` 一次会把重建排到本次编码之后，
    /// 于是这一帧用旧尺寸的编码器编新尺寸的画面。
    private func reconfigureEncoderIfNeededOnCaptureQueue(reason: String) {
        dispatchPrecondition(condition: .onQueue(captureQueue))
        guard let sessionId = state.sessionId else { return }
        // 采纳新尺寸 + bump token 在同一临界区完成，所以不会重建两次。
        guard let change = state.consumePendingRenderSizeChange() else { return }

        if let previous = swapEncoder(nil) {
            teardownEncoder(previous)
        }
        guard installEncoder(width: Int(change.to.width), height: Int(change.to.height)) else { return }

        // 事件一律在临界区之外发（`EventStore` 自带锁、`sendState` 走 WebSocket）——
        // 锁内调它们就是把「本项修掉的死锁」换个形状请回来。
        EventStore.shared.record("facet.liveView.reconfigured", params: [
            "sessionId": sessionId,
            "reason": reason,
            "width": Int(change.to.width),
            "height": Int(change.to.height),
            "previousWidth": Int(change.from.width),
            "previousHeight": Int(change.from.height)
        ])
        sendState(LiveViewStateEvent(
            sessionId: sessionId,
            actualFps: state.targetFps,
            streamBackend: state.activeStreamBackend,
            codec: "h264",
            reason: reason,
            capturePermission: wantsReplayKit ? capturePermission : nil,
            width: Int(change.to.width),
            height: Int(change.to.height)
        ))
    }

    private func handleReplayKitFrame(_ pixelBuffer: CVPixelBuffer, pts: CMTime) {
        // ① ReplayKit 的 sample handler 线程：只做锁下的廉价判断，绝不阻塞、
        //    绝不碰 UIScreen、绝不碰编码器。改造前这里直接读写主线程状态、还经
        //    `refreshRenderSizeIfNeededLocked` 在非主线程读 `UIScreen`
        //    （planning/201 §0.3 / §1.2）。
        let fpsSnapshot = state.targetFps
        let minIntervalNs = UInt64(1_000_000_000 / fpsSnapshot)
        guard let admission = state.admitReplayKitFrame(
            nowNs: DispatchTime.now().uptimeNanoseconds,
            minIntervalNs: minIntervalNs
        ) else {
            // 丢帧优于排队：排队只会让画面延迟越积越大，而 LiveView 要的是「现在」。
            return
        }
        let captureWallTsUs = UInt64(Date().timeIntervalSince1970 * 1_000_000)
        let presentationTime = pts.isValid
            ? pts
            : CMTime(value: CMTimeValue(admission.seq) * CMTimeValue(1_000_000 / fpsSnapshot), timescale: 1_000_000)

        // ② 编码串行到 `captureQueue`，与 `performCapture` / `teardownEncoder` 同域，
        //    所有 VT 调用因此天然互斥。
        //
        //    `pixelBuffer` 是 CVPixelBuffer（CF 类型），Swift 的 ARC 会随闭包捕获持有它，
        //    所以异步化之后不需要手动 retain —— 但这条依赖必须写明：改成传裸指针
        //    或 `Unmanaged` 就会变成 use-after-free，而 handler 返回后 ReplayKit
        //    随时可能回收这块 buffer。
        captureQueue.async { [weak self] in
            guard let self else { return }
            defer { self.state.finishReplayKitFrame() }
            if self.state.hasPendingRenderSizeChange {
                self.reconfigureEncoderIfNeededOnCaptureQueue(reason: "replaykit-rotation")
            }
            guard let session = self.currentEncoder() else { return }
            _ = self.encodePixelBuffer(
                pixelBuffer,
                in: session,
                pts: presentationTime,
                token: nil,
                seq: admission.seq,
                captureWallTsUs: captureWallTsUs,
                forceKeyframe: admission.forceKeyframe
            )
            // Deliberately no CompleteFrames: the encoder runs in RealTime mode and emits
            // frames through the output callback on its own. Flushing on every frame kept
            // an in-flight frame permanently available to deadlock a concurrent flush.
        }
    }

    private func encodePixelBuffer(
        _ pixelBuffer: CVPixelBuffer,
        in compressionSession: VTCompressionSession,
        pts: CMTime,
        token: UInt64?,
        seq: UInt32,
        captureWallTsUs: UInt64,
        forceKeyframe: Bool
    ) -> Bool {
        var frameProperties: CFDictionary?
        if forceKeyframe {
            frameProperties = [kVTEncodeFrameOptionKey_ForceKeyFrame: kCFBooleanTrue] as CFDictionary
        }
        let ctx = FrameContext(token: token, seq: seq, captureWallTsUs: captureWallTsUs)
        let retainedContext = Unmanaged.passRetained(ctx)
        let status = VTCompressionSessionEncodeFrame(
            compressionSession,
            imageBuffer: pixelBuffer,
            presentationTimeStamp: pts,
            duration: .invalid,
            frameProperties: frameProperties,
            sourceFrameRefcon: retainedContext.toOpaque(),
            infoFlagsOut: nil
        )
        if status != noErr {
            retainedContext.release()
            return false
        }
        return true
    }

    private func makePixelBuffer(job: CaptureJob) -> CVPixelBuffer? {
        let width = Int(job.renderSize.width)
        let height = Int(job.renderSize.height)
        guard width > 0, height > 0 else { return nil }

        let attrs: [CFString: Any] = [
            kCVPixelBufferCGImageCompatibilityKey: true,
            kCVPixelBufferCGBitmapContextCompatibilityKey: true,
            kCVPixelBufferIOSurfacePropertiesKey: [:]
        ]
        var pixelBuffer: CVPixelBuffer?
        let status = CVPixelBufferCreate(
            kCFAllocatorDefault,
            width,
            height,
            kCVPixelFormatType_32BGRA,
            attrs as CFDictionary,
            &pixelBuffer
        )
        guard status == kCVReturnSuccess, let pixelBuffer else { return nil }

        CVPixelBufferLockBaseAddress(pixelBuffer, [])
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, []) }

        guard
            let baseAddress = CVPixelBufferGetBaseAddress(pixelBuffer),
            let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
            let context = CGContext(
                data: baseAddress,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: CVPixelBufferGetBytesPerRow(pixelBuffer),
                space: colorSpace,
                bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
            )
        else {
            return nil
        }

        guard renderUIKitFrame(into: context, width: width, height: height, job: job) else {
            return nil
        }
        return pixelBuffer
    }

    /// 这一处的 `runOnMain` **保留**：`drawHierarchy` 与 `UIScreen.main.bounds` 天然要
    /// 主线程（planning/201 §1.3）。但守卫先在锁下判一次——不通过就根本不进
    /// `main.sync`，把临界区缩到只剩真正需要主线程的那段绘制。
    ///
    /// 于是 uikit-render 每帧仍有一次抢主线程；本项修的是**编码回调**那条链，
    /// 不是整条采集链（§8 风险最后一条）。
    private func renderUIKitFrame(into context: CGContext, width: Int, height: Int, job: CaptureJob) -> Bool {
        guard state.isCaptureCurrent(token: job.token) else { return false }
        return runOnMain {
            guard self.state.isCaptureCurrent(token: job.token) else { return false }

            let screenBounds = UIScreen.main.bounds
            guard screenBounds.width > 0 else { return false }

            context.saveGState()
            defer {
                context.restoreGState()
            }

            context.setFillColor(UIColor.black.cgColor)
            context.fill(CGRect(x: 0, y: 0, width: width, height: height))
            // CVPixelBuffer-backed CGContext uses CoreGraphics' bottom-left origin.
            // Convert it to UIKit's top-left coordinate system before drawHierarchy,
            // otherwise the encoded LiveView is vertically flipped.
            context.translateBy(x: 0, y: CGFloat(height))
            let renderScale = job.renderSize.width / screenBounds.width
            context.scaleBy(x: renderScale, y: -renderScale)
            UIGraphicsPushContext(context)
            defer {
                UIGraphicsPopContext()
            }

            var sawPatchedVideo = false
            for window in activeWindows() {
                #if canImport(AVFoundation) && canImport(ObjectiveC)
                let drew = VideoLayerFramePatcher.withPatchedVideoLayers(
                    in: window,
                    onPatchState: { hasPatches in
                        sawPatchedVideo = sawPatchedVideo || hasPatches
                    }
                ) { afterScreenUpdates in
                    window.drawHierarchy(in: window.bounds, afterScreenUpdates: afterScreenUpdates)
                }
                if !drew {
                    window.layer.render(in: context)
                }
                #else
                if !window.drawHierarchy(in: window.bounds, afterScreenUpdates: false) {
                    window.layer.render(in: context)
                }
                #endif
            }
            if sawPatchedVideo {
                self.markPatchedVideoFrameRendered()
            }
            if job.timestampOverlayEnabled {
                self.drawTimestampOverlay(renderScale: renderScale, precision: job.timestampPrecision)
            }
            return true
        }
    }

    private func drawTimestampOverlay(renderScale: CGFloat, precision: String) {
        let now = Date()
        let text: String
        if precision == "sec" {
            let f = DateFormatter()
            f.dateFormat = "HH:mm:ss"
            text = f.string(from: now)
        } else {
            let f = DateFormatter()
            f.dateFormat = "HH:mm:ss.SSS"
            text = f.string(from: now)
        }
        let font = UIFont.monospacedSystemFont(ofSize: 9, weight: .medium)
        let attrs: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: UIColor.white,
            .backgroundColor: UIColor.black.withAlphaComponent(0.55),
        ]
        let size = (text as NSString).size(withAttributes: attrs)
        let screenWidth = UIScreen.main.bounds.width
        let x = (screenWidth - size.width) / 2
        let rect = CGRect(x: x, y: 3, width: size.width + 4, height: size.height + 2)
        (text as NSString).draw(in: rect, withAttributes: attrs)
    }

    /// 给 `liveViewCompressionCallback` 用的转发（`state` 是 private，自由函数够不着）。
    fileprivate func finishCapture(token: UInt64) {
        state.finishCapture(token: token)
    }

    /// VideoToolbox 输出回调线程。
    ///
    /// **改造后这条链一次都不碰主线程**：`state.acceptEncodedFrame` 走锁，
    /// `sendBinary` 本来就在非主线程调用。这就是 planning/201 §2 第一条目标——
    /// 主线程忙不再拖慢帧交付，主线程等编码器也不再可能闭合成环。
    fileprivate func handleEncodedFrame(sampleBuffer: CMSampleBuffer, context: FrameContext) {
        guard let nal = makeAnnexBNal(sampleBuffer: sampleBuffer) else {
            if let token = context.token {
                state.finishCapture(token: token)
            }
            return
        }
        let keyframe = isKeyframe(sampleBuffer)
        let ptsSeconds = CMTimeGetSeconds(CMSampleBufferGetPresentationTimeStamp(sampleBuffer))
        let ptsUs = UInt64(max(0, ptsSeconds) * 1_000_000)
        var payload = Data(count: 21 + nal.count)
        payload[0] = keyframe ? 0x01 : 0x00
        writeUInt64BE(ptsUs, into: &payload, offset: 1)
        writeUInt32BE(context.seq, into: &payload, offset: 9)
        writeUInt64BE(context.captureWallTsUs, into: &payload, offset: 13)
        payload.replaceSubrange(21..<payload.count, with: nal)
        guard state.acceptEncodedFrame(token: context.token) else { return }
        sendBinary(payload)
    }

}

private func applicationStateName() -> String {
    facetSceneStateName()
}

public struct LiveViewStateEvent: Encodable, Equatable {
    public let sessionId: String
    public let actualFps: Int
    public let streamBackend: String
    public let codec: String
    public let reason: String
    public let capturePermission: String?
    public let captureError: String?
    public let width: Int?
    public let height: Int?

    public init(
        sessionId: String,
        actualFps: Int,
        streamBackend: String,
        codec: String,
        reason: String,
        capturePermission: String? = nil,
        captureError: String? = nil,
        width: Int? = nil,
        height: Int? = nil
    ) {
        self.sessionId = sessionId
        self.actualFps = actualFps
        self.streamBackend = streamBackend
        self.codec = codec
        self.reason = reason
        self.capturePermission = capturePermission
        self.captureError = captureError
        self.width = width
        self.height = height
    }
}

private let liveViewCompressionCallback: VTCompressionOutputCallback = { refcon, sourceFrameRefcon, status, _, sampleBuffer in
    guard
        status == noErr,
        let refcon,
        let sourceFrameRefcon,
        let sampleBuffer
    else {
        if let sourceFrameRefcon {
            let context = Unmanaged<LiveViewSession.FrameContext>.fromOpaque(sourceFrameRefcon).takeRetainedValue()
            if let refcon, let token = context.token {
                let session = Unmanaged<LiveViewSession>.fromOpaque(refcon).takeUnretainedValue()
                session.finishCapture(token: token)
            }
        }
        return
    }
    let session = Unmanaged<LiveViewSession>.fromOpaque(refcon).takeUnretainedValue()
    let context = Unmanaged<LiveViewSession.FrameContext>.fromOpaque(sourceFrameRefcon).takeRetainedValue()
    session.handleEncodedFrame(sampleBuffer: sampleBuffer, context: context)
}

private func makeAnnexBNal(sampleBuffer: CMSampleBuffer) -> Data? {
    guard let blockBuffer = CMSampleBufferGetDataBuffer(sampleBuffer) else { return nil }
    var totalLength = 0
    var dataPointer: UnsafeMutablePointer<Int8>?
    guard CMBlockBufferGetDataPointer(blockBuffer, atOffset: 0, lengthAtOffsetOut: nil, totalLengthOut: &totalLength, dataPointerOut: &dataPointer) == noErr,
          let dataPointer else {
        return nil
    }

    var out = Data()
    let startCode: [UInt8] = [0x00, 0x00, 0x00, 0x01]
    if isKeyframe(sampleBuffer), let format = CMSampleBufferGetFormatDescription(sampleBuffer) {
        appendParameterSet(index: 0, format: format, startCode: startCode, out: &out)
        appendParameterSet(index: 1, format: format, startCode: startCode, out: &out)
    }

    let bytes = UnsafeBufferPointer(
        start: UnsafeRawPointer(dataPointer).assumingMemoryBound(to: UInt8.self),
        count: totalLength
    )
    var offset = 0
    while offset + 4 <= totalLength {
        let nalLen = (UInt32(bytes[offset]) << 24)
            | (UInt32(bytes[offset + 1]) << 16)
            | (UInt32(bytes[offset + 2]) << 8)
            | UInt32(bytes[offset + 3])
        offset += 4
        let len = Int(nalLen)
        guard len > 0, offset + len <= totalLength else { break }
        out.append(contentsOf: startCode)
        out.append(UnsafeBufferPointer(start: bytes.baseAddress!.advanced(by: offset), count: len))
        offset += len
    }
    return out.isEmpty ? nil : out
}

private func appendParameterSet(index: Int, format: CMFormatDescription, startCode: [UInt8], out: inout Data) {
    var pointer: UnsafePointer<UInt8>?
    var size = 0
    var count = 0
    let status = CMVideoFormatDescriptionGetH264ParameterSetAtIndex(
        format,
        parameterSetIndex: index,
        parameterSetPointerOut: &pointer,
        parameterSetSizeOut: &size,
        parameterSetCountOut: &count,
        nalUnitHeaderLengthOut: nil
    )
    guard status == noErr, let pointer, size > 0 else { return }
    out.append(contentsOf: startCode)
    out.append(UnsafeBufferPointer(start: pointer, count: size))
}

private func isKeyframe(_ sampleBuffer: CMSampleBuffer) -> Bool {
    guard let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false),
          CFArrayGetCount(attachments) > 0,
          let dict = unsafeBitCast(CFArrayGetValueAtIndex(attachments, 0), to: CFDictionary?.self) else {
        return true
    }
    let notSync = CFDictionaryGetValue(dict, Unmanaged.passUnretained(kCMSampleAttachmentKey_NotSync).toOpaque())
    if notSync == nil { return true }
    return !CFBooleanGetValue(unsafeBitCast(notSync, to: CFBoolean.self))
}

private func writeUInt32BE(_ value: UInt32, into data: inout Data, offset: Int) {
    data[offset] = UInt8((value >> 24) & 0xff)
    data[offset + 1] = UInt8((value >> 16) & 0xff)
    data[offset + 2] = UInt8((value >> 8) & 0xff)
    data[offset + 3] = UInt8(value & 0xff)
}

private func writeUInt64BE(_ value: UInt64, into data: inout Data, offset: Int) {
    data[offset] = UInt8((value >> 56) & 0xff)
    data[offset + 1] = UInt8((value >> 48) & 0xff)
    data[offset + 2] = UInt8((value >> 40) & 0xff)
    data[offset + 3] = UInt8((value >> 32) & 0xff)
    data[offset + 4] = UInt8((value >> 24) & 0xff)
    data[offset + 5] = UInt8((value >> 16) & 0xff)
    data[offset + 6] = UInt8((value >> 8) & 0xff)
    data[offset + 7] = UInt8(value & 0xff)
}

private func even(_ value: Int) -> Int {
    value % 2 == 0 ? value : value + 1
}
#else
final class LiveViewSession {
    init(fps: Int, bitrate: Int, keyframeInterval: Int, maxSize: Int, enableReplayKit: Bool, sendBinary: @escaping (Data) -> Void, sendState: @escaping (LiveViewStateEvent) -> Void) {}
    func start(sessionId: String) -> Bool { false }
    func stop() -> Int { 0 }
    func requestKeyframe() {}
    func update(fps: Int?, enableReplayKit: Bool?, maxSize: Int? = nil, bitrate: Int? = nil, overlay: [String: Any]? = nil) -> Bool { false }
}

public struct LiveViewStateEvent: Encodable, Equatable {
    public let sessionId: String
    public let actualFps: Int
    public let streamBackend: String
    public let codec: String
    public let reason: String
    public let capturePermission: String?
    public let width: Int?
    public let height: Int?

    public init(
        sessionId: String,
        actualFps: Int,
        streamBackend: String,
        codec: String,
        reason: String,
        capturePermission: String? = nil,
        width: Int? = nil,
        height: Int? = nil
    ) {
        self.sessionId = sessionId
        self.actualFps = actualFps
        self.streamBackend = streamBackend
        self.codec = codec
        self.reason = reason
        self.capturePermission = capturePermission
        self.width = width
        self.height = height
    }
}
#endif
