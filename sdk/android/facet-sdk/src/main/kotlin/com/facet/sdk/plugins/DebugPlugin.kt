package com.facet.sdk

import com.facet.sdk.transport.MessageCodec
import com.facet.sdk.transport.WsRequest
import org.json.JSONObject
import org.json.JSONArray

internal fun WebSocketServer.debugPlugin(): NativeRequestPlugin = NativeRequestPlugin(
    FacetBuiltinPlugin.DEBUG, mapOf<String, (WsRequest) -> String>(
        "getDebugLeases" to { request -> MessageCodec.encodeResponse(request.tag, DebugLeases.status()) },
        "setDebugLease" to { request ->
            try { MessageCodec.encodeResponse(request.tag, DebugLeases.set(request.params ?: JSONObject())) }
            catch (e: WatcherSelectorException) { MessageCodec.encodeError(request.tag, e.code, e.message) }
        },
        "releaseDebugLease" to { request ->
            try { MessageCodec.encodeResponse(request.tag, DebugLeases.release(request.params ?: JSONObject())) }
            catch (e: WatcherSelectorException) { MessageCodec.encodeError(request.tag, e.code, e.message) }
        },
        "handleDebugWatcher" to { request ->
            val holder = request.params?.optString("holder").orEmpty()
            val deadline = android.os.SystemClock.elapsedRealtime() + 1900L
            runOnMain(MessageCodec.encodeError(request.tag, "E_DEBUG_UNKNOWN", "Main thread did not finish before deadline")) {
                if (android.os.SystemClock.elapsedRealtime() >= deadline || !DebugLeases.owned(holder)) {
                    MessageCodec.encodeError(request.tag, "E_DEBUG_LEASE", "Own an active watcher lease first; queued call may have expired")
                } else {
                    val handled = AppAlertWatcher.handleIfNeeded("facet.debug", holder) { ActivityTracker.currentActivity()?.window?.decorView }
                    MessageCodec.encodeResponse(request.tag, JSONObject().put("handled", JSONArray(handled.map { it.toJson() })))
                }
            }
        },
        "rawCommand" to { request ->

                    val response = handleRawCommand(request.params)
                    EventStore.record("facet.rawCommand", mapOf(
                        "command" to response.optString("command"),
                        "contentType" to response.optString("contentType"),
                    ))
                    MessageCodec.encodeResponse(request.tag, response)
        },
        "setTouchVisualizer" to { request ->
            MessageCodec.encodeResponse(
                    request.tag,
                    handleSetTouchVisualizer(request.params),
                )
                // 只画不注入（planning/243 §4.5）：输入走了设备面（scrcpy）时 SDK 看不到
                // 那一笔，server 于是另发这一条，让设备端触点不再依赖「输入恰好走 SDK 腿」。
        },
        "drawTouchVisualizer" to { request ->
            MessageCodec.encodeResponse(
                    request.tag,
                    handleDrawTouchVisualizer(request.params),
                )
                // 注入前的「别把接下来这几下当人手」招呼，见 InteractionMonitor.muteDeviceTouch。
        },
        "setDeviceTouchMute" to { request ->
            MessageCodec.encodeResponse(
                    request.tag,
                    JSONObject().put("ok", true).also {
                        interactionMonitor?.muteDeviceTouch(request.params?.optLong("durationMs") ?: 0L)
                    },
                )
        },
        "getAlertWatcher" to { request ->
            MessageCodec.encodeResponse(
                    request.tag,
                    AppAlertWatcher.statePayload(),
                )
        },
        "handleAlertWatcher" to { request ->

                    // 188 —— 「现在就扫一遍」，给启动前清场用。与闸门共用同一套判别；
                    // View 操作必须在主线程，所以复用 runOnMain（阻塞式，语义同闸门）。
                    // trigger 由发起方（server）随请求给：设备只知道「扫一遍」，
                    // 是清场还是信号确认只有调用方清楚。存进记录，lastHandled 才看得到。
                    val trigger = request.params?.optString("trigger")?.takeIf { it.isNotEmpty() }
                    val handled = runOnMain(emptyList<AppAlertHandledRecord>()) {
                        AppAlertWatcher.handleIfNeeded(trigger) { ActivityTracker.currentActivity()?.window?.decorView }
                    }
                    MessageCodec.encodeResponse(
                        request.tag,
                        JSONObject().put("handled", JSONArray(handled.map { it.toJson() })),
                    )
        },
        "setAlertWatcher" to { request ->

                    val raw = request.params?.optJSONObject("config") ?: request.params ?: JSONObject()
                    try {
                        AppAlertWatcher.update(AppAlertWatcherConfig.parse(raw))
                        MessageCodec.encodeResponse(request.tag, AppAlertWatcher.statePayload())
                    } catch (e: WatcherSelectorException) {
                        // 规则非法必须报出来；静默接受会让调用方以为规则生效而实际没有。
                        MessageCodec.encodeError(request.tag, e.code, e.message)
                    }
        },
        "getPopupShield" to { request ->
            MessageCodec.encodeResponse(
                    request.tag,
                    popupShieldResponse(PopupShieldStore.get(context)),
                )
        },
        "setPopupShield" to { request ->
            MessageCodec.encodeResponse(
                    request.tag,
                    popupShieldResponse(handleSetPopupShield(request.params)),
                )
        },
        "getWindowSecureBypass" to { request ->
            MessageCodec.encodeResponse(
                    request.tag,
                    windowSecureBypassResponse(),
                )
        },
        "setWindowSecureBypass" to { request ->
            handleSetWindowSecureBypass(request.tag, request.params)
        },
        "setDesignMode" to { request ->
            handleSetDesignMode(request.tag, request.params)
        },
    )
)
