package com.facet.sdk.ws

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertSame
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Test
import java.net.InetSocketAddress
import java.net.Socket
import java.net.SocketAddress
import java.net.URI
import javax.net.ssl.SSLHandshakeException
import javax.net.ssl.SSLSocket
import javax.net.ssl.SSLSocketFactory

class TlsSocketConnectorTest {
    @Test
    fun connectsWrapsHandshakesAndVerifiesBeforeReturning() {
        val rawSocket = RecordingSocket()
        val sslSocket = SSLSocketFactory.getDefault().createSocket() as SSLSocket
        val trackedSockets = mutableListOf<Socket>()
        var wrappedHost: String? = null
        var wrappedPort: Int? = null
        var handshakeCalled = false
        val connector = DefaultTlsSocketConnector(
            rawSocketFactory = { rawSocket },
            sslSocketWrapper = { raw, host, port ->
                assertSame(rawSocket, raw)
                wrappedHost = host
                wrappedPort = port
                sslSocket
            },
            handshaker = {
                assertSame(sslSocket, it)
                assertEquals("HTTPS", it.sslParameters.endpointIdentificationAlgorithm)
                handshakeCalled = true
            },
            nanoTime = { 0L }
        )

        val result = connector.connect(URI("wss://relay.example.test:9443/sdk-relay"), 10_000) {
            trackedSockets += it
            true
        }

        assertSame(sslSocket, result)
        assertEquals(InetSocketAddress("relay.example.test", 9443), rawSocket.endpoint)
        assertEquals(10_000, rawSocket.timeoutMs)
        assertEquals("relay.example.test", wrappedHost)
        assertEquals(9443, wrappedPort)
        assertTrue(handshakeCalled)
        assertEquals(0, sslSocket.soTimeout)
        assertEquals(listOf(rawSocket, sslSocket), trackedSockets)

        sslSocket.close()
        rawSocket.close()
    }

    @Test
    fun closesSocketsWhenTlsEndpointVerificationFailsDuringHandshake() {
        val rawSocket = RecordingSocket()
        val sslSocket = SSLSocketFactory.getDefault().createSocket() as SSLSocket
        val connector = DefaultTlsSocketConnector(
            rawSocketFactory = { rawSocket },
            sslSocketWrapper = { _, _, _ -> sslSocket },
            handshaker = {
                assertEquals("HTTPS", it.sslParameters.endpointIdentificationAlgorithm)
                throw SSLHandshakeException("No subject alternative DNS name matching wrong-host.example")
            },
            nanoTime = { 0L }
        )

        try {
            connector.connect(URI("wss://wrong-host.example/sdk-relay"), 10_000) { true }
            fail("Expected hostname verification to fail")
        } catch (error: SSLHandshakeException) {
            assertTrue(error.message.orEmpty().contains("wrong-host.example"))
        }

        assertTrue(sslSocket.isClosed)
        assertTrue(rawSocket.closed)
    }

    @Test
    fun closesSocketWhenConnectionWasCancelledBeforeTcpConnect() {
        val rawSocket = RecordingSocket()
        val connector = DefaultTlsSocketConnector(
            rawSocketFactory = { rawSocket },
            nanoTime = { 0L }
        )

        try {
            connector.connect(URI("wss://relay.example.test/sdk-relay"), 10_000) { false }
            fail("Expected cancellation to stop TLS setup")
        } catch (_: Exception) {
            // Expected.
        }

        assertFalse(rawSocket.connectCalled)
        assertTrue(rawSocket.closed)
    }

    private class RecordingSocket : Socket() {
        var endpoint: SocketAddress? = null
        var timeoutMs: Int? = null
        var connectCalled = false
        var closed = false

        override fun connect(endpoint: SocketAddress?, timeout: Int) {
            this.endpoint = endpoint
            timeoutMs = timeout
            connectCalled = true
        }

        override fun close() {
            closed = true
        }
    }
}
