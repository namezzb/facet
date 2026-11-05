package com.facet.sdk.paint

import android.view.View
import org.junit.Assert.*
import org.junit.Test
import org.mockito.Mockito.*

class AndroidTouchCollectorTest {
    @Test fun unavailableRuntimeCannotCertifyTouchOrWindowIdentity() {
        // Local JVM has neither an attached Android window nor a JVMTI agent.
        val view = mock(View::class.java)
        val evidence = AndroidTouchCollector.collect(view, emptyList(), intArrayOf(0, 0))
        assertEquals("unknown", evidence.getString("state"))
        assertFalse(evidence.has("consumesDown"))
        assertNull(AndroidPaintInspector.windowChannelName(view))
        assertEquals(0, AndroidPaintInspector.touchListenerState(view))
        verifyNoInteractions(view)
    }
}
