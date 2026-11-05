package com.facet.sdk

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class WindowSecureFlagGuardTest {
    private data class Target(val name: String)

    private class Harness {
        val clearCounts = mutableMapOf<Target, Int>()
        val restoreCounts = mutableMapOf<Target, Int>()
        val listeners = mutableMapOf<Target, () -> Unit>()
        /** 模拟宿主窗口当前是否置着 FLAG_SECURE —— clear 只有在置着时才算真的清掉。 */
        val secure = mutableMapOf<Target, Boolean>()

        val guard = WindowSecureFlagGuard<Target, () -> Unit>(
            clearSecureFlag = { target ->
                clearCounts[target] = clearCounts.getOrDefault(target, 0) + 1
                if (secure[target] == true) {
                    secure[target] = false
                    true
                } else {
                    false
                }
            },
            restoreSecureFlag = { target ->
                restoreCounts[target] = restoreCounts.getOrDefault(target, 0) + 1
                secure[target] = true
            },
            addBeforeDrawListener = { target, listener ->
                listeners[target] = listener
                listener
            },
            removeBeforeDrawListener = { target, listener ->
                if (listeners[target] === listener) listeners.remove(target)
            },
        )
    }

    @Test
    fun clearsImmediatelyAndBeforeEveryDrawWhileResumed() {
        val harness = Harness()
        val activity = Target("short-drama")

        harness.guard.setEnabled(true)
        harness.guard.onResumed(activity)
        assertEquals(1, harness.clearCounts[activity])

        harness.listeners.getValue(activity).invoke()
        harness.listeners.getValue(activity).invoke()

        assertEquals(3, harness.clearCounts[activity])
    }

    @Test
    fun detachesOnPauseAndReattachesWhenConfigurationIsReenabled() {
        val harness = Harness()
        val activity = Target("player")

        harness.guard.onResumed(activity)
        harness.guard.setEnabled(true)
        assertTrue(harness.listeners.containsKey(activity))

        harness.guard.setEnabled(false)
        assertFalse(harness.listeners.containsKey(activity))

        harness.guard.setEnabled(true)
        assertTrue(harness.listeners.containsKey(activity))
        assertEquals(2, harness.clearCounts[activity])

        harness.guard.onPaused(activity)
        assertFalse(harness.listeners.containsKey(activity))
    }

    @Test
    fun movesTheObserverWhenTheForegroundActivityChanges() {
        val harness = Harness()
        val first = Target("first")
        val second = Target("second")

        harness.guard.setEnabled(true)
        harness.guard.onResumed(first)
        harness.guard.onResumed(second)

        assertFalse(harness.listeners.containsKey(first))
        assertTrue(harness.listeners.containsKey(second))
        assertEquals(1, harness.clearCounts[first])
        assertEquals(1, harness.clearCounts[second])
    }

    /**
     * 2026-08-04 端到端实测抓到的缺陷：停止时只摘监听、不还 flag，于是 API 报「未在绕过」
     * 而画面仍对所有截屏/录屏敞开。
     */
    @Test
    fun restoresTheFlagItClearedWhenDisabled() {
        val harness = Harness()
        val activity = Target("player")
        harness.secure[activity] = true

        harness.guard.setEnabled(true)
        harness.guard.onResumed(activity)
        assertEquals(false, harness.secure[activity])

        harness.guard.setEnabled(false)

        assertEquals(1, harness.restoreCounts[activity])
        assertEquals(true, harness.secure[activity])
    }

    @Test
    fun doesNotAddSecureToAWindowThatNeverHadIt() {
        val harness = Harness()
        val activity = Target("plain")
        harness.secure[activity] = false

        harness.guard.setEnabled(true)
        harness.guard.onResumed(activity)
        harness.guard.setEnabled(false)

        // 宿主本来没置位，凭空加上 secure 会改变它的行为。
        assertEquals(null, harness.restoreCounts[activity])
        assertEquals(false, harness.secure[activity])
    }

    @Test
    fun restoresOnPauseAndClearsAgainOnNextResume() {
        val harness = Harness()
        val activity = Target("player")
        harness.secure[activity] = true

        harness.guard.setEnabled(true)
        harness.guard.onResumed(activity)
        harness.guard.onPaused(activity)
        assertEquals(true, harness.secure[activity])

        harness.guard.onResumed(activity)
        assertEquals(false, harness.secure[activity])
    }

    @Test
    fun restoresTheOutgoingActivityWhenTheForegroundChanges() {
        val harness = Harness()
        val first = Target("first")
        val second = Target("second")
        harness.secure[first] = true
        harness.secure[second] = true

        harness.guard.setEnabled(true)
        harness.guard.onResumed(first)
        harness.guard.onResumed(second)

        // 切走的那个必须还回去，否则它会一直裸着直到进程结束。
        assertEquals(true, harness.secure[first])
        assertEquals(false, harness.secure[second])
    }
}
