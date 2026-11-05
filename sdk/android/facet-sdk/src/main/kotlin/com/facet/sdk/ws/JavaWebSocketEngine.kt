package com.facet.sdk.ws

import org.java_websocket.client.WebSocketClient
import org.java_websocket.drafts.Draft_6455
import org.java_websocket.framing.CloseFrame
import org.java_websocket.handshake.ServerHandshake
import java.net.URI
import java.net.Socket
import java.nio.ByteBuffer
import kotlin.concurrent.thread

internal class JavaWebSocketEngine(
    private val tlsSocketConnector: TlsSocketConnector = DefaultTlsSocketConnector()
) : FacetWebSocketEngine {
    override fun connect(
        url: String,
        headers: Map<String, String>,
        listener: FacetWebSocketEngine.Listener
    ): FacetWebSocketEngine.Connection {
        val uri = URI(url)
        val client = object : WebSocketClient(uri, Draft_6455(), headers, CONNECT_TIMEOUT_MS) {
            override fun onOpen(handshakedata: ServerHandshake?) {
                listener.onOpen()
            }

            override fun onMessage(message: String?) {
                if (message != null) {
                    listener.onMessage(message)
                }
            }

            override fun onMessage(bytes: ByteBuffer?) {
                if (bytes != null) {
                    val arr = ByteArray(bytes.remaining())
                    bytes.get(arr)
                    listener.onMessage(arr)
                }
            }

            override fun onClosing(code: Int, reason: String?, remote: Boolean) {
                listener.onClosing(code, reason.orEmpty())
            }

            override fun onClose(code: Int, reason: String?, remote: Boolean) {
                listener.onClosed(code, reason.orEmpty())
            }

            override fun onError(ex: Exception?) {
                listener.onFailure(ex ?: RuntimeException("WebSocket error"))
            }
        }

        val connection = JavaWebSocketConnection(client)
        if (uri.scheme.equals("wss", ignoreCase = true)) {
            startSecureClient(uri, connection, listener)
        } else {
            connection.startClient()
        }
        return connection
    }

    private fun startSecureClient(
        uri: URI,
        connection: JavaWebSocketConnection,
        listener: FacetWebSocketEngine.Listener
    ) {
        thread(name = "Facet-WebSocket-TLS", isDaemon = true) {
            try {
                val socket = tlsSocketConnector.connect(uri, CONNECT_TIMEOUT_MS) { preparingSocket ->
                    connection.trackPreparationSocket(preparingSocket)
                }
                try {
                    if (!connection.startClient(socket)) {
                        closeQuietly(socket)
                    }
                } catch (error: Throwable) {
                    closeQuietly(socket)
                    throw error
                }
            } catch (error: Throwable) {
                connection.clearPreparationSocket()
                if (!connection.isCancelled) {
                    listener.onFailure(error)
                }
            }
        }
    }

    private class JavaWebSocketConnection(
        private val client: WebSocketClient
    ) : FacetWebSocketEngine.Connection {
        private val stateLock = Any()
        private var preparationSocket: Socket? = null
        private var clientStarted = false
        private var cancelled = false

        val isCancelled: Boolean
            get() = synchronized(stateLock) { cancelled }

        fun trackPreparationSocket(socket: Socket): Boolean {
            val accepted = synchronized(stateLock) {
                if (cancelled) {
                    false
                } else {
                    preparationSocket = socket
                    true
                }
            }
            if (!accepted) {
                closeQuietly(socket)
            }
            return accepted
        }

        fun clearPreparationSocket() {
            synchronized(stateLock) {
                if (!clientStarted) {
                    preparationSocket = null
                }
            }
        }

        fun startClient(socket: Socket? = null): Boolean {
            return synchronized(stateLock) {
                if (cancelled) {
                    return@synchronized false
                }
                if (socket != null) {
                    client.setSocket(socket)
                }
                clientStarted = true
                try {
                    client.connect()
                    preparationSocket = null
                    true
                } catch (error: Throwable) {
                    clientStarted = false
                    throw error
                }
            }
        }

        override fun send(text: String): Boolean {
            return try {
                if (!isClientStarted() || !client.isOpen) {
                    false
                } else {
                    client.send(text)
                    true
                }
            } catch (_: Throwable) {
                false
            }
        }

        override fun send(bytes: ByteArray): Boolean {
            return try {
                if (!isClientStarted() || !client.isOpen) {
                    false
                } else {
                    client.send(bytes)
                    true
                }
            } catch (_: Throwable) {
                false
            }
        }

        override fun hasBufferedData(): Boolean =
            isClientStarted() && client.hasBufferedData()

        override fun close(code: Int, reason: String) {
            if (!isClientStarted()) {
                cancel()
                return
            }
            try {
                client.close(code, reason)
            } catch (_: Throwable) {
                cancel()
            }
        }

        override fun cancel() {
            val state = synchronized(stateLock) {
                if (cancelled) {
                    return
                }
                cancelled = true
                val preparing = preparationSocket
                preparationSocket = null
                preparing to clientStarted
            }
            closeQuietly(state.first)
            if (!state.second) {
                return
            }
            try {
                client.closeConnection(CloseFrame.GOING_AWAY, "cancel")
            } catch (_: Throwable) {
                try {
                    client.close()
                } catch (_: Throwable) {
                    // Nothing else to do: the connection is already unusable.
                }
            }
        }

        private fun isClientStarted(): Boolean = synchronized(stateLock) { clientStarted }
    }

    private companion object {
        const val CONNECT_TIMEOUT_MS = 10_000

        fun closeQuietly(socket: Socket?) {
            try {
                socket?.close()
            } catch (_: Throwable) {
                // Best-effort cancellation/cleanup.
            }
        }
    }
}
