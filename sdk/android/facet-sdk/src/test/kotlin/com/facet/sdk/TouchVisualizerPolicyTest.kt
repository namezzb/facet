package com.facet.sdk

import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * 与 iOS `TouchVisualizerPolicyTests.swift` 逐条对应（同一判据两端各一份实现，
 * 靠两边各自的单测钉住语义一致）。
 *
 * 此前 Android 把同一判据 inline 写了三份（canDraw / handleSetTouchVisualizer / 配置初值），
 * 改默认值时极易漏改一处 —— 抽成 `touchVisualizerUsesDeviceOverlay` 后由本测试守住。
 */
class TouchVisualizerPolicyTest {

    @Test
    fun `missing mode defaults to web-only`() {
        // 设备端绘制必须 opt-in：残缺配置不能把 overlay 意外画到用户真机上。
        assertFalse(touchVisualizerUsesDeviceOverlay(JSONObject().put("enabled", true)))
    }

    @Test
    fun `off mode does not draw on device`() {
        assertFalse(
            touchVisualizerUsesDeviceOverlay(
                JSONObject().put("enabled", true).put("mode", "off"),
            ),
        )
    }

    @Test
    fun `disabled sdk-overlay does not draw on device`() {
        assertFalse(
            touchVisualizerUsesDeviceOverlay(
                JSONObject().put("enabled", false).put("mode", "sdk-overlay"),
            ),
        )
    }

    @Test
    fun `enabled sdk-overlay is the only drawing case`() {
        assertTrue(
            touchVisualizerUsesDeviceOverlay(
                JSONObject().put("enabled", true).put("mode", "sdk-overlay"),
            ),
        )
    }

    @Test
    fun `empty config still defaults to not drawing`() {
        // enabled 缺省 true、mode 缺省 off → 合起来仍是「不画」。
        assertFalse(touchVisualizerUsesDeviceOverlay(JSONObject()))
    }

    @Test
    fun `builtin default config does not draw and is not persisted anywhere`() {
        val config = defaultTouchVisualizerConfig()
        assertEquals(TOUCH_VISUALIZER_DEFAULT_MODE, config.optString("mode"))
        assertFalse(touchVisualizerUsesDeviceOverlay(config))
    }

    @Test
    fun `default mode matches the server-side canonical value`() {
        // 与 packages/server/src/touch-visualizer/defaults.ts 的 DEFAULT_PRESET='web-only'
        // （→ mode 'off'）对齐。四处默认值任一漂移都会让「未推配置的窗口期」
        // 与「已推配置」行为分叉，所以在这里把字面量钉死。
        assertEquals("off", TOUCH_VISUALIZER_DEFAULT_MODE)
        assertEquals("sdk-overlay", TOUCH_VISUALIZER_DEVICE_OVERLAY_MODE)
    }
}
