package com.facet.sdk.draw

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

class CustomDrawExtractorTest {
    @Test fun fourEquallyErasedCornersGiveTheRadius() {
        assertEquals(11f, uniformErasedRadiusPx(floatArrayOf(11f, 11f, 11.5f, 11f))!!, 0f)
    }

    @Test fun partlyOrUnequallyErasedCornersGiveNothing() {
        // 只擦了上面两个角（底部贴着别的卡片）、或四角半径不一样：画出来的不是单一圆角
        assertNull(uniformErasedRadiusPx(floatArrayOf(11f, 11f, 0f, 0f)))
        assertNull(uniformErasedRadiusPx(floatArrayOf(11f, 11f, 16f, 11f)))
        assertNull(uniformErasedRadiusPx(FloatArray(4)))
    }
}
