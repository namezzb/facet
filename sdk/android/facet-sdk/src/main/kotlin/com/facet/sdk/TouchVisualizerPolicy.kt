package com.facet.sdk

import org.json.JSONObject

/**
 * 触点可视化的**默认模式**。
 *
 * 设备端绘制是 opt-in：配置缺 `mode` 时必须落在 Web-only，否则一份残缺配置就能把 overlay
 * 意外画到用户的真机屏幕上。
 *
 * ⚠️ 这个值与 `packages/server/src/touch-visualizer/defaults.ts` 的 `DEFAULT_PRESET`
 * （`configForDeviceOverlay(false)` → `mode: 'off'`）必须一致。三端 SDK 各有一份同名常量
 * （iOS `TouchVisualizerPolicy.swift`、HarmonyOS `TouchVisualizerPolicy.ets`）——
 * 跨语言无法共享代码，所以靠「每端只有一处字面量 + 各自单测钉住」来防漂移。
 * 改默认值时四处一起改，漏一处就会出现「未推配置的窗口期」与「已推配置」行为分叉。
 */
const val TOUCH_VISUALIZER_DEFAULT_MODE = "off"

/** 设备端绘制模式名。只有它才允许在设备屏幕上画。 */
const val TOUCH_VISUALIZER_DEVICE_OVERLAY_MODE = "sdk-overlay"

/**
 * 这份配置是否要求**设备端**绘制。
 *
 * 抽成单点是因为原先同一判据在 `WebSocketServer` 里有三份 inline 副本
 * （canDraw / handleSetTouchVisualizer / 配置初值），改默认值时极易漏改一处。
 */
fun touchVisualizerUsesDeviceOverlay(config: JSONObject): Boolean {
    val enabled = config.optBoolean("enabled", true)
    val mode = config.optString("mode", TOUCH_VISUALIZER_DEFAULT_MODE)
    return enabled && mode == TOUCH_VISUALIZER_DEVICE_OVERLAY_MODE
}

/** SDK 侧的内建缺省配置（进程内存态，**不持久化**：App 冷启即回到这里）。 */
fun defaultTouchVisualizerConfig(): JSONObject = JSONObject()
    .put("enabled", true)
    .put("mode", TOUCH_VISUALIZER_DEFAULT_MODE)
    .put("appearance", JSONObject().put("opacity", 0.7))
    .put("sources", JSONObject().put("agent", JSONObject().put("color", "#3B82F6")))
