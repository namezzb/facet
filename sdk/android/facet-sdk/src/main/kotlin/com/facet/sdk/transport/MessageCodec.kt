package com.facet.sdk.transport

import org.json.JSONObject

object MessageCodec {
    fun decodeRequest(text: String): WsRequest {
        val json = JSONObject(text)
        return WsRequest(
            type = json.getString("type"),
            method = json.getString("method"),
            tag = json.getInt("tag"),
            params = json.optJSONObject("params"),
        )
    }

    fun encodeResponse(tag: Int, result: JSONObject): String =
        JSONObject()
            .put("type", "response")
            .put("tag", tag)
            .put("result", result)
            .toString()

    fun encodeError(tag: Int, code: String, message: String, context: JSONObject? = null): String =
        JSONObject()
            .put("type", "response")
            .put("tag", tag)
            .put("error", JSONObject().put("code", code).put("message", message).apply {
                context?.let { put("context", it) }
            })
            .toString()

    fun encodeEvent(event: String, data: JSONObject): String =
        JSONObject()
            .put("type", "event")
            .put("event", event)
            .put("data", data)
            .toString()

    fun getDeviceInfoResultJson(result: GetDeviceInfoResult): JSONObject =
        JSONObject()
            .put("deviceType", result.deviceType)
            .apply { result.deviceName?.takeIf { it.isNotBlank() }?.let { put("deviceName", it) } }
            .put("deviceModel", result.deviceModel)
            .apply { result.modelIdentifier?.takeIf { it.isNotBlank() }?.let { put("modelIdentifier", it) } }
            .put("osVersion", result.osVersion)
            .put("appBundleId", result.appBundleId)
            .put("appVersion", result.appVersion)
            .apply { result.appBuildId?.takeIf { it.isNotBlank() }?.let { put("appBuildId", it) } }
            .put("screenWidth", result.screenWidth)
            .put("screenHeight", result.screenHeight)
            .put("screenScale", result.screenScale)
            .apply { result.windowScreenFrame?.let { put("windowScreenFrame", rectPayloadJson(it)) } }
            .put("sdkVersion", result.sdkVersion)
            .put("sdkPackageVersion", result.sdkPackageVersion)
            .apply { result.devicePluginRuntimeVersion?.let { put("devicePluginRuntimeVersion", it) } }
            .apply { result.applicationDeviceId?.takeIf { it.isNotBlank() }?.let { put("applicationDeviceId", it) } }
            .put("stableDeviceId", result.stableDeviceId)
            .put("applicationState", result.applicationState)

    fun getScreenshotResultJson(result: GetScreenshotResult): JSONObject =
        JSONObject()
            .put("base64", result.base64)
            .put("width", result.width)
            .put("height", result.height)
            .put("format", result.format)

    fun hierarchySnapshotResultJson(result: HierarchySnapshotResult): JSONObject =
        JSONObject()
            .put(
                "appInfo",
                JSONObject()
                    .put("deviceType", result.appInfo.deviceType)
                    .put("screenScale", result.appInfo.screenScale)
                    .put("appState", result.appInfo.appState)
                    .apply { result.appInfo.appStateContext?.let { put("appStateContext", it) } }
            )
            .put("displayItems", result.displayItems.fold(org.json.JSONArray()) { acc, item ->
                acc.put(displayItemJson(item))
            })
            .apply {
                result.windowScreenFrame?.let { put("windowScreenFrame", rectPayloadJson(it)) }
                result.sharedAssociatedData?.let { shared ->
                    val obj = JSONObject()
                    for ((key, fields) in shared) {
                        val fieldsObj = JSONObject()
                        for ((k, v) in fields) fieldsObj.put(k, toJsonValue(v))
                        obj.put(key, fieldsObj)
                    }
                    put("sharedAssociatedData", obj)
                }
                result.captureDiagnostics?.let { diagnostics ->
                    put("captureDiagnostics", toJsonValue(diagnostics))
                }
                // planning/245 §4.2：分不出来时不报，服务端落 unknown 且不推断。
                result.treeReadiness?.let { put("treeReadiness", it) }
                // planning/314 §3.3：本采集器的状态口径，让下游知道「键缺席」在这条链路上算什么。
                result.stateCoverage?.let { coverage ->
                    put("stateCoverage", JSONObject().apply {
                        for ((field, tier) in coverage) put(field, tier)
                    })
                }
            }

    fun inputCommandResultJson(result: InputCommandResult): JSONObject =
        JSONObject()
            .put("success", result.success)
            .apply {
                result.guardPassed?.let { put("guardPassed", it) }
                result.expected?.let { put("expected", runtimeNodeIdentityJson(it)) }
                result.got?.let { put("got", runtimeNodeIdentityJson(it)) }
                result.mismatch?.let {
                    put(
                        "mismatch",
                        JSONObject()
                            .put("expected", runtimeNodeIdentityJson(it.expected))
                            .put("got", runtimeNodeIdentityJson(it.got))
                            .apply {
                                it.reason?.let { reason -> put("reason", reason) }
                            }
                    )
                }
            }

    fun startLiveViewResultJson(result: StartLiveViewResult): JSONObject =
        JSONObject()
            .put("ok", result.ok)
            .put("sessionId", result.sessionId)
            .apply {
                result.streamBackend?.let { put("streamBackend", it) }
                result.codec?.let { put("codec", it) }
                result.capabilities?.let { put("capabilities", org.json.JSONArray(it)) }
            }

    fun stopLiveViewResultJson(result: StopLiveViewResult): JSONObject =
        JSONObject()
            .put("ok", result.ok)
            .put("framesSent", result.framesSent)

    fun eventsResultJson(events: org.json.JSONArray): JSONObject =
        JSONObject().put("events", events)

    fun getViewScreenshotsResultJson(totalCount: Int): JSONObject =
        JSONObject()
            .put("accepted", true)
            .put("totalCount", totalCount)

    fun viewScreenshotEventJson(
        oid: Int,
        task: String,
        base64: String,
        width: Int,
        height: Int,
        index: Int,
        totalCount: Int,
    ): JSONObject =
        JSONObject()
            .put("oid", oid)
            .put("task", task)
            .put("base64", base64)
            .put("width", width)
            .put("height", height)
            .put("format", "png")
            .put("index", index)
            .put("totalCount", totalCount)

    fun rawCommandResultJson(params: JSONObject?): JSONObject {
        val command = params?.optString("command")?.takeIf { it.isNotBlank() }
            ?: params?.opt("type")?.toString()
            ?: "rawCommand"
        val contentType = params?.optString("contentType")?.takeIf { it.isNotBlank() }
            ?: "application/json"
        val content = params?.optString("content")?.takeIf { it.isNotBlank() }
            ?: (params?.toString() ?: "{}")
        return JSONObject()
            .put("ok", true)
            .put("command", command)
            .put("content", content)
            .put("contentType", contentType)
    }

    fun viewDetailResultJson(item: DisplayItem?): JSONObject =
        JSONObject().apply {
            if (item == null) {
                put("view", JSONObject.NULL)
            } else {
                put("view", displayItemJson(item))
            }
        }

    fun displayItemJson(item: DisplayItem): JSONObject =
        JSONObject()
            .put("cls", item.cls)
            .put("oid", item.oid)
            .put("frame", rectPayloadJson(item.frame))
            .put("bounds", rectPayloadJson(item.bounds))
            .put("alpha", item.alpha)
            .put("isHidden", item.isHidden)
            .put("subitems", item.subitems.fold(org.json.JSONArray()) { acc, child ->
                acc.put(displayItemJson(child))
            })
            .apply {
                // 314 §3.1 —— 交互状态全部条件 put：`null` 即未采集，键不上 wire。
                // 这六个此前是无条件 put(String, Boolean) 的 primitive 重载，false 照发，
                // 于是 Flutter 子树上补出来的 false 与原生观测到的 false 在下游长得一模一样。
                item.click?.let { put("click", it) }
                item.longClick?.let { put("longClick", it) }
                item.enabled?.let { put("enabled", it) }
                item.selected?.let { put("selected", it) }
                item.checked?.let { put("checked", it) }
                item.focused?.let { put("focused", it) }
                item.scrollable?.let { put("scrollable", it) }
                item.focusable?.let { put("focusable", it) }
                item.editable?.let { put("editable", it) }
                item.placeholder?.let { put("placeholder", it) }
                item.accessibilityIdentifier?.let { put("accessibilityIdentifier", it) }
                item.accessibilityLabel?.let { put("accessibilityLabel", it) }
                item.text?.let { put("text", it) }
                item.value?.let { put("value", it) }
                item.scrollDirection?.let { put("scrollDirection", it) }
                item.backgroundColor?.let { put("backgroundColor", it) }
                item.cornerRadius?.let { put("cornerRadius", it) }
                item.textColor?.let { put("textColor", it) }
                item.textSize?.let { put("textSize", it) }
                item.textFont?.let { put("textFont", it) }
                item.textWeight?.let { put("textWeight", it) }
                item.textMaxLines?.let { put("textMaxLines", it) }
                item.textAlignment?.let { put("textAlignment", it) }
                item.lineHeight?.let { put("lineHeight", it) }
                item.lineSpacing?.let { put("lineSpacing", it) }
                item.lineCount?.let { put("lineCount", it) }
                item.truncated?.let { put("truncated", it) }
                item.textInnerBoundsX?.let { put("textInnerBoundsX", it) }
                item.textInnerBoundsY?.let { put("textInnerBoundsY", it) }
                item.textInnerBoundsW?.let { put("textInnerBoundsW", it) }
                item.textInnerBoundsH?.let { put("textInnerBoundsH", it) }
                item.clipsToBounds?.let { put("clipsToBounds", it) }
                item.scrollOffsetX?.let { put("scrollOffsetX", it) }
                item.scrollOffsetY?.let { put("scrollOffsetY", it) }
                item.contentWidth?.let { put("contentWidth", it) }
                item.contentHeight?.let { put("contentHeight", it) }
                item.contentInsetTop?.let { put("contentInsetTop", it) }
                item.contentInsetLeft?.let { put("contentInsetLeft", it) }
                item.contentInsetBottom?.let { put("contentInsetBottom", it) }
                item.contentInsetRight?.let { put("contentInsetRight", it) }
                item.safeAreaTop?.let { put("safeAreaTop", it) }
                item.safeAreaLeft?.let { put("safeAreaLeft", it) }
                item.safeAreaBottom?.let { put("safeAreaBottom", it) }
                item.safeAreaRight?.let { put("safeAreaRight", it) }
                // planning/290 Phase 2 —— 这份 JSON 是**手写**的：光在 DisplayItem 上加字段、
                // 在采集处赋值还不够，漏了这几行字段就永远发不出去（2026-08-31 真机上就是这么翻的车）。
                item.paddingTop?.let { put("paddingTop", it) }
                item.paddingLeft?.let { put("paddingLeft", it) }
                item.paddingBottom?.let { put("paddingBottom", it) }
                item.paddingRight?.let { put("paddingRight", it) }
                item.marginTop?.let { put("marginTop", it) }
                item.marginLeft?.let { put("marginLeft", it) }
                item.marginBottom?.let { put("marginBottom", it) }
                item.marginRight?.let { put("marginRight", it) }
                item.paintEvidence?.let { put("paintEvidence", it.json()) }
                item.windowInputIdentity?.let { put("windowInputIdentity", it) }
                item.touchDispatch?.let { put("touchDispatch", it) }
                item.visibilityScope?.let { put("visibilityScope", it) }
                item.domEvidence?.let { put("domEvidence", it) }
                item.renderEvidence?.let { put("renderEvidence", it) }
                item.elevation?.let { put("elevation", it) }
                item.rotation?.let { put("rotation", it) }
                item.scaleX?.let { put("scaleX", it) }
                item.scaleY?.let { put("scaleY", it) }
                item.borderWidth?.let { put("borderWidth", it) }
                item.borderColor?.let { put("borderColor", it) }
                item.classChain?.let { put("classChain", org.json.JSONArray(it)) }
                item.ivarTraces?.let { traces ->
                    put("ivarTraces", org.json.JSONArray().apply {
                        for (trace in traces) put(JSONObject().apply {
                            put("hostClassName", trace.hostClassName)
                            put("ivarName", trace.ivarName)
                            put("relation", trace.relation)
                            trace.qualifiedHostClassName?.let { put("qualifiedHostClassName", it) }
                        })
                    })
                }
                item.hostViewController?.let { put("hostViewController", it) }
                item.source?.let { put("source", it) }
                item.virtual?.let { put("virtual", it) }
                item.kind?.let { put("kind", it) }
                item.imgUrl?.let { put("imgUrl", it) }
                item.properties?.let { put("properties", toJsonValue(it)) }
                item.flutterDebug?.let { debug ->
                    val obj = JSONObject()
                    debug.widgetType?.let { obj.put("widgetType", it) }
                    debug.widgetKey?.let { obj.put("widgetKey", it) }
                    debug.renderObjectType?.let { obj.put("renderObjectType", it) }
                    debug.constraints?.let { obj.put("constraints", it) }
                    debug.constraintsTight?.let { obj.put("constraintsTight", it) }
                    debug.constraintsUnbounded?.let { obj.put("constraintsUnbounded", it) }
                    debug.flexFactor?.let { obj.put("flexFactor", it) }
                    debug.flexFit?.let { obj.put("flexFit", it) }
                    debug.hasOverflow?.let { obj.put("hasOverflow", it) }
                    debug.overflowAmount?.let { obj.put("overflowAmount", it) }
                    debug.isRepaintBoundary?.let { obj.put("isRepaintBoundary", it) }
                    debug.hasKey?.let { obj.put("hasKey", it) }
                    debug.keyType?.let { obj.put("keyType", it) }
                    debug.semanticsId?.let { obj.put("semanticsId", it) }
                    debug.creationLocation?.let { loc ->
                        val locObj = JSONObject()
                        locObj.put("file", loc.file)
                        locObj.put("line", loc.line)
                        locObj.put("column", loc.column)
                        loc.name?.let { locObj.put("name", it) }
                        obj.put("creationLocation", locObj)
                    }
                    debug.isLocalProject?.let { obj.put("isLocalProject", it) }
                    put("flutterDebug", obj)
                }
                item.webviewDebug?.let { debug ->
                    val obj = JSONObject()
                    for ((k, v) in debug) obj.put(k, v)
                    put("webviewDebug", obj)
                }
                item.representedAsKeyWindow?.let { put("representedAsKeyWindow", it) }
                item.windowLevel?.let { put("windowLevel", it) }
                item.associatedData?.let { categories ->
                    val arr = org.json.JSONArray()
                    for (cat in categories) {
                        val catObj = JSONObject().put("name", cat.name)
                        if (cat.ref != null) {
                            catObj.put("ref", cat.ref)
                        } else if (cat.fields != null) {
                            val fieldsObj = JSONObject()
                            for ((k, v) in cat.fields) {
                                fieldsObj.put(k, toJsonValue(v))
                            }
                            catObj.put("fields", fieldsObj)
                        }
                        cat.scope?.let { catObj.put("scope", it.wireValue) }
                        arr.put(catObj)
                    }
                    put("associatedData", arr)
                }
                item.associatedDataScope?.let { put("associatedDataScope", it) }
            }

    private fun toJsonValue(value: Any?): Any = when (value) {
        null -> JSONObject.NULL
        is String, is Number, is Boolean -> value
        is Map<*, *> -> JSONObject().apply {
            for ((k, v) in value) if (k is String) put(k, toJsonValue(v))
        }
        is List<*> -> org.json.JSONArray().apply {
            for (item in value) put(toJsonValue(item))
        }
        else -> value.toString()
    }

    private fun rectPayloadJson(rect: RectPayload): JSONObject =
        JSONObject()
            .put("x", rect.x)
            .put("y", rect.y)
            .put("width", rect.width)
            .put("height", rect.height)

    private fun runtimeNodeIdentityJson(identity: RuntimeNodeIdentity): JSONObject =
        JSONObject()
            .put("runtimeId", identity.runtimeId)
            .apply {
                identity.className?.let { put("className", it) }
                identity.frame?.let { put("frame", hitFramePayloadJson(it)) }
                identity.accessibilityId?.let { put("accessibilityId", it) }
                identity.text?.let { put("text", it) }
            }

    private fun hitFramePayloadJson(frame: HitFramePayload): JSONObject =
        JSONObject()
            .put("x", frame.x)
            .put("y", frame.y)
            .put("w", frame.w)
            .put("h", frame.h)
}
