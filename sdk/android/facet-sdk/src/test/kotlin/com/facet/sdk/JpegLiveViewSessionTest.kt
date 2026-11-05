package com.facet.sdk

import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class JpegLiveViewSessionTest {
    @Test
    fun capturesImmediatelyWhenAppContentRedraws() {
        assertTrue(jpegFrameCaptureDue(true, 200, 100, 1_000))
    }

    @Test
    fun idlesUntilHeartbeatWhenContentIsStatic() {
        assertFalse(jpegFrameCaptureDue(false, 999, 100, 1_000))
        assertTrue(jpegFrameCaptureDue(false, 1_100, 100, 1_000))
    }

    @Test
    fun capturesTheFirstFrameAndRecoversFromClockReset() {
        assertTrue(jpegFrameCaptureDue(false, 100, 0, 1_000))
        assertTrue(jpegFrameCaptureDue(false, 100, 200, 1_000))
    }
}
