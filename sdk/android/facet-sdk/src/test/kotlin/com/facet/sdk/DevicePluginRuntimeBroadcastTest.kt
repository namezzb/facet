package com.facet.sdk

import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Test

class DevicePluginRuntimeBroadcastTest {
    @Test
    fun broadcastsRuntimeEventsToEveryActiveTransport() {
        val received = mutableListOf<String>()
        val firstOwner = "runtime-broadcast-test-first"
        val secondOwner = "runtime-broadcast-test-second"
        DevicePluginRuntime.registerEventSender(firstOwner) { name, payload ->
            received.add("first:$name:${payload.getInt("applicationState")}")
        }
        DevicePluginRuntime.registerEventSender(secondOwner) { name, payload ->
            received.add("second:$name:${payload.getInt("applicationState")}")
        }

        try {
            DevicePluginRuntime.broadcastTransportEvent(
                "applicationStateChanged",
                JSONObject().put("applicationState", 0),
            )
        } finally {
            DevicePluginRuntime.unregisterEventSender(firstOwner)
            DevicePluginRuntime.unregisterEventSender(secondOwner)
        }

        assertEquals(
            listOf(
                "first:applicationStateChanged:0",
                "second:applicationStateChanged:0",
            ),
            received,
        )
    }
}
