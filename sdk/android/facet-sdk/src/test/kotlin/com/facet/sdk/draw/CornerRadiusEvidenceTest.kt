package com.facet.sdk.draw

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import kotlin.math.pow

class CornerRadiusEvidenceTest {

    @Test
    fun uniformRadiusAcceptsSmallSamplingNoiseAndRejectsAsymmetricCorners() {
        assertEquals(8f, uniformCornerRadiusPx(listOf(8f, 8.2f, 7.8f, 8f))!!, 0.01f)
        assertNull(uniformCornerRadiusPx(listOf(4f, 4f, 12f, 12f)))
        assertNull(uniformCornerRadiusPx(listOf(8f, 8f, 0f, 0f)))
        assertNull(uniformCornerRadiusPx(listOf(0f, Float.NaN)))
    }

    @Test
    fun fullSurfaceRoundRectIgnoresSmallBadges() {
        val operations = listOf(
            DrawOp.RoundRect(intArrayOf(0, 0, 100, 60), 8f, 8f, 0, "fill", 0f),
            DrawOp.RoundRect(intArrayOf(80, 0, 100, 20), 10f, 10f, 0, "fill", 0f),
        )
        assertEquals(8f, fullSurfaceRoundRectRadiusPx(operations, 100, 60)!!, 0.01f)
    }

    @Test
    fun alphaEstimatorRecognizesOnlySymmetricRoundedMasks() {
        val width = 40
        val height = 28
        val radius = 6f
        fun roundedAlpha(x: Int, y: Int): Int {
            val inMiddle = x >= radius && x < width - radius || y >= radius && y < height - radius
            if (inMiddle) return 255
            val cx = if (x < radius) radius - 0.5f else width - radius - 0.5f
            val cy = if (y < radius) radius - 0.5f else height - radius - 0.5f
            return if ((x - cx).pow(2) + (y - cy).pow(2) <= radius.pow(2)) 255 else 0
        }
        val estimated = estimateRoundedAlphaRadiusPx(width, height, ::roundedAlpha)
        assertTrue(estimated != null && estimated in 5f..7f)

        assertNull(estimateRoundedAlphaRadiusPx(width, height) { x, y ->
            if (x == 0 && y == 0) 0 else 255
        })
    }
}
