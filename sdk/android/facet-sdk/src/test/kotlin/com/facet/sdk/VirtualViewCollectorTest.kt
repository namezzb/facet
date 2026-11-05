package com.facet.sdk

import android.view.View
import com.facet.sdk.virtualview.VirtualViewCollector
import com.facet.sdk.virtualview.VirtualViewCollectorContext
import com.facet.sdk.virtualview.VirtualViewCollectorDescriptor
import com.facet.sdk.virtualview.VirtualViewNode
import com.facet.sdk.virtualview.VirtualViewRect
import dev.fixture.virtualview.collector.VirtualViewCollectorFactory
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertSame
import org.junit.Assert.assertTrue
import org.junit.Test
import org.mockito.Mockito.mock

class VirtualViewCollectorTest {
    @After
    fun tearDown() {
        System.clearProperty("facet.virtualViewCollectorFactory")
        CollectorRegistry.dispose()
        VirtualViewCollectorFactory.collectors = emptyList()
    }

    @Test
    fun `factory collectors are installed as individual Facet registry entries`() {
        System.setProperty("facet.virtualViewCollectorFactory", "dev.fixture.virtualview.collector.VirtualViewCollectorFactory")
        val low = FakeVirtualViewCollector("business.low", priority = 1)
        val high = FakeVirtualViewCollector("business.high", priority = 10)
        VirtualViewCollectorFactory.collectors = listOf(low, high)

        VirtualViewCollectorInstaller.installFrom(javaClass.classLoader)

        val winner = CollectorRegistry.collectorFor(mock(View::class.java))
        assertEquals("business.high", winner?.collectorId)
        assertTrue(winner is VirtualViewTreeCollector)
        assertSame(high, (winner as VirtualViewTreeCollector).businessCollector)
    }

    @Test
    fun `business nodes become virtual DisplayItems with Facet owned properties`() {
        val collector = FakeVirtualViewCollector(
            id = "business.demo",
            nodes = listOf(
                VirtualViewNode(
                    id = "title",
                    className = "Business.Title",
                    frame = VirtualViewRect(1.0, 2.0, 30.0, 12.0),
                    text = "业务标题",
                    properties = mapOf("businessValue" to "kept"),
                ),
            ),
        )

        val items = VirtualViewTreeCollector(collector).collectSubtree(mock(View::class.java))

        assertEquals(1, items.size)
        val item = items.single()
        assertEquals("Business.Title", item.cls)
        assertEquals("业务标题", item.text)
        assertEquals("virtual-view", item.source)
        assertEquals(true, item.virtual)
        assertEquals("business.demo", item.properties?.get("virtualView.collector.id"))
        assertEquals("Demo business.demo", item.properties?.get("virtualView.collector.displayName"))
        assertEquals("title", item.properties?.get("virtualView.node.id"))
        assertEquals("kept", item.properties?.get("businessValue"))
    }

    @Test
    fun `invalid business subtree fails closed`() {
        val collector = FakeVirtualViewCollector(
            id = "business.invalid",
            nodes = listOf(
                VirtualViewNode(
                    id = "same",
                    className = "Business.One",
                    frame = VirtualViewRect(0.0, 0.0, 10.0, 10.0),
                ),
                VirtualViewNode(
                    id = "same",
                    className = "Business.Two",
                    frame = VirtualViewRect(10.0, 0.0, 10.0, 10.0),
                ),
            ),
        )

        assertTrue(VirtualViewTreeCollector(collector).collectSubtree(mock(View::class.java)).isEmpty())
    }

    private class FakeVirtualViewCollector(
        id: String,
        priority: Int = 0,
        private val nodes: List<VirtualViewNode> = emptyList(),
    ) : VirtualViewCollector {
        override val descriptor = VirtualViewCollectorDescriptor(
            id = id,
            displayName = "Demo $id",
            priority = priority,
        )

        override fun canCollect(view: View): Boolean = true

        override fun collectSubtree(
            host: View,
            context: VirtualViewCollectorContext,
        ): List<VirtualViewNode> = nodes
    }
}
