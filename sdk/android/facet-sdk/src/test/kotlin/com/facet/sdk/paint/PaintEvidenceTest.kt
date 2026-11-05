package com.facet.sdk.paint

import org.junit.Assert.*
import org.junit.Test

class PaintEvidenceTest {
    private fun fill(kind: String = "solid", colors: List<Int> = listOf(0xFF262626.toInt())) =
        PaintFill(0f, 0f, 80f, 40f, List(8) { 4f }, kind, colors, 1f)

    @Test fun encodesKnownAbsentClipAndCurrentLocalMapping() {
        val evidence = PaintEvidence(PaintObservation.known(emptyList()), PaintObservation.known(emptyList()),
            PaintObservation.known(emptyList()), PaintObservation.known("source-over"),
            localToScreen = PaintObservation.known(listOf(1f, 0f, 0f, 1f, 42f, 63f)),
            clipBounds = PaintObservation.known(null), childClipBounds = PaintObservation.known(PaintClip(2f, 4f, 80f, 60f)))
        val json = evidence.json()
        assertTrue(json.getJSONObject("clipBounds").has("value"))
        assertTrue(json.getJSONObject("clipBounds").isNull("value"))
        assertEquals(42.0, json.getJSONObject("localToScreen").getJSONArray("value").getDouble(4), 0.001)
        assertEquals(80.0, json.getJSONObject("childClipBounds").getJSONObject("value").getDouble("w"), 0.001)
    }
    @Test fun encodesEmptyUnknownAndAllGradientStopsWithoutLosingAlpha() {
        val fill = PaintFill(8f, 12f, 80f, 40f, List(8) { 4f }, "linear-gradient", listOf(0xFF000000.toInt(), 0x80112233.toInt(), 0x00000000), 0.5f)
        val evidence = PaintEvidence(PaintObservation.known(listOf(fill)), PaintObservation.known(emptyList()), PaintObservation.known(listOf(1, 0)), PaintObservation.unknown("unobserved-blend"))
        val json = evidence.json()
        assertEquals("android-view", json.getString("collector"))
        val colors = json.getJSONObject("background").getJSONArray("value").getJSONObject(0).getJSONArray("colors")
        assertEquals(listOf("#FF000000", "#80112233", "#00000000"), (0..2).map { colors.getString(it) })
        assertEquals(0.5, json.getJSONObject("background").getJSONArray("value").getJSONObject(0).getDouble("alpha"), 0.0001)
        assertEquals(0, json.getJSONObject("foreground").getJSONArray("value").length())
        assertFalse(json.getJSONObject("compositing").has("value"))
        assertEquals("unobserved-blend", json.getJSONObject("compositing").getString("reason"))
    }
    @Test fun zPrecedesEnabledDrawingOrderAndTiesAreStable() {
        assertEquals(listOf(2, 1, 0), sortPaintChildren(listOf(1f, 1f, -1f), listOf(2, 1, 0)))
        assertEquals(listOf(1, 2, 0), sortPaintChildren(listOf(5f, 0f, 0f), listOf(1, 0, 2)))
        assertEquals(emptyList<Int>(), sortPaintChildren(emptyList(), emptyList()))
    }
    @Test fun invalidOrdersAndNonfiniteZCannotBecomeEvidence() {
        assertNull(sortPaintChildren(listOf(1f, 2f), listOf(0, 0)))
        assertNull(sortPaintChildren(listOf(1f, 2f), listOf(0)))
        assertNull(sortPaintChildren(listOf(1f, 2f), listOf(0, 2)))
        assertNull(sortPaintChildren(listOf(Float.NaN), listOf(0)))
    }

    @Test fun knownSingleSolidFillProjectsToStyleBackgroundColor() {
        assertEquals("#FF262626", solidBackgroundColor(PaintObservation.known(listOf(fill()))))
    }

    @Test fun ambiguousOrUncertainPaintCannotProjectToStyleBackgroundColor() {
        val solid = fill()
        assertNull(solidBackgroundColor(PaintObservation.known(emptyList())))
        assertNull(solidBackgroundColor(PaintObservation.known(listOf(solid, solid))))
        assertNull(solidBackgroundColor(PaintObservation.known(listOf(fill("linear-gradient", listOf(0xFF000000.toInt(), 0xFFFFFFFF.toInt()))))))
        assertNull(solidBackgroundColor(PaintObservation.known(listOf(fill(colors = emptyList())))))
        assertNull(solidBackgroundColor(PaintObservation.estimated(listOf(solid), "drawable-read-estimated")))
        assertNull(solidBackgroundColor(PaintObservation.unknown("drawable-read-failed")))
    }

    // 「读不到」要说清失败在哪：异常类 + Drawable 类，不带消息与堆栈。
    @Test fun drawableReadFailureNamesTheExceptionAndDrawableClasses() {
        assertEquals("drawable-read-failed:IllegalStateException@ArrayList",
            drawableReadFailedReason(IllegalStateException::class.java, java.util.ArrayList::class.java))
        assertEquals("drawable-read-failed:NullPointerException",
            drawableReadFailedReason(NullPointerException::class.java, null))
        val anonymous = object : RuntimeException() {}
        assertTrue(drawableReadFailedReason(anonymous.javaClass, null).startsWith("drawable-read-failed:"))
        assertFalse(drawableReadFailedReason(anonymous.javaClass, null).endsWith(":"))
    }
    @Test fun perCornerRadiiTreatsTheOldPlatformNpeAsNoArray() {
        // API ≤ 29 的 getCornerRadii() 没设逐角半径时 NPE（`mRadiusArray.clone()`），API 30+ 返回 null：两者同义。
        assertNull(perCornerRadiiOrNull { throw NullPointerException("Attempt to invoke virtual method 'java.lang.Object float[].clone()' on a null object reference") })
        assertNull(perCornerRadiiOrNull { null })
        assertArrayEquals(floatArrayOf(1f, 1f, 2f, 2f, 3f, 3f, 4f, 4f), perCornerRadiiOrNull { floatArrayOf(1f, 1f, 2f, 2f, 3f, 3f, 4f, 4f) }, 0f)
        // 别的异常不是「没有逐角数组」，照旧冒到 drawable-read-failed。
        assertThrows(IllegalStateException::class.java) { perCornerRadiiOrNull { throw IllegalStateException() } }
    }
}
