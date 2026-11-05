import Foundation
#if canImport(UIKit)
import UIKit
#endif
#if canImport(AVFoundation)
import AVFoundation
#endif
#if canImport(ObjectiveC)
import ObjectiveC
#endif
#if canImport(FacetSDKObjC)
import FacetSDKObjC
#endif

public enum Facet {
    public enum StartError: Error { case pluginProfileRequiresAppRestart }
    private static let lock = NSRecursiveLock()
    private static var server: WebSocketServer?
    private static var localConfigurationState = LocalConfigurationState()
    private static var installedBuiltinPlugins: Set<FacetBuiltinPlugin>?
    #if canImport(UIKit)
    private static var lifecycleObserversInstalled = false
    #endif
    /// 是否采集「谁持有这个视图」的 ivar 溯源（planning/65）。默认开，只扫 App 自己的类：
    /// 真机实测 97 节点 0.13 ms、每次快照 +52 B（65 §4.1）。每次 full capture 生效，minimal 不采。
    public static var ivarTraceEnabled: Bool = true

    /// 实际生效的采集范围。产品只有两态，`allClasses` 是量成本上界用的内部口径，宿主 API 到不了。
    static var ivarTraceScope: IvarTraceScope { ivarTraceEnabled ? .appClasses : .off }

    public static func start(configuration: FacetConfiguration = FacetConfiguration()) throws {
        let next = try WebSocketServer(configuration: configuration)
        lock.lock()
        let selected = configuration.builtInPlugins.union([.identity])
        if let installed = installedBuiltinPlugins, installed != selected {
            lock.unlock()
            throw StartError.pluginProfileRequiresAppRestart
        }
        installedBuiltinPlugins = selected
        let previous = server
        server = next
        localConfigurationState.record(configuration)
        lock.unlock()

        previous?.stop()
        if configuration.builtInPlugins.contains(.capture) || configuration.builtInPlugins.contains(.media) { installVideoLayerCapture() }
        if configuration.builtInPlugins.contains(.debug) { applyPopupShield() }
        if configuration.builtInPlugins.contains(.webview) { installWebViewCollector() }
        if configuration.builtInPlugins.contains(.frameworks) { installVirtualViewCollectors() }
        next.start()
        installLifecycleObservers()
        // planning/32 sources.device —— 人手直接摸屏幕的触点流。必须在 server.start()
        // 之后装：推送出口是在那里注册的，早装则首批触点没有推送口，静默丢掉。
        if configuration.builtInPlugins.contains(.events) { DeviceTouchEmitter.install() }
        // planning/335 P3 —— 界面树变化信号。同样在 server.start() 之后：发送器是那里注册的。
        if configuration.builtInPlugins.contains(.events) { ViewTreeChangeEmitter.install() }
        EventStore.shared.record("facet.sdk.started", params: [
            "portStart": Int(configuration.portRange.lowerBound),
            "portEnd": Int(configuration.portRange.upperBound),
            "sdkVersion": configuration.sdkVersion
        ])
        recordLifecycle(phase: currentLifecyclePhase(), source: "sdk.start")
    }

    public static func stop() {
        lock.lock()
        let current = server
        server = nil
        lock.unlock()
        current?.stop()
    }

    /// Stop the local WebSocketServer if running. Called by RemoteConnectionManager
    /// when the remote connection is actually established.
    internal static func stopLocalIfRunning() {
        stop()
    }

    /// Restart local mode with the most recently requested local configuration.
    internal static func resumeLocal() throws {
        lock.lock()
        defer { lock.unlock() }
        try start(configuration: localConfigurationState.current)
    }

    /// Latest identifier supplied by the integrating App. Remote request handling reads
    /// this at request time so local and remote modes report the same business identity.
    internal static func currentApplicationDeviceId() -> String? {
        lock.lock()
        defer { lock.unlock() }
        return localConfigurationState.current.applicationDeviceId
    }

    internal static func currentBuiltinPlugins() -> Set<FacetBuiltinPlugin> {
        lock.lock()
        defer { lock.unlock() }
        return localConfigurationState.current.builtInPlugins
    }

    private static var appBuildId: String?

    /// 产出这个包的 CI 构建标识，进快照元数据（`app.buildId`），拿它能回到那次构建的产物（安装包、符号、
    /// 依赖清单）。由集成 App 给（例如读 MTL 写进 Info.plist 的 `build_id`）；本地构建不要设。
    /// 随时可设，下一次 `getDeviceInfo` 起生效；传 nil / 空串清掉。
    public static func setAppBuildId(_ buildId: String?) {
        let trimmed = buildId?.trimmingCharacters(in: .whitespacesAndNewlines)
        lock.lock()
        defer { lock.unlock() }
        appBuildId = trimmed?.isEmpty == false ? trimmed : nil
    }

    internal static func currentAppBuildId() -> String? {
        lock.lock()
        defer { lock.unlock() }
        return appBuildId
    }

    internal static func screenCaptureBypassEnabled() -> Bool {
        ScreenCaptureBypassController.enabled
    }

    @discardableResult
    internal static func requestScreenCaptureBypass(_ enabled: Bool) -> ConnectionBoundScreenCaptureBypassState.Snapshot {
        ScreenCaptureBypassController.setRequested(enabled)
    }

    internal static func reportScreenCaptureBypassConnection(source: String, connected: Bool) {
        ScreenCaptureBypassController.reportConnection(source: source, connected: connected)
        FacetDesignMode.reportConnection(source: source, connected: connected)
    }

    public static func mark(_ tag: String, params: [String: Any] = [:]) {
        var enriched = params
        enriched["eventType"] = "anchor"
        enriched["anchorTag"] = tag
        EventStore.shared.record(tag, params: enriched)
    }

    #if canImport(UIKit)
    public static func registerViewDataProvider(_ provider: FacetViewDataProvider) {
        ViewDataProviderRegistry.register(provider)
    }
    #endif

    public static func setLoginState(loggedIn: Bool, userId: String?) {
        var params: [String: Any] = ["loggedIn": loggedIn]
        if let userId {
            params["userId"] = userId
        }
        mark("facet.loginState", params: params)
    }

    // MARK: - Remote Connection

    /// Connect to a remote Facet server. The SDK switches from local mode (WebSocket server)
    /// to remote mode (WebSocket client). Config is persisted; app restarts within TTL auto-reconnect.
    ///
    /// - Parameters:
    ///   - host: Server hostname or IP
    ///   - port: Server port
    ///   - pairCode: One-time pair code from Command Center's Remote Launch tab
    ///   - ttl: Connection validity in seconds. After expiry, falls back to local mode.
    public static func connectRemote(host: String, port: Int, pairCode: String, ttl: TimeInterval) {
        stop()
        installVideoLayerCapture()
        RemoteConnectionManager.shared.connect(host: host, port: port, pairCode: pairCode, ttl: ttl)
        installLifecycleObservers()
        EventStore.shared.record("facet.sdk.remoteStarted", params: [
            "host": host,
            "port": port,
            "ttl": ttl
        ])
    }

    /// Disconnect from the remote server and clear persisted config.
    /// Falls back to local mode (call `start()` to re-enable).
    public static func disconnectRemote() {
        RemoteConnectionManager.shared.disconnect()
    }

    /// Handle a Remote Launch URL from the App's registered scheme handler. Both the
    /// canonical `facet://connect?...` route and integrating-App custom routes are supported.
    public static func handleRemoteURL(_ url: URL) {
        installVideoLayerCapture()
        RemoteConnectionManager.shared.handleURL(url)
        installLifecycleObservers()
    }

    private static func installLifecycleObservers() {
        #if canImport(UIKit)
        lock.lock()
        if lifecycleObserversInstalled {
            lock.unlock()
            return
        }
        lifecycleObserversInstalled = true
        lock.unlock()

        _ = NotificationCenter.default.addObserver(
            forName: UIScene.didActivateNotification,
            object: nil,
            queue: nil
        ) { _ in
            recordLifecycle(phase: "foreground", source: "sceneDidActivate")
        }
        _ = NotificationCenter.default.addObserver(
            forName: UIScene.didEnterBackgroundNotification,
            object: nil,
            queue: nil
        ) { _ in
            recordLifecycle(phase: "background", source: "sceneDidEnterBackground")
        }
        // 188 §4.4 L1 — 失活信号：系统弹窗会让 App inactive 但不 background，
        // 这是 device plane 拿不到、只有进程内才有的线索。
        // 台前调度下 activationState 会说谎，先把事件事实层装上——它是
        // facetSceneStateName / facetHasForegroundScene / keyWindowSceneActivationState
        // 三处判据的纠正来源，装晚了这三处在启动初期会读到未纠正的值。
        FacetSceneLifecycleFacts.install()
        AlertSignalEmitter.install()
        // 键盘 frame 的权威出处（planning/310）。只做增强：拿不到就退回窗口扫描，
        // 合成节点照样上报，只是把 frame 标成「重建的」而不是「证出来的」。
        KeyboardFrameNotification.install()
        #endif
    }

    private static func applyPopupShield() {
        #if canImport(UIKit)
        let callback: @convention(c) (UnsafePointer<CChar>) -> Void = { kind in
            PopupShieldToast.handleInterception(kind: String(cString: kind))
        }
        FacetPopupShieldSetInterceptCallback(callback)
        // 188 §4.4.1 #2 —— 同一套 swizzle 两用：拦截时 deny（上面的 callback），
        // 放行时发预告信号，让 device plane 知道「哪一类权限弹窗要出现了」。
        let signal: @convention(c) (UnsafePointer<CChar>) -> Void = { kind in
            AlertSignalEmitter.emit(reason: "permission-api:" + String(cString: kind))
        }
        FacetPopupShieldSetPermissionSignalCallback(signal)
        FacetPopupShieldApplyPersistedConfig()
        #endif
    }

    private static func installVideoLayerCapture() {
        #if canImport(UIKit) && canImport(AVFoundation) && canImport(ObjectiveC)
        VideoLayerFramePatcher.install()
        #endif
    }

    #if canImport(UIKit) && canImport(WebKit)
    private static var webViewCollectorInstalled = false
    #endif

    /// Register the core WKWebView DOM collector once (see planning/172). Idempotent.
    private static func installWebViewCollector() {
        #if canImport(UIKit) && canImport(WebKit)
        lock.lock()
        defer { lock.unlock() }
        guard !webViewCollectorInstalled else { return }
        webViewCollectorInstalled = true
        CollectorRegistry.shared.register(WebViewTreeCollector())
        #endif
    }

    #if canImport(UIKit)
    private static var virtualViewCollectorInstalled = false
    #endif

    /// Install the optional Virtual View collector adapter without linking the API module at build time.
    private static func installVirtualViewCollectors() {
        #if canImport(UIKit)
        lock.lock()
        defer { lock.unlock() }
        guard !virtualViewCollectorInstalled else { return }
        let adapters = FacetVirtualViewCollectorFactoryCreateAll().map(VirtualViewTreeCollector.init)
        guard !adapters.isEmpty else { return }
        do {
            try CollectorRegistry.shared.registerAll(adapters)
            virtualViewCollectorInstalled = true
        } catch {
            NSLog("[FacetVirtualView] collector factory installation failed: %@", String(describing: error))
        }
        #endif
    }

    private static func currentLifecyclePhase() -> String {
        #if canImport(UIKit)
        return facetSnapshotAppState()
        #else
        return "foreground"
        #endif
    }

    private static func recordLifecycle(phase: String, source: String) {
        EventStore.shared.record("facet.lifecycle", params: [
            "phase": phase,
            "source": source
        ])
    }

}

struct LocalConfigurationState {
    private(set) var current: FacetConfiguration

    init(initial: FacetConfiguration = FacetConfiguration()) {
        current = initial
    }

    mutating func record(_ configuration: FacetConfiguration) {
        current = configuration
    }
}
