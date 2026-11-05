package com.facet.sdk

import org.json.JSONObject

/**
 * `deviceGeometryChanged` 事件（planning/208）。
 *
 * 宿主侧过去只能等下一次 `getDeviceInfo` 或 5s 轮询才发现显示屏 / 窗口几何变了，于是转屏或
 * 改窗口尺寸后 LiveView 与快照会拿旧口径换算一段时间。这个事件把变更主动推上去。
 *
 * `source` 说明触发来源，便于排查漏推：
 * - `configuration` —— Application 级 `onConfigurationChanged`，接的是**旋转**与 density 变化；
 * - `layout` —— decorView layout 变化，接的是**多窗口 resize**（Android 10+ 的多窗口 resize 只改
 *   Activity config，Application 级回调收不到，只靠 `configuration` 会漏掉 `operate set-window`）；
 * - `resumed` —— Activity 回前台补一次，后台期间可能被改过窗口。
 */
internal fun deviceGeometryChangedEvent(
    screen: SizeDp,
    density: Float,
    windowScreenFrame: com.facet.sdk.transport.RectPayload?,
    source: String,
): JSONObject = JSONObject()
    .put("screenWidth", screen.width)
    .put("screenHeight", screen.height)
    .put("screenScale", density)
    .put("source", source)
    .apply {
        windowScreenFrame?.let {
            put(
                "windowScreenFrame",
                JSONObject()
                    .put("x", it.x)
                    .put("y", it.y)
                    .put("width", it.width)
                    .put("height", it.height),
            )
        }
    }
