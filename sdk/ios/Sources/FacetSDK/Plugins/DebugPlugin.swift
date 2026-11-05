import Foundation
#if canImport(UserNotifications)
import UserNotifications
#endif
#if canImport(UIKit)
import UIKit
#endif

// Existing SDK behavior is retained behind a native plugin's method table.
extension RequestHandler {
    static func debugPlugin() -> NativeRequestPlugin {
        NativeRequestPlugin(id: .debug, handlers: [
            "getDebugLeases": { request, _, _ in
                try encodeDict(tag: request.tag, dict: DebugLeases.status())
            },
            "setDebugLease": { request, rawData, _ in
                do { return try encodeDict(tag: request.tag, dict: DebugLeases.set(requestParams(from: rawData))) }
                catch let error as WatcherSelectorError { return try encodeError(tag: request.tag, code: error.code, message: error.message) }
            },
            "releaseDebugLease": { request, rawData, _ in
                do { return try encodeDict(tag: request.tag, dict: DebugLeases.release(requestParams(from: rawData))) }
                catch let error as WatcherSelectorError { return try encodeError(tag: request.tag, code: error.code, message: error.message) }
            },
            "handleDebugWatcher": { request, rawData, _ in
                let holder = requestParams(from: rawData)["holder"] as? String ?? ""
                return try runOnMain { Result<Data, Error> {
                    guard DebugLeases.owned("watcher", holder: holder) else {
                        return try encodeError(tag: request.tag, code: "E_DEBUG_LEASE", message: "Own an active watcher lease first")
                    }
                    let handled = AppAlertWatcher.shared.handleIfNeeded(trigger: "facet.debug", requiredHolder: holder)
                    return try encodeDict(tag: request.tag, dict: ["handled": handled.map(\.asDictionary)])
                } }.get()
            },
            "rawCommand": { request, rawData, sdkVersion in
                let result = handleRawCommand(params: requestParams(from: rawData))
                EventStore.shared.record("facet.rawCommand", params: [
                    "command": result.command,
                    "contentType": result.contentType
                ])
                return try encode(tag: request.tag, result: result)
            },
            "setTouchVisualizer": { request, rawData, sdkVersion in
                let result = handleSetTouchVisualizer(params: requestParams(from: rawData))
                EventStore.shared.record("facet.touchVisualizer.updated", params: [
                    "enabled": result.enabled,
                    "mode": result.mode
                ])
                return try encode(tag: request.tag, result: result)
            },
            "drawTouchVisualizer": { request, rawData, sdkVersion in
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
            },
            "setDeviceTouchMute": { request, rawData, sdkVersion in
                // 注入前的「别把接下来这几下当人手」招呼。见 DeviceTouchEmitter.mute。
                let ms = (requestParams(from: rawData)["durationMs"] as? Double) ?? 0
                DeviceTouchEmitter.mute(forMilliseconds: ms)
                return try encode(tag: request.tag, result: ["ok": true])
            },
            "getAlertWatcher": { request, rawData, sdkVersion in
                return try encodeDict(tag: request.tag, dict: AppAlertWatcher.statePayload())
            },
            "setAlertWatcher": { request, rawData, sdkVersion in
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
            },
            "handleAlertWatcher": { request, rawData, sdkVersion in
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
            },
            "getPopupShield": { request, rawData, sdkVersion in
                return try encode(tag: request.tag, result: PopupShieldResponse(ok: true, config: PopupShieldStore.get()))
            },
            "setPopupShield": { request, rawData, sdkVersion in
                let params = requestParams(from: rawData)
                let config = params["config"] as? [String: Any] ?? params
                let merged = PopupShieldStore.set(config)
                EventStore.shared.record("facet.popupShield.updated", params: ["enabled": merged.enabled])
                return try encode(tag: request.tag, result: PopupShieldResponse(ok: true, config: merged))
            },
            "getWindowSecureBypass": { request, rawData, sdkVersion in
                return try encode(
                    tag: request.tag,
                    result: ScreenCaptureBypassResponse(
                        ok: true,
                        enabled: Facet.screenCaptureBypassEnabled()
                    )
                )
            },
            "setWindowSecureBypass": { request, rawData, sdkVersion in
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
            },
            "setDesignMode": { request, rawData, sdkVersion in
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
            },
        ])
    }
}

extension RequestHandler {
    static func gateIfNeeded(method: String, plugins: NativeRequestPlugins = .standard) {
        guard plugins.enabled.contains(.debug) else { return }
        if AppAlertWatcher.shared.shouldGate(method: method) {
            AppAlertWatcher.shared.handleIfNeeded(trigger: "gate")
        }
    }

    static func handleRawCommand(params: [String: Any]) -> RawCommandResult {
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

    static func handlePopupShieldProbe(command: String) -> RawCommandResult {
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

    static func probeNotificationPermission() -> String {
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

    static func handleSetTouchVisualizer(params: [String: Any]) -> SetTouchVisualizerResult {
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
