package com.facet.sdk.draw

import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class DrawOpTest {
    @Test fun fullViewDrawCoversTheViewWithinOnePixel() {
        // 海报铺满 222×310 的 View；取整差 1px 也算
        assertTrue(coversView(intArrayOf(0, 0, 222, 310), 222, 310))
        assertTrue(coversView(intArrayOf(-1, 1, 221, 311), 222, 310))
    }

    @Test fun partialOrEmptyDrawsDoNotCover() {
        // 右上角的「独播」角标只占一角
        assertFalse(coversView(intArrayOf(135, 11, 211, 55), 222, 310))
        assertFalse(coversView(intArrayOf(0, 0, 222, 310), 0, 0))
        assertFalse(coversView(intArrayOf(0, 0, 222), 222, 310))
    }
}
