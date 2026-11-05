package com.facet.sdk

import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Test

class AppStateContextBridgeTest {
    @Test
    fun addsTopActivityToLifecycleOnlyState() {
        val result = addTopActivityHint(
            JSONObject().put("lifecycle", JSONObject().put("phase", "foreground")),
            " com.example.video.MainActivity ",
        )

        assertEquals(
            "com.example.video.MainActivity",
            result.getJSONObject("businessStateHints").getString("topActivity"),
        )
    }

    @Test
    fun preservesBusinessProvidedTopActivity() {
        val result = addTopActivityHint(
            JSONObject().put(
                "businessStateHints",
                JSONObject().put("topActivity", "BusinessRouteActivity"),
            ),
            "com.example.video.MainActivity",
        )

        assertEquals(
            "BusinessRouteActivity",
            result.getJSONObject("businessStateHints").getString("topActivity"),
        )
    }

    @Test
    fun buildsApplicationStateChangeEventsForTransportRefresh() {
        val foreground = applicationStateChangedEvent(
            phase = "foreground",
            activity = "com.example.video.MainActivity",
            source = "onActivityStarted",
        )
        val background = applicationStateChangedEvent(
            phase = "background",
            activity = "com.example.video.MainActivity",
            source = "onActivityStopped",
        )

        assertEquals(0, foreground.getInt("applicationState"))
        assertEquals("foreground", foreground.getString("phase"))
        assertEquals("com.example.video.MainActivity", foreground.getString("activity"))
        assertEquals("onActivityStarted", foreground.getString("source"))
        assertEquals(2, background.getInt("applicationState"))
    }

    @Test
    fun derivesApplicationStateFromStartedActivityCount() {
        assertEquals(2, androidApplicationState(0))
        assertEquals(2, androidApplicationState(-1))
        assertEquals(0, androidApplicationState(1))
        assertEquals(0, androidApplicationState(2))
    }
}
