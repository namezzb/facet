package com.facet.sdk

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

class AndroidDeviceIdentityTest {
    @Test
    fun usesBuildModelAsDisplayModel() {
        assertEquals("Pixel 9 Pro", AndroidDeviceIdentity.displayModel(" Pixel 9 Pro "))
    }

    @Test
    fun fallsBackToAndroidWhenBuildModelIsBlank() {
        assertEquals("Android", AndroidDeviceIdentity.displayModel(""))
        assertEquals("Android", AndroidDeviceIdentity.displayModel(null))
    }

    @Test
    fun buildsDebugIdentifierFromManufacturerProductAndDevice() {
        assertEquals(
            "google/caiman/caiman",
            AndroidDeviceIdentity.modelIdentifier(" google ", "caiman", " caiman "),
        )
    }

    @Test
    fun skipsBlankIdentifierSegments() {
        assertEquals(
            "samsung/e3q",
            AndroidDeviceIdentity.modelIdentifier("samsung", "", "e3q"),
        )
        assertNull(AndroidDeviceIdentity.modelIdentifier("", " ", null))
    }
}
