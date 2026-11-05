package com.facet.sdk

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

class AndroidCornerRadiusValueTest {

    private class GetterBackedRadius {
        @Suppress("unused")
        private fun getCornerRadius(): Float = 18f
    }

    private class FieldBackedRadii(
        @Suppress("unused") private val mCornerRadii: FloatArray,
    )

    @Test
    fun readsCommonGetterAndFieldShapes() {
        assertEquals(18f, reflectedUniformCornerRadiusPx(GetterBackedRadius())!!, 0.01f)
        assertEquals(
            8f,
            reflectedUniformCornerRadiusPx(FieldBackedRadii(floatArrayOf(8f, 8f, 8f, 8f)))!!,
            0.01f,
        )
    }

    @Test
    fun rejectsAsymmetricOrImplausiblyLargeValues() {
        assertNull(reflectedUniformCornerRadiusPx(FieldBackedRadii(floatArrayOf(4f, 4f, 12f, 12f))))
        assertNull(reflectedUniformCornerRadiusPx(GetterBackedRadius(), maximum = 10f))
    }
}
