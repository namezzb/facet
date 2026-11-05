package com.facet.sdk

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class IvarTracerTest {
    private class Widget
    private open class BaseScreen {
        @Suppress("unused") val inherited = Widget()
    }
    private class Screen : BaseScreen() {
        @Suppress("unused") val own = Widget()
        @Suppress("unused") val empty: Widget? = null
        @Suppress("unused") val self = this
        companion object {
            @Suppress("unused") @JvmStatic val shared = Widget()
        }
    }

    // 真实采集按声明类型过滤 android 的 View/Activity/Fragment/GestureDetector；这里换成 Widget，
    // 直接验证类链、static 跳过、null 跳过与宿主类名的口径。
    private fun traceScreen(scope: IvarTraceScope): Pair<Screen, IvarTraceIndex> {
        val screen = Screen()
        val index = IvarTraceIndex()
        IvarTracer.markFields(
            screen, scope, interesting = { it is Widget }, index = index,
            declaredType = { Widget::class.java.isAssignableFrom(it) },
        )
        return screen to index
    }

    @Test
    fun `app scope walks the whole app class chain and names the declaring class`() {
        val (screen, index) = traceScreen(IvarTraceScope.APP_CLASSES)
        assertEquals(listOf(IvarTrace("Screen", "own", "", Screen::class.java.name)), index.tracesFor(screen.own))
        assertEquals(listOf(IvarTrace("BaseScreen", "inherited", "", BaseScreen::class.java.name)), index.tracesFor(screen.inherited))
        assertNull("static 字段不读", index.tracesFor(Screen.shared))
        assertEquals(1, index.hostCount)
    }

    private class FirstNamespace {
        open class Host {
            val inherited = Widget()
        }
    }
    private class SecondNamespace {
        class Host : FirstNamespace.Host() {
            val own = Widget()
        }
    }

    @Test
    fun `same simple names keep distinct nested declaring class identities`() {
        val host = SecondNamespace.Host()
        val index = IvarTraceIndex()
        IvarTracer.markFields(
            host, IvarTraceScope.APP_CLASSES, interesting = { it is Widget }, index = index,
            declaredType = { it == Widget::class.java },
        )
        val own = index.tracesFor(host.own)!!.single()
        val inherited = index.tracesFor(host.inherited)!!.single()
        assertEquals("Host", own.hostClassName)
        assertEquals("Host", inherited.hostClassName)
        assertEquals(SecondNamespace.Host::class.java.name, own.qualifiedHostClassName)
        assertEquals(FirstNamespace.Host::class.java.name, inherited.qualifiedHostClassName)
        assertFalse(own.qualifiedHostClassName == inherited.qualifiedHostClassName)
        assertTrue(own.qualifiedHostClassName!!.contains('$'))
    }

    @Test
    fun `off scope never touches reflection`() {
        val (screen, index) = traceScreen(IvarTraceScope.OFF)
        assertNull(index.tracesFor(screen.own))
        assertEquals(0, index.fieldReads)
    }

    @Test
    fun `stop rules separate app classes from platform and support libraries`() {
        assertTrue(IvarTracer.stopsAt(java.util.ArrayList::class.java, IvarTraceScope.APP_CLASSES))
        assertTrue(IvarTracer.stopsAt(android.view.ViewGroup::class.java, IvarTraceScope.APP_CLASSES))
        assertTrue(IvarTracer.stopsAt(android.app.Activity::class.java, IvarTraceScope.APP_CLASSES))
        assertFalse(IvarTracer.stopsAt(Screen::class.java, IvarTraceScope.APP_CLASSES))

        assertTrue("旧口径在 View 处截止", IvarTracer.stopsAt(android.view.ViewGroup::class.java, IvarTraceScope.ALL_CLASSES))
        assertFalse("旧口径会扫 Activity", IvarTracer.stopsAt(android.app.Activity::class.java, IvarTraceScope.ALL_CLASSES))
        assertFalse(IvarTracer.stopsAt(android.widget.TextView::class.java, IvarTraceScope.ALL_CLASSES))
    }

    @Test
    fun `host switch only reaches the two product scopes`() {
        // 宿主 API 是个布尔；ALL_CLASSES 是量成本上界用的内部口径，从这里到不了（planning/65 §3.3）。
        val original = Facet.ivarTraceEnabled
        try {
            Facet.ivarTraceEnabled = true
            assertEquals(IvarTraceScope.APP_CLASSES, Facet.ivarTraceScope)
            Facet.ivarTraceEnabled = false
            assertEquals(IvarTraceScope.OFF, Facet.ivarTraceScope)
        } finally {
            Facet.ivarTraceEnabled = original
        }
    }

    @Test
    fun `scope parses its wire names`() {
        assertEquals(IvarTraceScope.APP_CLASSES, IvarTraceScope.parse("appClasses"))
        assertEquals(IvarTraceScope.ALL_CLASSES, IvarTraceScope.parse("allClasses"))
        assertNull(IvarTraceScope.parse("everything"))
        assertNull(IvarTraceScope.parse(null))
    }
}
