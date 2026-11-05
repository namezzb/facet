import Foundation
import Network
import OSLog
#if canImport(FacetSDKObjC)
import FacetSDKObjC
#endif
#if canImport(UIKit)
import UIKit

@_silgen_name("FacetInputTapAtPoint")
private func FacetInputTapAtPoint(_ x: CGFloat, _ y: CGFloat, _ window: UIWindow) -> Int32

@_silgen_name("FacetInputDoubleTapAtPoint")
private func FacetInputDoubleTapAtPoint(_ x: CGFloat, _ y: CGFloat, _ intervalMs: Int32, _ window: UIWindow) -> Int32

@_silgen_name("FacetInputLongPressAtPoint")
private func FacetInputLongPressAtPoint(_ x: CGFloat, _ y: CGFloat, _ durationMs: Int32, _ window: UIWindow) -> Int32

@_silgen_name("FacetInputSwipe")
private func FacetInputSwipe(_ fromX: CGFloat, _ fromY: CGFloat, _ toX: CGFloat, _ toY: CGFloat, _ durationMs: Int32, _ steps: Int32, _ holdAtEndMs: Int32, _ window: UIWindow) -> Int32

@_silgen_name("FacetInputStreamTouchBegan")
private func FacetInputStreamTouchBegan(_ x: CGFloat, _ y: CGFloat, _ touchId: NSString, _ window: UIWindow) -> Int32

@_silgen_name("FacetInputStreamTouchMoved")
private func FacetInputStreamTouchMoved(_ x: CGFloat, _ y: CGFloat, _ touchId: NSString) -> Int32

@_silgen_name("FacetInputStreamTouchEnded")
private func FacetInputStreamTouchEnded(_ x: CGFloat, _ y: CGFloat, _ touchId: NSString) -> Int32
#endif
#if canImport(UserNotifications)
import UserNotifications
#endif

@available(iOS 14.0, macOS 11.0, *)
private let webSocketServerLogger = Logger(
    subsystem: "com.facet.sdk",
    category: "WebSocketServer"
)

public final class WebSocketServer {
    private let configuration: FacetConfiguration
    private let requestPlugins: NativeRequestPlugins
    private let queue = DispatchQueue(label: "com.facet.sdk.websocket")
    private var listener: NWListener?
    private var stopped = true
    private var backgrounded = false
    private var liveViewSession: LiveViewSession?
    private var jpegLiveViewSession: JpegLiveViewSession?
    private var liveViewConnection: NWConnection?
    private var activeConnections: [NWConnection] = []
    private var validatedConnectionIds = Set<ObjectIdentifier>()
    private var localConnectionNotified = false
    private let screenCaptureBypassConnectionSource = "local-websocket:\(UUID().uuidString)"
    private var lifecycleObservers: [NSObjectProtocol] = []

    public init(configuration: FacetConfiguration = FacetConfiguration()) throws {
        self.configuration = configuration
        self.requestPlugins = NativeRequestPlugins(enabled: configuration.builtInPlugins)
    }

    /// 在各推送源 `EventSenderRegistry` 里的注册名（每个实例一份）。
    private lazy var senderOwner = "ws-server-\(ObjectIdentifier(self).hashValue)"

    public func start() {
        stopped = false
        backgrounded = false
        #if canImport(UIKit) && canImport(AVFoundation) && canImport(ObjectiveC)
        if requestPlugins.enabled.contains(.capture) || requestPlugins.enabled.contains(.media) { VideoLayerFramePatcher.install() }
        #endif
        let broadcast: (String, [String: Any]) -> Void = { [weak self] eventName, payload in
            guard let self else { return }
            self.queue.async { [weak self] in
                guard let self else { return }
                for conn in self.activeConnections {
                    let envelope: [String: Any] = ["type": "event", "event": eventName, "data": payload]
                    if let data = try? JSONSerialization.data(withJSONObject: envelope) {
                        self.send(data, opcode: .text, on: conn)
                    }
                }
            }
        }
        // 推送出口按 owner 注册：与反连客户端同时在线时两边都收得到（不抢同一个槽）。
        // 188 §4.4 L1 失活信号、planning/32 sources.device 人手触点、planning/335 P3 界面树变化
        // 都是纯推送（没有对应的请求），要覆盖的正是没有命令流的空窗期。
        registerEventSenders(owner: senderOwner, broadcast)
        startListener(at: configuration.portRange.lowerBound)
        installLifecycleObservers()
    }

    public func stop() {
        stopped = true
        unregisterEventSenders(owner: senderOwner)
        removeLifecycleObservers()
        #if canImport(UIKit)
        runOnMain { clearTouchVisualizerOverlays() }
        #endif
        closeAllConnections()
        listener?.cancel()
        listener = nil
    }

    private func installLifecycleObservers() {
        guard lifecycleObservers.isEmpty else { return }
        #if canImport(UIKit)
        lifecycleObservers.append(NotificationCenter.default.addObserver(
            forName: UIScene.didEnterBackgroundNotification,
            object: nil, queue: nil
        ) { [weak self] _ in
            self?.suspendForBackground()
        })
        lifecycleObservers.append(NotificationCenter.default.addObserver(
            forName: UIScene.willEnterForegroundNotification,
            object: nil, queue: nil
        ) { [weak self] _ in
            self?.resumeFromBackground()
        })
        lifecycleObservers.append(NotificationCenter.default.addObserver(
            forName: UIScene.didActivateNotification,
            object: nil, queue: nil
        ) { [weak self] _ in
            self?.resumeFromBackground()
        })
        #endif
    }

    private func removeLifecycleObservers() {
        for observer in lifecycleObservers {
            NotificationCenter.default.removeObserver(observer)
        }
        lifecycleObservers.removeAll()
    }

    private func suspendForBackground() {
        guard !stopped, !backgrounded else { return }
        guard !facetHasForegroundScene() else { return }
        backgrounded = true
        ServerLifecycleEvents.recordSuspended(port: listener?.port?.rawValue)
        #if canImport(UIKit)
        runOnMain { clearTouchVisualizerOverlays() }
        #endif

        if let conn = liveViewConnection {
            struct BackgroundEvent: Encodable { let reason: String }
            try? sendEvent(name: "liveViewState", data: BackgroundEvent(reason: "backgrounded"), on: conn)
        }

        closeAllConnections()
        // cancel is async — stateUpdateHandler .cancelled will nil the reference
        // and release the port. Don't nil here to avoid racing with the handler.
        listener?.cancel()
    }

    private func resumeFromBackground() {
        guard !stopped, backgrounded else { return }
        backgrounded = false
        // If listener is still cancelling, its .cancelled callback is the only
        // reliable completion signal and will restart it. A fixed-delay retry used
        // to check only once after 300 ms; an iPad window resize can complete the
        // foreground transition before NWListener finishes cancelling, leaving port
        // 47300 permanently closed until another app background/foreground cycle.
        if listener == nil {
            ServerLifecycleEvents.recordResume(starting: true, pendingPort: nil)
            startListener(at: configuration.portRange.lowerBound)
        } else {
            ServerLifecycleEvents.recordResume(starting: false, pendingPort: listener?.port?.rawValue)
        }
    }

    private func closeAllConnections() {
        _ = liveViewSession?.stop()
        liveViewSession = nil
        _ = jpegLiveViewSession?.stop()
        jpegLiveViewSession = nil
        liveViewConnection = nil
        for connection in activeConnections {
            connection.cancel()
        }
        activeConnections.removeAll()
        validatedConnectionIds.removeAll()
        showLocalDisconnectedIfNeeded()
    }

    private func startListener(at port: UInt16) {
        guard !stopped else {
            ServerLifecycleEvents.recordStartSkipped(reason: "stopped")
            return
        }
        let next = Self.nextPort(after: port, in: configuration.portRange)
        let candidate: NWListener
        do {
            candidate = try Self.makeListener(port: port)
        } catch {
            ServerLifecycleEvents.recordBindFailed(port: port, nextPort: next, error: error)
            if let next {
                startListener(at: next)
            }
            return
        }
        listener = candidate
        // 回调都在 `queue` 上串行跑：.failed 时据此分清是没绑上，还是听着听着出了错
        var ready = false
        candidate.stateUpdateHandler = { [weak self, weak candidate] state in
            guard let self, let candidate else { return }
            switch state {
            case .ready:
                ready = true
                ServerLifecycleEvents.recordListening(port: port)
            case .failed(let error):
                candidate.cancel()
                if self.listener === candidate {
                    self.listener = nil
                }
                if ready {
                    ServerLifecycleEvents.recordAcceptLoopExited(
                        port: port, stopped: self.stopped, backgrounded: self.backgrounded, restarting: next != nil, error: error
                    )
                } else {
                    ServerLifecycleEvents.recordBindFailed(port: port, nextPort: next, error: error)
                }
                if let next {
                    self.startListener(at: next)
                }
            case .cancelled:
                if self.listener === candidate {
                    self.listener = nil
                    let restarting = WebSocketListenerRestartPolicy.shouldRestartAfterCancellation(
                        stopped: self.stopped,
                        backgrounded: self.backgrounded
                    )
                    ServerLifecycleEvents.recordAcceptLoopExited(
                        port: port, stopped: self.stopped, backgrounded: self.backgrounded, restarting: restarting
                    )
                    if restarting {
                        self.startListener(at: self.configuration.portRange.lowerBound)
                    }
                }
            default:
                break
            }
        }
        candidate.newConnectionHandler = { [weak self] connection in
            self?.accept(connection)
        }
        candidate.start(queue: queue)
    }

    /// The listener cancellation callback is authoritative: foreground resume may
    /// arrive while cancellation is still pending, so restarting there closes the
    /// lifecycle race without guessing how long Network.framework needs.
    enum WebSocketListenerRestartPolicy {
        static func shouldRestartAfterCancellation(stopped: Bool, backgrounded: Bool) -> Bool {
            !stopped && !backgrounded
        }
    }

    private static func makeListener(port: UInt16) throws -> NWListener {
        let params = NWParameters.tcp
        let wsOptions = NWProtocolWebSocket.Options(.version13)
        params.defaultProtocolStack.applicationProtocols.insert(wsOptions, at: 0)
        let endpointPort = NWEndpoint.Port(integerLiteral: port)
        return try NWListener(using: params, on: endpointPort)
    }

    private static func nextPort(after port: UInt16, in range: ClosedRange<UInt16>) -> UInt16? {
        guard port < range.upperBound else { return nil }
        return port + 1
    }

    private func accept(_ connection: NWConnection) {
        activeConnections.append(connection)
        connection.start(queue: queue)
        receive(on: connection)
    }

    private func removeConnection(_ connection: NWConnection) {
        connection.cancel()
        activeConnections.removeAll { $0 === connection }
        let wasValidated = validatedConnectionIds.remove(ObjectIdentifier(connection)) != nil
        if wasValidated, validatedConnectionIds.isEmpty {
            showLocalDisconnectedIfNeeded()
        }
        if liveViewConnection === connection {
            _ = liveViewSession?.stop()
            liveViewSession = nil
            _ = jpegLiveViewSession?.stop()
            jpegLiveViewSession = nil
            liveViewConnection = nil
        }
    }

    private func receive(on connection: NWConnection) {
        connection.receiveMessage { [weak self] data, _, _, error in
            guard let self else { return }
            if let data, !data.isEmpty {
                self.handleTextMessage(data, on: connection)
            }
            if error == nil, let data, !data.isEmpty {
                self.receive(on: connection)
            } else {
                self.removeConnection(connection)
            }
        }
    }

    private func handleTextMessage(_ data: Data, on connection: NWConnection) {
        do {
            let request = try MessageCodec.decodeRequest(data)
            if request.type != "request" {
                try sendError(tag: request.tag, code: "E_BAD_MESSAGE", message: "expected request", on: connection)
                return
            }
            if let error = requestPlugins.rejection(for: request) {
                send(error, opcode: .text, on: connection)
                return
            }
            switch request.method {
            case "getDeviceInfo":
                showLocalConnectedIfNeeded(connection)
                sendSharedResponse(request: request, rawData: data, on: connection)
            case "getScreenshot":
                let screenshotParams = requestParams(from: data)
                if let source = resolveSource(from: screenshotParams),
                   let collector = CollectorRegistry.shared.collector(forSource: source, oid: selectOid(from: screenshotParams)),
                   let oid = selectOid(from: screenshotParams) {
                    RequestHandler.gateIfNeeded(method: request.method, plugins: requestPlugins)
                    let tag = request.tag
                    collector.screenshot(oid: oid) { [weak self] base64 in
                        if let base64 {
                            let result = GetScreenshotResult(base64: base64, width: 0, height: 0, format: "png")
                            do {
                                try self?.send(tag: tag, result: result, on: connection)
                            } catch {
                                try? self?.sendError(tag: tag, code: "E_SCREENSHOT", message: error.localizedDescription, on: connection)
                            }
                        } else {
                            try? self?.sendError(tag: tag, code: "E_COLLECTOR_SCREENSHOT_UNAVAILABLE", message: "framework node screenshot is unavailable", on: connection)
                        }
                    }
                    return
                }
                if resolveSource(from: screenshotParams) != nil {
                    try? sendError(tag: request.tag, code: "E_COLLECTOR_NODE_UNAVAILABLE", message: "framework node is unavailable; capture again", on: connection)
                    return
                }
                sendSharedResponse(request: request, rawData: data, on: connection)
            case "getHierarchySnapshot":
                RequestHandler.gateIfNeeded(method: request.method, plugins: requestPlugins)
                let tag = request.tag
                let hierarchyParams = requestParams(from: data)
                let minimal = (hierarchyParams["captureMode"] as? String) == "minimal"
                let designTokens = (hierarchyParams["designTokens"] as? Bool) == true
                makeHierarchySnapshotAsync(minimal: minimal, designTokens: designTokens) { [weak self] result in
                    do {
                        try self?.send(tag: tag, result: result, on: connection)
                    } catch {
                        NSLog("[FacetSDK] hierarchy encode error: \(error)")
                        try? self?.sendError(tag: tag, code: "E_HIERARCHY", message: error.localizedDescription, on: connection)
                    }
                }
                return
            case "getViewDetail":
                let detailParams = requestParams(from: data)
                if resolveSource(from: detailParams) != nil {
                    RequestHandler.gateIfNeeded(method: request.method, plugins: requestPlugins)
                    let tag = request.tag
                    handleGetViewDetailAsync(params: detailParams) { [weak self] result in
                        do {
                            try self?.send(tag: tag, result: result, on: connection)
                        } catch {
                            try? self?.sendError(tag: tag, code: "E_VIEW_DETAIL", message: error.localizedDescription, on: connection)
                        }
                    }
                    return
                }
                sendSharedResponse(request: request, rawData: data, on: connection)
            case "getViewScreenshots":
                let screenshotParams = requestParams(from: data)
                if let source = resolveSource(from: screenshotParams),
                   let collector = screenshotOids(from: screenshotParams).compactMap({ CollectorRegistry.shared.collector(forSource: source, oid: $0) }).first ?? CollectorRegistry.shared.collector(forSource: source) {
                    RequestHandler.gateIfNeeded(method: request.method, plugins: requestPlugins)
                    let tag = request.tag
                    let oids = screenshotOids(from: screenshotParams)
                    let tasks = screenshotTasks(from: screenshotParams)
                    handleCollectorViewScreenshots(collector: collector, oids: oids, tasks: tasks) { [weak self] events in
                        do {
                            try self?.send(tag: tag, result: GetViewScreenshotsResult(accepted: true, totalCount: events.count), on: connection)
                            for event in events {
                                try self?.sendEvent(name: "viewScreenshot", data: event, on: connection)
                            }
                        } catch {
                            try? self?.sendError(tag: tag, code: "E_VIEW_SCREENSHOTS", message: error.localizedDescription, on: connection)
                        }
                    }
                    return
                }
                if resolveSource(from: screenshotParams) != nil {
                    try? sendError(tag: request.tag, code: "E_COLLECTOR_NODE_UNAVAILABLE", message: "framework nodes are unavailable; capture again", on: connection)
                    return
                }
                let dispatch = RequestHandler.dispatchViewScreenshots(request: request, rawData: data, plugins: requestPlugins)
                send(dispatch.response, opcode: .text, on: connection)
                for event in dispatch.events {
                    try sendEvent(name: "viewScreenshot", data: event, on: connection)
                }
            case "readConsoleLogs":
                RequestHandler.dispatchConsoleLogRead(request: request, rawData: data, plugins: requestPlugins) { [weak self, weak connection] response in
                    guard let self, let connection else { return }
                    self.send(response, opcode: .text, on: connection)
                }
                return
            case "selectView":
                let selectParams = requestParams(from: data)
                if let source = resolveSource(from: selectParams),
                   let collector = CollectorRegistry.shared.collector(forSource: source, oid: selectOid(from: selectParams)),
                   let oid = selectOid(from: selectParams) {
                    RequestHandler.gateIfNeeded(method: request.method, plugins: requestPlugins)
                    let tag = request.tag
                    let durationMs = selectDurationMs(from: selectParams)
                    collector.highlight(oid: oid, durationMs: durationMs) { [weak self] ok in
                        let result = SelectViewResult(
                            ok: ok,
                            selected: ok ? SelectedViewIdentity(
                                runtimeId: selectParams["runtimeId"] as? String ?? "",
                                oid: oid,
                                className: source,
                                frame: RectPayload(x: 0, y: 0, width: 0, height: 0)
                            ) : nil,
                            error: ok ? nil : "flutter highlight unavailable"
                        )
                        EventStore.shared.record("facet.selectView", params: [
                            "success": result.ok,
                            "cleared": false,
                            "runtimeId": result.selected?.runtimeId ?? "",
                            "oid": result.selected?.oid ?? 0
                        ])
                        do {
                            try self?.send(tag: tag, result: result, on: connection)
                        } catch {
                            try? self?.sendError(tag: tag, code: "E_SELECT_VIEW", message: error.localizedDescription, on: connection)
                        }
                    }
                    return
                }
                if resolveSource(from: selectParams) != nil {
                    try? sendError(tag: request.tag, code: "E_COLLECTOR_NODE_UNAVAILABLE", message: "framework node is unavailable; capture again", on: connection)
                    return
                }
                sendSharedResponse(request: request, rawData: data, on: connection)
            case "hitTestAndHighlightAtPoint":
                RequestHandler.gateIfNeeded(method: request.method, plugins: requestPlugins)
                let hitParams = requestParams(from: data)
                let tag = request.tag
                handleHitTestAndHighlightAtPointAsync(params: hitParams) { [weak self] result in
                    do {
                        try self?.send(tag: tag, result: result, on: connection)
                    } catch {
                        try? self?.sendError(tag: tag, code: "E_HIT_TEST", message: error.localizedDescription, on: connection)
                    }
                }
                return
            case "startLiveView":
                RequestHandler.gateIfNeeded(method: request.method, plugins: requestPlugins)
                _ = liveViewSession?.stop()
                liveViewSession = nil
                _ = jpegLiveViewSession?.stop()
                jpegLiveViewSession = nil
                liveViewConnection = nil
                let sessionId = UUID().uuidString
                let params = requestParams(from: data)
                let codec = (params["codec"] as? String)?.lowercased()
                if codec != "h264" {
                    let session = JpegLiveViewSession(
                        fps: intParam(params, key: "fps", defaultValue: 5, minValue: 1, maxValue: 10),
                        quality: intParam(params, key: "quality", defaultValue: 75, minValue: 1, maxValue: 100),
                        maxSize: intParam(params, key: "maxSize", defaultValue: 1280, minValue: 0, maxValue: 7680),
                        sendFrame: { [weak self, weak connection] frame in
                            guard let self, let connection else { return }
                            try? self.sendEvent(name: "liveViewFrame", data: frame, on: connection)
                        },
                        sendState: { [weak self, weak connection] state in
                            guard let self, let connection else { return }
                            try? self.sendEvent(name: "liveViewState", data: state, on: connection)
                        }
                    )
                    guard session.start(sessionId: sessionId) else {
                        try sendError(tag: request.tag, code: "E_LIVEVIEW_START_FAILED", message: "failed to start JPEG live view", on: connection)
                        return
                    }
                    jpegLiveViewSession = session
                    liveViewConnection = connection
                    EventStore.shared.record("facet.liveView.started", params: ["sessionId": sessionId, "streamBackend": "uikit-render", "codec": "jpeg"])
                    try send(tag: request.tag, result: StartLiveViewResult(ok: true, sessionId: sessionId, streamBackend: "uikit-render", codec: "jpeg", capabilities: ["hotMaxSize"]), on: connection)
                    return
                }
                let overlayDict = (params["overlay"] as? [String: Any])
                let tsOverlay = overlayDict?["timestamp"] as? [String: Any]
                let tsEnabled = (tsOverlay?["enabled"] as? Bool) ?? false
                let tsPrecision = (tsOverlay?["precision"] as? String) ?? "ms"
                let session = LiveViewSession(
                    fps: intParam(params, key: "fps", defaultValue: 30, minValue: 1, maxValue: 60),
                    bitrate: intParam(params, key: "bitrate", defaultValue: 4_000_000, minValue: 250_000, maxValue: 20_000_000),
                    keyframeInterval: intParam(params, key: "keyframeInterval", defaultValue: 30, minValue: 1, maxValue: 300),
                    maxSize: intParam(params, key: "maxSize", defaultValue: 0, minValue: 0, maxValue: 7680),
                    enableReplayKit: (params["captureMode"] as? String) == "system-screen",
                    sendBinary: { [weak self, weak connection] payload in
                        guard let self, let connection else { return }
                        self.queue.async {
                            self.send(payload, opcode: .binary, on: connection)
                        }
                    },
                    sendState: { [weak self, weak connection] state in
                        guard let self, let connection else { return }
                        try? self.sendEvent(name: "liveViewState", data: state, on: connection)
                    }
                )
                #if canImport(UIKit) && canImport(VideoToolbox)
                session.timestampOverlayEnabled = tsEnabled
                session.timestampPrecision = tsPrecision
                #endif
                guard session.start(sessionId: sessionId) else {
                    try sendError(tag: request.tag, code: "E_LIVEVIEW_START_FAILED", message: "failed to start H.264 encoder", on: connection)
                    return
                }
                liveViewSession = session
                liveViewConnection = connection
                EventStore.shared.record("facet.liveView.started", params: ["sessionId": sessionId, "streamBackend": "uikit-render", "codec": "h264"])
                try send(tag: request.tag, result: StartLiveViewResult(ok: true, sessionId: sessionId, streamBackend: "uikit-render", codec: "h264", capabilities: ["hotMaxSize", "hotBitrate"]), on: connection)
            case "stopLiveView":
                RequestHandler.gateIfNeeded(method: request.method, plugins: requestPlugins)
                let framesSent: Int
                if liveViewConnection == nil || liveViewConnection === connection {
                    framesSent = (liveViewSession?.stop() ?? 0) + (jpegLiveViewSession?.stop() ?? 0)
                    liveViewSession = nil
                    jpegLiveViewSession = nil
                    liveViewConnection = nil
                    EventStore.shared.record("facet.liveView.stopped", params: requestParams(from: data))
                } else {
                    framesSent = 0
                }
                try send(tag: request.tag, result: StopLiveViewResult(ok: true, framesSent: framesSent), on: connection)
            case "requestKeyframe":
                RequestHandler.gateIfNeeded(method: request.method, plugins: requestPlugins)
                if liveViewConnection == nil || liveViewConnection === connection {
                    liveViewSession?.requestKeyframe()
                }
                EventStore.shared.record("facet.liveView.keyframeRequested", params: [:])
                try send(tag: request.tag, result: OkResult(ok: true), on: connection)
            case "updateLiveView":
                RequestHandler.gateIfNeeded(method: request.method, plugins: requestPlugins)
                let params = requestParams(from: data)
                if liveViewConnection == nil || liveViewConnection === connection {
                    let fps = params.keys.contains("fps") ? intParam(params, key: "fps", defaultValue: 30, minValue: 1, maxValue: 60) : nil
                    let enableReplayKit = params.keys.contains("captureMode") ? (params["captureMode"] as? String) == "system-screen" : nil
                    let maxSize = params.keys.contains("maxSize") ? intParam(params, key: "maxSize", defaultValue: 0, minValue: 0, maxValue: 7680) : nil
                    let bitrate = params.keys.contains("bitrate") ? intParam(params, key: "bitrate", defaultValue: 4_000_000, minValue: 250_000, maxValue: 20_000_000) : nil
                    let quality = params.keys.contains("quality") ? intParam(params, key: "quality", defaultValue: 75, minValue: 1, maxValue: 100) : nil
                    _ = liveViewSession?.update(fps: fps, enableReplayKit: enableReplayKit, maxSize: maxSize, bitrate: bitrate)
                    _ = jpegLiveViewSession?.update(fps: fps, maxSize: maxSize, quality: quality)
                    EventStore.shared.record("facet.liveView.updated", params: [
                        "fps": fps ?? NSNull(),
                        "captureMode": params["captureMode"] ?? NSNull(),
                        "maxSize": maxSize ?? NSNull(),
                        "bitrate": bitrate ?? NSNull()
                    ])
                }
                try send(tag: request.tag, result: OkResult(ok: true), on: connection)
            default:
                // 本地模式只保留需要连接或 collector 异步能力的方法；其余一律走共享分发。
                sendSharedResponse(request: request, rawData: data, on: connection)
            }
        } catch {
            let tag = (try? MessageCodec.decodeRequest(data).tag) ?? 0
            try? sendError(tag: tag, code: "E_JSON_DECODE", message: error.localizedDescription, on: connection)
        }
    }

    private func sendSharedResponse(
        request: WsRequest,
        rawData: Data,
        on connection: NWConnection,
        performAlertGate: Bool = true
    ) {
        send(
            RequestHandler.dispatch(
                request: request,
                rawData: rawData,
                sdkVersion: configuration.sdkVersion,
                performAlertGate: performAlertGate,
                plugins: requestPlugins
            ),
            opcode: .text,
            on: connection
        )
    }

    private func send<Result: Encodable>(tag: Int, result: Result, on connection: NWConnection) throws {
        let data = try MessageCodec.encodeResponse(tag: tag, result: result)
        send(data, opcode: .text, on: connection)
    }

    private func sendError(tag: Int, code: String, message: String, on connection: NWConnection) throws {
        let data = try MessageCodec.encodeError(tag: tag, code: code, message: message)
        send(data, opcode: .text, on: connection)
    }

    private func sendEvent<DataPayload: Encodable>(name: String, data: DataPayload, on connection: NWConnection) throws {
        let payload = try MessageCodec.encodeEvent(event: name, data: data)
        send(payload, opcode: .text, on: connection)
    }

    private func send(_ data: Data, opcode: NWProtocolWebSocket.Opcode, on connection: NWConnection) {
        let metadata = NWProtocolWebSocket.Metadata(opcode: opcode)
        let context = NWConnection.ContentContext(identifier: "facet-sdk", metadata: [metadata])
        connection.send(content: data, contentContext: context, isComplete: true, completion: .contentProcessed { [weak self, weak connection] error in
            guard let self, let connection, error != nil else { return }
            self.queue.async {
                self.removeConnection(connection)
            }
        })
    }

    private func showLocalConnectedIfNeeded(_ connection: NWConnection) {
        validatedConnectionIds.insert(ObjectIdentifier(connection))
        guard !localConnectionNotified else { return }
        localConnectionNotified = true
        Facet.reportScreenCaptureBypassConnection(
            source: screenCaptureBypassConnectionSource,
            connected: true
        )
        ConnectionToast.show(connected: true, mode: .local)
    }

    private func showLocalDisconnectedIfNeeded() {
        guard localConnectionNotified else { return }
        localConnectionNotified = false
        Facet.reportScreenCaptureBypassConnection(
            source: screenCaptureBypassConnectionSource,
            connected: false
        )
        ConnectionToast.show(connected: false, mode: .local)
    }

    /// Monotonic; `DispatchTime` does not jump when the wall clock is adjusted.
    private static func millis(_ from: DispatchTime, _ to: DispatchTime) -> Double {
        Double(to.uptimeNanoseconds &- from.uptimeNanoseconds) / 1_000_000
    }
    private static func millis(since started: DispatchTime) -> Double {
        millis(started, DispatchTime.now())
    }

    private func makeHierarchySnapshotAsync(minimal: Bool = false, designTokens: Bool = false, completion: @escaping (HierarchySnapshotResult) -> Void) {
        #if canImport(UIKit)
        let buildStarted = DispatchTime.now()
        // Every phase below is measured, never inferred: the main-thread queue wait
        // and the traversal are timed separately because only their split says
        // whether a slow capture is contention or our own tree walk.
        //
        // minimal 同样要 prefetch：Flutter / WebView 的子树只有 collector 采得到，跳过它们
        // 在线 selector（query / wait / tap）在这些页上就一个节点都找不到（planning/335）。
        // minimal 省的是证据（关联数据、DOM / 渲染证据），不是内容。没有宿主视图时
        // prefetch 几乎零成本（WebView 先找视图，没有就直接回）。
        if #available(iOS 14.0, *) {
            webSocketServerLogger.debug(
                "Hierarchy snapshot prefetch starting (hasCollectors=\(CollectorRegistry.shared.hasCollectors, privacy: .public))"
            )
        }
        let prefetchStarted = DispatchTime.now()
        CollectorRegistry.shared.prefetchAll(timeout: 3.0) {
            if #available(iOS 14.0, *) {
                webSocketServerLogger.debug("Hierarchy snapshot prefetch finished")
            }
            let prefetchMs = Self.millis(since: prefetchStarted)
            let queuedAt = DispatchTime.now()
            var traversal: (queueMs: Double, traversalMs: Double)?
            var result = runOnMain { () -> HierarchySnapshotResult in
                if #available(iOS 14.0, *) {
                    webSocketServerLogger.debug("Hierarchy snapshot building on main thread")
                }
                let mainStarted = DispatchTime.now()
                let built = self.buildHierarchyResult(minimal: minimal, designTokens: designTokens)
                traversal = (Self.millis(queuedAt, mainStarted), Self.millis(since: mainStarted))
                return built
            }
            result.captureDiagnostics?["webPrefetchMs"] = .number(prefetchMs)
            if let traversal {
                result.captureDiagnostics?["mainQueueMs"] = .number(traversal.queueMs)
                result.captureDiagnostics?["mainAndTraversalMs"] = .number(traversal.traversalMs)
            }
            result.captureDiagnostics?["totalBuildMs"] = .number(Self.millis(since: buildStarted))
            if #available(iOS 14.0, *) {
                webSocketServerLogger.debug(
                    "Hierarchy snapshot ready (refs=\(result.displayItems.count, privacy: .public))"
                )
            }
            completion(result)
        }
        #else
        completion(HierarchySnapshotResult(
            appInfo: HierarchyAppInfo(
                deviceType: "ios",
                screenScale: 1,
                appState: nil,
                appStateContext: facetSnapshotAppStateContext(legacyState: nil)
            ),
            displayItems: []
        ))
        #endif
    }

    private func makeHierarchySnapshot() -> HierarchySnapshotResult {
        #if canImport(UIKit)
        return runOnMain {
            let state = facetSnapshotAppState()
            let captureContext = ViewDataCaptureContext()
            let providerCapture = ViewDataProviderRegistry.openCapture(context: captureContext)
            defer { providerCapture.close() }
            let items = activeWindows().compactMap {
                displayItem(forLayer: $0.layer, depth: 0, capture: providerCapture)
            }
            let sharedData = captureContext.sharedData.snapshot()
            return HierarchySnapshotResult(
                appInfo: HierarchyAppInfo(
                    deviceType: "ios",
                    screenScale: Double(UIScreen.main.scale),
                    appState: state,
                    appStateContext: facetSnapshotAppStateContext(legacyState: state)
                ),
                displayItems: items,
                sharedAssociatedData: sharedData,
                windowScreenFrame: keyWindowScreenFrame(),
                sceneActivationState: keyWindowSceneActivationState(),
                treeReadiness: hierarchyTreeReadiness(items: items)
            )
        }
        #else
        return HierarchySnapshotResult(
            appInfo: HierarchyAppInfo(
                deviceType: "ios",
                screenScale: 1,
                appState: nil,
                appStateContext: facetSnapshotAppStateContext(legacyState: nil)
            ),
            displayItems: [],
            sharedAssociatedData: nil
        )
        #endif
    }

    #if canImport(UIKit)
    private func buildHierarchyResult(minimal: Bool = false, designTokens: Bool = false) -> HierarchySnapshotResult {
        let state = facetSnapshotAppState()
        let providerCapture: ViewDataRegistryCapture?
        let captureContext: ViewDataCaptureContext?
        if minimal {
            providerCapture = nil
            captureContext = nil
        } else {
            let ctx = ViewDataCaptureContext(designTokens: designTokens)
            providerCapture = ViewDataProviderRegistry.openCapture(context: ctx)
            captureContext = ctx
        }
        defer { providerCapture?.close() }
        let keyboard = keyboardFrameInScreen()
        let keyboardVisible = keyboard != nil
        let windows = activeWindows()
        // planning/65：持有者溯源在遍历前一次扫完（同一段主线程时间），遍历时按对象身份查表。
        let ivarTraceScope = Facet.ivarTraceScope
        let ivarTraces: IvarTraceIndex? = (!minimal && ivarTraceScope != .off)
            ? IvarTracer.trace(windows: windows, scope: ivarTraceScope) : nil
        var items = windows.compactMap { window -> DisplayItem? in
            // 键盘可见时,跳过键盘/文字效果窗口的空壳节点,改用下面的合成 SoftKeyboard 节点。
            if keyboardVisible && isKeyboardHostWindow(window) { return nil }
            return displayItem(forLayer: window.layer, depth: 0, capture: providerCapture, minimal: minimal, ivarTraces: ivarTraces)
        }
        if let keyboard {
            items.append(DisplayItem.softKeyboard(
                frame: rectPayload(keyboard.frame), oid: -987654321, frameSource: keyboard.source))
        }
        let sharedData = captureContext?.sharedData.snapshot()
        var captureDiagnostics: [String: JSONValue] = [
            "captureMode": .string(minimal ? "minimal" : "full"),
            "ivarTraceScope": .string(ivarTraceScope.rawValue),
        ]
        if let ivarTraces {
            captureDiagnostics["ivarTraceMs"] = .number(ivarTraces.elapsedMs)
            captureDiagnostics["ivarTraceHosts"] = .number(Double(ivarTraces.hostCount))
            captureDiagnostics["ivarTraceReads"] = .number(Double(ivarTraces.ivarReads))
        }
        return HierarchySnapshotResult(
            appInfo: HierarchyAppInfo(
                deviceType: "ios",
                screenScale: Double(UIScreen.main.scale),
                appState: state,
                appStateContext: facetSnapshotAppStateContext(legacyState: state)
            ),
            displayItems: items,
            sharedAssociatedData: sharedData,
            windowScreenFrame: keyWindowScreenFrame(),
            sceneActivationState: keyWindowSceneActivationState(),
            treeReadiness: hierarchyTreeReadiness(items: items),
            captureDiagnostics: captureDiagnostics
        )
    }

    #endif

    private func handleHitTestAndHighlightAtPoint(params: [String: Any]) -> HitTestAndHighlightAtPointResult {
        #if canImport(UIKit)
        return runOnMain {
            guard let pointDict = params["point"] as? [String: Any],
                  let x = pointDict["x"] as? Double,
                  let y = pointDict["y"] as? Double else {
                return HitTestAndHighlightAtPointResult(ok: false, highlighted: false, error: "missing point parameter")
            }
            let highlightDict = params["highlight"] as? [String: Any]
            let color = (highlightDict?["color"] as? String) ?? "#5B8CFF"
            let durationMs = (highlightDict?["durationMs"] as? Int)
                ?? (highlightDict?["durationMs"] as? Double).map { Int($0) }
                ?? 900

            let point = CGPoint(x: x, y: y)
            let windows = activeWindows().sorted { $0.windowLevel.rawValue > $1.windowLevel.rawValue }

            var hitStack: [HitTestAnnotationEntry] = []
            var hitView: UIView?

            for window in windows {
                let localPoint = window.convert(point, from: nil)
                if window.point(inside: localPoint, with: nil), let hit = window.hitTest(localPoint, with: nil) {
                    hitView = hit
                    // Walk up the view hierarchy to build hitStack (innermost first)
                    var current: UIView? = hit
                    while let view = current {
                        hitStack.append(hitTestAnnotationEntry(for: view))
                        if view is UIWindow { break }
                        current = view.superview
                    }
                    break
                }
            }

            guard let target = hitView else {
                return HitTestAndHighlightAtPointResult(ok: true, highlighted: false)
            }

            // Select semantic target: prefer clickable parent over leaf label/image
            let semanticTarget = selectSemanticTargetForAnnotation(hitStack: hitStack, rootView: target)

            // Highlight the semantic target
            highlightAnnotation(view: semanticTarget.view, colorHex: color, durationMs: durationMs)

            return HitTestAndHighlightAtPointResult(
                ok: true,
                target: semanticTarget.entry,
                hitStack: hitStack,
                highlighted: true
            )
        }
        #else
        return HitTestAndHighlightAtPointResult(ok: false, highlighted: false, error: "UIKit unavailable")
        #endif
    }

    private func handleGetViewDetailAsync(params: [String: Any], completion: @escaping (ViewDetailResult) -> Void) {
        #if canImport(UIKit)
        if let source = resolveSource(from: params),
           let collector = CollectorRegistry.shared.collector(forSource: source, oid: selectOid(from: params)),
           let oid = selectOid(from: params) {
            collector.detail(oid: oid) { result in
                if let detail = result {
                    let item = displayItemFromCollectorDetail(detail, oid: oid, source: source)
                    completion(ViewDetailResult(view: item))
                } else {
                    completion(ViewDetailResult(view: nil))
                }
            }
            return
        }
        if resolveSource(from: params) != nil { completion(ViewDetailResult(view: nil)); return }
        #endif
        completion(RequestHandler.handleGetViewDetail(params: params))
    }

    private func handleHitTestAndHighlightAtPointAsync(params: [String: Any], completion: @escaping (HitTestAndHighlightAtPointResult) -> Void) {
        #if canImport(UIKit)
        let nativeResult = handleHitTestAndHighlightAtPoint(params: params)
        guard nativeResult.ok,
              let target = nativeResult.target,
              let pointDict = params["point"] as? [String: Any],
              let x = pointDict["x"] as? Double,
              let y = pointDict["y"] as? Double else {
            completion(nativeResult)
            return
        }

        // 泛化的 collector hitTest 路由(planning/172 §4.8 / 190):不再写死 Flutter——
        // 由命中视图沿 superview 链找认领它的 collector(WKWebView 命中的是内部
        // WKContentView,必须向上找宿主)。归属必须由真实宿主确认；类名相同不代表同一引擎。
        let hitCollector: ViewTreeCollector? = runOnMain { () -> ViewTreeCollector? in
            var view = target.nativeOid.flatMap { findView(oid: $0) }
            while let v = view {
                if let c = CollectorRegistry.shared.collector(for: v) { return c }
                view = v.superview
            }
            return nil
        }
        guard let collector = hitCollector,
              collector.capabilities().contains("hitTest") else {
            completion(nativeResult)
            return
        }
        let source = collector.source

        collector.hitTest(x: x, y: y) { collectorHitResult in
            guard let collectorHit = collectorHitResult,
                  let entries = collectorHit["entries"] as? [[String: Any]],
                  let firstEntry = entries.first else {
                completion(nativeResult)
                return
            }

            func entryClassName(_ entry: [String: Any]) -> String? {
                (entry["className"] as? String)
                    ?? (entry["widgetType"] as? String)
                    ?? (entry["renderType"] as? String)
            }

            let oid = firstEntry["oid"] as? Int ?? 0
            let collectorTarget = HitTestAnnotationEntry(
                runtimeId: nil,
                nativeOid: oid,
                className: entryClassName(firstEntry) ?? "CollectorNode",
                frame: nil,
                text: firstEntry["text"] as? String,
                accessibilityId: nil,
                source: source,
                backendNodeId: String(oid)
            )

            var collectorHitStack: [HitTestAnnotationEntry] = [collectorTarget]
            for entry in entries.dropFirst() {
                let entryOid = entry["oid"] as? Int ?? 0
                collectorHitStack.append(HitTestAnnotationEntry(
                    runtimeId: nil,
                    nativeOid: entryOid,
                        className: entryClassName(entry),
                    frame: nil,
                    text: entry["text"] as? String,
                    accessibilityId: nil,
                    source: source,
                    backendNodeId: String(entryOid)
                ))
            }
            collectorHitStack.append(contentsOf: nativeResult.hitStack ?? [])

            completion(HitTestAndHighlightAtPointResult(
                ok: true,
                target: collectorTarget,
                hitStack: collectorHitStack,
                highlighted: nativeResult.highlighted
            ))
        }
        #else
        completion(HitTestAndHighlightAtPointResult(ok: false, highlighted: false, error: "UIKit unavailable"))
        #endif
    }

    private func handleCollectorViewScreenshots(collector: ViewTreeCollector, oids: [Int], tasks: [String], completion: @escaping ([ViewScreenshotEventPayload]) -> Void) {
        let group = DispatchGroup()
        var events: [ViewScreenshotEventPayload] = []
        let lock = NSLock()
        for oid in oids {
            for task in tasks {
                group.enter()
                let completedScreenshot: (String?) -> Void = { base64 in
                    if let base64 {
                        lock.lock()
                        events.append(ViewScreenshotEventPayload(
                            oid: oid, task: task,
                            base64: base64, width: 0, height: 0, format: "png",
                            index: events.count, totalCount: 0
                        ))
                        lock.unlock()
                    }
                    group.leave()
                }
                if let owner = CollectorRegistry.shared.collector(forSource: collector.source, oid: oid) {
                    owner.screenshot(oid: oid, completion: completedScreenshot)
                } else { completedScreenshot(nil) }
            }
        }
        group.notify(queue: .main) {
            var fixed = events
            for i in fixed.indices { fixed[i] = ViewScreenshotEventPayload(
                oid: fixed[i].oid, task: fixed[i].task,
                base64: fixed[i].base64, width: fixed[i].width, height: fixed[i].height,
                format: fixed[i].format, index: i, totalCount: fixed.count
            )}
            completion(fixed)
        }
    }

}

func jsonString(_ value: Any) -> String {
    guard
        JSONSerialization.isValidJSONObject(value),
        let data = try? JSONSerialization.data(withJSONObject: value, options: [.sortedKeys]),
        let string = String(data: data, encoding: .utf8)
    else {
        return "{}"
    }
    return string
}

func requestParams(from data: Data) -> [String: Any] {
    guard
        let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
        let params = root["params"] as? [String: Any]
    else {
        return [:]
    }
    return params
}

func intParam(_ params: [String: Any], key: String, defaultValue: Int, minValue: Int, maxValue: Int) -> Int {
    let raw: Int?
    if let value = params[key] as? Int {
        raw = value
    } else if let value = params[key] as? Double, value.isFinite {
        raw = Int(value)
    } else if let value = params[key] as? String {
        raw = Int(value)
    } else {
        raw = nil
    }
    return max(minValue, min(maxValue, raw ?? defaultValue))
}

func boolParam(_ params: [String: Any], key: String, defaultValue: Bool) -> Bool {
    if let value = params[key] as? Bool {
        return value
    }
    if let value = params[key] as? String {
        return value == "true" || value == "1"
    }
    if let value = params[key] as? Int {
        return value != 0
    }
    if let value = params[key] as? Double, value.isFinite {
        return value != 0
    }
    return defaultValue
}

func intValue(_ value: Any?, defaultValue: Int, minValue: Int, maxValue: Int) -> Int {
    let raw: Int?
    if let value = value as? Int {
        raw = value
    } else if let value = value as? Double, value.isFinite {
        raw = Int(value)
    } else if let value = value as? String {
        raw = Int(value)
    } else {
        raw = nil
    }
    return max(minValue, min(maxValue, raw ?? defaultValue))
}

func runOnMain<T>(_ body: @escaping () -> T) -> T {
    if Thread.isMainThread {
        return body()
    }
    return DispatchQueue.main.sync(execute: body)
}


/// 视图是否处于「选中态」(planning/233 问题 6)。
///
/// 只认 `UIControl.isSelected` 是不够的:iOS 里用 `UIImageView` + image/tintColor 表达选中
/// 非常常见(外部工程的点赞图标就是),那类视图永远读不到状态,用例只能退回"从计数文案推断"。
///
/// `UIAccessibilityTraitSelected` 是 iOS 表达选中态的**平台标准**,而且
/// **`XCUIElement.isSelected` 读的就是它** —— 认它才能与 iOS 生态既有做法对齐,
/// 也让 App 侧有一个不改视图类就能表达选中态的办法。
/// (另两端本来就读平台通用属性:Android `View.isSelected`、HarmonyOS ArkUI `attrs['selected']`,
///  iOS 是三端里唯一读了窄接口的那个。)
#if canImport(UIKit)
func facetViewIsSelected(_ view: UIView?) -> Bool? {
    guard let view else { return nil }
    if (view as? UIControl)?.isSelected == true { return true }
    if view.accessibilityTraits.contains(.selected) { return true }
    return nil
}
#else
// 非 UIKit 构建(macOS 单测)下 `UIView` 是 `NSObject` 的 typealias,没有这两个属性。
func facetViewIsSelected(_ view: UIView?) -> Bool? { nil }
#endif

/// `focusable` = **能否接收焦点**,按平台的焦点模型取同一个语义(planning/314 §3.5、裁决 2)。
///
/// 此前这里按控件类型分叉:文本控件取 `canBecomeFirstResponder`(键盘焦点)、其余取
/// `canBecomeFocused`(tvOS 焦点引擎)。后者在 iPhone 上对 `UICollectionViewCell` 默认返回
/// true、对 `UIButton` 返回 false —— 2026-09-14 的一份优酷真机快照里 67 个 `focusable=true`
/// **全部**是 `UICollectionViewCell` 子类,18 个 `UIButton` 一个都不在里面。也就是说这个字段
/// 在 iPhone 上量的是「这个节点是不是 cell」,与焦点能力无关;同一份快照里它与 `clickable`
/// 的重合只有 6 个(Android 上是 24/24 全重合),同名字段两端量的不是一回事。
///
/// 它不只是多印一个词:`ref-map` 的折叠判据认 `focusable`,所以那 57 个假 true 还让 57 个
/// 本该折叠的 cell wrapper 留成了独立节点。
///
/// tvOS 上导航焦点就是输入焦点的载体,取焦点引擎的答案才是对的;iOS/iPadOS 取键盘焦点能力。
/// 两者是**同一个语义在不同焦点模型下的取值**,不是两个字段(§3.7)。
///
/// 同一个焦点模型下的「当前是否持有焦点」由 `facetViewFocused` 给出,两者必须同源:
/// `focused` 此前写的是 `isFirstResponder || isFocused`,把两种模型用「或」揉在一起 ——
/// 它们在各自平台上本来就只有一个成立,或起来不会更准,只会让「这个 true 是哪种焦点」不可知。
/// 按 §3.7 的裁决焦点不拆成两个字段(TV 上导航焦点就是输入焦点的载体,拆开会让每个消费端多一个
/// 分支,而分支的两侧在任何单一设备上永远只有一侧有值),所以修法是**取值按平台的焦点模型来**。
#if canImport(UIKit)
func facetViewFocusable(_ view: UIView?) -> Bool? {
    guard let view else { return nil }
    #if os(tvOS)
    return view.canBecomeFocused
    #else
    return view.canBecomeFirstResponder
    #endif
}

func facetViewFocused(_ view: UIView?) -> Bool? {
    guard let view else { return nil }
    #if os(tvOS)
    return view.isFocused
    #else
    return view.isFirstResponder
    #endif
}
#else
func facetViewFocusable(_ view: UIView?) -> Bool? { nil }
func facetViewFocused(_ view: UIView?) -> Bool? { nil }
#endif

enum WindowSceneSelection: Equatable {
    case foregroundActive
    case foregroundInactive
    case all
}

func preferredWindowSceneSelection(hasForegroundActive: Bool, hasForegroundInactive: Bool) -> WindowSceneSelection {
    if hasForegroundActive { return .foregroundActive }
    if hasForegroundInactive { return .foregroundInactive }
    return .all
}

/// 扫描到的候选 frame 是不是"一块真的、正在显示的键盘"。纯几何,放在 UIKit 块外以便单测。
///
/// viewport 是键盘宿主窗口在屏幕坐标系里的范围，不能用 UIScreen.main.bounds：
/// iPad 小窗的整窗容器可能不足物理屏幕高度的 90%，却仍覆盖整个应用。
/// 四条各挡一种假阳性:
/// - `height > 1` — 空壳/零高视图。
/// - `origin.y < viewport.maxY - 1` — 收起态:键盘宿主整体移到屏幕下方。
/// - `maxY > viewport.midY` — 贴着屏幕底部才是键盘;半空中的不是。
/// - `height < viewport.height * 0.9` — **键盘不应占满整个宿主窗口**。铺满整窗的是父容器
///   (`UIInputSetContainerView` 恒定全屏且不随键盘升降),把它当键盘会导致占位盖住整个画面,
///   而且键盘收起后依旧盖着——那个窗口一旦创建就常驻。
func isPlausibleKeyboardFrame(_ frame: CGRect, viewport: CGRect) -> Bool {
    guard !viewport.isEmpty, !viewport.isInfinite, !frame.isInfinite,
          [frame.origin.x, frame.origin.y, frame.width, frame.height,
           viewport.origin.x, viewport.origin.y, viewport.width, viewport.height].allSatisfy(\.isFinite),
          frame.width > 0, frame.intersects(viewport) else { return false }
    guard frame.height > 1 else { return false }
    guard frame.origin.y < viewport.maxY - 1 else { return false }
    guard frame.maxY > viewport.midY else { return false }
    guard frame.height < viewport.height * 0.9 else { return false }
    return true
}

/// 从候选里挑出"键盘那一块"。
///
/// 输入法的内部视图层级是私有实现,类名会随 iOS 版本变,所以类名只当粗筛、不作判据:
/// - `named` 是类名命中的候选,优先采信;
/// - `fallback` 是键盘宿主窗口里的所有视图,类名一个都没命中时(将来 UIKit 换了实现)才用。
///
/// 两组内部都取**最高**的那个:铺满整屏的父容器已经被 `isPlausibleKeyboardFrame` 挡在外面,
/// 剩下最高的就是键盘整体,比它矮的是键盘内部的候选栏/键区。
func selectKeyboardFrame(named: [CGRect], fallback: [CGRect], viewport: CGRect) -> CGRect? {
    let pick = { (candidates: [CGRect]) -> CGRect? in
        candidates
            .filter { isPlausibleKeyboardFrame($0, viewport: viewport) }
            .max { $0.height < $1.height }
    }
    return pick(named) ?? pick(fallback)
}

/// 软键盘 frame 的出处。节点照样是 occluder —— 这里只说明那个矩形是**证出来的**还是
/// **重建出来的**,不参与是否遮挡的判定。
/// 放在 `#if canImport(UIKit)` 外：跨平台的 `MessageTypes.swift` 要用它。
enum KeyboardFrameSource: String {
    /// `UIKeyboardFrameEndUserInfoKey` —— 系统自己给的答案。
    case notification = "uikit-keyboard-notification"
    /// 遍历键盘宿主窗口按几何判据挑出来的。是重建,不是事实。
    case windowScan = "uikit-window-scan"
}

#if canImport(UIKit)
weak var lastTextInputResponder: UIResponder?
struct InputDispatchOutcome {
    let success: Bool
    let backend: String?
}
var streamingTouchWindows: [String: UIWindow] = [:]
var selectHighlightOverlays: [Int: UIView] = [:]
var objectOidMap: [ObjectIdentifier: Int] = [:]
var nextObjectOid = 1
// 内建缺省在 TouchVisualizerPolicy.swift 单点定义（默认 off = 设备端不画）。
var touchVisualizerConfig: [String: Any] = defaultTouchVisualizerConfig()

/// 键盘/文字效果宿主窗口(UIRemoteKeyboardWindow / UITextEffectsWindow)。其内容由输入法
/// 进程远程渲染,应用内只有空代理;键盘可见时用合成 SoftKeyboard 节点替代它,避免空壳。
func isKeyboardHostWindow(_ window: UIWindow) -> Bool {
    let name = NSStringFromClass(type(of: window))
    return name.contains("RemoteKeyboard") || name.contains("TextEffects")
}

/// 键盘容器视图的类名线索。**只是粗筛,不是判据**——输入法的内部视图层级是私有实现,
/// 类名随 iOS 版本变;真正决定取哪一块的是 `isPlausibleKeyboardFrame` 的几何判据。
///
/// 已知层级(iOS 13–18 观察到的形态):
/// `UIRemoteKeyboardWindow → UIInputSetContainerView → UIInputSetHostView`,
/// 其中只有 HostView 随键盘升降,ContainerView 恒定铺满整屏——所以名字命中不等于就是键盘,
/// 必须再过一遍几何判据。
private let keyboardContainerClassNames = [
    "UIInputSetHostView",
    "UIInputSetContainerView",
    "KeyboardItemContainer",
    "RemoteKeyboardPlaceholder",
]

/// 键盘通知里的权威 frame。**只做增强,不替换扫描**:通知受观察者注册时序影响
/// (SDK 起来之前就弹出的键盘不会补发),所以扫描仍是保底路径。
enum KeyboardFrameNotification {
    private static let lock = NSLock()
    private static var observed: CGRect?
    private static var installed = false

    static func install() {
        lock.lock()
        if installed { lock.unlock(); return }
        installed = true
        lock.unlock()
        let center = NotificationCenter.default
        for name in [UIResponder.keyboardWillChangeFrameNotification, UIResponder.keyboardDidChangeFrameNotification] {
            _ = center.addObserver(forName: name, object: nil, queue: nil) { note in
                let frame = (note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? NSValue)?.cgRectValue
                lock.lock(); observed = frame.flatMap { $0.isNull || $0.isInfinite ? nil : $0 }; lock.unlock()
            }
        }
        // 收起后那个 frame 就不再描述屏幕上的任何东西,留着只会变成陈旧答案。
        for name in [UIResponder.keyboardWillHideNotification, UIResponder.keyboardDidHideNotification] {
            _ = center.addObserver(forName: name, object: nil, queue: nil) { _ in
                lock.lock(); observed = nil; lock.unlock()
            }
        }
    }

    static func frame() -> CGRect? {
        lock.lock(); defer { lock.unlock() }
        return observed
    }

    /// 测试用:直接摆一个观察值,不经过 NotificationCenter。
    static func setObservedForTesting(_ frame: CGRect?) {
        lock.lock(); observed = frame; lock.unlock()
    }
}

/// 软键盘在屏幕坐标系的可见 frame;不可见返回 nil。
/// 同步扫描键盘宿主窗口 —— 比键盘通知可靠(不受观察者注册时序影响)。
///
/// 扫描时同时攒两组候选:类名命中的、以及窗口里的所有视图。前者优先,后者是类名全不命中
/// 时的兜底(将来 UIKit 换了实现也不至于整个失灵)。两组都交给 `selectKeyboardFrame`
/// 按几何判据挑。
func keyboardFrameInScreen() -> (frame: CGRect, source: KeyboardFrameSource)? {
    for window in activeWindows() where isKeyboardHostWindow(window) {
        if let found = keyboardFrame(in: window) { return found }
    }
    return nil
}

/// 与普通视图树一样显式转到 screen 空间；候选与宿主范围必须在同一坐标系。
/// 单独保留窗口入口，便于在 UIKit 中验证小窗和隐藏的键盘子树。
func keyboardFrame(in window: UIWindow) -> (frame: CGRect, source: KeyboardFrameSource)? {
    guard !window.isHidden, window.alpha > 0,
          let viewport = UIKitOcclusionCollector.frameInScreen(window.layer) else { return nil }
    // 走到这里说明已经独立确认了「键盘宿主窗口可见」,此时那份缓存才有意义——它只是
    // 替我们回答「这块到底多大」,而不是回答「有没有键盘」。仍然过一遍同样的几何判据:
    // 通知可能来自别的 scene,或者停在一个跟当前宿主对不上的坐标系里。
    if let observed = KeyboardFrameNotification.frame(), isPlausibleKeyboardFrame(observed, viewport: viewport) {
        return (observed, .notification)
    }
    var namedViews: [UIView] = []
    var allViews: [UIView] = []
    func collect(_ view: UIView) {
        guard !view.isHidden, view.alpha > 0 else { return }
        allViews.append(view)
        let cls = NSStringFromClass(type(of: view))
        if keyboardContainerClassNames.contains(where: { cls.contains($0) }) {
            namedViews.append(view)
        }
        for child in view.subviews { collect(child) }
    }
    collect(window)
    let named = namedViews.compactMap { UIKitOcclusionCollector.frameInScreen($0.layer) }
    if let frame = selectKeyboardFrame(named: named, fallback: [], viewport: viewport) {
        return (frame, .windowScan)
    }
    // 常见路径不用为整棵子树换算坐标；类名无有效命中时才检查其他可见视图。
    let all = allViews.compactMap { UIKitOcclusionCollector.frameInScreen($0.layer) }
    return selectKeyboardFrame(named: [], fallback: all, viewport: viewport).map { ($0, .windowScan) }
}

func activeWindows() -> [UIWindow] {
    var collected: [UIWindow] = []
    let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
    // 同样走有效状态：只看 activationState 会把侧栏里的 scene 当成焦点，
    // 于是取窗口、取树、报状态三件事一起错到同一个 scene 上。
    let selection = preferredWindowSceneSelection(
        hasForegroundActive: scenes.contains { facetEffectiveActivationState($0) == .foregroundActive },
        hasForegroundInactive: scenes.contains { facetEffectiveActivationState($0) == .foregroundInactive }
    )
    let selectedScenes = scenes.filter { scene in
        switch selection {
        case .foregroundActive:
            return facetEffectiveActivationState(scene) == .foregroundActive
        case .foregroundInactive:
            return facetEffectiveActivationState(scene) == .foregroundInactive
        case .all:
            return true
        }
    }
    collected.append(contentsOf: selectedScenes.flatMap { $0.windows })

    // Keep legacy/effect windows that are not attached to a scene, but do not
    // reintroduce windows from background scenes after foreground selection.
    let selectedSceneIds = Set(selectedScenes.map(ObjectIdentifier.init))
    collected.append(contentsOf: UIApplication.shared.windows.filter { window in
        guard let scene = window.windowScene else { return true }
        return selectedSceneIds.contains(ObjectIdentifier(scene))
    })

    var seen = Set<ObjectIdentifier>()
    let unique = collected.filter { window in
        let id = ObjectIdentifier(window)
        if seen.contains(id) { return false }
        seen.insert(id)
        return true
    }
    return unique
        .enumerated()
        .sorted { lhs, rhs in
            let leftLevel = lhs.element.windowLevel.rawValue
            let rightLevel = rhs.element.windowLevel.rawValue
            if leftLevel == rightLevel { return lhs.offset < rhs.offset }
            return leftLevel < rightLevel
        }
        .map { $0.element }
}

/// App SDK screenshot 的逻辑画布。SDK 只能画自己的 UIWindow，因此返回 key window 的
/// app-local bounds；没有可用 window 时才退回 screen bounds，避免伪造“整屏截图”。
func appScreenshotBounds(windows: [UIWindow], fallback: CGRect) -> CGRect {
    guard let window = windows.first(where: { $0.isKeyWindow }) ?? windows.first,
          window.bounds.width > 0,
          window.bounds.height > 0 else {
        return fallback
    }
    return CGRect(origin: .zero, size: window.bounds.size)
}

/// Key window 在物理屏坐标系里的 frame（含窗口偏移）。窄窗（Stage Manager / Split View /
/// Slide Over）时反映窗口在整屏中的位置，供服务端把 window-local 视图树平移到设备截图坐标系；
/// 全屏时约等于屏幕。取不到 key window 时返回 nil。
func keyWindowScreenFrame() -> RectPayload? {
    let windows = activeWindows()
    guard let window = windows.first(where: { $0.isKeyWindow }) ?? windows.first else { return nil }
    let fixedSpace = window.screen.fixedCoordinateSpace
    let fixedFrame = window.convert(window.bounds, to: fixedSpace)
    let orientation: String
    if let exact = InterfaceOrientation.name(for: window) {
        orientation = exact
    } else if let rawValue = window.windowScene?.interfaceOrientation.rawValue,
              let fallback = InterfaceOrientation.name(rawValue: rawValue) {
        orientation = fallback
    } else {
        orientation = "portrait"
    }
    return rectPayload(InterfaceOrientation.screenRect(
        fromFixed: fixedFrame,
        fixedBounds: fixedSpace.bounds,
        orientation: orientation
    ))
}

/// Key window 所属 scene 的激活状态。
///
/// 为什么不用 `UIApplication.applicationState`：iPad 台前调度 / Split View 把 app 收进侧台后
/// 它依然是 `.active`/`.inactive`，两者都上报成 "foreground"。
///
/// ⚠ 但 `UIScene.activationState` **也分不出焦点与侧台**，别把它当那个区分用。
/// 2026-09-18 iPad Air 5 / iPadOS 26.6.1 真机实测（截图对照）：按 Home 之后屏幕是主屏、
/// app 只剩右边缘一条侧台窄条，这里仍然返回 `foregroundActive`。这条注释原先断言
/// 「侧台 app 报 foregroundInactive」，是未经真机验证的假设，服务端曾据此短路整条前台复核。
/// 能用的只有反向：`background` / `unattached` 确实说明这棵树不是当前屏幕内容。
///
/// 侧台的**几何**更是进程内拿不到：`UIWindowSceneGeometry.systemFrame` 与
/// `UIWindowScene.isFullScreen` 在 iOS 上都是 `API_UNAVAILABLE(ios)`（只有 macCatalyst），
/// 所以 `keyWindowScreenFrame()` 只能给「假如在主舞台会落在哪」。真实摆放要靠设备面。
func keyWindowSceneActivationState() -> String? {
    let windows = activeWindows()
    guard let window = windows.first(where: { $0.isKeyWindow }) ?? windows.first,
          let scene = window.windowScene else { return nil }
    switch facetEffectiveActivationState(scene) {
    case .foregroundActive: return "foregroundActive"
    case .foregroundInactive: return "foregroundInactive"
    case .background: return "background"
    case .unattached: return "unattached"
    @unknown default: return nil
    }
}

/// 视图树的**内容就绪度**（planning/245 §4.2）。纯读判定，不影响 `displayItems` 组装。
///
/// 服务端看到的"SDK 刚连上、窗口层级还没建起来"与"这一页真的没有可见元素"是同一个形状
/// ——一个 window、底下什么都没有、返回成功。245 §7.2 实测到的 `sdk(refs=0)` 就是它，
/// 当时只能拿 `refCount > 100` 当就绪判据（纯猜）。分得开这两者的事实只在 app 进程内：
///
/// - **warming**：窗口层级还没建起来。三条都是明确的生命周期事实，不是阈值——
///   一个 active window 都没有 / scene 还是 `unattached` / key window 还没
///   `makeKeyAndVisible`（`isHidden`）/ 根 VC 的 view 还没加载（`viewIfLoaded == nil`）。
/// - **empty**：层级建好了、根 VC 的 view 也加载了，树里却除窗口本身外一个子节点都没有。
///   这是页面事实，重试无用。
/// - **ready**：其余。
///
/// `foregroundInactive` 不算 warming：iPad 台前调度下它是「可见但非焦点」，树本身是就绪的
/// （该场景的处置在服务端，见 245 §7.4）。
func hierarchyTreeReadiness(items: [DisplayItem]) -> String {
    let windows = activeWindows()
    guard let window = windows.first(where: { $0.isKeyWindow }) ?? windows.first else { return "warming" }
    if let scene = window.windowScene, scene.activationState == .unattached {
        return "warming"
    }
    if window.isHidden { return "warming" }
    if let root = window.rootViewController, root.viewIfLoaded == nil { return "warming" }
    if items.isEmpty { return "warming" }
    return items.contains { !$0.subitems.isEmpty } ? "ready" : "empty"
}

#endif

func selectOid(from params: [String: Any]) -> Int? {
    if let oid = params["oid"] as? Int {
        return oid
    }
    if let oid = params["oid"] as? Double, oid.isFinite {
        return Int(oid)
    }
    if let oid = params["oid"] as? String, let parsed = Int(oid) {
        return parsed
    }
    if let runtimeId = params["runtimeId"] as? String {
        return oidFromRuntimeId(runtimeId)
    }
    if let nodeId = params["nodeId"] as? String {
        return Int(nodeId) ?? oidFromRuntimeId(nodeId)
    }
    return nil
}

func oidFromRuntimeId(_ runtimeId: String) -> Int? {
    let pattern = #"^@(?:ios|android)(?:-[a-z]+)?-(\d+)$"#
    guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
    let range = NSRange(runtimeId.startIndex..<runtimeId.endIndex, in: runtimeId)
    guard
        let match = regex.firstMatch(in: runtimeId, range: range),
        match.numberOfRanges > 1,
        let idRange = Range(match.range(at: 1), in: runtimeId)
    else {
        return nil
    }
    return Int(runtimeId[idRange])
}

func sourceFromRuntimeId(_ runtimeId: String) -> String? {
    let pattern = #"^@(?:ios|android)-([a-z]+)-\d+$"#
    guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
    let range = NSRange(runtimeId.startIndex..<runtimeId.endIndex, in: runtimeId)
    guard
        let match = regex.firstMatch(in: runtimeId, range: range),
        match.numberOfRanges > 1,
        let srcRange = Range(match.range(at: 1), in: runtimeId)
    else {
        return nil
    }
    return String(runtimeId[srcRange])
}

func resolveSource(from params: [String: Any]) -> String? {
    if let source = params["source"] as? String { return source }
    if let runtimeId = params["runtimeId"] as? String {
        return sourceFromRuntimeId(runtimeId)
    }
    return nil
}

func selectDurationMs(from params: [String: Any]) -> Int {
    let raw = (params["durationMs"] as? Int)
        ?? (params["durationMs"] as? Double).map { Int($0) }
        ?? (params["durationMs"] as? String).flatMap { Int($0) }
        ?? 1200
    return min(5000, max(50, raw))
}

func screenshotOids(from params: [String: Any]) -> [Int] {
    if let oids = params["oids"] as? [Int] {
        return oids
    }
    if let oids = params["oids"] as? [Double] {
        return oids.map { Int($0) }
    }
    if let oids = params["oids"] as? [String] {
        return oids.compactMap { Int($0) ?? oidFromRuntimeId($0) }
    }
    if let oid = selectOid(from: params) {
        return [oid]
    }
    return []
}

func screenshotTasks(from params: [String: Any]) -> [String] {
    let raw = params["tasks"] as? [String] ?? []
    let filtered = raw.filter { $0 == "solo" || $0 == "group" }
    return filtered.isEmpty ? ["group"] : filtered
}

#if canImport(UIKit)
func renderViewScreenshot(view: UIView, task: String) -> (base64: String, width: Double, height: Double)? {
    guard view.bounds.width > 0, view.bounds.height > 0 else { return nil }
    let hiddenChildren: [UIView]
    if task == "solo" {
        hiddenChildren = view.subviews.filter { !$0.isHidden }
        hiddenChildren.forEach { $0.isHidden = true }
    } else {
        hiddenChildren = []
    }
    defer {
        hiddenChildren.forEach { $0.isHidden = false }
    }

    let renderer = UIGraphicsImageRenderer(bounds: view.bounds)
    let image = renderer.image { _ in
        #if canImport(AVFoundation) && canImport(ObjectiveC)
        let drew: Bool
        if let window = view.window {
            drew = VideoLayerFramePatcher.withPatchedVideoLayers(in: window) { afterScreenUpdates in
                view.drawHierarchy(in: view.bounds, afterScreenUpdates: afterScreenUpdates)
            }
        } else {
            drew = view.drawHierarchy(in: view.bounds, afterScreenUpdates: false)
        }
        if !drew {
            if let context = UIGraphicsGetCurrentContext() {
                view.layer.render(in: context)
            }
        }
        #else
        if !view.drawHierarchy(in: view.bounds, afterScreenUpdates: false) {
            if let context = UIGraphicsGetCurrentContext() {
                view.layer.render(in: context)
            }
        }
        #endif
    }
    guard let data = image.pngData() else { return nil }
    return (
        base64: data.base64EncodedString(),
        width: Double(image.size.width * image.scale),
        height: Double(image.size.height * image.scale)
    )
}

func findView(oid: Int) -> UIView? {
    for window in activeWindows().sorted(by: { $0.windowLevel.rawValue > $1.windowLevel.rawValue }) {
        if let found = findView(oid: oid, in: window) {
            return found
        }
    }
    return nil
}

func findView(oid: Int, in view: UIView) -> UIView? {
    if objectOid(view) == oid {
        return view
    }
    for child in view.subviews {
        if let found = findView(oid: oid, in: child) {
            return found
        }
    }
    return nil
}

/// Resolve a layer-backed snapshot node. UIView-backed layer nodes use their
/// host view as identity, while pure layers (including CATextLayer) use the
/// CALayer object itself.
func findLayer(oid: Int) -> CALayer? {
    for window in activeWindows().sorted(by: { $0.windowLevel.rawValue > $1.windowLevel.rawValue }) {
        if let found = findLayer(oid: oid, in: window.layer) {
            return found
        }
    }
    return nil
}

func findLayer(oid: Int, in layer: CALayer) -> CALayer? {
    let identityObject: AnyObject = (layer.delegate as? UIView) ?? layer
    if objectOid(identityObject) == oid {
        return layer
    }
    for child in layer.sublayers ?? [] {
        if let found = findLayer(oid: oid, in: child) {
            return found
        }
    }
    return nil
}

func detailDisplayItem(oid: Int) -> DisplayItem? {
    if let view = findView(oid: oid) {
        return displayItem(for: view)
    }
    guard let layer = findLayer(oid: oid) else { return nil }
    return displayItem(forLayer: layer, depth: 0)
}

func highlight(view: UIView, durationMs: Int) {
    let oid = objectOid(view)
    clearSelectHighlights(oid: oid)

    guard let window = view.window ?? (view as? UIWindow) ?? activeWindows().last else {
        return
    }
    let frame = view.convert(view.bounds, to: window)
    guard frame.width > 0, frame.height > 0 else {
        return
    }

    let overlay = UIView(frame: frame.insetBy(dx: -2, dy: -2))
    overlay.isUserInteractionEnabled = false
    overlay.tag = ViewTreeChangeEmitter.sdkOverlayTag
    overlay.backgroundColor = UIColor.systemYellow.withAlphaComponent(0.16)
    overlay.layer.borderWidth = 2
    overlay.layer.borderColor = UIColor.systemRed.cgColor
    overlay.layer.cornerRadius = 4
    overlay.layer.masksToBounds = false
    window.addSubview(overlay)
    selectHighlightOverlays[oid] = overlay

    DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(durationMs)) {
        if selectHighlightOverlays[oid] === overlay {
            overlay.removeFromSuperview()
            selectHighlightOverlays.removeValue(forKey: oid)
        }
    }
}

func clearSelectHighlights(oid: Int? = nil) {
    if let oid {
        selectHighlightOverlays.removeValue(forKey: oid)?.removeFromSuperview()
        return
    }
    for overlay in selectHighlightOverlays.values {
        overlay.removeFromSuperview()
    }
    selectHighlightOverlays.removeAll()
}

/// 一笔拖动的可视化：起点圆 + 轨迹折线 + 跟手头点。
///
/// 形状照 [planning/32](../../../../planning/32-touch-visualizer.md) 的显示语义，
/// 目标取自 [32a](../../../../planning/32a-android-touch-visualizer.md)：
/// **「让用户看清滑动的方向和距离，而不是跟踪手指轨迹」**。
///
/// 这条目标同时否掉了两种做法：每个 `touchMoved` 画一个水波（糊成一片，且只有
/// 在动的时候才读得出来），以及只画一个跟手的点（任一静止帧里什么都不说明——
/// 看不出从哪滑到哪、多远）。轨迹才两样都给：一条线里同时有方向和距离，而且
/// 它在截图、LiveView 帧、录屏 mp4 里都成立。
final class StreamingTouchTrail {
    let originDot: UIView
    let headDot: UIView
    let trail: CAShapeLayer
    var points: [CGPoint]
    var expiry: DispatchWorkItem?

    init(originDot: UIView, headDot: UIView, trail: CAShapeLayer, start: CGPoint) {
        self.originDot = originDot
        self.headDot = headDot
        self.trail = trail
        self.points = [start]
    }

    func removeAll() {
        expiry?.cancel()
        originDot.layer.removeAllAnimations()
        headDot.layer.removeAllAnimations()
        trail.removeAllAnimations()
        originDot.removeFromSuperview()
        headDot.removeFromSuperview()
        trail.removeFromSuperlayer()
    }
}

/// 单击判据：整笔位移不超过这个点数就当点击，画成与 agent tap 一致的水波。
///
/// 44pt 是手指触达尺寸，取它的一半作阈值 —— 比这更小的位移，人眼读到的就是「点了一下」，
/// 画成轨迹反而让同一个动作在设备端和 agent 操作长得不一样（planning/todo 2026-08-15）。
let touchTapSlop: CGFloat = 22

/// 已 began 但还没超过 `touchTapSlop` 的手势：起点先记着，不画。
/// 一旦超阈值就补画起点并转成轨迹；始终没超就在 ended 时画一个水波。
var pendingTouchTaps: [String: (start: CGPoint, source: String)] = [:]

/// 进行中的拖动（按 touchId）。
///
/// **每笔都带自愈超时**：`touchEnded` 不保证会到（连接掉线、页面刷新、app 切后台
/// 都会让这一笔断在半路），而一条不会消失的轨迹会一直印在真机屏幕、LiveView 帧
/// 和录屏 mp4 上。既有的 `streamingTouchWindows` 也有同样的悬挂问题，但那个不可见，
/// 所以一直没被发现。
var streamingTouchTrails: [String: StreamingTouchTrail] = [:]
var fadingTouchTrails: [StreamingTouchTrail] = []

/// 没有后续事件时的存活上限。取 3s：rAF 推流的间隔是毫秒级，正常拖动永远够不着。
private let streamingTouchCursorTimeout: TimeInterval = 3.0

/// 抬手后的停留与淡出。
///
/// 32a 定的是「停留 500ms → 淡出 350ms」共 850ms，但那是给**快滑**（flick）设计的
/// ——快滑本身只有一瞬，全靠抬手后的停留才读得到。真机上跑连续拖动时 850ms 明显拖沓
/// （用户实测反馈），因为拖动过程中轨迹已经看了一路，抬手只需要一个收尾。
/// 缩到 250 + 250 = 500ms。做 flick/drag 分模式时（32a §）快滑那条再单独放长。
private let touchTrailHoldSeconds: TimeInterval = 0.25
private let touchTrailFadeSeconds: TimeInterval = 0.25

/// 轨迹采样的最小位移。rAF 推流下相邻两点常常只差零点几个 pt，全存进 path 只是
/// 让它变长，读起来没有任何差别。
private let touchTrailMinStepPt: CGFloat = 2.0

/// 同时存活的一次性水波上限。防「快速连点 / 上游异常重放」把屏幕铺满，
/// 也顺带压住主线程上的 view 增删（那条路正是 planning/201 在收敛的）。
private let touchRippleLimit = 6
var activeTouchRipples: [UIView] = []

func showTouchVisualizer(kind: String, command: [String: Any], source: String = "agent") {
    guard touchVisualizerCanDraw(source: source) else { return }

    // 连续触点单独走一条：拖动是一笔手势，不是一串独立的点击。
    switch kind {
    case "touchBegan":
        // 先不画：这一下可能是点击也可能是拖动的开头，等位移过了 slop 才知道。
        // 判据落在这里而不是调用方，是为了让三端（含 device 源的人手触摸）走同一套。
        if let touchId = command["touchId"] as? String,
           let point = touchVisualizerPoint(kind: "touchBegan", command: command) {
            pendingTouchTaps[touchId] = (start: point, source: source)
            // 与轨迹同样的自愈：ended 不保证会到（掉线 / 刷新 / 切后台）。pending 不可见，
            // 悬挂的代价是下一笔同 touchId 的手势会拿到过期起点，把拖动误判成点击。
            DispatchQueue.main.asyncAfter(deadline: .now() + streamingTouchCursorTimeout) {
                pendingTouchTaps.removeValue(forKey: touchId)
            }
        }
        return
    case "touchMoved":
        updateStreamingTouchTrail(command: command, source: source)
        return
    case "touchEnded":
        endStreamingTouchTrail(command: command, source: source)
        return
    case "swipe":
        // 离散 swipe 也是一笔手势：一次性把 起点→终点 的轨迹画出来，
        // 而不是只在起点点一下（原行为只画起点，看不出滑去了哪）。
        showDiscreteSwipeTrail(command: command, source: source)
        return
    default:
        break
    }

    guard let point = touchVisualizerPoint(kind: kind, command: command) else { return }
    showTouchTapMarker(at: point, source: source)
}

/// 设备端点击标记 —— **一个头点**，不是水波。
///
/// agent 的 tap/doubleTap/longPress 与人手的单击（began→ended 位移不过 slop）都走这里，
/// 所以设备端所有触点都是同一个视觉语言：点击 = 头点，拖动 = 轨迹 + 同款头点。
/// 水波只在 Web 画（浏览器里那份是即时跟手的，扩散动画在那儿才读得出「点了一下」）。
func showTouchTapMarker(at point: CGPoint, source: String) {
    guard let window = touchVisualizerWindow(for: point) else { return }

    let ripple = makeTouchMarker(at: point, style: .head, source: source)
    window.addSubview(ripple)

    // 超出上限就把最旧的立刻撤掉，保证屏幕上最多 touchRippleLimit 个。
    activeTouchRipples.append(ripple)
    while activeTouchRipples.count > touchRippleLimit {
        activeTouchRipples.removeFirst().removeFromSuperview()
    }

    // 只淡出，不放大 —— 1.8× 扩散是水波的签名，留给 Web 那份。
    UIView.animate(withDuration: 0.9, delay: 0.12, options: [.curveEaseOut], animations: {
        ripple.alpha = 0
    }, completion: { _ in
        ripple.removeFromSuperview()
        if let index = activeTouchRipples.firstIndex(where: { $0 === ripple }) {
            activeTouchRipples.remove(at: index)
        }
    })
}

/// 拖动进行中：轨迹延长、头点跟手。轨迹**不淡出**——它要一直留着，
/// 抬手后才按 32a 的时间线（停留 500ms → 淡出 350ms）收尾。
func updateStreamingTouchTrail(command: [String: Any], source: String = "agent") {
    guard let touchId = command["touchId"] as? String else { return }
    guard let point = touchVisualizerPoint(kind: "touchMoved", command: command) else { return }

    // 还在「可能是点击」阶段：位移没过 slop 就先不画。
    // 人手的单击（began→ended 几乎无位移）因此不会留下轨迹，改由 ended 画水波 ——
    // 与 agent tap 完全一致。真正的拖动一超阈值就转成轨迹，起点补在 began 那个点上，
    // 所以方向信息不丢。
    if let pending = pendingTouchTaps[touchId] {
        if hypot(point.x - pending.start.x, point.y - pending.start.y) <= touchTapSlop {
            return
        }
        pendingTouchTaps.removeValue(forKey: touchId)
        startStreamingTouchTrail(touchId: touchId, start: pending.start, source: pending.source)
        // 起点画完后继续按下面的常规路径把当前点接上。
    }

    if let existing = streamingTouchTrails[touchId], existing.headDot.superview != nil {
        // 直接改 center，不走动画：rAF 节奏下逐帧补间只会让头点滞后于真实触点。
        existing.headDot.center = point
        appendTrailPoint(existing, point: point)
        existing.expiry = scheduleStreamingTouchExpiry(touchId: touchId, previous: existing.expiry)
        return
    }

    startStreamingTouchTrail(touchId: touchId, start: point, source: source)
}

/// 起一条新轨迹（起点 + 头点 + 线）。抽出来是因为有两个入口：常规的首个 move，
/// 以及「pending 点击超过 slop 后转成拖动」那条 —— 后者要把起点补在 began 的位置。
func startStreamingTouchTrail(touchId: String, start: CGPoint, source: String) {
    guard let window = touchVisualizerWindow(for: start) else { return }
    let trail = makeTrailLayer(source: source)
    let originDot = makeTouchMarker(at: start, style: .origin, source: source)
    let headDot = makeTouchMarker(at: start, style: .head, source: source)
    // 线在最下，起点次之，头点最上——重叠时头点始终可见。
    window.layer.addSublayer(trail)
    window.addSubview(originDot)
    window.addSubview(headDot)

    let record = StreamingTouchTrail(originDot: originDot, headDot: headDot, trail: trail, start: start)
    record.expiry = scheduleStreamingTouchExpiry(touchId: touchId, previous: nil)
    streamingTouchTrails[touchId] = record
    redrawTrail(record)
}

func endStreamingTouchTrail(command: [String: Any], source: String = "agent") {
    guard let touchId = command["touchId"] as? String else { return }
    // 全程没超过 slop = 这是一次点击，画水波而不是轨迹。
    if let pending = pendingTouchTaps.removeValue(forKey: touchId) {
        let point = touchVisualizerPoint(kind: "touchEnded", command: command) ?? pending.start
        showTouchTapMarker(at: point, source: pending.source)
        return
    }
    guard let record = streamingTouchTrails.removeValue(forKey: touchId) else { return }
    record.expiry?.cancel()
    if let point = touchVisualizerPoint(kind: "touchEnded", command: command) {
        record.headDot.center = point
        appendTrailPoint(record, point: point, force: true)
    }
    fadeOutTouchTrail(record)
}

/// 离散 swipe：起点 → 终点一次性画完，同样按 32a 的时间线收尾。
func showDiscreteSwipeTrail(command: [String: Any], source: String = "agent") {
    guard
        let fromX = command["fromX"] as? Double, let fromY = command["fromY"] as? Double,
        let toX = command["toX"] as? Double, let toY = command["toY"] as? Double
    else {
        return
    }
    let start = CGPoint(x: fromX, y: fromY)
    let end = CGPoint(x: toX, y: toY)
    guard let window = touchVisualizerWindow(for: start) else { return }

    let trail = makeTrailLayer(source: source)
    let originDot = makeTouchMarker(at: start, style: .origin, source: source)
    let headDot = makeTouchMarker(at: end, style: .head, source: source)
    window.layer.addSublayer(trail)
    window.addSubview(originDot)
    window.addSubview(headDot)

    let record = StreamingTouchTrail(originDot: originDot, headDot: headDot, trail: trail, start: start)
    record.points.append(end)
    redrawTrail(record)
    fadeOutTouchTrail(record)
}

/// 关闭设备端绘制、会话结束或 App 进后台时清干净，别让旧圆点继续留在真机上。
func clearTouchVisualizerOverlays() {
    clearStreamingTouchTrails()

    let fading = fadingTouchTrails
    fadingTouchTrails.removeAll()
    for record in fading {
        record.removeAll()
    }

    let ripples = activeTouchRipples
    activeTouchRipples.removeAll()
    for ripple in ripples {
        ripple.layer.removeAllAnimations()
        ripple.removeFromSuperview()
    }
}

/// 拖动被中断（会话结束 / 输入通道断开）时清干净，别留下一条不动的轨迹。
func clearStreamingTouchTrails() {
    // pending 里只有起点、没有 view，清掉即可 —— 但必须清：否则配置关掉/切后台之后，
    // 那笔手势的 ended 还会补画一个水波出来。
    pendingTouchTaps.removeAll()
    let trails = Array(streamingTouchTrails.values)
    streamingTouchTrails.removeAll()
    for record in trails {
        record.removeAll()
    }
}

private func appendTrailPoint(_ record: StreamingTouchTrail, point: CGPoint, force: Bool = false) {
    if let last = record.points.last, !force {
        let dx = point.x - last.x
        let dy = point.y - last.y
        guard (dx * dx + dy * dy) >= touchTrailMinStepPt * touchTrailMinStepPt else { return }
    }
    record.points.append(point)
    redrawTrail(record)
}

private func redrawTrail(_ record: StreamingTouchTrail) {
    guard record.points.count >= 2 else { return }
    let path = CGMutablePath()
    path.move(to: record.points[0])
    for point in record.points.dropFirst() {
        path.addLine(to: point)
    }
    // 轨迹是每帧重画的，关掉隐式动画，否则 CAShapeLayer 的 path 会补间成拖影。
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    record.trail.path = path
    CATransaction.commit()
}

private func fadeOutTouchTrail(_ record: StreamingTouchTrail) {
    if !fadingTouchTrails.contains(where: { $0 === record }) {
        fadingTouchTrails.append(record)
    }
    // 停留 → 淡出 → 清理，照 32a 的三段时间线：先让人读一眼方向和距离，再消失。
    UIView.animate(withDuration: touchTrailFadeSeconds, delay: touchTrailHoldSeconds, options: [.curveEaseOut], animations: {
        record.originDot.alpha = 0
        record.headDot.alpha = 0
        record.trail.opacity = 0
    }, completion: { _ in
        record.removeAll()
        if let index = fadingTouchTrails.firstIndex(where: { $0 === record }) {
            fadingTouchTrails.remove(at: index)
        }
    })
}

private func makeTrailLayer(source: String) -> CAShapeLayer {
    let opacity = touchVisualizerOpacity()
    let layer = CAShapeLayer()
    layer.strokeColor = touchVisualizerColor(source: source).withAlphaComponent(opacity).cgColor
    layer.fillColor = UIColor.clear.cgColor
    layer.lineWidth = 5
    layer.lineCap = .round
    layer.lineJoin = .round
    return layer
}

private func scheduleStreamingTouchExpiry(touchId: String, previous: DispatchWorkItem?) -> DispatchWorkItem {
    previous?.cancel()
    let work = DispatchWorkItem {
        guard let record = streamingTouchTrails.removeValue(forKey: touchId) else { return }
        fadeOutTouchTrail(record)
    }
    DispatchQueue.main.asyncAfter(deadline: .now() + streamingTouchCursorTimeout, execute: work)
    return work
}

private func touchVisualizerWindow(for point: CGPoint) -> UIWindow? {
    let windows = activeWindows().sorted { $0.windowLevel.rawValue > $1.windowLevel.rawValue }
    return windows.first(where: { window in
        let local = window.convert(point, from: nil)
        return window.point(inside: local, with: nil)
    }) ?? windows.first
}

enum TouchMarkerStyle {
    /// 一次性水波（tap / doubleTap / longPress）：44pt = 手指触达尺寸，
    /// 它会扩散到 1.8× 后消失，这个量级合适。
    case ripple
    /// 轨迹头点：实心但**明显小于水波**。它是常驻元素（整笔拖动期间一直在），
    /// 用触达尺寸会盖住底下内容、也把注意力从轨迹本身抢走。
    case head
    /// 轨迹起点：空心小圈。做小做空是为了让「从哪儿开始」一眼可辨，
    /// 又不跟头点抢注意力——两者同样醒目的话，静止帧里读不出方向。
    case origin

    var diameter: CGFloat {
        switch self {
        case .ripple: return 44
        case .head: return 26
        case .origin: return 20
        }
    }

    var filled: Bool { self != .origin }
    var borderWidth: CGFloat { self == .origin ? 3 : 2 }
}

private func makeTouchMarker(at point: CGPoint, style: TouchMarkerStyle = .ripple, source: String = "agent") -> UIView {
    let opacity = touchVisualizerOpacity()
    let color = touchVisualizerColor(source: source).withAlphaComponent(opacity)
    let diameter = style.diameter
    let marker = UIView(frame: CGRect(
        x: point.x - diameter / 2,
        y: point.y - diameter / 2,
        width: diameter,
        height: diameter
    ))
    marker.isUserInteractionEnabled = false
    // planning/335 P3：SDK 自己画的触点不算「App 界面变了」。
    marker.tag = ViewTreeChangeEmitter.sdkOverlayTag
    marker.backgroundColor = style.filled ? color : .clear
    marker.layer.cornerRadius = diameter / 2
    marker.layer.borderWidth = style.borderWidth
    marker.layer.borderColor = color.withAlphaComponent(min(1, opacity + 0.2)).cgColor
    return marker
}

/// 能不能画：总开关 + 渲染路径 + **这条输入的来源是否要显示**。
///
/// 最后一项此前一直没实现——`sources` 配置早就在（默认 `user.show = false`），
/// 但判据只看 `enabled && mode`，于是用户在 Web 上拖动时设备也画一份，与 Web 自己
/// 那份重复。缺了它是因为指令里没有来源字段，SDK 分不清；现在请求级带上了 `source`。
///
/// 取不到对应的 source 配置时**按显示处理**：漏配只会多画一个点，反过来会让 agent
/// 的操作静默不可见——那正是 TouchVisualizer 立项要解决的问题本身。
func touchVisualizerCanDraw(source: String = "agent") -> Bool {
    guard touchVisualizerUsesDeviceOverlay(touchVisualizerConfig) else { return false }
    let sources = touchVisualizerConfig["sources"] as? [String: Any]
    guard let entry = sources?[source] as? [String: Any] else { return true }
    return entry["show"] as? Bool ?? true
}

/// 把一条以**整屏**坐标表达的绘制命令（core 的 `drawTouchVisualizer`）换成 key window 坐标，
/// 绘制层其余部分照旧按 window 坐标画。点对 (x,y)、(fromX,fromY)、(toX,toY) 都换；没有窗口时原样返回。
func touchVisualizerCommandInWindow(_ command: [String: Any]) -> [String: Any] {
    guard let window = activeWindows().first else { return command }
    var out = command
    for (xKey, yKey) in [("x", "y"), ("fromX", "fromY"), ("toX", "toY")] {
        guard let x = command[xKey] as? Double, let y = command[yKey] as? Double else { continue }
        let local = InterfaceOrientation.windowPoint(fromScreen: CGPoint(x: x, y: y), in: window)
        out[xKey] = Double(local.x)
        out[yKey] = Double(local.y)
    }
    return out
}

func touchVisualizerPoint(kind: String, command: [String: Any]) -> CGPoint? {
    let x = (command["x"] as? Double) ?? (command["fromX"] as? Double)
    let y = (command["y"] as? Double) ?? (command["fromY"] as? Double)
    guard let x, let y else { return nil }
    return CGPoint(x: x, y: y)
}

func touchVisualizerOpacity() -> CGFloat {
    let appearance = touchVisualizerConfig["appearance"] as? [String: Any]
    let raw = (appearance?["opacity"] as? Double) ?? 0.7
    return CGFloat(min(1, max(0.05, raw)))
}

/// 按来源取色：agent / user / device 各一色，远端观众要能一眼分出「谁在操作」。
///
/// 此前这里写死读 `sources["agent"].color`，无视传入来源 —— 于是人手直接摸真机画出来的
/// 也是 agent 蓝，跟 agent 自己的操作混作一团。实测抓帧时就是靠"怎么是蓝的"发现的。
func touchVisualizerColor(source: String = "agent") -> UIColor {
    let sources = touchVisualizerConfig["sources"] as? [String: Any]
    let entry = sources?[source] as? [String: Any]
    let fallback = sources?["agent"] as? [String: Any]
    let hex = (entry?["color"] as? String) ?? (fallback?["color"] as? String) ?? "#3B82F6"
    return colorFromHex(hex) ?? UIColor.systemBlue
}

func colorFromHex(_ value: String) -> UIColor? {
    let trimmed = value.trimmingCharacters(in: CharacterSet(charactersIn: "# "))
    guard trimmed.count == 6, let rgb = Int(trimmed, radix: 16) else { return nil }
    return UIColor(
        red: CGFloat((rgb >> 16) & 0xff) / 255,
        green: CGFloat((rgb >> 8) & 0xff) / 255,
        blue: CGFloat(rgb & 0xff) / 255,
        alpha: 1
    )
}

/// Adapts a collector `detail` payload to a DisplayItem. Understands both the Flutter shape
/// (`widgetType`/`size`/`constraints`) and the generic collector shape
/// (`className`/`frame`/`text`/`webviewDebug`) — planning/172 §4.8 / 190.
func displayItemFromCollectorDetail(_ detail: [String: Any], oid: Int, source: String) -> DisplayItem {
    let className = (detail["className"] as? String)
        ?? (detail["widgetType"] as? String)
        ?? "CollectorNode"
    let frame: RectPayload
    if let frameDict = detail["frame"] as? [String: Any] {
        func num(_ key: String) -> Double {
            (frameDict[key] as? Double) ?? (frameDict[key] as? NSNumber)?.doubleValue ?? 0
        }
        frame = RectPayload(x: num("x"), y: num("y"), width: num("width"), height: num("height"))
    } else {
        let sizeDict = detail["size"] as? [String: Any]
        let w = sizeDict?["width"] as? Double ?? 0
        let h = sizeDict?["height"] as? Double ?? 0
        frame = RectPayload(x: 0, y: 0, width: w, height: h)
    }
    var flutterDebug: FlutterDebugInfo? = nil
    if source == "flutter" {
        flutterDebug = FlutterDebugInfo(
            widgetType: className,
            widgetKey: detail["key"] as? String,
            renderObjectType: detail["renderObjectType"] as? String,
            constraints: detail["constraints"] as? String,
            constraintsTight: nil, constraintsUnbounded: nil,
            flexFactor: nil, flexFit: nil,
            hasOverflow: nil, overflowAmount: nil,
            isRepaintBoundary: nil, hasKey: detail["key"] != nil,
            keyType: nil, semanticsId: nil,
            creationLocation: nil, isLocalProject: nil
        )
    }
    var webviewDebug: [String: String]? = nil
    if let raw = detail["webviewDebug"] as? [String: Any] {
        var out: [String: String] = [:]
        for (key, value) in raw {
            if let s = value as? String, !s.isEmpty { out[key] = s }
        }
        if !out.isEmpty { webviewDebug = out }
    }
    return DisplayItem(
        cls: className, oid: oid, frame: frame, bounds: frame,
        alpha: 1.0, isHidden: false,
        accessibilityIdentifier: nil, accessibilityLabel: nil,
        text: detail["text"] as? String,
        representedAsKeyWindow: nil, windowLevel: nil,
        click: nil, longClick: nil, enabled: nil, selected: nil, focused: nil,
        scrollable: nil, scrollDirection: nil,
        backgroundColor: nil, cornerRadius: nil,
        textColor: nil, textSize: nil, textFont: nil, textWeight: nil,
        textMaxLines: nil, textAlignment: nil,
        lineHeight: nil, lineSpacing: nil, lineCount: nil, truncated: nil,
        textInnerBoundsX: nil, textInnerBoundsY: nil,
        textInnerBoundsW: nil, textInnerBoundsH: nil,
        clipsToBounds: nil,
        scrollOffsetX: nil, scrollOffsetY: nil,
        contentWidth: nil, contentHeight: nil,
        contentInsetTop: nil, contentInsetLeft: nil,
        contentInsetBottom: nil, contentInsetRight: nil,
        safeAreaTop: nil, safeAreaLeft: nil, safeAreaBottom: nil, safeAreaRight: nil,
        elevation: nil, rotation: nil, scaleX: nil, scaleY: nil,
        borderWidth: nil, borderColor: nil,
        classChain: nil, memoryAddress: nil, hostViewController: nil,
        source: source, virtual: true, flutterDebug: flutterDebug,
        webviewDebug: webviewDebug,
        associatedData: nil, subitems: []
    )
}

/// 单个 UIView 的节点（getViewDetail 用，仍走 UIView 子树）。
/// 沿 View 树递归。递归帧里只留子节点数组：节点自己的取值在 `viewNodeItem` 里算（不内联），
/// 它的栈帧在往下递归之前就退掉了。Debug 构建下 DisplayItem 的七十多个参数各占一格栈，留在递归帧里
/// 几层就把主线程栈用完（见 `displayItem(forLayer:)`）。
func displayItem(
    for view: UIView,
    depth: Int = 0,
    capture: ViewDataRegistryCapture? = nil
) -> DisplayItem {
    let subitems = depth < 48 ? view.subviews.map { displayItem(for: $0, depth: depth + 1, capture: capture) } : []
    return viewNodeItem(for: view, capture: capture, subitems: subitems)
}

@inline(never)
private func viewNodeItem(for view: UIView, capture: ViewDataRegistryCapture?, subitems: [DisplayItem]) -> DisplayItem {
    let absoluteFrame = view.convert(view.bounds, to: nil)
    let label = view.accessibilityLabel
    let textLabel = view as? UILabel
    let textField = view as? UITextField
    let textView = view as? UITextView
    let text = textLabel?.text ?? textField?.text ?? textView?.text ?? extractTextFallback(view)

    let isControl = view is UIControl
    let hasGesture = view.gestureRecognizers?.contains(where: { $0 is UITapGestureRecognizer }) ?? false
    // 文字样式全在一个不内联的函数里算：本函数沿树递归，Debug 构建下每个临时值都占一格栈，
    // 都放在这里会把深的树（优酷首页）递归到栈溢出
    let tx = displayTextFields(label: textLabel, field: textField, textView: textView, host: view, hasText: text != nil)
    let bgColor = view.backgroundColor
    let bgHex = bgColor.flatMap { colorToHex($0) }
    let cr = view.layer.cornerRadius > 0 ? view.layer.cornerRadius : nil

    let isScrollView = view is UIScrollView
    var scrollDir: String? = nil
    if let sv = view as? UIScrollView {
        let hScroll = sv.contentSize.width > sv.bounds.width
        let vScroll = sv.contentSize.height > sv.bounds.height
        if hScroll && vScroll { scrollDir = "both" }
        else if hScroll { scrollDir = "horizontal" }
        else { scrollDir = "vertical" }
    }

    let scrollView = view as? UIScrollView

    let associatedData = capture != nil
        ? capture!.query(for: view)
        : ViewDataProviderRegistry.query(for: view)
    let hostViewController = findHostViewController(view)
    var item = DisplayItem(
        cls: simpleClassName(for: view),
        oid: objectOid(view),
        frame: rectPayload(absoluteFrame),
        bounds: rectPayload(view.bounds),
        alpha: round2(Double(view.alpha)),
        isHidden: view.isHidden,
        accessibilityIdentifier: view.accessibilityIdentifier,
        accessibilityLabel: label,
        text: text,
        representedAsKeyWindow: (view as? UIWindow)?.isKeyWindow,
        windowLevel: (view as? UIWindow).map { Double($0.windowLevel.rawValue) },
        click: (isControl || hasGesture) ? true : nil,
        longClick: view.gestureRecognizers?.contains(where: { $0 is UILongPressGestureRecognizer }) == true ? true : nil,
        enabled: isControl ? (view as! UIControl).isEnabled : nil,
        selected: facetViewIsSelected(view),
        focused: facetViewFocused(view),
        scrollable: isScrollView ? true : nil,
        scrollDirection: scrollDir,
        backgroundColor: bgHex,
        cornerRadius: cr.map { round2(Double($0)) },
        textColor: tx.textColor,
        textSize: tx.textSize,
        textFont: tx.textFont,
        textWeight: tx.textWeight,
        textMaxLines: tx.textMaxLines,
        textAlignment: tx.textAlignment,
        lineHeight: tx.lineHeight,
        lineSpacing: tx.lineSpacing,
        lineCount: tx.lineCount,
        truncated: tx.truncated,
        textInnerBoundsX: tx.innerX,
        textInnerBoundsY: tx.innerY,
        textInnerBoundsW: tx.innerW,
        textInnerBoundsH: tx.innerH,
        clipsToBounds: view.clipsToBounds ? true : nil,
        scrollOffsetX: scrollView.map { round2(Double($0.contentOffset.x)) },
        scrollOffsetY: scrollView.map { round2(Double($0.contentOffset.y)) },
        contentWidth: scrollView.map { round2(Double($0.contentSize.width)) },
        contentHeight: scrollView.map { round2(Double($0.contentSize.height)) },
        contentInsetTop: scrollView.map { round2(Double($0.adjustedContentInset.top)) },
        contentInsetLeft: scrollView.map { round2(Double($0.adjustedContentInset.left)) },
        contentInsetBottom: scrollView.map { round2(Double($0.adjustedContentInset.bottom)) },
        contentInsetRight: scrollView.map { round2(Double($0.adjustedContentInset.right)) },
        safeAreaTop: (view is UIWindow) ? round2(Double(view.safeAreaInsets.top)) : nil,
        safeAreaLeft: (view is UIWindow) ? round2(Double(view.safeAreaInsets.left)) : nil,
        safeAreaBottom: (view is UIWindow) ? round2(Double(view.safeAreaInsets.bottom)) : nil,
        safeAreaRight: (view is UIWindow) ? round2(Double(view.safeAreaInsets.right)) : nil,
        elevation: iosElevation(view.layer).map { round2($0) },
        rotation: iosRotation(view).map { round2($0) },
        scaleX: iosScaleX(view).map { round2($0) },
        scaleY: iosScaleY(view).map { round2($0) },
        borderWidth: view.layer.borderWidth > 0 ? round2(Double(view.layer.borderWidth)) : nil,
        borderColor: view.layer.borderWidth > 0 ? view.layer.borderColor.flatMap { colorToHex(UIColor(cgColor: $0)) } : nil,
        classChain: buildClassChain(view),
        memoryAddress: pointerAddress(view),
        hostViewController: hostViewController.map { simpleClassName(for: $0) },
        source: nil,
        virtual: nil,
        associatedData: associatedData?.data,
        associatedDataScope: associatedData?.scope.rawValue,
        subitems: subitems,
        displayName: viewControllerRootDisplayName(for: view),
        focusable: facetViewFocusable(view),
        editable: textField != nil ? true : textView.map { $0.isEditable },
        editing: textField.map { $0.isEditing },
        placeholder: textField?.placeholder
    )
    attachQualifiedClassInfo(to: &item, object: view, hostViewController: hostViewController)
    item.imgName = imageAssetName(view)
    return item
}

/// UIImageView 的图片名。`UIImage(named:)`、`UIImage(systemName:)` 取的图挂着 `UIImageAsset`，它的 `assetName`
/// 不是公开 API：按 responds 判过再取，系统没有这个属性就不报。解码 / 绘制出来的图系统也给一个 asset，
/// 名字是随机 UUID（iOS 27 实测），那不是图片名，不报。
/// 不内联：调用方沿 View 树递归（见 `displayItem(for:)`）。
@inline(never)
func imageAssetName(_ view: UIView) -> String? {
    guard let asset = (view as? UIImageView)?.image?.imageAsset else { return nil }
    let key = "assetName"
    guard asset.responds(to: NSSelectorFromString(key)),
          let name = asset.value(forKey: key) as? String, !name.isEmpty,
          UUID(uuidString: name) == nil else { return nil }
    return name
}

/// ObjC @try/@catch text extraction for custom views (see CWExtractTextSafely).
func extractTextFallback(_ view: UIView) -> String? {
    CWExtractTextSafely(view) as String?
}

/// 一个节点上报的文字样式（DisplayItem 的 text* / line* 字段）。用类：递归采集的栈帧里只留一个引用。
final class DisplayTextFields {
    var textColor: String?
    var textSize: Double?
    var textFont: String?
    var textWeight: Int?
    var textMaxLines: Int?
    var textAlignment: String?
    var lineHeight: Double?
    var lineSpacing: Double?
    var lineCount: Int?
    var truncated: Bool?
    var innerX: Double?
    var innerY: Double?
    var innerW: Double?
    var innerH: Double?
}

/// UILabel / UITextField / UITextView 照原样取；别的 View 有文字时按属性探测（YYLabel 等，见 customTextStyle），
/// 不挂在 View 上的 CATextLayer 读图层自己的字体与颜色（见 catTextLayerStyle）。
@inline(never)
func displayTextFields(label: UILabel?, field: UITextField?, textView: UITextView?, host: UIView?, layer: CALayer? = nil, hasText: Bool) -> DisplayTextFields {
    let out = DisplayTextFields()
    let custom = (label == nil && field == nil && textView == nil && hasText) ? (customTextStyle(host) ?? catTextLayerStyle(layer)) : nil
    let font: UIFont? = label?.font ?? field?.font ?? textView?.font ?? custom?.font
    let color: UIColor? = label?.textColor ?? field?.textColor ?? textView?.textColor ?? custom?.color
    out.textColor = color.flatMap { colorToHex($0) }
    out.textSize = font.map { round2(Double($0.pointSize)) }
    out.textFont = font?.familyName
    out.textWeight = font.map { iosUIFontWeight($0) }
    out.textMaxLines = label.map { $0.numberOfLines } ?? custom?.maxLines
    if font != nil {
        out.textAlignment = iosTextAlignment(label?.textAlignment ?? field?.textAlignment ?? textView?.textAlignment ?? custom?.alignment ?? .natural)
    }
    out.lineHeight = iosTextLineHeight(label) ?? custom?.lineHeight
    out.lineSpacing = iosTextLineSpacing(label) ?? custom?.lineSpacing
    out.lineCount = label.map { iosTextLineCount($0) } ?? custom?.lineCount
    out.truncated = label.map { iosTextTruncated($0) } ?? custom?.truncated
    if let inner = label.flatMap({ iosTextInnerBounds($0) }) ?? custom?.innerBounds {
        (out.innerX, out.innerY, out.innerW, out.innerH) = (inner.x, inner.y, inner.w, inner.h)
    }
    return out
}

/// UILabel / UITextField / UITextView 以外自己画字的 View（YYLabel 等）的文字样式。
/// 只有字体、颜色这些属性按名字探测（见 CWExtractTextStyleSafely）；行数、截断、文字区域来自它的排版对象。
struct CustomTextStyle {
    let font: UIFont?
    let color: UIColor?
    let lineHeight: Double?
    let lineSpacing: Double?
    let maxLines: Int?
    let alignment: NSTextAlignment?
    let lineCount: Int?
    let truncated: Bool?
    let innerBounds: (x: Double, y: Double, w: Double, h: Double)?
}

func customTextStyle(_ view: UIView?) -> CustomTextStyle? {
    guard let view, let raw = CWExtractTextStyleSafely(view) else { return nil }
    let font = raw["font"] as? UIFont
    let paragraph = raw["paragraph"] as? NSParagraphStyle
    let lineHeight: Double?
    if let minimum = paragraph?.minimumLineHeight, minimum > 0 {
        lineHeight = round2(Double(minimum))
    } else {
        lineHeight = font.map { round2(Double($0.lineHeight)) }
    }
    let lineSpacing = paragraph.flatMap { $0.lineSpacing > 0 ? round2(Double($0.lineSpacing)) : nil }
    return CustomTextStyle(
        font: font,
        color: raw["color"] as? UIColor,
        lineHeight: lineHeight,
        lineSpacing: lineSpacing,
        maxLines: (raw["numberOfLines"] as? NSNumber)?.intValue,
        alignment: (raw["textAlignment"] as? NSNumber).flatMap { NSTextAlignment(rawValue: $0.intValue) },
        lineCount: (raw["lineCount"] as? NSNumber)?.intValue,
        truncated: (raw["truncated"] as? NSNumber)?.boolValue,
        innerBounds: customTextInnerBounds(view, raw)
    )
}

/// 排版结果的文字区域放回 View：按垂直对齐（YYLabel 默认居中）偏移，再转成屏幕坐标。
private func customTextInnerBounds(_ view: UIView, _ raw: [String: Any]) -> (x: Double, y: Double, w: Double, h: Double)? {
    guard var rect = (raw["textRect"] as? NSValue)?.cgRectValue, rect.width > 0, rect.height > 0,
          view.bounds.width > 0, view.bounds.height > 0 else { return nil }
    let boundingHeight = (raw["textBoundingSize"] as? NSValue)?.cgSizeValue.height ?? rect.maxY
    switch (raw["verticalAlignment"] as? NSNumber)?.intValue {
    case 1: rect.origin.y += (view.bounds.height - boundingHeight) / 2
    case 2: rect.origin.y += view.bounds.height - boundingHeight
    default: break
    }
    let abs = view.convert(rect, to: nil)
    return (x: round2(Double(abs.origin.x)), y: round2(Double(abs.origin.y)), w: round2(Double(abs.width)), h: round2(Double(abs.height)))
}

// MARK: - Layer-主干 hierarchy 采集（对齐 harness YHViewTreeCollector+FacetMac）
//
// 整棵树以 CALayer 为主干递归，通过 layer.delegate 反查宿主 UIView。
// AVPlayer / 视频等场景里大量渲染层（FigVideoLayer / FigSubtitleCALayer 等）是没有宿主
// UIView 的裸 CALayer，只遍历 view.subviews 会整棵丢失，故必须按 layer 走。

/// SDK/调试工具自身注入的私有层 —— 不应出现在被检视 App 的视图树里。
///
/// 判定按**类型自己的名字**走，不按它所在模块的名字。此前用的是「限定名里含 `.Facet`
/// 或以 `Facet` 开头」，于是 `FacetSDKTests.NamedRootView` 这种**宿主模块名恰好以
/// Facet 开头**的普通 view 也被当成私有层滤掉（`ViewControllerRootViewNamingTests`
/// 因此在所有机器上失败，不是本机环境问题）。同样会误伤的还有 App 侧任何名字以
/// Facet 开头的模块。
private func isInspectorPrivateType(_ type: Any.Type) -> Bool {
    // Swift 类型的限定名是 `<模块>.<类型>`（私有类型中间还会多一段 `(unknown context…)`）；
    // ObjC 类可能只有裸类名，或落在 `__ObjC.` 下。
    let qualified = String(reflecting: type)
    // 我们自己的 Swift 类型：模块名必须**正好**是 FacetSDK —— `FacetSDKTests` 不算。
    if qualified.hasPrefix("FacetSDK.") { return true }
    // 调试工具与我们的 ObjC 类按类名前缀判定（它们没有模块名可依）。
    let simpleName = qualified.split(separator: ".").last.map(String.init) ?? qualified
    return ["YH", "LKS_", "Lookin", "Facet"].contains { simpleName.hasPrefix($0) }
}

func isInspectorPrivateLayer(_ layer: CALayer, hostView: UIView?) -> Bool {
    if isInspectorPrivateType(type(of: layer)) { return true }
    if let hostView, isInspectorPrivateType(type(of: hostView)) { return true }
    return false
}

/// AVPlayer 内部解码渲染层（FigVideoLayer / FigVideoContainerLayer / FigSubtitleCALayer 等）
/// 没有宿主 UIView、无自动化语义，其 frame 反映的是视频原始解码分辨率（如 960x540、负偏移），
/// 而非上屏布局，暴露出来只会被误判为异常尺寸节点。承载视频的 AVPlayerLayer /
/// AVPlayerLayerIntermediateLayer / PlayerContainerView 尺寸正确、仍需保留，这里只裁掉其下
/// 的 Fig 私有渲染子层。
///
/// 三个条件同时满足才裁，避免把业务自定义的 `FigureLayer` / `FigBadgeLayer` 等误删：
///   1. 类名 `Fig` 前缀（Apple CoreMedia/MediaToolbox 私有解码层命名）；
///   2. 无宿主 UIView（`layer.delegate` 不是 view）——业务层通常是某个 view 的 backing layer；
///   3. 处于 AVPlayer/AVSampleBuffer 视频承载层之下（祖先链含已知视频层或另一个 Fig 层）。
func isVideoInternalRenderLayer(_ layer: CALayer) -> Bool {
    guard simpleClassName(for: layer).hasPrefix("Fig") else { return false }
    if layer.delegate is UIView { return false }
    return hasVideoRenderAncestor(layer)
}

/// 祖先链里是否存在 AVPlayer/AVSampleBuffer 视频承载层，或另一个 Fig 内部层（Fig 层会嵌套）。
func hasVideoRenderAncestor(_ layer: CALayer) -> Bool {
    var current = layer.superlayer
    var depth = 0
    while let node = current, depth < 24 {
        let name = simpleClassName(for: node)
        if name.hasPrefix("AVPlayerLayer")
            || name.hasPrefix("AVSampleBufferDisplayLayer")
            || name.hasPrefix("Fig") {
            return true
        }
        current = node.superlayer
        depth += 1
    }
    return false
}

/// planning/168 Phase 1 — 动画/合成内部渲染层。Lottie 等动画容器（LottieAnimationLayer /
/// MainThreadAnimationLayer）之下会展开成几十个逐帧渲染的中间层（ImageCompositionLayer /
/// ShapeCompositionLayer …），全部同 frame、无自动化语义，暴露出来只会淹没真实节点
/// （实测一个 Lottie 动画贡献 ~55 行、占整棵树 ~22%）。承载动画的 `LottieAnimationView`
/// 是 UIView、保留即可标记「这里有动画」。
///
/// 与 `isVideoInternalRenderLayer` 同款手术式判据，三条件同时满足才裁：
///   1. 无宿主 UIView（`layer.delegate` 不是 view）——业务自绘层通常是某个 view 的 backing layer；
///   2. 处于已知动画容器之下（祖先链含 *AnimationLayer / *CompositionLayer / CAEmitterLayer）；
///   3. 自身及子树都不含真实文字（带非空字符串的 `CATextLayer`）——容器后缀是通用匹配，
///      业务自定义 `XxxAnimationLayer` 里嵌的倒计时/角标文字是自动化语义，不能随中间层一起裁；
///      含文字的分支整条保留（无文字的兄弟仍会在各自节点上被裁）。Lottie 文本走
///      CoreTextRenderLayer（非 CATextLayer），不会因此被误保留。
///
/// 因此不在动画容器下的 `CATextLayer`（文字）/ `CAShapeLayer`（图标）/ `CAGradientLayer`
/// （唯一视觉）等「直接用 CALayer 渲染」的业务内容一律不受影响。
func isAnimationInternalLayer(_ layer: CALayer) -> Bool {
    if layer.delegate is UIView { return false }
    if !hasAnimationContainerAncestor(layer) { return false }
    return !animationSubtreeHasRealText(layer, depth: 0)
}

/// 该 layer 或其子树里是否存在携带非空字符串的 CATextLayer（真实文字内容）。
/// 只在「已确认处于动画容器下、即将被裁」时调用；无文字的子树整棵裁掉时本函数恰好各层访问一次。
func animationSubtreeHasRealText(_ layer: CALayer, depth: Int) -> Bool {
    if depth > 24 { return false }
    if let text = catTextLayerText(layer), !text.isEmpty { return true }
    for sub in layer.sublayers ?? [] where animationSubtreeHasRealText(sub, depth: depth + 1) {
        return true
    }
    return false
}

/// 祖先链里是否存在已知动画/合成容器层。
func hasAnimationContainerAncestor(_ layer: CALayer) -> Bool {
    var current = layer.superlayer
    var depth = 0
    while let node = current, depth < 24 {
        if isAnimationContainerLayerName(simpleClassName(for: node)) { return true }
        current = node.superlayer
        depth += 1
    }
    return false
}

/// 已知动画容器/合成层类名。用通用后缀匹配（不绑定具体业务），与 `isVideoInternalRenderLayer`
/// 硬编码 AVPlayer/Fig 同一性质——都是「渲染框架的私有中间层」。
func isAnimationContainerLayerName(_ name: String) -> Bool {
    return name.hasSuffix("AnimationLayer")     // LottieAnimationLayer / MainThreadAnimationLayer / *AnimationLayer
        || name.hasSuffix("CompositionLayer")   // ImageCompositionLayer / ShapeCompositionLayer / PreCompositionLayer …
        || name.hasPrefix("CAEmitterLayer")     // 粒子发射器内部层
}

/// 满屏且整体在屏幕外的层（如已滑走的整页容器）跳过，避免树里塞入大量不可见整页节点。
func isLayerOffScreenFullPage(_ layer: CALayer) -> Bool {
    let frame = layer.frame
    if frame.isEmpty { return false }
    let screenBounds = UIScreen.main.bounds
    var frameOnScreen = layer.convert(layer.bounds, to: nil)
    if frameOnScreen.isNull { frameOnScreen = frame }
    let isOffScreen = frameOnScreen.maxX <= 0 ||
        frameOnScreen.maxY <= 0 ||
        frameOnScreen.minX >= screenBounds.width ||
        frameOnScreen.minY >= screenBounds.height
    if !isOffScreen { return false }
    return frame.width >= screenBounds.width || frame.height >= screenBounds.height
}

/// 取 Swift demangled 后的 simpleName（去掉 module 前缀和嵌套类路径）。
func simpleClassName(for object: AnyObject) -> String {
    let full = String(describing: type(of: object))
    if let lastDot = full.lastIndex(of: ".") {
        return String(full[full.index(after: lastDot)...])
    }
    return full
}

/// layer-主干递归节点。hostView 通过 layer.delegate 反查。
/// 沿 CALayer 树递归采集。递归帧里只留一个引用与子节点数组：节点自己的取值在 `layerNodeHead`（往下递归之前）
/// 与 `layerNodeItem`（子节点采完之后）里算，两个都不内联，栈帧在递归前后就退掉了。
/// 原来全在本函数里：Debug 构建下 DisplayItem 的七十多个参数与各种临时值每个占一格栈，一层十几万字节，
/// 2026-10-21 iPad 优酷「短剧」页递归 7 层就把主线程栈用完、App 崩溃（EXC_BAD_ACCESS，stack size exceeded）。
func displayItem(
    forLayer layer: CALayer,
    depth: Int,
    capture: ViewDataRegistryCapture? = nil,
    minimal: Bool = false,
    ivarTraces: IvarTraceIndex? = nil
) -> DisplayItem? {
    if depth > 48 { return nil }
    guard let head = layerNodeHead(layer, minimal: minimal) else { return nil }
    var subitems = head.collectedSubitems
    if !head.handledByCollector {
        for sublayer in layer.sublayers ?? [] {
            if isLayerOffScreenFullPage(sublayer) { continue }
            if let child = displayItem(forLayer: sublayer, depth: depth + 1, capture: capture, minimal: minimal, ivarTraces: ivarTraces) {
                subitems.append(child)
            }
        }
    }
    return layerNodeItem(layer, head: head, subitems: subitems, depth: depth, capture: capture, minimal: minimal, ivarTraces: ivarTraces)
}

/// `displayItem(forLayer:)` 往下递归之前要的东西。用 class：递归帧里只占一个引用。
private final class LayerNodeHead {
    let hostView: UIView?
    let identityObject: AnyObject
    let cls: String
    let hostViewController: UIViewController?
    let absoluteFrame: CGRect
    let isKeyWindow: Bool
    let windowLevel: Double?
    let label: String?
    let textLabel: UILabel?
    let textField: UITextField?
    let textView: UITextView?
    let text: String?
    let handledByCollector: Bool
    let collectedSubitems: [DisplayItem]
    let domEvidence: [String: Any]?
    let renderEvidence: [String: Any]?

    init(hostView: UIView?, identityObject: AnyObject, cls: String, hostViewController: UIViewController?, absoluteFrame: CGRect,
         isKeyWindow: Bool, windowLevel: Double?, label: String?, textLabel: UILabel?, textField: UITextField?, textView: UITextView?,
         text: String?, handledByCollector: Bool, collectedSubitems: [DisplayItem], domEvidence: [String: Any]?, renderEvidence: [String: Any]?) {
        self.hostView = hostView; self.identityObject = identityObject; self.cls = cls; self.hostViewController = hostViewController
        self.absoluteFrame = absoluteFrame; self.isKeyWindow = isKeyWindow; self.windowLevel = windowLevel; self.label = label
        self.textLabel = textLabel; self.textField = textField; self.textView = textView; self.text = text
        self.handledByCollector = handledByCollector; self.collectedSubitems = collectedSubitems
        self.domEvidence = domEvidence; self.renderEvidence = renderEvidence
    }
}

/// 节点过滤、身份、文字与框架采集器的子树；返回 nil 表示这一层不出节点。
@inline(never)
private func layerNodeHead(_ layer: CALayer, minimal: Bool) -> LayerNodeHead? {
    let hostView = (layer.delegate as? UIView).flatMap { $0.layer === layer ? $0 : nil }
    if isInspectorPrivateLayer(layer, hostView: hostView) { return nil }
    if isVideoInternalRenderLayer(layer) { return nil }
    if isAnimationInternalLayer(layer) { return nil }  // 168 Phase 1 — 裁掉动画容器下的逐帧渲染中间层

    let identityObject: AnyObject = hostView ?? layer
    let cls = simpleClassName(for: identityObject)
    let hostViewController = hostView.flatMap { findHostViewController($0) }

    let absoluteFrame = UIKitOcclusionCollector.frameInScreen(layer) ?? layer.superlayer?.convert(layer.frame, to: nil) ?? layer.frame
    guard isEncodableHierarchyRect(absoluteFrame),
          isEncodableHierarchyRect(layer.bounds) else {
        NSLog(
            "[FacetSDK] hierarchy skipped layer with invalid geometry: class=%@ frame=%@ bounds=%@",
            cls,
            String(describing: absoluteFrame),
            String(describing: layer.bounds)
        )
        return nil
    }
    let isKeyWindow = (hostView as? UIWindow)?.isKeyWindow ?? false
    let windowLevel = (hostView as? UIWindow).map { Double($0.windowLevel.rawValue) }
    let label = hostView?.accessibilityLabel
    let textLabel = hostView as? UILabel
    let textField = hostView as? UITextField
    let textView = hostView as? UITextView
    let text = textLabel?.text
        ?? textField?.text
        ?? textView?.text
        ?? catTextLayerText(layer)
        ?? hostView.flatMap { extractTextFallback($0) }

    var subitems: [DisplayItem] = []
    var handledByCollector = false
    var domEvidence: [String: Any]?
    var renderEvidence: [String: Any]?

    if let hostView, let collector = CollectorRegistry.shared.collector(for: hostView) {
        handledByCollector = true
        let collectedItems = collector.collectSubtree(container: hostView)
        if !minimal {
            domEvidence = collector.domEvidence(container: hostView)
            renderEvidence = collector.renderEvidence(container: hostView)
        }
        if absoluteFrame.origin == .zero {
            subitems.append(contentsOf: collectedItems)
        } else {
            subitems.append(contentsOf: offsetCollectedItems(collectedItems, by: absoluteFrame.origin))
        }
    } else if let hostView, let hint = KnownFrameworkDetector.detect(hostView) {
        handledByCollector = true
        subitems.append(DisplayItem(
            cls: hint.name, oid: objectOid(hostView),
            frame: rectPayload(absoluteFrame), bounds: rectPayload(layer.bounds),
            alpha: 1.0, isHidden: false,
            accessibilityIdentifier: nil, accessibilityLabel: nil,
            text: "\(hint.name) view detected. Install \(hint.packageName) to inspect.",
            representedAsKeyWindow: nil, windowLevel: nil,
            click: nil, longClick: nil, enabled: nil, selected: nil, focused: nil,
            scrollable: nil, scrollDirection: nil,
            backgroundColor: nil, cornerRadius: nil,
            textColor: nil, textSize: nil, textFont: nil, textWeight: nil,
            textMaxLines: nil, textAlignment: nil,
            lineHeight: nil, lineSpacing: nil, lineCount: nil, truncated: nil,
            textInnerBoundsX: nil, textInnerBoundsY: nil,
            textInnerBoundsW: nil, textInnerBoundsH: nil,
            clipsToBounds: nil,
            scrollOffsetX: nil, scrollOffsetY: nil,
            contentWidth: nil, contentHeight: nil,
            contentInsetTop: nil, contentInsetLeft: nil,
            contentInsetBottom: nil, contentInsetRight: nil,
            safeAreaTop: nil, safeAreaLeft: nil, safeAreaBottom: nil, safeAreaRight: nil,
            elevation: nil, rotation: nil, scaleX: nil, scaleY: nil,
            borderWidth: nil, borderColor: nil,
            classChain: nil, memoryAddress: nil, hostViewController: nil,
            source: hint.name.lowercased(), virtual: true,
            associatedData: nil,
            subitems: []
        ))
    }

    return LayerNodeHead(
        hostView: hostView, identityObject: identityObject, cls: cls, hostViewController: hostViewController,
        absoluteFrame: absoluteFrame, isKeyWindow: isKeyWindow, windowLevel: windowLevel, label: label,
        textLabel: textLabel, textField: textField, textView: textView, text: text,
        handledByCollector: handledByCollector, collectedSubitems: subitems, domEvidence: domEvidence, renderEvidence: renderEvidence
    )
}

/// 子节点采完之后拼出这一层的 DisplayItem。
@inline(never)
private func layerNodeItem(
    _ layer: CALayer,
    head: LayerNodeHead,
    subitems: [DisplayItem],
    depth: Int,
    capture: ViewDataRegistryCapture?,
    minimal: Bool,
    ivarTraces: IvarTraceIndex?
) -> DisplayItem {
    let hostView = head.hostView, identityObject = head.identityObject, cls = head.cls
    let hostViewController = head.hostViewController, absoluteFrame = head.absoluteFrame
    let isKeyWindow = head.isKeyWindow, windowLevel = head.windowLevel, label = head.label
    let textLabel = head.textLabel, textField = head.textField, textView = head.textView, text = head.text
    let domEvidence = head.domEvidence, renderEvidence = head.renderEvidence
    let isControl = hostView is UIControl
    let hasGesture = hostView?.gestureRecognizers?.contains(where: { $0 is UITapGestureRecognizer }) ?? false
    let isScrollView = hostView is UIScrollView
    var scrollDir: String? = nil
    if let sv = hostView as? UIScrollView {
        let hScroll = sv.contentSize.width > sv.bounds.width
        let vScroll = sv.contentSize.height > sv.bounds.height
        if hScroll && vScroll { scrollDir = "both" }
        else if hScroll { scrollDir = "horizontal" }
        else { scrollDir = "vertical" }
    }

    // 文字样式全在一个不内联的函数里算：本函数沿树递归，Debug 构建下每个临时值都占一格栈，
    // 都放在这里会把深的树（优酷首页）递归到栈溢出
    let tx = displayTextFields(label: textLabel, field: textField, textView: textView, host: hostView, layer: layer, hasText: text != nil)
    let bgColor = hostView?.backgroundColor ?? (layer.backgroundColor.map { UIColor(cgColor: $0) })
    let bgHex = bgColor.flatMap { colorToHex($0) }
    let cr = layer.cornerRadius > 0 ? layer.cornerRadius : nil

    let scrollView = hostView as? UIScrollView
    let isWindow = hostView is UIWindow

    let associatedData: ViewDataCaptureResult? = minimal ? nil : hostView.flatMap { view in
        capture != nil
            ? capture!.query(for: view)
            : ViewDataProviderRegistry.query(for: view)
    }
    var item = DisplayItem(
        cls: cls,
        oid: objectOid(identityObject),
        frame: rectPayload(absoluteFrame),
        bounds: rectPayload(layer.bounds),
        alpha: round2(Double(layer.opacity)),
        isHidden: layer.isHidden,
        accessibilityIdentifier: hostView?.accessibilityIdentifier,
        accessibilityLabel: label,
        text: text,
        representedAsKeyWindow: (depth == 0 && isKeyWindow) ? true : nil,
        windowLevel: windowLevel,
        click: (isControl || hasGesture) ? true : nil,
        longClick: hostView?.gestureRecognizers?.contains(where: { $0 is UILongPressGestureRecognizer }) == true ? true : nil,
        enabled: isControl ? (hostView as! UIControl).isEnabled : nil,
        selected: facetViewIsSelected(hostView),
        focused: facetViewFocused(hostView),
        scrollable: isScrollView ? true : nil,
        scrollDirection: scrollDir,
        backgroundColor: bgHex,
        cornerRadius: cr.map { round2(Double($0)) },
        textColor: tx.textColor,
        textSize: tx.textSize,
        textFont: tx.textFont,
        textWeight: tx.textWeight,
        textMaxLines: tx.textMaxLines,
        textAlignment: tx.textAlignment,
        lineHeight: tx.lineHeight,
        lineSpacing: tx.lineSpacing,
        lineCount: tx.lineCount,
        truncated: tx.truncated,
        textInnerBoundsX: tx.innerX,
        textInnerBoundsY: tx.innerY,
        textInnerBoundsW: tx.innerW,
        textInnerBoundsH: tx.innerH,
        clipsToBounds: (hostView?.clipsToBounds ?? layer.masksToBounds) ? true : nil,
        scrollOffsetX: scrollView.map { round2(Double($0.contentOffset.x)) },
        scrollOffsetY: scrollView.map { round2(Double($0.contentOffset.y)) },
        contentWidth: scrollView.map { round2(Double($0.contentSize.width)) },
        contentHeight: scrollView.map { round2(Double($0.contentSize.height)) },
        contentInsetTop: scrollView.map { round2(Double($0.adjustedContentInset.top)) },
        contentInsetLeft: scrollView.map { round2(Double($0.adjustedContentInset.left)) },
        contentInsetBottom: scrollView.map { round2(Double($0.adjustedContentInset.bottom)) },
        contentInsetRight: scrollView.map { round2(Double($0.adjustedContentInset.right)) },
        safeAreaTop: isWindow ? round2(Double(hostView!.safeAreaInsets.top)) : nil,
        safeAreaLeft: isWindow ? round2(Double(hostView!.safeAreaInsets.left)) : nil,
        safeAreaBottom: isWindow ? round2(Double(hostView!.safeAreaInsets.bottom)) : nil,
        safeAreaRight: isWindow ? round2(Double(hostView!.safeAreaInsets.right)) : nil,
        elevation: iosElevation(layer).map { round2($0) },
        rotation: hostView.flatMap { iosRotation($0) }.map { round2($0) },
        scaleX: hostView.flatMap { iosScaleX($0) }.map { round2($0) },
        scaleY: hostView.flatMap { iosScaleY($0) }.map { round2($0) },
        borderWidth: layer.borderWidth > 0 ? round2(Double(layer.borderWidth)) : nil,
        borderColor: layer.borderWidth > 0 ? layer.borderColor.flatMap { colorToHex(UIColor(cgColor: $0)) } : nil,
        classChain: buildClassChain(identityObject),
        memoryAddress: pointerAddress(identityObject),
        hostViewController: hostViewController.map { simpleClassName(for: $0) },
        source: nil,
        virtual: nil,
        associatedData: associatedData?.data,
        associatedDataScope: associatedData?.scope.rawValue,
        subitems: subitems,
        displayName: hostView.flatMap { viewControllerRootDisplayName(for: $0) },
        focusable: facetViewFocusable(hostView),
        editable: textField != nil ? true : textView.map { $0.isEditable },
        editing: textField.map { $0.isEditing },
        placeholder: textField?.placeholder
    )
    attachQualifiedClassInfo(to: &item, object: identityObject, hostViewController: hostViewController)
    if !minimal {
        item.paintEvidence = UIKitOcclusionCollector.paint(layer: layer, frame: absoluteFrame, children: subitems)
        item.domEvidence = domEvidence?.mapValues(JSONValue.init)
        item.renderEvidence = renderEvidence?.mapValues(JSONValue.init)
        item.touchDispatch = UIKitOcclusionCollector.touch(layer: layer, frame: absoluteFrame, children: subitems)
        if let window = hostView as? UIWindow { item.inputWindowGroup = UIKitOcclusionCollector.windowGroup(window) }
        if let ivarTraces {
            // 节点身份是 hostView（有）或 layer；hostView 自己的 layer 若被谁持有也归到这个节点。
            var traces = ivarTraces.traces(for: identityObject) ?? []
            if hostView != nil, let layerTraces = ivarTraces.traces(for: layer) { traces += layerTraces }
            item.ivarTraces = traces.isEmpty ? nil : traces
        }
    }
    return item
}

private func offsetCollectedItems(_ items: [DisplayItem], by origin: CGPoint) -> [DisplayItem] {
    items.map { item in
        var shifted = DisplayItem(
            cls: item.cls, oid: item.oid,
            frame: RectPayload(
                x: item.frame.x + Double(origin.x),
                y: item.frame.y + Double(origin.y),
                width: item.frame.width, height: item.frame.height
            ),
            bounds: item.bounds, alpha: item.alpha, isHidden: item.isHidden,
            accessibilityIdentifier: item.accessibilityIdentifier,
            accessibilityLabel: item.accessibilityLabel, text: item.text,
            representedAsKeyWindow: nil, windowLevel: nil,
            click: item.click, longClick: item.longClick, enabled: item.enabled,
            selected: item.selected, focused: item.focused,
            scrollable: item.scrollable, scrollDirection: item.scrollDirection,
            backgroundColor: item.backgroundColor, cornerRadius: item.cornerRadius,
            textColor: item.textColor, textSize: item.textSize,
            textFont: item.textFont, textWeight: item.textWeight,
            textMaxLines: item.textMaxLines, textAlignment: item.textAlignment,
            lineHeight: item.lineHeight, lineSpacing: item.lineSpacing,
            lineCount: item.lineCount, truncated: item.truncated,
            // WebView range geometry is collector-local just like frame. Convert it to the
            // screen coordinate space while attaching the virtual DOM subtree to its host.
            textInnerBoundsX: item.source == "webview" ? item.textInnerBoundsX.map { $0 + Double(origin.x) } : item.textInnerBoundsX,
            textInnerBoundsY: item.source == "webview" ? item.textInnerBoundsY.map { $0 + Double(origin.y) } : item.textInnerBoundsY,
            textInnerBoundsW: item.textInnerBoundsW, textInnerBoundsH: item.textInnerBoundsH,
            clipsToBounds: item.clipsToBounds,
            scrollOffsetX: item.scrollOffsetX, scrollOffsetY: item.scrollOffsetY,
            contentWidth: item.contentWidth, contentHeight: item.contentHeight,
            contentInsetTop: item.contentInsetTop, contentInsetLeft: item.contentInsetLeft,
            contentInsetBottom: item.contentInsetBottom, contentInsetRight: item.contentInsetRight,
            safeAreaTop: nil, safeAreaLeft: nil, safeAreaBottom: nil, safeAreaRight: nil,
            elevation: item.elevation, rotation: item.rotation,
            scaleX: item.scaleX, scaleY: item.scaleY,
            borderWidth: item.borderWidth, borderColor: item.borderColor,
            classChain: item.classChain, memoryAddress: item.memoryAddress,
            hostViewController: item.hostViewController,
            source: item.source, virtual: item.virtual, flutterDebug: item.flutterDebug,
            properties: item.properties,
            webviewDebug: item.webviewDebug,
            associatedData: item.associatedData,
            associatedDataScope: item.associatedDataScope,
            subitems: offsetCollectedItems(item.subitems, by: origin),
            displayName: item.displayName,
            focusable: item.focusable, editable: item.editable, editing: item.editing, placeholder: item.placeholder, value: item.value, visibilityScope: item.visibilityScope
        )
        shifted.qualifiedClassName = item.qualifiedClassName
        shifted.qualifiedClassChain = item.qualifiedClassChain
        shifted.qualifiedHostViewController = item.qualifiedHostViewController
        return shifted
    }
}

/// 颜色 → `#AARRGGBB`。各分量四舍五入到 0–255：原来是截断，10% 的白（0.1 × 255 = 25.5）报成 `#19FFFFFF`，
/// 30% 报成 `#4C…`，`0x9A / 255` 的浮点误差把 154 截成 153，设计 Token 全按四舍五入的取值，iPad 上四分之一的
/// 「不在色板」是这么来的。半透明的不进到 255（与 `UIKitOcclusionCollector` 同一规则），免得被当成不透明。
func colorToHex(_ color: UIColor) -> String? {
    var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
    guard color.getRed(&r, green: &g, blue: &b, alpha: &a) else { return nil }
    if a < 0.001 { return nil }
    let byte = { (value: CGFloat) in Int((min(max(value, 0), 1) * 255).rounded()) }
    let ai = a < 1 ? min(254, byte(a)) : 255
    return String(format: "#%02X%02X%02X%02X", ai, byte(r), byte(g), byte(b))
}

func iosUIFontWeight(_ font: UIFont) -> Int {
    let traits = font.fontDescriptor.object(forKey: .traits) as? [UIFontDescriptor.TraitKey: Any]
    let w = traits?[.weight] as? CGFloat ?? 0
    if w <= -0.4 { return 100 }
    if w <= -0.2 { return 200 }
    if w <= -0.01 { return 300 }
    if w <= 0.1 { return 400 }
    if w <= 0.2 { return 500 }
    if w <= 0.3 { return 600 }
    if w <= 0.4 { return 700 }
    if w <= 0.6 { return 800 }
    return 900
}

func iosTextAlignment(_ alignment: NSTextAlignment) -> String {
    switch alignment {
    case .left: return "left"
    case .center: return "center"
    case .right: return "right"
    case .justified: return "justified"
    case .natural: return "natural"
    @unknown default: return "natural"
    }
}

func buildClassChain(_ object: AnyObject) -> [String] {
    var chain: [String] = []
    var cls: AnyClass? = type(of: object)
    while let c = cls {
        chain.append(simpleClassName(for: c as AnyObject))
        cls = class_getSuperclass(c)
        if cls === NSObject.self { chain.append("NSObject"); break }
    }
    return chain
}

/// 独立保留 runtime 身份，不 demangle、不从展示名推导；View/detail 与 layer/full/minimal 共用。
private func attachQualifiedClassInfo(to item: inout DisplayItem, object: AnyObject, hostViewController: UIViewController?) {
    item.qualifiedClassName = NSStringFromClass(type(of: object))
    var chain: [String] = []
    var cls: AnyClass? = type(of: object)
    while let current = cls {
        chain.append(NSStringFromClass(current))
        cls = class_getSuperclass(current)
    }
    item.qualifiedClassChain = chain
    item.qualifiedHostViewController = hostViewController.map { NSStringFromClass(type(of: $0)) }
}

func pointerAddress(_ object: AnyObject) -> String {
    String(format: "0x%llx", UInt(bitPattern: ObjectIdentifier(object)))
}

func findHostViewController(_ view: UIView) -> UIViewController? {
    var responder: UIResponder? = view.next
    while let r = responder {
        if let vc = r as? UIViewController { return vc }
        responder = r.next
    }
    return nil
}

/// UIViewController 本身不在 UIKit view hierarchy 中。只有直接 next responder 是
/// UIViewController 的 view 才可能是其根视图；不能沿 responder chain 向上找，否则每个
/// 普通子视图都会先命中同一个宿主 controller，再靠额外条件排除。
func viewControllerRootDisplayName(for view: UIView) -> String? {
    guard let viewController = view.next as? UIViewController,
          viewController.viewIfLoaded === view else { return nil }
    return simpleClassName(for: viewController)
}

// planning/290 §13（2026-09-03）—— **iOS 不上报 padding，这是决定，不是遗漏。**
//
// 曾经拿 `UIView.layoutMargins` 顶过一阵（Phase 2），配一个「四边都是系统默认 8pt 就不报」
// 的启发式。2026-08-31 真机实测（iPhone 13 / iOS 17.6.1 / demo，97 节点）说明了两件事：
//
// - 95 个有 hostView 的节点里 **76 个正好是 8/8/8/8**，被抑制掉 —— 启发式方向没错；
// - 但**留下的 19 个也不是开发者写的内边距**：`55 = 8 + 安全区 47`、`42 = 8 + 安全区 34`
//   （`insetsLayoutMarginsFromSafeArea` 默认 true，会把安全区加进 layoutMargins）。
//
// 也就是说这个字段既不完整也不准确。它当初还配着一个「建议值」标才勉强说得通，
// 而那个标 2026-08-31 就撤了（面板只摆值、不推断运行时行为），Box 图 2026-09-03 又不再画它，
// 于是它只剩属性面板里光秃秃一行 `padding: {top: 55, …}` —— 读的人无从知道那 55 里有 47 是安全区。
//
// 何况 UIKit 那半的真实间距根本不在这里：优酷 iOS 全仓 `layoutMargins` 只有个位数命中，
// 间距都写在 SnapKit/Masonry 的约束 `constant` 与 GaiaX（Rust stretch，flexbox）的 style 里。
// 真要补 iOS 的 declared padding/margin，应该从那两处入手（业务相关的走 plugin），
// **不要再回来采 layoutMargins**。

func iosElevation(_ layer: CALayer) -> Double? {
    let r = layer.shadowRadius
    let h = abs(layer.shadowOffset.height)
    let v = Double(r + h)
    return v > 0 ? v : nil
}

func iosRotation(_ view: UIView) -> Double? {
    let t = view.transform
    let angle = atan2(Double(t.b), Double(t.a))
    let degrees = angle * 180.0 / .pi
    return abs(degrees) > 0.01 ? degrees : nil
}

func iosScaleX(_ view: UIView) -> Double? {
    let t = view.transform
    let sx = sqrt(Double(t.a * t.a + t.c * t.c))
    return abs(sx - 1.0) > 0.001 ? sx : nil
}

func iosScaleY(_ view: UIView) -> Double? {
    let t = view.transform
    let sy = sqrt(Double(t.b * t.b + t.d * t.d))
    return abs(sy - 1.0) > 0.001 ? sy : nil
}



func round2(_ v: Double) -> Double {
    (v * 100).rounded() / 100
}

func isEncodableHierarchyRect(_ rect: CGRect) -> Bool {
    rect.origin.x.isFinite
        && rect.origin.y.isFinite
        && rect.size.width.isFinite
        && rect.size.width >= 0
        && rect.size.height.isFinite
        && rect.size.height >= 0
}

func rectPayload(_ rect: CGRect) -> RectPayload {
    RectPayload(x: round2(Double(rect.origin.x)), y: round2(Double(rect.origin.y)), width: round2(Double(rect.size.width)), height: round2(Double(rect.size.height)))
}

/**
 * 守卫要比对的那个目标 —— **必须与派发真正会作用的对象一致**，否则守卫是假的。
 *
 * 手势类看坐标（`hitView`），但 `text` / `key` 根本没有坐标：它们打的是 first responder
 * （见 `insertText` / `dispatchKey` 里同一个 `firstResponder() ?? lastTextInputResponder`）。
 * 此前这里一律走 `hitView`，于是带守卫的 text 命令**必然**判失败（`got` 为 nil）——
 * 守的是坐标、打的是焦点，两者根本不是一个东西。
 *
 * 三端口径（planning/301 §9.9）：Android 用 `root.findFocus()`，与它的 `insertText` 一致；
 * 鸿蒙没有 text 派发（整条落 stub），无物可守。`dismissKeyboard` 三端都返回 nil，
 * 即"带了守卫就判失败"——那是对的，它本来就没有单一目标。
 */
func inputGuardTarget(kind: String, command: [String: Any]) -> UIView? {
    switch kind {
    case "text", "key":
        return (firstResponder() ?? lastTextInputResponder) as? UIView
    case "dismissKeyboard":
        return nil
    default:
        return hitView(command: command)
    }
}

func performInputCommand(kind: String, command: [String: Any], expectedRuntimeId: String?) -> InputCommandResult {
    let hit = hitView(command: command)
    // 派发仍然用 `hit`（坐标）；守卫与 `got` 用 `guardTarget` —— 手势下两者是同一个 view，
    // 只有 text/key 才分岔。
    let guardTarget = inputGuardTarget(kind: kind, command: command)
    let got = guardTarget.map { view -> RuntimeNodeIdentity in
        let windowFrame = view.convert(view.bounds, to: nil)
        return RuntimeNodeIdentity(
            runtimeId: runtimeId(view),
            className: String(describing: type(of: view)),
            frame: HitFramePayload(x: round2(windowFrame.origin.x), y: round2(windowFrame.origin.y),
                                   w: round2(windowFrame.size.width), h: round2(windowFrame.size.height)),
            accessibilityId: view.accessibilityIdentifier,
            text: (view as? UILabel)?.text ?? (view as? UITextField)?.text
        )
    }
    if let expectedRuntimeId, got?.runtimeId != expectedRuntimeId {
        // Virtual node guard: if expectedRuntimeId refers to a collector-backed node,
        // the native hit test will land on the host view (e.g. FlutterView), not the
        // virtual node itself. Accept the guard if the hit view is a collector host.
        let source = sourceFromRuntimeId(expectedRuntimeId)
        let hitIsCollectorHost = guardTarget.flatMap { CollectorRegistry.shared.collector(for: $0) } != nil
        if source == nil || !hitIsCollectorHost {
            return InputCommandResult(
                success: false,
                guardPassed: false,
                expected: RuntimeNodeIdentity(runtimeId: expectedRuntimeId),
                got: got
            )
        }
    }

    let outcome: InputDispatchOutcome
    switch kind {
    case "tap":
        outcome = dispatchHIDTap(command: command, hit: hit)
    case "doubleTap":
        outcome = dispatchHIDDoubleTap(command: command, hit: hit)
    case "longPress":
        outcome = dispatchHIDLongPress(command: command, hit: hit)
    case "swipe":
        outcome = dispatchHIDSwipe(command: command, hit: hit)
    case "touchBegan":
        outcome = beginHIDStreamingTouch(command: command, hit: hit)
    case "touchMoved":
        outcome = moveHIDStreamingTouch(command: command)
    case "touchEnded":
        outcome = endHIDStreamingTouch(command: command)
    case "text":
        outcome = InputDispatchOutcome(success: insertText(command["text"] as? String ?? ""), backend: "ui-key-input")
    case "key":
        outcome = InputDispatchOutcome(success: dispatchKey(command["key"] as? String ?? ""), backend: "ui-key-input")
    case "dismissKeyboard":
        outcome = InputDispatchOutcome(success: dismissKeyboard(), backend: "ui-key-input")
    default:
        outcome = InputDispatchOutcome(success: false, backend: nil)
    }
    return InputCommandResult(
        success: outcome.success,
        guardPassed: expectedRuntimeId == nil ? nil : true,
        got: got,
        backend: outcome.backend
    )
}

func hitView(command: [String: Any]) -> UIView? {
    let x = (command["x"] as? Double) ?? (command["fromX"] as? Double)
    let y = (command["y"] as? Double) ?? (command["fromY"] as? Double)
    guard let x, let y else { return nil }
    let point = CGPoint(x: x, y: y)
    let windows = activeWindows().sorted { $0.windowLevel.rawValue > $1.windowLevel.rawValue }
    for window in windows {
        let localPoint = window.convert(point, from: nil)
        if window.point(inside: localPoint, with: nil), let hit = window.hitTest(localPoint, with: nil) {
            return hit
        }
    }
    return nil
}

func dispatchHIDTap(command: [String: Any], hit: UIView?) -> InputDispatchOutcome {
    guard let target = inputWindowPoint(command: command, hit: hit) else {
        return InputDispatchOutcome(success: false, backend: nil)
    }
    let ok = FacetInputTapAtPoint(target.point.x, target.point.y, target.window) == 1
    if ok, let responder = nearestTextInput(from: hit) {
        lastTextInputResponder = responder
    }
    return InputDispatchOutcome(success: ok, backend: ok ? "ui-hid" : nil)
}

func dispatchHIDDoubleTap(command: [String: Any], hit: UIView?) -> InputDispatchOutcome {
    guard let target = inputWindowPoint(command: command, hit: hit) else {
        return InputDispatchOutcome(success: false, backend: nil)
    }
    let interval = intValue(command["intervalMs"], defaultValue: 80, minValue: 20, maxValue: 240)
    let ok = FacetInputDoubleTapAtPoint(
        target.point.x,
        target.point.y,
        Int32(interval),
        target.window
    ) == 1
    return InputDispatchOutcome(success: ok, backend: ok ? "ui-hid" : nil)
}

func dispatchHIDLongPress(command: [String: Any], hit: UIView?) -> InputDispatchOutcome {
    guard let target = inputWindowPoint(command: command, hit: hit) else {
        return InputDispatchOutcome(success: false, backend: nil)
    }
    let duration = intValue(command["durationMs"], defaultValue: 600, minValue: 50, maxValue: 5_000)
    let ok = FacetInputLongPressAtPoint(
        target.point.x,
        target.point.y,
        Int32(duration),
        target.window
    ) == 1
    return InputDispatchOutcome(success: ok, backend: ok ? "ui-hid" : nil)
}

func dispatchHIDSwipe(command: [String: Any], hit: UIView?) -> InputDispatchOutcome {
    guard
        let from = inputWindowPoint(command: command, hit: hit, xKey: "fromX", yKey: "fromY"),
        let to = inputWindowPoint(command: command, hit: hit, xKey: "toX", yKey: "toY", windowOverride: from.window)
    else {
        return InputDispatchOutcome(success: false, backend: nil)
    }
    let duration = intValue(command["durationMs"], defaultValue: 250, minValue: 50, maxValue: 5_000)
    let steps = intValue(command["steps"], defaultValue: 0, minValue: 0, maxValue: 240)
    let holdAtEndMs = intValue(command["holdAtEndMs"], defaultValue: 0, minValue: 0, maxValue: 3_000)
    let ok = FacetInputSwipe(
        from.point.x,
        from.point.y,
        to.point.x,
        to.point.y,
        Int32(duration),
        Int32(steps),
        Int32(holdAtEndMs),
        from.window
    ) == 1
    return InputDispatchOutcome(success: ok, backend: ok ? "ui-hid" : nil)
}

func beginHIDStreamingTouch(command: [String: Any], hit: UIView?) -> InputDispatchOutcome {
    guard
        let touchId = command["touchId"] as? String,
        let target = inputWindowPoint(command: command, hit: hit)
    else {
        return InputDispatchOutcome(success: false, backend: nil)
    }
    let ok = FacetInputStreamTouchBegan(
        target.point.x,
        target.point.y,
        touchId as NSString,
        target.window
    ) == 1
    if ok {
        streamingTouchWindows[touchId] = target.window
    }
    return InputDispatchOutcome(success: ok, backend: ok ? "ui-hid" : nil)
}

func moveHIDStreamingTouch(command: [String: Any]) -> InputDispatchOutcome {
    guard
        let touchId = command["touchId"] as? String,
        let window = streamingTouchWindows[touchId],
        let target = inputWindowPoint(command: command, hit: nil, windowOverride: window)
    else {
        return InputDispatchOutcome(success: false, backend: nil)
    }
    let ok = FacetInputStreamTouchMoved(target.point.x, target.point.y, touchId as NSString) == 1
    return InputDispatchOutcome(success: ok, backend: ok ? "ui-hid" : nil)
}

func endHIDStreamingTouch(command: [String: Any]) -> InputDispatchOutcome {
    guard
        let touchId = command["touchId"] as? String,
        let window = streamingTouchWindows[touchId],
        let target = inputWindowPoint(command: command, hit: nil, windowOverride: window)
    else {
        return InputDispatchOutcome(success: false, backend: nil)
    }
    let ok = FacetInputStreamTouchEnded(target.point.x, target.point.y, touchId as NSString) == 1
    streamingTouchWindows.removeValue(forKey: touchId)
    return InputDispatchOutcome(success: ok, backend: ok ? "ui-hid" : nil)
}

func inputWindowPoint(
    command: [String: Any],
    hit: UIView?,
    xKey: String = "x",
    yKey: String = "y",
    windowOverride: UIWindow? = nil
) -> (window: UIWindow, point: CGPoint)? {
    guard
        let x = command[xKey] as? Double,
        let y = command[yKey] as? Double
    else {
        return nil
    }
    guard let window = windowOverride ?? hit?.window ?? activeWindows().first else {
        return nil
    }
    let screenPoint = CGPoint(x: x, y: y)
    return (window, window.convert(screenPoint, from: nil))
}

func insertText(_ text: String) -> Bool {
    guard !text.isEmpty else { return true }
    guard let input = (firstResponder() ?? lastTextInputResponder) as? UIKeyInput else { return false }
    input.insertText(text)
    return true
}

/// 主动收起软键盘:对所有活动窗口 endEditing(true),让当前 first responder resign。
func dismissKeyboard() -> Bool {
    var didEnd = false
    for window in activeWindows() {
        if window.endEditing(true) {
            didEnd = true
        }
    }
    return didEnd
}

func dispatchKey(_ key: String) -> Bool {
    guard let input = (firstResponder() ?? lastTextInputResponder) as? UIKeyInput else { return false }
    switch key {
    case "backspace":
        input.deleteBackward()
        return true
    case "enter":
        input.insertText("\n")
        return true
    default:
        return false
    }
}

func firstResponder() -> UIResponder? {
    for window in activeWindows() {
        if let responder = firstResponder(in: window) {
            return responder
        }
    }
    return nil
}

func firstResponder(in view: UIView) -> UIResponder? {
    if view.isFirstResponder { return view }
    for child in view.subviews {
        if let responder = firstResponder(in: child) {
            return responder
        }
    }
    return nil
}

func nearestTextInput(from view: UIView?) -> UIResponder? {
    var current = view
    while let node = current {
        if node is UIKeyInput {
            return node
        }
        current = node.superview
    }
    return nil
}

func runtimeId(_ view: UIView) -> String {
    "@ios-\(objectOid(view))"
}

func objectOid(_ object: AnyObject) -> Int {
    let key = ObjectIdentifier(object)
    if let oid = objectOidMap[key] {
        return oid
    }
    let oid = nextObjectOid
    nextObjectOid += 1
    objectOidMap[key] = oid
    return oid
}

func iosTextLineHeight(_ label: UILabel?) -> Double? {
    guard let label else { return nil }
    if let attributed = label.attributedText,
       attributed.length > 0,
       let style = attributed.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as? NSParagraphStyle,
       style.minimumLineHeight > 0 {
        return round2(Double(style.minimumLineHeight))
    }
    return round2(Double(label.font.lineHeight))
}

func iosTextLineSpacing(_ label: UILabel?) -> Double? {
    guard let label,
          let attributed = label.attributedText,
          attributed.length > 0,
          let style = attributed.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as? NSParagraphStyle,
          style.lineSpacing > 0 else { return nil }
    return round2(Double(style.lineSpacing))
}

// Custom UILabel subclasses may override textRect(forBounds:limitedToNumberOfLines:)
// or sizeThatFits(_:) with implementations that crash (e.g. XYExpandableLabel in
// xiaohongshu). Skip text-metric calculations when the override is non-standard.
private let _baseTextRectIMP: IMP? = class_getMethodImplementation(
    UILabel.self, #selector(UILabel.textRect(forBounds:limitedToNumberOfLines:)))

private func textRectOverridden(by label: UILabel) -> Bool {
    guard let base = _baseTextRectIMP else { return true }
    return class_getMethodImplementation(
        type(of: label), #selector(UILabel.textRect(forBounds:limitedToNumberOfLines:))) != base
}

func iosTextLineCount(_ label: UILabel) -> Int {
    guard let font = label.font, label.bounds.width > 0 else { return 0 }
    if textRectOverridden(by: label) { return 0 }
    let lineHeight = font.lineHeight
    guard lineHeight > 0 else { return 0 }
    var rect = CGRect.zero
    guard CWTextRectSafely(label, CGRect(x: 0, y: 0, width: label.bounds.width, height: .greatestFiniteMagnitude), 0, &rect) else { return 0 }
    return max(1, Int((rect.height / lineHeight).rounded()))
}

func iosTextTruncated(_ label: UILabel) -> Bool {
    guard label.bounds.width > 0, label.bounds.height > 0 else { return false }
    if textRectOverridden(by: label) { return false }
    var fitSize = CGSize.zero
    guard CWSizeThatFitsSafely(label, CGSize(width: label.bounds.width, height: .greatestFiniteMagnitude), &fitSize) else { return false }
    return fitSize.height > label.bounds.height + 1
}

func iosTextInnerBounds(_ label: UILabel) -> (x: Double, y: Double, w: Double, h: Double)? {
    guard label.bounds.width > 0, label.bounds.height > 0 else { return nil }
    if textRectOverridden(by: label) { return nil }
    var textRect = CGRect.zero
    guard CWTextRectSafely(label, label.bounds, label.numberOfLines, &textRect) else { return nil }
    let absRect = label.convert(textRect, to: nil)
    return (
        x: round2(Double(absRect.origin.x)),
        y: round2(Double(absRect.origin.y)),
        w: round2(Double(absRect.size.width)),
        h: round2(Double(absRect.size.height))
    )
}

// MARK: - hitTestAndHighlightAtPoint

/// Build an annotation entry dictionary for a view, matching the protocol's
/// `HitTestAndHighlightAtPointResult.target` / `hitStack[]` shape.
private func hitTestAnnotationEntry(for view: UIView) -> HitTestAnnotationEntry {
    let absoluteFrame = view.convert(view.bounds, to: nil)
    let text = (view as? UILabel)?.text
        ?? (view as? UITextField)?.text
        ?? (view as? UITextView)?.text
        ?? (view as? UIButton)?.titleLabel?.text
    let truncatedText = text
    return HitTestAnnotationEntry(
        runtimeId: runtimeId(view),
        nativeOid: objectOid(view),
        className: simpleClassName(for: view),
        frame: HitFramePayload(
            x: round2(Double(absoluteFrame.origin.x)),
            y: round2(Double(absoluteFrame.origin.y)),
            w: round2(Double(absoluteFrame.size.width)),
            h: round2(Double(absoluteFrame.size.height))
        ),
        text: truncatedText,
        accessibilityId: view.accessibilityIdentifier
    )
}

private struct SemanticTarget {
    let view: UIView
    let entry: HitTestAnnotationEntry
}

/// Pick the best interactive target from the hit stack.
/// If the deepest view is a leaf (UILabel / UIImageView) and its parent is a UIControl,
/// prefer the parent. Otherwise walk up looking for the first UIControl.
private func selectSemanticTargetForAnnotation(hitStack: [HitTestAnnotationEntry], rootView: UIView) -> SemanticTarget {
    // hitStack[0] = innermost (deepest), hitStack[last] = outermost (window)
    let isLeafContent = rootView is UILabel || rootView is UIImageView
    if isLeafContent && hitStack.count >= 2 {
        let parentEntry = hitStack[1]
        if let parentOid = parentEntry.nativeOid,
           let parentView = findView(oid: parentOid),
           parentView is UIControl {
            return SemanticTarget(view: parentView, entry: parentEntry)
        }
    }
    // Walk up from innermost looking for a UIControl
    for i in 0..<hitStack.count {
        let entry = hitStack[i]
        if let oid = entry.nativeOid,
           let v = findView(oid: oid),
           v is UIControl {
            return SemanticTarget(view: v, entry: entry)
        }
    }
    // Fall back to deepest view
    return SemanticTarget(view: rootView, entry: hitStack.first ?? hitTestAnnotationEntry(for: rootView))
}

/// Draw a temporary highlight overlay on the given view using the specified hex color.
private func highlightAnnotation(view: UIView, colorHex: String, durationMs: Int) {
    guard let window = view.window ?? (view as? UIWindow) ?? activeWindows().last else {
        return
    }
    let frame = view.convert(view.bounds, to: window)
    guard frame.width > 0, frame.height > 0 else { return }

    let color = parseHexColor(colorHex) ?? UIColor(red: 91/255, green: 140/255, blue: 255/255, alpha: 1)
    let overlay = UIView(frame: frame.insetBy(dx: -2, dy: -2))
    overlay.isUserInteractionEnabled = false
    overlay.tag = ViewTreeChangeEmitter.sdkOverlayTag
    overlay.backgroundColor = color.withAlphaComponent(0.16)
    overlay.layer.borderWidth = 2
    overlay.layer.borderColor = color.cgColor
    overlay.layer.cornerRadius = 4
    overlay.layer.masksToBounds = false
    window.addSubview(overlay)

    DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(durationMs)) {
        overlay.removeFromSuperview()
    }
}

/// Parse "#RRGGBB" or "#RRGGBBAA" into a UIColor.
private func parseHexColor(_ value: String) -> UIColor? {
    let trimmed = value.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "#", with: "")
    guard trimmed.count == 6 || trimmed.count == 8 else { return nil }
    guard let hex = UInt64(trimmed, radix: 16) else { return nil }
    if trimmed.count == 6 {
        let r = CGFloat((hex >> 16) & 0xFF) / 255
        let g = CGFloat((hex >> 8) & 0xFF) / 255
        let b = CGFloat(hex & 0xFF) / 255
        return UIColor(red: r, green: g, blue: b, alpha: 1)
    } else {
        let r = CGFloat((hex >> 24) & 0xFF) / 255
        let g = CGFloat((hex >> 16) & 0xFF) / 255
        let b = CGFloat((hex >> 8) & 0xFF) / 255
        let a = CGFloat(hex & 0xFF) / 255
        return UIColor(red: r, green: g, blue: b, alpha: a)
    }
}
#endif
