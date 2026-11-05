package com.facet.sdk

import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test

class DesignModeStateTest {
    private val seen = ArrayList<Boolean>()
    private val listener = FacetDesignModeListener { seen += it }
    private var clock = 0L
    private val scheduled = ArrayList<Long>()

    @Before
    fun setUp() {
        DesignModeState.dispatch = { it.run() }
        DesignModeState.now = { clock }
        DesignModeState.scheduleExpiry = { scheduled += it }
        DesignModeState.setConnection("local", false)
        DesignModeState.setConnection("remote", false)
        DesignModeState.resetForTest()
        DesignModeState.addListener(listener)
    }

    @After
    fun tearDown() {
        DesignModeState.removeListener(listener)
        DesignModeState.setConnection("local", false)
        DesignModeState.setConnection("remote", false)
    }

    @Test
    fun onOnlyWhileHeldAndConnected() {
        // 没连接时要了也不生效
        assertFalse(DesignModeState.request(true, "core-a", TTL))
        assertEquals(emptyList<Boolean>(), seen)
        DesignModeState.setConnection("local", true)
        assertTrue(DesignModeState.on)
        assertFalse(DesignModeState.request(false, "core-a", TTL))
        assertTrue(DesignModeState.request(true, "core-a", TTL))
        assertEquals(listOf(true, false, true), seen)
    }

    @Test
    fun oneCoreLettingGoKeepsItOnForAnother() {
        DesignModeState.setConnection("local", true)
        DesignModeState.request(true, "core-a", TTL)
        DesignModeState.request(true, "core-b", TTL)
        assertTrue("core-b 还持有", DesignModeState.request(false, "core-a", TTL))
        assertFalse(DesignModeState.request(false, "core-b", TTL))
        assertEquals(listOf(true, false), seen)
    }

    @Test
    fun aCoreThatStopsRenewingRunsOut() {
        DesignModeState.setConnection("local", true)
        DesignModeState.request(true, "core-a", TTL)
        clock = 30_000
        DesignModeState.request(true, "core-b", TTL) // core-b 续着，core-a 不再续（进程没了）
        assertEquals(listOf(TTL, TTL - 30_000), scheduled)
        clock = TTL
        assertTrue("core-a 到期，core-b 还在", DesignModeState.sweep())
        clock = TTL + 30_000
        assertFalse(DesignModeState.sweep())
        assertEquals(listOf(true, false), seen)
    }

    @Test
    fun lastConnectionDroppingTurnsItOffAndForgetsTheLeases() {
        DesignModeState.setConnection("local", true)
        DesignModeState.setConnection("remote", true)
        DesignModeState.request(true, "core-a", TTL)
        DesignModeState.setConnection("remote", false)
        assertTrue("还有一条连接，照开", DesignModeState.on)
        DesignModeState.setConnection("local", false)
        assertFalse(DesignModeState.on)
        // 重连不自动恢复：要 core 再送一次
        DesignModeState.setConnection("local", true)
        assertFalse(DesignModeState.on)
        assertEquals(listOf(true, false), seen)
    }

    @Test
    fun listenerAddedWhileOnIsToldRightAway() {
        DesignModeState.setConnection("local", true)
        DesignModeState.request(true, "core-a", TTL)
        val late = ArrayList<Boolean>()
        val lateListener = FacetDesignModeListener { late += it }
        DesignModeState.addListener(lateListener)
        assertEquals(listOf(true), late)
        DesignModeState.removeListener(lateListener)
    }

    private companion object {
        const val TTL = 90_000L
    }
}
