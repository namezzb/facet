package com.facet.sdk

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class ConnectionBoundScreenCaptureBypassStateTest {
    @Test
    fun defaultsOnOnlyAfterTheFirstConnection() {
        val applied = mutableListOf<Boolean>()
        val state = ConnectionBoundScreenCaptureBypassState(onEffectiveChange = applied::add)

        assertFalse(state.snapshot().effective)

        val connected = state.setConnection("local", true)

        assertTrue(connected.requested)
        assertTrue(connected.effective)
        assertEquals(listOf(true), applied)
    }

    @Test
    fun explicitDisableWinsAcrossReconnectsInTheSameProcess() {
        val applied = mutableListOf<Boolean>()
        val state = ConnectionBoundScreenCaptureBypassState(onEffectiveChange = applied::add)
        state.setConnection("remote-1", true)

        state.setRequested(false)
        state.setConnection("remote-1", false)
        val reconnected = state.setConnection("remote-2", true)

        assertFalse(reconnected.requested)
        assertFalse(reconnected.effective)
        assertEquals(listOf(true, false), applied)
    }

    @Test
    fun oneDisconnectDoesNotDisableAnotherLiveConnection() {
        val applied = mutableListOf<Boolean>()
        val state = ConnectionBoundScreenCaptureBypassState(onEffectiveChange = applied::add)
        state.setConnection("local", true)
        state.setConnection("remote", true)

        val oneLeft = state.setConnection("local", false)

        assertTrue(oneLeft.effective)
        assertEquals(1, oneLeft.connectionCount)
        assertEquals(listOf(true), applied)
    }

    @Test
    fun lastDisconnectAlwaysRestoresProtection() {
        val applied = mutableListOf<Boolean>()
        val state = ConnectionBoundScreenCaptureBypassState(onEffectiveChange = applied::add)
        state.setConnection("local", true)

        val disconnected = state.setConnection("local", false)

        assertTrue(disconnected.requested)
        assertFalse(disconnected.effective)
        assertEquals(listOf(true, false), applied)
    }

    @Test
    fun duplicateConnectionCallbacksAreIdempotent() {
        val applied = mutableListOf<Boolean>()
        val state = ConnectionBoundScreenCaptureBypassState(onEffectiveChange = applied::add)

        state.setConnection("local", true)
        state.setConnection("local", true)
        state.setConnection("local", false)
        state.setConnection("local", false)

        assertEquals(listOf(true, false), applied)
        assertEquals(0, state.snapshot().connectionCount)
    }
}
