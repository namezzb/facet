package com.facet.sdk

import com.facet.sdk.ws.FacetWebSocketEngine
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import java.util.Collections
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean

class RemoteOutboundDispatcherTest {
    @Test
    fun prioritizesControlAndBoundsVideoBeforeSocketQueue() {
        val connection = FakeConnection().apply { buffered = true }
        val dispatcher = RemoteOutboundDispatcher { connection }
        try {
            repeat(9) { dispatcher.sendVideo(byteArrayOf(0, it.toByte())) }
            dispatcher.sendVideo(byteArrayOf(1, 99))
            dispatcher.sendControl("response")
            connection.buffered = false

            waitUntil { connection.sent.size >= 2 }
            assertEquals("text:response", connection.sent[0])
            assertEquals("binary:1", connection.sent[1])
            assertTrue(dispatcher.droppedVideoFrames.get() >= 9)
        } finally {
            dispatcher.close()
        }
    }

    // 2026-10-10 全量里上一条偶发首发 binary：worker 先 poll 控制队列（空），再查 socket 缓冲、取视频帧，
    // 控制消息恰在这两步之间入队就排到了视频后面。这里把 worker 卡在缓冲检查里、趁机入队控制消息，固定那个交错。
    @Test
    fun controlQueuedWhileWorkerChecksSocketBufferStillPrecedesVideo() {
        val checking = CountDownLatch(1)
        val release = CountDownLatch(1)
        val armed = AtomicBoolean(true)
        val connection = FakeConnection {
            if (armed.compareAndSet(true, false)) {
                checking.countDown()
                release.await(1, TimeUnit.SECONDS)
            }
        }
        val ready = AtomicBoolean(false)
        val dispatcher = RemoteOutboundDispatcher { if (ready.get()) connection else null }
        try {
            dispatcher.sendVideo(byteArrayOf(1, 7))
            ready.set(true)
            assertTrue(checking.await(1, TimeUnit.SECONDS))
            dispatcher.sendControl("response")
            release.countDown()

            waitUntil { connection.sent.size >= 2 }
            assertEquals(listOf("text:response", "binary:1"), connection.sent.take(2))
        } finally {
            dispatcher.close()
        }
    }

    @Test
    fun closeDoesNotLeakInterruptedExceptionAfterSendFailure() {
        val sendStarted = CountDownLatch(1)
        val uncaught = Collections.synchronizedList(mutableListOf<Throwable>())
        val previous = Thread.getDefaultUncaughtExceptionHandler()
        Thread.setDefaultUncaughtExceptionHandler { thread, error ->
            if (thread.name == "facet-relay-outbound") uncaught.add(error) else previous?.uncaughtException(thread, error)
        }
        val connection = object : FacetWebSocketEngine.Connection {
            override fun send(text: String): Boolean {
                sendStarted.countDown()
                throw IllegalStateException("send failed")
            }
            override fun send(bytes: ByteArray): Boolean = true
            override fun hasBufferedData(): Boolean = false
            override fun close(code: Int, reason: String) = Unit
            override fun cancel() = Unit
        }
        val dispatcher = RemoteOutboundDispatcher { connection }
        try {
            dispatcher.sendControl("response")
            assertTrue(sendStarted.await(1, TimeUnit.SECONDS))
            dispatcher.close()
            Thread.sleep(20L)
            assertTrue(uncaught.isEmpty())
        } finally {
            dispatcher.close()
            Thread.setDefaultUncaughtExceptionHandler(previous)
        }
    }

    private fun waitUntil(predicate: () -> Boolean) {
        val deadline = System.currentTimeMillis() + 1_000L
        while (!predicate() && System.currentTimeMillis() < deadline) Thread.sleep(5L)
        assertTrue(predicate())
    }

    private class FakeConnection(
        private val onBufferCheck: () -> Unit = {},
    ) : FacetWebSocketEngine.Connection {
        @Volatile var buffered = false
        val sent: MutableList<String> = Collections.synchronizedList(mutableListOf())
        override fun send(text: String): Boolean = sent.add("text:$text")
        override fun send(bytes: ByteArray): Boolean = sent.add("binary:${bytes.firstOrNull()?.toInt() ?: -1}")
        override fun hasBufferedData(): Boolean {
            onBufferCheck()
            return buffered
        }
        override fun close(code: Int, reason: String) = Unit
        override fun cancel() = Unit
    }
}
