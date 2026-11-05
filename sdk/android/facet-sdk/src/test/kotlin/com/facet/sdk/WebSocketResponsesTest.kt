package com.facet.sdk

import java.io.ByteArrayOutputStream
import java.io.IOException
import java.io.OutputStream
import java.util.concurrent.CountDownLatch
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit
import org.junit.Assert.*
import org.junit.Test

class WebSocketResponsesTest {
    @Test fun collectorReplyWritesOffCallerThreadAndPreservesBatchOrder() {
        val executor = Executors.newSingleThreadExecutor()
        val done = CountDownLatch(1)
        val caller = Thread.currentThread()
        var writer: Thread? = null
        val output = object : ByteArrayOutputStream() {
            override fun flush() { writer = Thread.currentThread(); done.countDown() }
        }
        try {
            enqueueWebSocketResponses(executor, output, listOf("first", "second")) { fail("write failed") }
            assertTrue(done.await(3, TimeUnit.SECONDS))
            assertNotSame(caller, writer)
            val expected = byteArrayOf(0x81.toByte(), 5) + "first".toByteArray() +
                byteArrayOf(0x81.toByte(), 6) + "second".toByteArray()
            assertArrayEquals(expected, output.toByteArray())
        } finally { executor.shutdownNow() }
    }

    @Test fun disconnectedSocketIsReportedOnTheWorkerWithoutThrowingIntoCollector() {
        val executor = Executors.newSingleThreadExecutor()
        val failed = CountDownLatch(1)
        val output = object : OutputStream() { override fun write(value: Int) { throw IOException("closed") } }
        try {
            enqueueWebSocketResponses(executor, output, listOf("reply")) { failed.countDown() }
            assertTrue(failed.await(3, TimeUnit.SECONDS))
        } finally { executor.shutdownNow() }
    }
}
