package com.facet.sdk

import android.content.Context
import android.content.res.Resources
import android.os.Build
import com.facet.sdk.transport.RectPayload
import kotlin.math.abs
import kotlin.math.roundToInt

/**
 * 显示屏 / app 窗口几何（planning/208）。
 *
 * 病根：`makeDeviceInfo()` 过去在 API 30+ 用 `currentWindowMetrics.bounds` 上报 `screenWidth/Height`，
 * 那是 **app 窗口**；API<30 分支却用 `getRealMetrics`，那是**显示屏**——两个分支两种语义。多窗口 /
 * 分屏 / freeform 下窗口 ≠ 显示屏（Xiaomi Pad 7 实测窗口 540×720dp、显示屏 1164×777dp），而宿主侧
 * 几乎所有消费方都把 `device.screen` 当显示屏用，于是 LiveView 出黑边、点击偏移、快照拉伸。
 *
 * 现在的口径：`screenWidth/Height` 恒为显示屏，app 窗口单独走 `windowScreenFrame`。
 *
 * 算术全部抽成纯函数，方便 JVM 单测（本模块没有 Robolectric）。
 */

internal data class SizeDp(val width: Int, val height: Int)

/** 一次几何采样，用于变更去抖。 */
internal data class GeometrySample(
    val screen: SizeDp,
    val density: Float,
    val window: RectPayload?,
)

/**
 * SDK 与宿主之间 px ↔ dp 的唯一换算系数：系统的 density，与 adb `wm density` 同值。
 *
 * 宿主拿 adb 的 `wm size` / `wm density` 当 `device.screen`，设备面的系统树、截图与 adb 输入都按它算；SDK 这边
 * 树的 frame 由宿主按这一帧的 `screenScale` 换算，padding / 行高 / 命中测试 / 落点则是 SDK 自己换。做屏幕适配的 app
 * 会改自己那份 density（AutoSize 一类运行中改 DisplayMetrics，或覆盖 Activity 的 densityDpi），过去这几处各读各的
 * Resources，同一台设备上就有了两三种 dp：车机优酷 BTK-W00 上树根 972×636（= 截图 2200 px ÷ 2.263），
 * `device.screen` 1173×768 @1.875（2026-09-16）。`Resources.getSystem()` 正是这些库拿来当基准、自己不改的那份。
 *
 * app 自己的 density 只留给「app 内单位 → 像素」：WebView 的 CSS 像素、业务虚拟树、画在 app 里的浮层尺寸。
 */
internal fun hostDensity(): Float =
    Resources.getSystem().displayMetrics.density.takeIf { it > 0f } ?: 1f

/** 物理像素 → dp。尺寸或 density 非正时返回 null，不上报 0×0。 */
internal fun displaySizeDp(widthPx: Int, heightPx: Int, density: Float): SizeDp? {
    if (widthPx <= 0 || heightPx <= 0 || density <= 0f) return null
    return SizeDp(
        width = (widthPx.toFloat() / density).roundToInt(),
        height = (heightPx.toFloat() / density).roundToInt(),
    )
}

/**
 * 窗口在显示屏坐标系里的 frame（dp）。`locationPx` 取自 `View.getLocationOnScreen`——
 * 它给的是**真实屏幕像素**，所以除以显示屏 density 才是显示屏 dp。
 */
internal fun windowFrameDp(locationPx: IntArray, widthPx: Int, heightPx: Int, density: Float): RectPayload? {
    if (locationPx.size < 2 || widthPx <= 0 || heightPx <= 0 || density <= 0f) return null
    return RectPayload(
        x = locationPx[0].toDouble() / density,
        y = locationPx[1].toDouble() / density,
        width = widthPx.toDouble() / density,
        height = heightPx.toDouble() / density,
    )
}

/**
 * 两次采样是否有实质变化。旋转会连发多次 configuration 回调、拖 resize 把手会刷一串 layout 回调，
 * 不做这道判断会把 socket 打满。
 */
internal fun geometryChanged(previous: GeometrySample?, next: GeometrySample): Boolean {
    if (previous == null) return true
    if (previous.screen != next.screen) return true
    if (abs(previous.density - next.density) > 0.001f) return true
    return !sameRect(previous.window, next.window)
}

private fun sameRect(a: RectPayload?, b: RectPayload?): Boolean {
    if (a == null || b == null) return a == null && b == null
    return abs(a.x - b.x) < 0.5
        && abs(a.y - b.y) < 0.5
        && abs(a.width - b.width) < 0.5
        && abs(a.height - b.height) < 0.5
}

/**
 * 读显示屏物理像素尺寸。
 *
 * `maximumWindowMetrics` 是 R+ 上唯一「不随多窗口收窄」的 API，也是 `getRealMetrics` 的官方替代；
 * 弃用 API 只留在 <30 分支，这样将来谁再拿弃用 API 读显示屏会重新冒出编译告警。
 */
internal fun readDisplaySizePx(context: Context): Pair<Int, Int>? {
    val wm = context.getSystemService(Context.WINDOW_SERVICE) as? android.view.WindowManager ?: return null
    val bounds = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
        val rect = wm.maximumWindowMetrics.bounds
        rect.width() to rect.height()
    } else {
        @Suppress("DEPRECATION")
        val realMetrics = android.util.DisplayMetrics().also { wm.defaultDisplay.getRealMetrics(it) }
        realMetrics.widthPixels to realMetrics.heightPixels
    }
    if (bounds.first > 0 && bounds.second > 0) return bounds
    val fallback = context.resources.displayMetrics
    if (fallback.widthPixels > 0 && fallback.heightPixels > 0) {
        return fallback.widthPixels to fallback.heightPixels
    }
    return null
}
