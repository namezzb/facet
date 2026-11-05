package com.facet.sdk.ws

import java.io.IOException
import java.net.InetSocketAddress
import java.net.Socket
import java.net.SocketException
import java.net.URI
import java.util.concurrent.TimeUnit
import javax.net.ssl.SSLSocket
import javax.net.ssl.SSLSocketFactory

internal fun interface TlsSocketConnector {
    fun connect(
        uri: URI,
        timeoutMs: Int,
        trackSocket: (Socket) -> Boolean
    ): Socket
}

internal class DefaultTlsSocketConnector(
    private val rawSocketFactory: () -> Socket = { Socket() },
    private val sslSocketWrapper: (Socket, String, Int) -> SSLSocket = { rawSocket, host, port ->
        val socket = (SSLSocketFactory.getDefault() as SSLSocketFactory)
            .createSocket(rawSocket, host, port, true)
        socket as? SSLSocket
            ?: throw IOException("Default SSL socket factory did not create an SSLSocket")
    },
    private val configureTls: (SSLSocket) -> Unit = { socket ->
        val parameters = socket.sslParameters
        parameters.endpointIdentificationAlgorithm = HTTPS_ENDPOINT_IDENTIFICATION
        socket.sslParameters = parameters
    },
    private val handshaker: (SSLSocket) -> Unit = { socket -> socket.startHandshake() },
    private val nanoTime: () -> Long = System::nanoTime
) : TlsSocketConnector {
    override fun connect(
        uri: URI,
        timeoutMs: Int,
        trackSocket: (Socket) -> Boolean
    ): Socket {
        require(uri.scheme.equals("wss", ignoreCase = true)) { "TLS connector requires a wss URI" }
        val host = uri.host ?: throw IllegalArgumentException("WSS URI must include a host")
        val port = if (uri.port >= 0) uri.port else DEFAULT_WSS_PORT
        val startedAt = nanoTime()
        val rawSocket = rawSocketFactory()
        var activeSocket: Socket = rawSocket

        try {
            if (!trackSocket(rawSocket)) {
                throw SocketException("WebSocket TLS connection was cancelled")
            }
            rawSocket.connect(InetSocketAddress(host, port), timeoutMs)

            val sslSocket = sslSocketWrapper(rawSocket, host, port)
            activeSocket = sslSocket
            if (!trackSocket(sslSocket)) {
                throw SocketException("WebSocket TLS connection was cancelled")
            }

            sslSocket.useClientMode = true
            configureTls(sslSocket)
            sslSocket.soTimeout = remainingTimeoutMs(startedAt, timeoutMs)
            handshaker(sslSocket)
            sslSocket.soTimeout = 0
            return sslSocket
        } catch (error: Throwable) {
            closeQuietly(activeSocket)
            if (activeSocket !== rawSocket) {
                closeQuietly(rawSocket)
            }
            throw error
        }
    }

    private fun remainingTimeoutMs(startedAt: Long, timeoutMs: Int): Int {
        if (timeoutMs <= 0) return 0
        val elapsedNanos = (nanoTime() - startedAt).coerceAtLeast(0L)
        val elapsedMs = TimeUnit.NANOSECONDS.toMillis(elapsedNanos)
        return (timeoutMs.toLong() - elapsedMs).coerceIn(1L, Int.MAX_VALUE.toLong()).toInt()
    }

    private fun closeQuietly(socket: Socket) {
        try {
            socket.close()
        } catch (_: Throwable) {
            // Preserve the original connection failure.
        }
    }

    private companion object {
        const val DEFAULT_WSS_PORT = 443
        const val HTTPS_ENDPOINT_IDENTIFICATION = "HTTPS"
    }
}
