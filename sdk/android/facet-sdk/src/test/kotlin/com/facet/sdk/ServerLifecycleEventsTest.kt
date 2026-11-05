package com.facet.sdk

import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import java.net.BindException

class ServerLifecycleEventsTest {
    /** EventStore 是进程级单例：只看这次调用之后新记的那几条。 */
    private fun recordedAfter(action: () -> Unit): List<JSONObject> {
        val before = EventStore.list(null).length().let { n -> if (n == 0) null else EventStore.list(null).getJSONObject(n - 1).getString("id") }
        action()
        val after = EventStore.list(before)
        return (0 until after.length()).map { after.getJSONObject(it) }
    }

    @Test
    fun `回前台恢复被跳过时记下那个 socket 的端口与关没关`() {
        val events = recordedAfter { ServerLifecycleEvents.resume(starting = false, port = 47300, socketClosed = true) }
        assertEquals(1, events.size)
        assertEquals(ServerLifecycleEvents.RESUME, events[0].getString("tag"))
        val params = events[0].getJSONObject("params")
        assertEquals("skipped", params.getString("action"))
        assertEquals(47300, params.getInt("port"))
        assertTrue(params.getBoolean("socketClosed"))
    }

    @Test
    fun `真去重起时 action 是 starting`() {
        val params = recordedAfter { ServerLifecycleEvents.resume(starting = true, port = null, socketClosed = null) }
            .single().getJSONObject("params")
        assertEquals("starting", params.getString("action"))
        assertFalse(params.has("port"))
    }

    @Test
    fun `绑端口失败记端口段与异常`() {
        val params = recordedAfter { ServerLifecycleEvents.bindFailed(47300, 47309, BindException("Address already in use")) }
            .single().getJSONObject("params")
        assertEquals(47300, params.getInt("portStart"))
        assertEquals(47309, params.getInt("portEnd"))
        assertEquals("BindException: Address already in use", params.getString("error"))
    }

    @Test
    fun `回后台：有 socket 时记端口，没有时 hadSocket 为 false`() {
        val events = recordedAfter {
            ServerLifecycleEvents.suspended(47300)
            ServerLifecycleEvents.suspended(null)
        }
        assertEquals(listOf(ServerLifecycleEvents.SUSPENDED, ServerLifecycleEvents.SUSPENDED), events.map { it.getString("tag") })
        assertTrue(events[0].getJSONObject("params").getBoolean("hadSocket"))
        assertEquals(47300, events[0].getJSONObject("params").getInt("port"))
        assertFalse(events[1].getJSONObject("params").getBoolean("hadSocket"))
    }

    @Test
    fun `accept 循环退出记端口、是否 stop、socket 关没关与异常`() {
        val params = recordedAfter {
            ServerLifecycleEvents.acceptLoopExited(47300, stopped = false, socketClosed = true, error = java.net.SocketException("Socket closed"))
        }.single().getJSONObject("params")
        assertEquals(47300, params.getInt("port"))
        assertFalse(params.getBoolean("stopped"))
        assertTrue(params.getBoolean("socketClosed"))
        assertEquals("SocketException: Socket closed", params.getString("error"))
    }

    @Test
    fun `监听与跳过启动各记一条`() {
        val events = recordedAfter {
            ServerLifecycleEvents.listening(47301)
            ServerLifecycleEvents.startSkipped("stopped")
        }
        assertEquals(47301, events[0].getJSONObject("params").getInt("port"))
        assertEquals(ServerLifecycleEvents.START_SKIPPED, events[1].getString("tag"))
        assertEquals("stopped", events[1].getJSONObject("params").getString("reason"))
    }
}
