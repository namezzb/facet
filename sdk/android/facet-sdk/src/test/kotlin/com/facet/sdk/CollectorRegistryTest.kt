package com.facet.sdk

import android.view.View
import com.facet.sdk.transport.DisplayItem
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertSame
import org.junit.Assert.assertTrue
import org.junit.Test
import org.mockito.Mockito.mock

class CollectorRegistryTest {
    @Test
    fun `same-source engines require an unambiguous node owner`() {
        val first = FakeCollector("engine-one", sharedSource = "flutter", nodeId = 10)
        val second = FakeCollector("engine-two", sharedSource = "flutter", nodeId = 20)
        CollectorRegistry.registerAll(listOf(first, second))
        assertNull(CollectorRegistry.collectorForSource("flutter"))
        assertSame(first, CollectorRegistry.collectorForSource("flutter", 10))
        assertSame(second, CollectorRegistry.collectorForSource("flutter", 20))
        assertNull(CollectorRegistry.collectorForSource("flutter", 99))
    }
    @After
    fun tearDown() {
        CollectorRegistry.dispose()
    }

    @Test
    fun `highest priority collector wins across the unified registry`() {
        val host = mock(View::class.java)
        val low = FakeCollector("low", priority = 1)
        val high = FakeCollector("high", priority = 10)
        CollectorRegistry.registerAll(listOf(low, high))

        assertSame(high, CollectorRegistry.collectorFor(host))
    }

    @Test
    fun `equal priority match fails closed instead of depending on registration order`() {
        val host = mock(View::class.java)
        CollectorRegistry.registerAll(listOf(
            FakeCollector("one", priority = 3),
            FakeCollector("two", priority = 3),
        ))

        assertNull(CollectorRegistry.collectorFor(host))
    }

    @Test
    fun `throwing matcher is isolated and a healthy collector can still win`() {
        val host = mock(View::class.java)
        val healthy = FakeCollector("healthy", priority = 1)
        CollectorRegistry.registerAll(listOf(
            FakeCollector("broken", priority = 20, throwOnMatch = true),
            healthy,
        ))

        assertSame(healthy, CollectorRegistry.collectorFor(host))
    }

    @Test
    fun `batch registration rejects duplicate ids atomically`() {
        val result = runCatching {
            CollectorRegistry.registerAll(listOf(
                FakeCollector("same"),
                FakeCollector("same"),
            ))
        }

        assertTrue(result.isFailure)
        assertEquals(null, CollectorRegistry.collectorFor(mock(View::class.java)))
    }

    private class FakeCollector(
        override val collectorId: String,
        override val priority: Int = 0,
        private val throwOnMatch: Boolean = false,
        private val sharedSource: String = collectorId,
        private val nodeId: Int? = null,
    ) : ViewTreeCollector {
        override val source: String = sharedSource
        override fun ownsNode(oid: Int): Boolean = oid == nodeId

        override fun canCollect(view: View): Boolean {
            if (throwOnMatch) error("match failed")
            return true
        }

        override fun prefetch(onComplete: () -> Unit) = onComplete()

        override fun collectSubtree(container: View): List<DisplayItem> = emptyList()

        override fun markTimedOut() = Unit
    }
}
