package com.facet.sdk

import com.facet.sdk.transport.RectPayload
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * planning/208 —— 显示屏 / 窗口几何换算的纯函数单测。
 *
 * golden 值取自真机（Xiaomi Pad 7 / HyperOS / SDK 35，横屏，demo 在 freeform 窗口）：
 * 显示屏 3200×2136 px @440dpi（density 2.75）→ 1164×777 dp；窗口 bounds [75,110][1560,2090]
 * → 1485×1980 px → 540×720 dp @(27.3, 40)。改这些数字前先想清楚设备侧到底变了什么。
 */
class DisplayGeometryTest {
    @Test
    fun 横屏显示屏换算成dp() {
        assertEquals(SizeDp(1164, 777), displaySizeDp(3200, 2136, 2.75f))
    }

    @Test
    fun 竖屏显示屏换算成dp() {
        assertEquals(SizeDp(777, 1164), displaySizeDp(2136, 3200, 2.75f))
    }

    @Test
    fun 非法尺寸或density一律返回null不上报零尺寸() {
        assertNull(displaySizeDp(0, 2136, 2.75f))
        assertNull(displaySizeDp(3200, -1, 2.75f))
        assertNull(displaySizeDp(3200, 2136, 0f))
    }

    @Test
    fun 窗口frame换算成显示屏dp() {
        val frame = windowFrameDp(intArrayOf(75, 110), 1485, 1980, 2.75f)!!
        assertEquals(27.27, frame.x, 0.01)
        assertEquals(40.0, frame.y, 0.01)
        assertEquals(540.0, frame.width, 0.01)
        assertEquals(720.0, frame.height, 0.01)
    }

    @Test
    fun 窗口尺寸非法返回null() {
        assertNull(windowFrameDp(intArrayOf(0, 0), 0, 1980, 2.75f))
        assertNull(windowFrameDp(intArrayOf(0), 1485, 1980, 2.75f))
    }

    @Test
    fun 首次采样算变化() {
        val sample = GeometrySample(SizeDp(1164, 777), 2.75f, null)
        assertTrue(geometryChanged(null, sample))
    }

    @Test
    fun 只有窗口变化也算变化() {
        val screen = SizeDp(1164, 777)
        val before = GeometrySample(screen, 2.75f, RectPayload(27.3, 40.0, 540.0, 720.0))
        val after = GeometrySample(screen, 2.75f, RectPayload(27.3, 40.0, 640.0, 720.0))
        assertTrue(geometryChanged(before, after))
    }

    @Test
    fun 同值不算变化() {
        val sample = GeometrySample(SizeDp(1164, 777), 2.75f, RectPayload(27.3, 40.0, 540.0, 720.0))
        val same = GeometrySample(SizeDp(1164, 777), 2.75f, RectPayload(27.3, 40.0, 540.0, 720.0))
        assertFalse(geometryChanged(sample, same))
    }

    @Test
    fun 亚像素抖动不算变化() {
        // layout 回调会带来 0.x 的浮动，不能因此刷事件。
        val before = GeometrySample(SizeDp(1164, 777), 2.75f, RectPayload(27.3, 40.0, 540.0, 720.0))
        val after = GeometrySample(SizeDp(1164, 777), 2.75f, RectPayload(27.5, 40.2, 540.3, 720.1))
        assertFalse(geometryChanged(before, after))
    }

    @Test
    fun 旋转导致的宽高互换算变化() {
        val before = GeometrySample(SizeDp(777, 1164), 2.75f, null)
        val after = GeometrySample(SizeDp(1164, 777), 2.75f, null)
        assertTrue(geometryChanged(before, after))
    }

    @Test
    fun 事件带上窗口frame与source() {
        val json = deviceGeometryChangedEvent(
            screen = SizeDp(1164, 777),
            density = 2.75f,
            windowScreenFrame = RectPayload(27.3, 40.0, 540.0, 720.0),
            source = "layout",
        )
        assertEquals(1164, json.getInt("screenWidth"))
        assertEquals(777, json.getInt("screenHeight"))
        assertEquals(2.75, json.getDouble("screenScale"), 0.001)
        assertEquals("layout", json.getString("source"))
        assertEquals(540.0, json.getJSONObject("windowScreenFrame").getDouble("width"), 0.001)
    }

    @Test
    fun 没有窗口时事件不带该键() {
        val json = deviceGeometryChangedEvent(SizeDp(1164, 777), 2.75f, null, "configuration")
        assertFalse(json.has("windowScreenFrame"))
    }
}
