import Foundation
#if canImport(UIKit)
import UIKit
#endif
#if canImport(UserNotifications)
import UserNotifications
#endif

/// Shared request dispatch logic — called by both WebSocketServer (local mode) and
/// WebSocketClient (remote mode). Encapsulates all the "handle method X" business logic
/// so it's transport-agnostic.
///
/// LiveView is NOT handled here — it requires transport-specific session/connection
/// management and stays in the transport layer.
enum RequestHandler {

    /// Dispatch a decoded request to the appropriate handler.
    /// Returns either a success response Data or an error response Data.
    static func dispatch(
        request: WsRequest,
        rawData: Data,
        sdkVersion: Int,
        performAlertGate: Bool = true
    ) -> Data {
        // 188 §4.5 L2 — 请求闸门：会被弹层干扰的方法执行前先处置一次。
        // 与 device plane 同语义；规则集为空时短路，不碰视图树。
        if performAlertGate {
            gateIfNeeded(method: request.method)
        }

        do {
            switch request.method {
            case "getDeviceInfo":
                return try encode(
                    tag: request.tag,
                    result: makeDeviceInfo(
                        sdkVersion: sdkVersion,
                        applicationDeviceId: Facet.currentApplicationDeviceId()
                    )
                )
            case "getScreenshot":
                return try encode(tag: request.tag, result: makeScreenshot())
            case "getHierarchySnapshot":
                return try encode(tag: request.tag, result: makeHierarchySnapshot())
            case "getViewDetail":
                return try encode(tag: request.tag, result: handleGetViewDetail(params: requestParams(from: rawData)))
            case "getViewScreenshots":
                return try makeViewScreenshotsDispatch(request: request, rawData: rawData).response
            case "rawCommand":
                let result = handleRawCommand(params: requestParams(from: rawData))
                EventStore.shared.record("facet.rawCommand", params: [
                    "command": result.command,
                    "contentType": result.contentType
                ])
                return try encode(tag: request.tag, result: result)
            case "inputCommand":
                return try encode(tag: request.tag, result: handleInputCommand(rawData))
            case "setOrientation":
                let params = requestParams(from: rawData)
                guard let orientation = RequestedSceneOrientation.parse(params["orientation"]) else {
                    return try encodeError(
                        tag: request.tag,
                        code: "E_BAD_ORIENTATION",
                        message: "orientation must be portrait or landscape"
                    )
                }
                return try encode(tag: request.tag, result: SceneOrientationController.request(orientation))
            case "selectView":
                let params = requestParams(from: rawData)
                let result = handleSelectView(params: params)
                EventStore.shared.record("facet.selectView", params: [
                    "success": result.ok,
                    "cleared": result.cleared ?? false,
                    "runtimeId": result.selected?.runtimeId ?? "",
                    "oid": result.selected?.oid ?? 0
                ])
                return try encode(tag: request.tag, result: result)
            case "setTouchVisualizer":
                let result = handleSetTouchVisualizer(params: requestParams(from: rawData))
                EventStore.shared.record("facet.touchVisualizer.updated", params: [
                    "enabled": result.enabled,
                    "mode": result.mode
                ])
                return try encode(tag: request.tag, result: result)
            case "drawTouchVisualizer":
                // 只画不注入（planning/243 §4.5）：输入走了设备面（DeviceKit / host-capture）时
                // SDK 看不到那一笔，server 于是另发这一条 —— 设备端触点不再依赖
                // 「输入恰好走 SDK 腿」。走同一个 showTouchVisualizer，两条路画出来必然一致。
                let drawParams = requestParams(from: rawData)
                guard let command = drawParams["command"] as? [String: Any],
                      let kind = command["kind"] as? String else {
                    return try encodeDict(tag: request.tag, dict: ["ok": false, "error": "command required"])
                }
                let source = (drawParams["source"] as? String) ?? "agent"
                #if canImport(UIKit)
                // 这条路的坐标是注入用的**整屏**坐标，绘制层按 window 坐标画：先换过来，
                // 否则 App 不占满屏（台前调度 / Split View / 兼容窗口）时触点偏一个窗口原点。
                DispatchQueue.main.async {
                    showTouchVisualizer(kind: kind, command: touchVisualizerCommandInWindow(command), source: source)
                }
                #endif
                return try encode(tag: request.tag, result: ["ok": true])
            case "setDeviceTouchMute":
                // 注入前的「别把接下来这几下当人手」招呼。见 DeviceTouchEmitter.mute。
                let ms = (requestParams(from: rawData)["durationMs"] as? Double) ?? 0
                DeviceTouchEmitter.mute(forMilliseconds: ms)
                return try encode(tag: request.tag, result: ["ok": true])
            case "getEvents":
                let params = requestParams(from: rawData)
                return try encode(tag: request.tag, result: EventsResult(events: EventStore.shared.list(sinceEventId: params["sinceEventId"] as? String)))
            case "getAlertWatcher":
                return try encodeDict(tag: request.tag, dict: AppAlertWatcher.statePayload())
            case "setAlertWatcher":
                let params = requestParams(from: rawData)
                let raw = params["config"] as? [String: Any] ?? params
                do {
                    AppAlertWatcher.shared.update(try AppAlertWatcherConfig.parse(raw))
                } catch let error as WatcherSelectorError {
                    // 规则非法必须报出来；静默接受会让调用方以为规则生效而实际没有。
                    return try encodeError(tag: request.tag, code: error.code, message: error.message)
                }
                EventStore.shared.record("facet.alertWatcher.updated", params: [
                    "enabled": AppAlertWatcher.shared.config.enabled,
                    "rules": AppAlertWatcher.shared.config.rules.count,
                ])
                return try encodeDict(tag: request.tag, dict: AppAlertWatcher.statePayload())
            case "handleAlertWatcher":
                // 188 —— 「现在就扫一遍」。给「启动测试前先清场」用：屏幕上早就挂着的弹层
                // 不产生任何新事件，L1 信号帮不上，闸门也要等下一条命令。
                // 与闸门共用 handleIfNeeded()，判别与 strict 语义完全一致。
                // trigger 由发起方（server）随请求给：设备只知道「扫一遍」，
                // 是清场还是信号确认只有调用方清楚。存进记录，`lastHandled` 才看得到。
                let trigger = requestParams(from: rawData)["trigger"] as? String
                let handled = AppAlertWatcher.shared.handleIfNeeded(trigger: trigger)
                return try encodeDict(tag: request.tag, dict: [
                    "handled": handled.map(\.asDictionary),
                ])
            case "getPopupShield":
                return try encode(tag: request.tag, result: PopupShieldResponse(ok: true, config: PopupShieldStore.get()))
            case "setPopupShield":
                let params = requestParams(from: rawData)
                let config = params["config"] as? [String: Any] ?? params
                let merged = PopupShieldStore.set(config)
                EventStore.shared.record("facet.popupShield.updated", params: ["enabled": merged.enabled])
                return try encode(tag: request.tag, result: PopupShieldResponse(ok: true, config: merged))
            case "getWindowSecureBypass":
                return try encode(
                    tag: request.tag,
                    result: ScreenCaptureBypassResponse(
                        ok: true,
                        enabled: Facet.screenCaptureBypassEnabled()
                    )
                )
            case "setWindowSecureBypass":
                let params = requestParams(from: rawData)
                guard let enabled = strictBoolean(params["enabled"]) else {
                    return try encodeError(
                        tag: request.tag,
                        code: "E_WINDOW_SECURE_BYPASS_BAD_CONFIG",
                        message: "params.enabled must be a boolean"
                    )
                }
                let snapshot = Facet.requestScreenCaptureBypass(enabled)
                EventStore.shared.record("facet.screenCaptureBypass.updated", params: [
                    "requested": snapshot.requested,
                    "enabled": snapshot.effective,
                ])
                return try encode(
                    tag: request.tag,
                    result: ScreenCaptureBypassResponse(ok: true, enabled: snapshot.effective)
                )
            case "setDesignMode":
                // planning 315：每个 core 持有一份带期限的租约（holder = 那个 core），任何一份还在且有控制连接就开着；
                // 最后一条连接断开即关。
                let params = requestParams(from: rawData)
                guard let on = strictBoolean(params["on"]),
                      let holder = params["holder"] as? String, !holder.isEmpty,
                      let ttlMs = (params["ttlMs"] as? NSNumber)?.doubleValue, ttlMs > 0 else {
                    return try encodeError(tag: request.tag, code: "E_DESIGN_MODE_BAD_PARAMS", message: "params need on (boolean), holder (string), ttlMs (> 0)")
                }
                let effective = FacetDesignMode.request(on, holder: holder, ttlMs: ttlMs)
                EventStore.shared.record("facet.designMode.updated", params: ["requested": on, "holder": holder, "effective": effective])
                return try encodeDict(tag: request.tag, dict: ["on": effective])
            case "setConsoleCapture":
                let enabled = (requestParams(from: rawData)["enabled"] as? Bool) ?? false
                return try encode(tag: request.tag, result: ConsoleCapture.shared.setEnabled(enabled))
            case "readConsoleLogs":
                let params = requestParams(from: rawData)
                let afterSequence = uint64Param(params["afterSequence"]) ?? 0
                let limit = min(max((params["limit"] as? Int) ?? 200, 1), 1_000)
                return try encode(
                    tag: request.tag,
                    result: ConsoleCapture.shared.read(afterSequence: afterSequence, limit: limit)
                )
            case "devicePluginListCapabilities":
                return try encodeDict(tag: request.tag, dict: [
                    "capabilities": DevicePluginRuntime.shared.listCapabilities()
                ])
            case "devicePluginInvoke":
                return handleDevicePluginInvoke(tag: request.tag, params: requestParams(from: rawData))
            case "devicePluginCancel":
                return handleDevicePluginCancel(tag: request.tag, params: requestParams(from: rawData))
            case "devicePluginSubscribe":
                return handleDevicePluginSubscribe(tag: request.tag, params: requestParams(from: rawData))
            case "devicePluginUnsubscribe":
                return handleDevicePluginUnsubscribe(tag: request.tag, params: requestParams(from: rawData))
            default:
                return try encodeError(tag: request.tag, code: "E_UNKNOWN_METHOD", message: "unknown method: \(request.method)")
            }
        } catch {
            return (try? encodeError(tag: request.tag, code: "E_HANDLER", message: error.localizedDescription))
                ?? Data()
        }
    }

    /// Runs the common alert gate for a transport-specific request before it handles the request itself.
    static func gateIfNeeded(method: String) {
        if AppAlertWatcher.shared.shouldGate(method: method) {
            AppAlertWatcher.shared.handleIfNeeded(trigger: "gate")
        }
    }

    /// Encodes a native view-screenshot response and its side-effect events from one capture pass.
    /// Both transports need to write the events themselves, but must not render the requested views twice.
    static func dispatchViewScreenshots(request: WsRequest, rawData: Data) -> (response: Data, events: [ViewScreenshotEventPayload]) {
        gateIfNeeded(method: request.method)
        do {
            return try makeViewScreenshotsDispatch(request: request, rawData: rawData)
        } catch {
            return (
                response: (try? encodeError(tag: request.tag, code: "E_HANDLER", message: error.localizedDescription)) ?? Data(),
                events: []
            )
        }
    }

    private static func makeViewScreenshotsDispatch(request: WsRequest, rawData: Data) throws -> (response: Data, events: [ViewScreenshotEventPayload]) {
        let events = handleGetViewScreenshots(params: requestParams(from: rawData))
        return (
            response: try encode(tag: request.tag, result: GetViewScreenshotsResult(accepted: true, totalCount: events.count)),
            events: events
        )
    }

    /// Returns true if the method is handled by RequestHandler (i.e., not LiveView).
    static func isHandled(_ method: String) -> Bool {
        switch method {
        case "getDeviceInfo", "getScreenshot", "getHierarchySnapshot",
             "getViewDetail", "getViewScreenshots", "rawCommand",
             "inputCommand", "setOrientation", "selectView", "setTouchVisualizer",
             "drawTouchVisualizer", "setDeviceTouchMute",
             "getEvents", "getAlertWatcher", "setAlertWatcher", "handleAlertWatcher",
             "getPopupShield", "setPopupShield",
             "getWindowSecureBypass", "setWindowSecureBypass", "setDesignMode",
             "setConsoleCapture", "readConsoleLogs",
             "devicePluginListCapabilities", "devicePluginInvoke", "devicePluginCancel",
             "devicePluginSubscribe", "devicePluginUnsubscribe":
            return true
        default:
            return false
        }
    }

    /// Async special case used by both local and remote transports. Keeping the wait
    /// outside `dispatch` prevents a long-poll from blocking unrelated requests on the
    /// WebSocket receive queue.
    static func dispatchConsoleLogRead(
        request: WsRequest,
        rawData: Data,
        completion: @escaping (Data) -> Void
    ) {
        let params = requestParams(from: rawData)
        let afterSequence = uint64Param(params["afterSequence"]) ?? 0
        let limit = min(max((params["limit"] as? Int) ?? 200, 1), 1_000)
        let waitMs = min(max((params["waitMs"] as? Int) ?? 0, 0), 2_000)
        ConsoleCapture.shared.read(
            afterSequence: afterSequence,
            limit: limit,
            waitMs: waitMs
        ) { result in
            do {
                completion(try encode(tag: request.tag, result: result))
            } catch {
                completion(
                    (try? encodeError(tag: request.tag, code: "E_HANDLER", message: error.localizedDescription))
                        ?? Data()
                )
            }
        }
    }

    // MARK: - Encoding helpers

    private static func encode<Result: Encodable>(tag: Int, result: Result) throws -> Data {
        try MessageCodec.encodeResponse(tag: tag, result: result)
    }

    private static func encodeError(tag: Int, code: String, message: String) throws -> Data {
        try MessageCodec.encodeError(tag: tag, code: code, message: message)
    }

    private static func uint64Param(_ value: Any?) -> UInt64? {
        if let number = value as? NSNumber { return number.uint64Value }
        if let value = value as? UInt64 { return value }
        if let value = value as? Int, value >= 0 { return UInt64(value) }
        return nil
    }

    /// JSONSerialization 把 boolean 与 number 都桥成 NSNumber；普通 `as? Bool` 会把数字 0/1
    /// 也吞进去。wire 只接受真正的 JSON boolean，和 Android/server 的严格校验保持一致。
    private static func strictBoolean(_ value: Any?) -> Bool? {
        guard let number = value as? NSNumber,
              CFGetTypeID(number) == CFBooleanGetTypeID() else { return nil }
        return number.boolValue
    }

    // MARK: - Business logic (static versions of WebSocketServer instance methods)

    private static func makeDeviceInfo(sdkVersion: Int, applicationDeviceId: String?) -> GetDeviceInfoResult {
        return runOnMain {
            let bundle = Bundle.main
            #if canImport(UIKit)
            let screen = UIScreen.main
            let screenScale = Double(screen.scale)
            let screenWidth = Double(screen.bounds.width)
            let screenHeight = Double(screen.bounds.height)
            let modelIdentifier = DeviceModel.identifier()
            let deviceModel = DeviceModel.displayName(identifier: modelIdentifier, fallback: UIDevice.current.model)
            let deviceName = UIDevice.current.name
            let osVersion = UIDevice.current.systemVersion
            let applicationState: Int = {
                switch facetSceneStateName() {
                case "active": return 0
                case "inactive": return 1
                case "background": return 2
                default: return 2
                }
            }()
            let windowScreenFrame = keyWindowScreenFrame()
            let sceneActivationState = keyWindowSceneActivationState()
            #else
            let screenScale = 1.0
            let screenWidth = 0.0
            let screenHeight = 0.0
            let deviceModel = Host.current().localizedName ?? "iOS Device"
            let deviceName: String? = deviceModel
            let modelIdentifier: String? = nil
            let osVersion = ProcessInfo.processInfo.operatingSystemVersionString
            let applicationState: Int = 0
            let windowScreenFrame: RectPayload? = nil
            let sceneActivationState: String? = nil
            #endif

            return GetDeviceInfoResult(
                deviceType: "ios",
                deviceModel: deviceModel,
                deviceName: deviceName,
                modelIdentifier: modelIdentifier,
                osVersion: osVersion,
                appBundleId: bundle.bundleIdentifier ?? "unknown",
                appVersion: bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0",
                appBuildId: Facet.currentAppBuildId(),
                screenWidth: screenWidth,
                screenHeight: screenHeight,
                screenScale: screenScale,
                windowScreenFrame: windowScreenFrame,
                sdkVersion: sdkVersion,
                applicationDeviceId: applicationDeviceId,
                stableDeviceId: StableDeviceId.get(),
                simulatorUdid: ProcessInfo.processInfo.environment["SIMULATOR_UDID"],
                iosWallTsMs: Date().timeIntervalSince1970 * 1000,
                interfaceOrientation: InterfaceOrientation.currentName(),
                applicationState: applicationState,
                sceneActivationState: sceneActivationState
            )
        }
    }

    private static func makeScreenshot() -> GetScreenshotResult {
        #if canImport(UIKit)
        return runOnMain {
            let windows = activeWindows()
            // SDK 只能渲染本进程 UIWindow，语义上是 app-plane crop，不是整机截图。
            // 旧实现用 UIScreen.bounds 建整屏画布，却把每个 window 都画在 (0,0)：
            // Stage Manager 下得到“整屏尺寸 + 左上角窗口内容 + 其余透明”的伪整屏图，
            // 而 hierarchy 已按 windowScreenFrame 平移到真实屏幕位置，叠框必然错位。
            // 返回 key window 尺寸的 app-local crop；Web/server 已能用 root frame 把 crop
            // 放回 windowScreenFrame，同时区域裁剪也能以 root origin 为基准换算。
            let bounds = appScreenshotBounds(windows: windows, fallback: UIScreen.main.bounds)
            let renderer = UIGraphicsImageRenderer(bounds: bounds)
            let image = renderer.image { _ in
                for window in windows {
                    #if canImport(AVFoundation) && canImport(ObjectiveC)
                    let drew = VideoLayerFramePatcher.withPatchedVideoLayers(in: window) { afterScreenUpdates in
                        window.drawHierarchy(in: window.bounds, afterScreenUpdates: afterScreenUpdates)
                    }
                    if !drew, let context = UIGraphicsGetCurrentContext() {
                        window.layer.render(in: context)
                    }
                    #else
                    if !window.drawHierarchy(in: window.bounds, afterScreenUpdates: false),
                       let context = UIGraphicsGetCurrentContext() {
                        window.layer.render(in: context)
                    }
                    #endif
                }
            }
            let data = image.pngData() ?? Data()
            return GetScreenshotResult(
                base64: data.base64EncodedString(),
                width: Double(image.size.width * image.scale),
                height: Double(image.size.height * image.scale),
                format: "png"
            )
        }
        #else
        return GetScreenshotResult(base64: "", width: 0, height: 0, format: "png")
        #endif
    }

    private static func makeHierarchySnapshot() -> HierarchySnapshotResult {
        #if canImport(UIKit)
        return runOnMain {
            let state = facetSnapshotAppState()
            return HierarchySnapshotResult(
                appInfo: HierarchyAppInfo(
                    deviceType: "ios",
                    screenScale: Double(UIScreen.main.scale),
                    appState: state,
                    appStateContext: facetSnapshotAppStateContext(legacyState: state)
                ),
                displayItems: activeWindows().compactMap { displayItem(forLayer: $0.layer, depth: 0) },
                windowScreenFrame: keyWindowScreenFrame(),
                sceneActivationState: keyWindowSceneActivationState()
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
            displayItems: []
        )
        #endif
    }

    private static func handleInputCommand(_ data: Data) -> InputCommandResult {
        #if canImport(UIKit)
        return runOnMain {
            guard
                let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                let params = root["params"] as? [String: Any],
                let command = params["command"] as? [String: Any],
                let kind = command["kind"] as? String
            else {
                return InputCommandResult(success: false, guardPassed: false)
            }
            let expectedRuntimeId = params["expectedRuntimeId"] as? String
            let result = performInputCommand(kind: kind, command: command, expectedRuntimeId: expectedRuntimeId)
            if result.success {
                // 与 WebSocketServer 那条入口保持一致：漏掉这里的话，走本路径的输入
                // 仍会无视 sources 配置照画，用户拖动依旧重复。
                let source = params["source"] as? String ?? "agent"
                showTouchVisualizer(kind: kind, command: command, source: source)
            }
            EventStore.shared.record("facet.input.\(kind)", params: [
                "success": result.success,
                "guardPassed": result.guardPassed ?? false,
                "gotRuntimeId": result.got?.runtimeId ?? "",
                "gotClassName": result.got?.className ?? ""
            ])
            return result
        }
        #else
        return InputCommandResult(success: false, guardPassed: false)
        #endif
    }

    private static func handleSelectView(params: [String: Any]) -> SelectViewResult {
        #if canImport(UIKit)
        return runOnMain {
            let targetOid = selectOid(from: params)
            if params["clear"] as? Bool == true {
                clearSelectHighlights(oid: targetOid)
                return SelectViewResult(ok: true, cleared: true)
            }

            guard let targetOid else {
                return SelectViewResult(ok: false, error: "runtimeId or oid required")
            }
            guard let view = findView(oid: targetOid) else {
                return SelectViewResult(ok: false, error: "view not found")
            }

            highlight(view: view, durationMs: selectDurationMs(from: params))
            let frame = view.convert(view.bounds, to: nil)
            return SelectViewResult(
                ok: true,
                selected: SelectedViewIdentity(
                    runtimeId: runtimeId(view),
                    oid: objectOid(view),
                    className: String(describing: type(of: view)),
                    frame: rectPayload(frame)
                )
            )
        }
        #else
        return SelectViewResult(ok: false, error: "UIKit unavailable")
        #endif
    }

    static func handleGetViewDetail(params: [String: Any]) -> ViewDetailResult {
        #if canImport(UIKit)
        return runOnMain {
            guard let targetOid = selectOid(from: params) else {
                return ViewDetailResult(view: nil)
            }
            return ViewDetailResult(view: detailDisplayItem(oid: targetOid))
        }
        #else
        return ViewDetailResult(view: nil)
        #endif
    }

    private static func handleGetViewScreenshots(params: [String: Any]) -> [ViewScreenshotEventPayload] {
        #if canImport(UIKit)
        return runOnMain {
            let tasks = screenshotTasks(from: params)
            let targetOids = screenshotOids(from: params)
            let views = targetOids.compactMap { oid in findView(oid: oid).map { (oid, $0) } }
            let total = views.count * tasks.count
            var events: [ViewScreenshotEventPayload] = []
            for (oid, view) in views {
                for task in tasks {
                    guard let shot = renderViewScreenshot(view: view, task: task) else { continue }
                    events.append(ViewScreenshotEventPayload(
                        oid: oid,
                        task: task,
                        base64: shot.base64,
                        width: shot.width,
                        height: shot.height,
                        format: "png",
                        index: events.count,
                        totalCount: total
                    ))
                }
            }
            EventStore.shared.record("facet.viewScreenshots.generated", params: ["requested": targetOids.count, "events": events.count])
            return events
        }
        #else
        return []
        #endif
    }

    private static func handleRawCommand(params: [String: Any]) -> RawCommandResult {
        let command = params["command"] as? String
            ?? params["type"].map { String(describing: $0) }
            ?? "rawCommand"
        if command == "popupShieldProbe" {
            return handlePopupShieldProbe(command: command)
        }
        let contentType = params["contentType"] as? String ?? "application/json"
        let content = params["content"] as? String ?? jsonString(params)
        return RawCommandResult(ok: true, command: command, content: content, contentType: contentType)
    }

    private static func handlePopupShieldProbe(command: String) -> RawCommandResult {
        #if canImport(UIKit)
        let pasteboardBefore = Int(FacetPopupShieldPasteboardBlockedCount())
        let pasteboardPayload: [String: Any] = runOnMain {
            let pasteboard = UIPasteboard.general
            let pasteboardString = pasteboard.string
            let hasStrings = pasteboard.hasStrings
            let numberOfItems = pasteboard.numberOfItems
            return [
                "pasteboardString": pasteboardString ?? NSNull(),
                "hasStrings": hasStrings,
                "numberOfItems": numberOfItems
            ]
        }
        let pasteboardAfter = Int(FacetPopupShieldPasteboardBlockedCount())
        let permissionBefore = Int(FacetPopupShieldPermissionDeniedCount())
        let permissionProbe = probeNotificationPermission()
        let permissionAfter = Int(FacetPopupShieldPermissionDeniedCount())
        var payload = pasteboardPayload
        payload["pasteboardBlockedDelta"] = pasteboardAfter - pasteboardBefore
        payload["permissionProbe"] = permissionProbe
        payload["permissionDeniedDelta"] = permissionAfter - permissionBefore
        return RawCommandResult(ok: true, command: command, content: jsonString(payload), contentType: "application/json")
        #else
        return RawCommandResult(ok: true, command: command, content: "{\"available\":false}", contentType: "application/json")
        #endif
    }

    private static func probeNotificationPermission() -> String {
        #if canImport(UserNotifications)
        let semaphore = DispatchSemaphore(value: 0)
        final class Box {
            var result = "pending"
        }
        let box = Box()
        UNUserNotificationCenter.current().requestAuthorization(options: []) { granted, error in
            if error != nil {
                box.result = "error"
            } else {
                box.result = granted ? "granted" : "denied"
            }
            semaphore.signal()
        }
        if semaphore.wait(timeout: .now() + 1) == .success {
            return box.result
        }
        return "timeout"
        #else
        return "unavailable"
        #endif
    }

    // MARK: - Device Plugin

    private static func encodeDict(tag: Int, dict: [String: Any]) throws -> Data {
        let envelope: [String: Any] = ["type": "response", "tag": tag, "result": dict]
        return try JSONSerialization.data(withJSONObject: envelope)
    }

    static func devicePluginInvokeResultValue(from result: [String: Any]) -> Any {
        return result["data"] ?? result["result"] ?? result
    }

    static func handleDevicePluginInvoke(tag: Int, params: [String: Any]) -> Data {
        let capabilityId = params["capabilityId"] as? String ?? ""
        let method = params["method"] as? String ?? ""
        let payload = params["payload"] as? [String: Any] ?? [:]
        let requestId = params["requestId"] as? String ?? ""
        let timeoutMs = params["timeoutMs"] as? Int ?? 0

        let version = DevicePluginRuntime.shared.capabilityVersion(for: capabilityId) ?? "unknown"

        do {
            let result = try DevicePluginRuntime.shared.invoke(
                capabilityId: capabilityId, method: method, payload: payload,
                requestId: requestId, timeoutMs: timeoutMs)
            let body: [String: Any] = [
                "requestId": requestId,
                "capabilityId": capabilityId,
                "capabilityVersion": result["capabilityVersion"] as? String ?? version,
                "result": devicePluginInvokeResultValue(from: result),
            ]
            return (try? JSONSerialization.data(withJSONObject: ["type": "response", "tag": tag, "result": body])) ?? Data()
        } catch let error as DevicePluginError {
            let body: [String: Any] = [
                "requestId": requestId,
                "capabilityId": capabilityId,
                "capabilityVersion": version,
                "error": ["code": error.code, "message": error.localizedDescription, "retryable": error.code == "E_TIMEOUT"] as [String: Any],
            ]
            return (try? JSONSerialization.data(withJSONObject: ["type": "response", "tag": tag, "result": body])) ?? Data()
        } catch {
            let body: [String: Any] = [
                "requestId": requestId,
                "capabilityId": capabilityId,
                "capabilityVersion": version,
                "error": ["code": "E_INVOKE_FAILED", "message": error.localizedDescription, "retryable": false] as [String: Any],
            ]
            return (try? JSONSerialization.data(withJSONObject: ["type": "response", "tag": tag, "result": body])) ?? Data()
        }
    }

    static func handleDevicePluginCancel(tag: Int, params: [String: Any]) -> Data {
        let requestId = params["requestId"] as? String ?? ""
        DevicePluginRuntime.shared.cancelInvocation(requestId: requestId)
        let body: [String: Any] = ["ok": true, "requestId": requestId]
        return (try? JSONSerialization.data(withJSONObject: ["type": "response", "tag": tag, "result": body])) ?? Data()
    }

    static func handleDevicePluginSubscribe(tag: Int, params: [String: Any]) -> Data {
        let capabilityId = params["capabilityId"] as? String ?? ""
        let events = params["events"] as? [String] ?? []
        do {
            let subscriptionId = try DevicePluginRuntime.shared.subscribe(capabilityId: capabilityId, events: events)
            let body: [String: Any] = ["subscriptionId": subscriptionId]
            return (try? JSONSerialization.data(withJSONObject: ["type": "response", "tag": tag, "result": body])) ?? Data()
        } catch let error as DevicePluginError {
            let body: [String: Any] = ["error": ["code": error.code, "message": error.localizedDescription]]
            return (try? JSONSerialization.data(withJSONObject: ["type": "response", "tag": tag, "result": body])) ?? Data()
        } catch {
            let body: [String: Any] = ["error": ["code": "E_SUBSCRIBE_FAILED", "message": error.localizedDescription]]
            return (try? JSONSerialization.data(withJSONObject: ["type": "response", "tag": tag, "result": body])) ?? Data()
        }
    }

    static func handleDevicePluginUnsubscribe(tag: Int, params: [String: Any]) -> Data {
        let subscriptionId = params["subscriptionId"] as? String ?? ""
        DevicePluginRuntime.shared.unsubscribe(subscriptionId: subscriptionId)
        let body: [String: Any] = ["ok": true]
        return (try? JSONSerialization.data(withJSONObject: ["type": "response", "tag": tag, "result": body])) ?? Data()
    }

    private static func handleSetTouchVisualizer(params: [String: Any]) -> SetTouchVisualizerResult {
        #if canImport(UIKit)
        let rawConfig = params["config"] as? [String: Any] ?? params
        runOnMain {
            touchVisualizerConfig = rawConfig
            if !touchVisualizerUsesDeviceOverlay(rawConfig) {
                clearTouchVisualizerOverlays()
            }
        }
        return SetTouchVisualizerResult(
            ok: true,
            enabled: rawConfig["enabled"] as? Bool ?? true,
            mode: rawConfig["mode"] as? String ?? touchVisualizerDefaultMode
        )
        #else
        return SetTouchVisualizerResult(ok: false, enabled: false, mode: "unavailable")
        #endif
    }
}
