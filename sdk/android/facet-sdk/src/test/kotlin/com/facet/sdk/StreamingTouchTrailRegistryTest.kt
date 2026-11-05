package com.facet.sdk

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertSame
import org.junit.Test

class StreamingTouchTrailRegistryTest {
    private data class Scheduled(val trail: Any, val runnable: Runnable, val delayMs: Long)

    @Test
    fun rearmCancelsExactRunnableAndIgnoresStaleCallback() {
        val scheduled = mutableListOf<Scheduled>()
        val cancelled = mutableListOf<Scheduled>()
        val expired = mutableListOf<Any>()
        val registry = registry(scheduled, cancelled, expired)
        val trail = Any()

        registry.register("touch-1", trail)
        registry.arm("touch-1", trail, 3_000L)
        registry.arm("touch-1", trail, 3_000L)

        assertEquals(2, scheduled.size)
        assertEquals(1, cancelled.size)
        assertSame(scheduled[0].runnable, cancelled[0].runnable)

        scheduled[0].runnable.run()
        assertSame(trail, registry["touch-1"])
        assertEquals(emptyList<Any>(), expired)

        scheduled[1].runnable.run()
        assertNull(registry["touch-1"])
        assertEquals(listOf(trail), expired)
    }

    @Test
    fun replacementTrailSurvivesPreviousWatchdog() {
        val scheduled = mutableListOf<Scheduled>()
        val cancelled = mutableListOf<Scheduled>()
        val expired = mutableListOf<Any>()
        val registry = registry(scheduled, cancelled, expired)
        val oldTrail = Any()
        val newTrail = Any()

        registry.register("touch-1", oldTrail)
        registry.arm("touch-1", oldTrail, 3_000L)
        registry.register("touch-1", newTrail)
        registry.arm("touch-1", newTrail, 3_000L)

        assertSame(scheduled[0].runnable, cancelled.single().runnable)
        scheduled[0].runnable.run()

        assertSame(newTrail, registry["touch-1"])
        assertEquals(emptyList<Any>(), expired)
    }

    @Test
    fun takeAndClearCancelEveryActiveWatchdog() {
        val scheduled = mutableListOf<Scheduled>()
        val cancelled = mutableListOf<Scheduled>()
        val expired = mutableListOf<Any>()
        val registry = registry(scheduled, cancelled, expired)
        val first = Any()
        val second = Any()

        registry.register("touch-1", first)
        registry.arm("touch-1", first, 3_000L)
        registry.register("touch-2", second)
        registry.arm("touch-2", second, 3_000L)

        assertSame(first, registry.take("touch-1"))
        assertEquals(listOf(second), registry.clear())
        assertEquals(2, cancelled.size)

        scheduled.forEach { it.runnable.run() }
        assertEquals(emptyList<Any>(), expired)
        assertNull(registry["touch-1"])
        assertNull(registry["touch-2"])
    }

    private fun registry(
        scheduled: MutableList<Scheduled>,
        cancelled: MutableList<Scheduled>,
        expired: MutableList<Any>,
    ): StreamingTouchTrailRegistry<Any> = StreamingTouchTrailRegistry(
        postDelayed = { trail, runnable, delayMs ->
            scheduled += Scheduled(trail, runnable, delayMs)
        },
        removeCallback = { trail, runnable ->
            cancelled += Scheduled(trail, runnable, 0L)
        },
        onExpired = { expired += it },
    )
}
