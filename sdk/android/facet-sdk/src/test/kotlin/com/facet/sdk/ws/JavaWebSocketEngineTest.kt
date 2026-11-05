package com.facet.sdk.ws

import org.java_websocket.WebSocket
import org.java_websocket.drafts.Draft_17
import org.java_websocket.handshake.ClientHandshake
import org.java_websocket.server.WebSocketServer
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.IOException
import java.net.InetAddress
import java.net.InetSocketAddress
import java.net.Socket
import java.nio.ByteBuffer
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicInteger
import java.util.concurrent.atomic.AtomicReference

class JavaWebSocketEngineTest {
    @Test
    fun exchangesTextAndBinaryOverDraft17() {
        val serverText = CountDownLatch(1)
        val serverError = AtomicReference<Exception?>()
        val clientVersion = AtomicReference<String?>()
        val clientHeader = AtomicReference<String?>()
        val server = object : WebSocketServer(
            InetSocketAddress(InetAddress.getLoopbackAddress(), 0),
            1,
            listOf(Draft_17())
        ) {
            override fun onOpen(connection: WebSocket, handshake: ClientHandshake) {
                clientVersion.set(handshake.getFieldValue("Sec-WebSocket-Version"))
                clientHeader.set(handshake.getFieldValue("X-Facet-Test"))
                connection.send("server-text")
                connection.send(byteArrayOf(1, 2, 3))
            }

            override fun onMessage(connection: WebSocket, message: String) {
                if (message == "client-text") {
                    serverText.countDown()
                }
            }

            override fun onClose(connection: WebSocket, code: Int, reason: String, remote: Boolean) = Unit

            override fun onError(connection: WebSocket?, error: Exception) {
                serverError.compareAndSet(null, error)
            }
        }

        val opened = CountDownLatch(1)
        val textMessage = CountDownLatch(1)
        val binaryMessage = CountDownLatch(1)
        val closed = CountDownLatch(1)
        val receivedBinary = AtomicReference<ByteArray?>()
        val failure = AtomicReference<Throwable?>()

        server.start()
        try {
            val port = awaitServerPort(server)
            val connection = JavaWebSocketEngine().connect(
                "ws://127.0.0.1:$port/sdk-relay",
                mapOf("X-Facet-Test" to "draft-17"),
                object : FacetWebSocketEngine.Listener {
                    override fun onOpen() {
                        opened.countDown()
                    }

                    override fun onMessage(text: String) {
                        if (text == "server-text") {
                            textMessage.countDown()
                        }
                    }

                    override fun onMessage(bytes: ByteArray) {
                        receivedBinary.set(bytes)
                        binaryMessage.countDown()
                    }

                    override fun onClosing(code: Int, reason: String) = Unit

                    override fun onClosed(code: Int, reason: String) {
                        closed.countDown()
                    }

                    override fun onFailure(error: Throwable) {
                        failure.compareAndSet(null, error)
                    }
                }
            )

            assertTrue("client did not open", opened.await(3, TimeUnit.SECONDS))
            assertTrue("server text was not received", textMessage.await(3, TimeUnit.SECONDS))
            assertTrue("server binary was not received", binaryMessage.await(3, TimeUnit.SECONDS))
            assertTrue("client send failed", connection.send("client-text"))
            assertTrue("server did not receive client text", serverText.await(3, TimeUnit.SECONDS))
            assertEquals("13", clientVersion.get())
            assertEquals("draft-17", clientHeader.get())
            assertArrayEquals(byteArrayOf(1, 2, 3), receivedBinary.get())
            assertEquals(null, failure.get())
            assertEquals(null, serverError.get())

            connection.close(1000, "test-complete")
            assertTrue("client did not close", closed.await(3, TimeUnit.SECONDS))
        } finally {
            server.stop(1_000)
        }
    }

    @Test
    fun handsPreparedSocketToClientForSecureConnection() {
        val serverOpened = CountDownLatch(1)
        val server = object : WebSocketServer(
            InetSocketAddress(InetAddress.getLoopbackAddress(), 0),
            1,
            listOf(Draft_17())
        ) {
            override fun onOpen(connection: WebSocket, handshake: ClientHandshake) {
                serverOpened.countDown()
                connection.send("prepared-socket")
            }

            override fun onMessage(connection: WebSocket, message: String) = Unit
            override fun onClose(connection: WebSocket, code: Int, reason: String, remote: Boolean) = Unit
            override fun onError(connection: WebSocket?, error: Exception) = Unit
        }
        val opened = CountDownLatch(1)
        val received = CountDownLatch(1)
        val failure = AtomicReference<Throwable?>()
        val connectorScheme = AtomicReference<String?>()

        server.start()
        try {
            val port = awaitServerPort(server)
            val connector = TlsSocketConnector { uri, timeoutMs, trackSocket ->
                connectorScheme.set(uri.scheme)
                Socket().also { socket ->
                    check(trackSocket(socket))
                    socket.connect(InetSocketAddress(uri.host, uri.port), timeoutMs)
                }
            }
            val connection = JavaWebSocketEngine(connector).connect(
                "wss://127.0.0.1:$port/sdk-relay",
                emptyMap(),
                object : FacetWebSocketEngine.Listener {
                    override fun onOpen() {
                        opened.countDown()
                    }

                    override fun onMessage(text: String) {
                        if (text == "prepared-socket") {
                            received.countDown()
                        }
                    }

                    override fun onClosing(code: Int, reason: String) = Unit
                    override fun onClosed(code: Int, reason: String) = Unit
                    override fun onFailure(error: Throwable) {
                        failure.compareAndSet(null, error)
                    }
                }
            )

            assertTrue("client did not open over the prepared socket", opened.await(3, TimeUnit.SECONDS))
            assertTrue("server did not accept the prepared socket", serverOpened.await(3, TimeUnit.SECONDS))
            assertTrue("client did not receive data over the prepared socket", received.await(3, TimeUnit.SECONDS))
            assertEquals("wss", connectorScheme.get())
            assertEquals(null, failure.get())
            connection.cancel()
        } finally {
            server.stop(1_000)
        }
    }

    @Test
    fun secureConnectReturnsImmediatelyAndCancelClosesPreparingSocket() {
        val connectorEntered = CountDownLatch(1)
        val releaseConnector = CountDownLatch(1)
        val connectorFinished = CountDownLatch(1)
        val preparingSocket = RecordingSocket()
        val failures = AtomicInteger(0)
        val connector = TlsSocketConnector { _, _, trackSocket ->
            check(trackSocket(preparingSocket))
            connectorEntered.countDown()
            try {
                releaseConnector.await(3, TimeUnit.SECONDS)
                throw IOException("cancelled")
            } finally {
                connectorFinished.countDown()
            }
        }
        val engine = JavaWebSocketEngine(connector)
        val startedAt = System.nanoTime()

        val connection = engine.connect(
            "wss://relay.example.test/sdk-relay",
            emptyMap(),
            object : FacetWebSocketEngine.Listener {
                override fun onOpen() = Unit
                override fun onMessage(text: String) = Unit
                override fun onClosing(code: Int, reason: String) = Unit
                override fun onClosed(code: Int, reason: String) = Unit
                override fun onFailure(error: Throwable) {
                    failures.incrementAndGet()
                }
            }
        )

        val elapsedMs = TimeUnit.NANOSECONDS.toMillis(System.nanoTime() - startedAt)
        assertTrue("secure connect blocked the caller for ${elapsedMs}ms", elapsedMs < 500)
        assertTrue(connectorEntered.await(1, TimeUnit.SECONDS))
        connection.cancel()
        assertTrue(preparingSocket.closed)
        releaseConnector.countDown()
        assertTrue(connectorFinished.await(1, TimeUnit.SECONDS))
        Thread.sleep(50)
        assertEquals(0, failures.get())
    }

    private fun awaitServerPort(server: WebSocketServer): Int {
        val deadline = System.nanoTime() + TimeUnit.SECONDS.toNanos(3)
        while (System.nanoTime() < deadline) {
            val port = server.port
            if (port > 0) return port
            Thread.sleep(10)
        }
        assertFalse("WebSocket test server did not bind", true)
        assertNotNull(server.address)
        return server.port
    }

    private class RecordingSocket : Socket() {
        @Volatile
        var closed = false

        override fun close() {
            closed = true
        }
    }
}
