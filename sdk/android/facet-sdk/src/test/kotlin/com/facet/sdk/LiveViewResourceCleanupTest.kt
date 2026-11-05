package com.facet.sdk

import org.junit.Assert.assertEquals
import org.junit.Test

class LiveViewResourceCleanupTest {

    @Test
    fun releaseLiveViewResources_releasesProducerBeforeSurfaceAndCodec() {
        val calls = mutableListOf<String>()

        releaseLiveViewResources(
            releaseVirtualDisplay = { calls += "virtualDisplay" },
            releaseSurface = { calls += "surface" },
            stopCodec = { calls += "codec.stop" },
            releaseCodec = { calls += "codec.release" },
        )

        assertEquals(
            listOf("virtualDisplay", "surface", "codec.stop", "codec.release"),
            calls,
        )
    }

    @Test
    fun releaseLiveViewResources_continuesAfterIndividualReleaseFailure() {
        val calls = mutableListOf<String>()
        val errors = mutableListOf<String>()

        releaseLiveViewResources(
            releaseVirtualDisplay = {
                calls += "virtualDisplay"
                throw IllegalStateException("already released")
            },
            releaseSurface = { calls += "surface" },
            stopCodec = {
                calls += "codec.stop"
                throw IllegalStateException("already stopped")
            },
            releaseCodec = { calls += "codec.release" },
            onError = { step, _ -> errors += step },
        )

        assertEquals(
            listOf("virtualDisplay", "surface", "codec.stop", "codec.release"),
            calls,
        )
        assertEquals(listOf("virtualDisplay", "codec.stop"), errors)
    }
}
