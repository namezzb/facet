import Foundation

/// SDK 远程连接 WebSocket 客户端。
///
/// 主动连接远程 server 的 `/sdk-relay` endpoint，连接方向与 WebSocketServer 相反。
/// 协议完全相同：server 发 request，SDK 处理后返回 response。
///
/// 使用 URLSessionWebSocketTask 实现（比 NWConnection 简单，不需要手动 WS upgrade）。
final class WebSocketClient {
    private let url: URL
    private let pairCode: String?
    private var relayToken: String?
    private let sdkVersion: Int
    private let requestPlugins: NativeRequestPlugins
    private let host: String
    private let port: Int
    private let queue = DispatchQueue(label: "com.facet.sdk.ws-client")
    private let screenCaptureBypassConnectionSource = "remote-websocket:\(UUID().uuidString)"

    private var task: URLSessionWebSocketTask?
    private var session: URLSession?
    private var stopped = false
    private var handshakeComplete = false
    private var liveViewSession: LiveViewSession?
    private var jpegLiveViewSession: JpegLiveViewSession?
    private(set) var isConnected: Bool = false

    var onConnectionChange: ((Bool) -> Void)?
    var onRelayTokenReceived: ((String) -> Void)?
    var onAuthenticationRejected: ((Int, String) -> Void)?

    private let wsScheme: String?
    private let basePath: String?

    init?(host: String, port: Int, pairCode: String?, relayToken: String?, sdkVersion: Int, wsScheme: String? = nil, basePath: String? = nil) {
        guard pairCode != nil || relayToken != nil else { return nil }
        self.host = host
        self.port = port
        self.pairCode = pairCode
        self.relayToken = relayToken
        self.sdkVersion = sdkVersion
        self.requestPlugins = NativeRequestPlugins(enabled: Facet.currentBuiltinPlugins())
        self.wsScheme = wsScheme
        self.basePath = basePath

        guard let url = Self.buildUrl(host: host, port: port, pairCode: pairCode, relayToken: relayToken, wsScheme: wsScheme, basePath: basePath) else {
            EventStore.shared.record("facet.remote.invalidURL", params: [
                "host": host,
                "port": port
            ])
            return nil
        }
        self.url = url
    }

    private static func buildUrl(host: String, port: Int, pairCode: String?, relayToken: String?, wsScheme: String? = nil, basePath: String? = nil) -> URL? {
        var components = URLComponents()
        components.scheme = wsScheme ?? (port == 443 ? "wss" : "ws")
        components.host = host
        components.port = port
        components.path = (basePath ?? "") + "/sdk-relay"
        var items = [
            URLQueryItem(name: "platform", value: "ios"),
            URLQueryItem(name: "stableDeviceId", value: StableDeviceId.get()),
        ]
        if let pairCode = pairCode {
            items.append(URLQueryItem(name: "pairCode", value: pairCode))
        } else if let relayToken = relayToken {
            items.append(URLQueryItem(name: "relayToken", value: relayToken))
        }
        components.queryItems = items
        return components.url
    }

    /// 在各推送源 `EventSenderRegistry` 里的注册名（每个实例一份）。
    private lazy var senderOwner = "ws-client-\(ObjectIdentifier(self).hashValue)"

    func start() {
        stopped = false
        #if canImport(UIKit) && canImport(AVFoundation) && canImport(ObjectiveC)
        if requestPlugins.enabled.contains(.capture) || requestPlugins.enabled.contains(.media) { VideoLayerFramePatcher.install() }
        #endif
        let broadcast: (String, [String: Any]) -> Void = { [weak self] eventName, payload in
            guard let self else { return }
            let envelope: [String: Any] = ["type": "event", "event": eventName, "data": payload]
            if let data = try? JSONSerialization.data(withJSONObject: envelope) {
                self.sendRaw(data)
            }
        }
        // 同 WebSocketServer：按 owner 注册，本地服务端可能同时在线，不能互相覆盖。
        registerEventSenders(owner: senderOwner, broadcast)
        connect()
    }

    func stop() {
        stopped = true
        unregisterEventSenders(owner: senderOwner)
        updateConnected(false)
        _ = liveViewSession?.stop()
        liveViewSession = nil
        _ = jpegLiveViewSession?.stop()
        jpegLiveViewSession = nil
        task?.cancel(with: .goingAway, reason: nil)
        task = nil
        session?.invalidateAndCancel()
        session = nil
    }

    // MARK: - Connection

    private func connect() {
        guard !stopped else { return }

        let connectUrl: URL
        if handshakeComplete, let relayToken = relayToken {
            connectUrl = Self.buildUrl(host: host, port: port, pairCode: nil, relayToken: relayToken, wsScheme: wsScheme, basePath: basePath) ?? url
        } else {
            connectUrl = url
        }

        let config = URLSessionConfiguration.default
        config.waitsForConnectivity = true
        session = URLSession(configuration: config)

        let wsTask = session!.webSocketTask(with: connectUrl)
        self.task = wsTask
        wsTask.resume()

        receiveLoop()
        EventStore.shared.record("facet.remote.connecting", params: ["url": connectUrl.absoluteString])
    }

    private func receiveLoop() {
        guard let task = task, !stopped else { return }

        task.receive { [weak self] result in
            guard let self = self, !self.stopped else { return }

            switch result {
            case .success(let message):
                self.handleMessage(message)
                // Continue receiving
                self.receiveLoop()

            case .failure(let error):
                let closeCode = task.closeCode.rawValue
                let closeReason = task.closeReason
                    .flatMap { String(data: $0, encoding: .utf8) } ?? ""

                if RemoteConnectionClosePolicy.shouldClearCredentials(code: closeCode) {
                    let eventName = closeCode == RemoteConnectionClosePolicy.userDisconnected
                        ? "facet.remote.disconnectedByServer"
                        : "facet.remote.authenticationRejected"
                    EventStore.shared.record(eventName, params: [
                        "host": self.host,
                        "port": self.port,
                        "code": closeCode,
                        "reason": closeReason
                    ])
                    self.stopped = true
                    self.updateConnected(false, showToast: false)
                    self.onAuthenticationRejected?(closeCode, closeReason)
                    return
                }

                if !RemoteConnectionClosePolicy.shouldReconnect(code: closeCode) {
                    EventStore.shared.record("facet.remote.localPreferred", params: [
                        "reason": closeReason.isEmpty ? "local-preferred" : closeReason
                    ])
                    self.stopped = true
                    self.updateConnected(false)
                    return
                }

                EventStore.shared.record("facet.remote.error", params: [
                    "error": error.localizedDescription
                ])
                self.updateConnected(false)

                // Reconnect with backoff if not stopped
                if !self.stopped {
                    self.scheduleReconnect()
                }
            }
        }
    }

    private func scheduleReconnect() {
        guard !stopped, relayToken != nil else { return }
        queue.asyncAfter(deadline: .now() + 3) { [weak self] in
            guard let self = self, !self.stopped else { return }
            self.task?.cancel()
            self.session?.invalidateAndCancel()
            self.handshakeComplete = true
            self.connect()
        }
    }

    private func updateConnected(_ connected: Bool, showToast: Bool = true) {
        guard isConnected != connected else { return }
        isConnected = connected
        Facet.reportScreenCaptureBypassConnection(
            source: screenCaptureBypassConnectionSource,
            connected: connected
        )
        if showToast {
            ConnectionToast.show(connected: connected, mode: .remote(host: url.host))
        }
        onConnectionChange?(connected)
    }

    // MARK: - Message Handling

    private func handleMessage(_ message: URLSessionWebSocketTask.Message) {
        switch message {
        case .string(let text):
            guard let data = text.data(using: .utf8) else { return }

            if !handshakeComplete, pairCode != nil {
                if handlePairResult(data) { return }
            }

            if !isConnected {
                updateConnected(true)
                EventStore.shared.record("facet.remote.connected", params: ["url": url.absoluteString])
            }
            handleTextMessage(data)
        case .data(let data):
            handleBinaryMessage(data)
        @unknown default:
            break
        }
    }

    private func handlePairResult(_ data: Data) -> Bool {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              json["type"] as? String == "pairResult",
              let token = json["relayToken"] as? String else { return false }

        self.relayToken = token
        self.handshakeComplete = true
        onRelayTokenReceived?(token)

        let ack = try? JSONSerialization.data(withJSONObject: ["type": "pairAck"])
        if let ack = ack, let text = String(data: ack, encoding: .utf8) {
            task?.send(.string(text)) { _ in }
        }

        updateConnected(true)
        EventStore.shared.record("facet.remote.paired", params: ["url": url.absoluteString])
        return true
    }

    private func handleTextMessage(_ data: Data) {
        do {
            let request = try MessageCodec.decodeRequest(data)
            guard request.type == "request" else {
                try sendError(tag: request.tag, code: "E_BAD_MESSAGE", message: "expected request")
                return
            }

            if let error = requestPlugins.rejection(for: request) { sendRaw(error); return }
            // LiveView methods need special handling (transport-specific session management)
            switch request.method {
            case "startLiveView":
                handleStartLiveView(request: request, rawData: data)
            case "stopLiveView":
                handleStopLiveView(request: request, rawData: data)
            case "requestKeyframe":
                liveViewSession?.requestKeyframe()
                try send(tag: request.tag, result: OkResult(ok: true))
            case "updateLiveView":
                handleUpdateLiveView(request: request, rawData: data)
            case "readConsoleLogs":
                RequestHandler.dispatchConsoleLogRead(request: request, rawData: data, plugins: requestPlugins) { [weak self] response in
                    self?.sendRaw(response)
                }
            case "getViewScreenshots":
                let dispatch = RequestHandler.dispatchViewScreenshots(request: request, rawData: data, plugins: requestPlugins)
                sendRaw(dispatch.response)
                for event in dispatch.events {
                    try? sendEvent(name: "viewScreenshot", data: event)
                }
            default:
                // All other methods go through the shared RequestHandler
                let response = RequestHandler.dispatch(
                    request: request,
                    rawData: data,
                    sdkVersion: sdkVersion,
                    plugins: requestPlugins
                )
                sendRaw(response)
            }
        } catch {
            let tag = (try? MessageCodec.decodeRequest(data).tag) ?? 0
            try? sendError(tag: tag, code: "E_JSON_DECODE", message: error.localizedDescription)
        }
    }

    private func handleBinaryMessage(_ data: Data) {
        // Binary frames from server are not expected in current protocol
        EventStore.shared.record("facet.remote.unexpectedBinary", params: [
            "size": data.count
        ])
    }

    // MARK: - LiveView Management

    private func handleStartLiveView(request: WsRequest, rawData: Data) {
        _ = liveViewSession?.stop()
        liveViewSession = nil
        _ = jpegLiveViewSession?.stop()
        jpegLiveViewSession = nil

        let sessionId = UUID().uuidString
        let params = requestParams(from: rawData)
        let codec = (params["codec"] as? String)?.lowercased()
        if codec != "h264" {
            let session = JpegLiveViewSession(
                fps: intParam(params, key: "fps", defaultValue: 5, minValue: 1, maxValue: 10),
                quality: intParam(params, key: "quality", defaultValue: 75, minValue: 1, maxValue: 100),
                maxSize: intParam(params, key: "maxSize", defaultValue: 1280, minValue: 0, maxValue: 7680),
                sendFrame: { [weak self] frame in
                    try? self?.sendEvent(name: "liveViewFrame", data: frame)
                },
                sendState: { [weak self] state in
                    try? self?.sendEvent(name: "liveViewState", data: state)
                }
            )
            guard session.start(sessionId: sessionId) else {
                try? sendError(tag: request.tag, code: "E_LIVEVIEW_START_FAILED", message: "failed to start JPEG live view")
                return
            }
            jpegLiveViewSession = session
            EventStore.shared.record("facet.liveView.started", params: [
                "sessionId": sessionId,
                "streamBackend": "uikit-render",
                "codec": "jpeg",
                "transport": "remote"
            ])
            try? send(tag: request.tag, result: StartLiveViewResult(
                ok: true, sessionId: sessionId,
                streamBackend: "uikit-render", codec: "jpeg",
                capabilities: ["hotMaxSize"]
            ))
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
            sendBinary: { [weak self] payload in
                self?.sendBinary(payload)
            },
            sendState: { [weak self] state in
                try? self?.sendEvent(name: "liveViewState", data: state)
            }
        )
        #if canImport(UIKit) && canImport(VideoToolbox)
        session.timestampOverlayEnabled = tsEnabled
        session.timestampPrecision = tsPrecision
        #endif

        guard session.start(sessionId: sessionId) else {
            try? sendError(tag: request.tag, code: "E_LIVEVIEW_START_FAILED", message: "failed to start H.264 encoder")
            return
        }

        liveViewSession = session
        EventStore.shared.record("facet.liveView.started", params: [
            "sessionId": sessionId,
            "streamBackend": "uikit-render",
            "codec": "h264",
            "transport": "remote"
        ])
        try? send(tag: request.tag, result: StartLiveViewResult(
            ok: true, sessionId: sessionId,
            streamBackend: "uikit-render", codec: "h264",
            capabilities: ["hotMaxSize", "hotBitrate"]
        ))
    }

    private func handleStopLiveView(request: WsRequest, rawData: Data) {
        let framesSent = (liveViewSession?.stop() ?? 0) + (jpegLiveViewSession?.stop() ?? 0)
        liveViewSession = nil
        jpegLiveViewSession = nil
        EventStore.shared.record("facet.liveView.stopped", params: requestParams(from: rawData))
        try? send(tag: request.tag, result: StopLiveViewResult(ok: true, framesSent: framesSent))
    }

    private func handleUpdateLiveView(request: WsRequest, rawData: Data) {
        let params = requestParams(from: rawData)
        let fps = params.keys.contains("fps") ? intParam(params, key: "fps", defaultValue: 30, minValue: 1, maxValue: 60) : nil
        let enableReplayKit = params.keys.contains("captureMode") ? (params["captureMode"] as? String) == "system-screen" : nil
        let maxSize = params.keys.contains("maxSize") ? intParam(params, key: "maxSize", defaultValue: 0, minValue: 0, maxValue: 7680) : nil
        let bitrate = params.keys.contains("bitrate") ? intParam(params, key: "bitrate", defaultValue: 4_000_000, minValue: 250_000, maxValue: 20_000_000) : nil
        let quality = params.keys.contains("quality") ? intParam(params, key: "quality", defaultValue: 75, minValue: 1, maxValue: 100) : nil
        let overlay = params.keys.contains("overlay") ? params["overlay"] as? [String: Any] : nil
        _ = liveViewSession?.update(fps: fps, enableReplayKit: enableReplayKit, maxSize: maxSize, bitrate: bitrate, overlay: overlay)
        _ = jpegLiveViewSession?.update(fps: fps, maxSize: maxSize, quality: quality)
        EventStore.shared.record("facet.liveView.updated", params: [
            "fps": fps ?? NSNull(),
            "captureMode": params["captureMode"] ?? NSNull(),
            "maxSize": maxSize ?? NSNull(),
            "bitrate": bitrate ?? NSNull(),
            "transport": "remote"
        ])
        try? send(tag: request.tag, result: OkResult(ok: true))
    }

    // MARK: - Send Helpers

    private func send<Result: Encodable>(tag: Int, result: Result) throws {
        let data = try MessageCodec.encodeResponse(tag: tag, result: result)
        sendRaw(data)
    }

    private func sendError(tag: Int, code: String, message: String) throws {
        let data = try MessageCodec.encodeError(tag: tag, code: code, message: message)
        sendRaw(data)
    }

    private func sendEvent<DataPayload: Encodable>(name: String, data: DataPayload) throws {
        let payload = try MessageCodec.encodeEvent(event: name, data: data)
        sendRaw(payload)
    }

    private func sendRaw(_ data: Data) {
        guard let task = task, task.state == .running else { return }
        guard let text = String(data: data, encoding: .utf8) else { return }
        task.send(.string(text)) { error in
            if let error = error {
                EventStore.shared.record("facet.remote.sendError", params: [
                    "error": error.localizedDescription
                ])
            }
        }
    }

    private func sendBinary(_ data: Data) {
        guard let task = task, task.state == .running else { return }
        task.send(.data(data)) { error in
            if let error = error {
                EventStore.shared.record("facet.remote.binarySendError", params: [
                    "error": error.localizedDescription
                ])
            }
        }
    }
}

enum RemoteConnectionClosePolicy {
    static let localPreferred = 4001
    static let userDisconnected = 4002
    static let authenticationRejected = 4003

    static func shouldReconnect(code: Int) -> Bool {
        code != localPreferred && code != userDisconnected && code != authenticationRejected
    }

    static func shouldClearCredentials(code: Int) -> Bool {
        code == userDisconnected || code == authenticationRejected
    }
}
