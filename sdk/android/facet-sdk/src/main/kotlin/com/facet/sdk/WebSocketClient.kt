package com.facet.sdk

import android.content.Context
import android.net.Uri
import android.util.Log
import com.facet.sdk.transport.MessageCodec
import com.facet.sdk.ws.FacetWebSocketEngine
import com.facet.sdk.ws.FacetWebSocketEngines
import org.json.JSONObject
import java.util.concurrent.CancellationException
import java.util.concurrent.Executors
import java.util.concurrent.RejectedExecutionException
import java.util.concurrent.ScheduledExecutorService
import java.util.concurrent.ScheduledFuture
import java.util.concurrent.TimeUnit

/**
 * Outbound WebSocket client — connects to a remote Facet server's `/sdk-relay` endpoint.
 *
 * The transport is supplied by [FacetWebSocketEngine], while protocol handling delegates to an
 * internal [WebSocketServer] instance so request/response behavior stays shared with local mode.
 */
internal class WebSocketClient(
    private val context: Context,
    private val host: String,
    private val port: Int,
    private val pairCode: String?,
    private var relayToken: String?,
    private val sdkVersion: Int,
    private val wsScheme: String? = null,
    private val basePath: String? = null,
    private val engine: FacetWebSocketEngine = FacetWebSocketEngines.create(),
) {
    private val eventSenderOwner = "websocket-client:${System.identityHashCode(this)}"
    private val screenCaptureBypassConnectionSource =
        "remote-websocket:${System.identityHashCode(this)}"
    /**
     * 连接与重连都排在这条单线程上。stop() 后 shutdown 且不再重建，
     * 之后所有排期被静默丢弃 —— 等价于原先向已取消的 CoroutineScope launch。
     */
    private val scheduler: ScheduledExecutorService =
        Executors.newSingleThreadScheduledExecutor { runnable ->
            Thread(runnable, "facet-relay-connect").apply { isDaemon = true }
        }
    private val scheduleLock = Any()
    private var pendingConnect: ScheduledFuture<*>? = null
    private var connection: FacetWebSocketEngine.Connection? = null
    private val outbound = RemoteOutboundDispatcher { connection }
    private var stopped = false
    private var suspended = false
    @Volatile
    private var handshakeComplete = false

    @Volatile
    var isConnected: Boolean = false
        private set

    private val handler = WebSocketServer(context, FacetConfiguration(sdkVersion = sdkVersion, builtInPlugins = Facet.currentBuiltinPlugins())).also {
        it.eventSink = ::broadcastEvent
        it.binarySink = ::sendBinary
    }

    var onConnectionChange: ((Boolean) -> Unit)? = null
    var onRelayTokenReceived: ((String) -> Unit)? = null
    var onAuthenticationRejected: ((Int, String) -> Unit)? = null
    var interactionMonitor: InteractionMonitor?
        get() = handler.interactionMonitor
        set(value) {
            handler.interactionMonitor = value
        }

    fun start() {
        stopped = false
        suspended = false
        DevicePluginRuntime.registerEventSender(eventSenderOwner) { eventName, payload ->
            broadcastEvent(eventName, payload)
        }
        schedule(0L) { connectNow() }
    }

    fun stop() {
        stopped = true
        suspended = false
        DevicePluginRuntime.unregisterEventSender(eventSenderOwner)
        handler.stop()
        outbound.close()
        updateConnected(false)
        connection?.cancel()
        connection = null
        outbound.clearPending()
        // 不取消这个 future 的话，stop() 之后 3 秒还会冒出一次重连。
        synchronized(scheduleLock) {
            pendingConnect?.cancel(false)
            pendingConnect = null
        }
        scheduler.shutdownNow()
    }

    fun suspendForBackground() {
        Log.i("FacetSDK", "Suspending remote client for background")
        suspended = true
        handler.suspendForBackground()
        updateConnected(false)
        connection?.cancel()
        connection = null
        outbound.clearPending()
    }

    fun resumeFromBackground() {
        if (connection != null || stopped) return
        Log.i("FacetSDK", "Resuming remote client from background")
        suspended = false
        schedule(0L) { connectNow() }
    }

    fun broadcastEvent(eventName: String, data: JSONObject) {
        val message = MessageCodec.encodeEvent(eventName, data)
        outbound.sendControl(message)
    }

    fun sendBinary(data: ByteArray) {
        outbound.sendVideo(data)
    }

    /**
     * 单次连接尝试；失败则重新排期。
     * 原实现是 `while + delay(3s)` 的协程循环，改成排期后等待期间不再占着线程。
     */
    private fun connectNow() {
        if (pairCode == null && relayToken == null) {
            Log.w("FacetSDK", "No pairCode or relayToken available, cannot connect")
            stopped = true
            return
        }
        if (!isActive()) return
        try {
            val url = buildRelayUrl()
            connection = engine.connect(url, listener = RemoteListener())
            return
        } catch (error: CancellationException) {
            // 与原协程实现一致：被取消时不重试。
            return
        } catch (error: Throwable) {
            Log.w("FacetSDK", "Remote connection failed: ${error.message}")
            EventStore.record(
                "facet.remote.connectionFailed",
                mapOf("host" to host, "port" to port, "error" to error.message.orEmpty())
            )
            updateConnected(false)
        }

        if (isActive()) {
            schedule(RECONNECT_DELAY_MS) { connectNow() }
        }
    }

    private fun scheduleReconnect() {
        if (!isActive() || relayToken == null) return
        schedule(RECONNECT_DELAY_MS) {
            if (!stopped && !suspended) {
                handshakeComplete = true
                connectNow()
            }
        }
    }

    /** 对应原先的 `scope.isActive && !stopped && !suspended`。 */
    private fun isActive(): Boolean = !stopped && !suspended && !scheduler.isShutdown

    private fun schedule(delayMs: Long, task: () -> Unit) {
        synchronized(scheduleLock) {
            if (scheduler.isShutdown) return
            // 同一时刻只保留一条连接链，避免 start()/resume()/reconnect 叠出多条。
            pendingConnect?.cancel(false)
            pendingConnect = try {
                scheduler.schedule(Runnable { task() }, delayMs, TimeUnit.MILLISECONDS)
            } catch (error: RejectedExecutionException) {
                null
            }
        }
    }

    private fun buildRelayUrl(): String {
        val authorityHost = if (host.contains(":") && !host.startsWith("[")) {
            "[$host]"
        } else {
            host
        }
        val scheme = wsScheme ?: if (port == 443) "wss" else "ws"
        val builder = Uri.Builder()
            .scheme(scheme)
            .encodedAuthority("$authorityHost:$port")
            .path((basePath ?: "") + "/sdk-relay")
            .appendQueryParameter("platform", "android")
            .appendQueryParameter("stableDeviceId", StableDeviceId.get(context))

        if (handshakeComplete && relayToken != null) {
            builder.appendQueryParameter("relayToken", relayToken)
        } else if (pairCode != null) {
            builder.appendQueryParameter("pairCode", pairCode)
        }

        return builder.build().toString()
    }

    private fun updateConnected(connected: Boolean, showToast: Boolean = true) {
        if (isConnected == connected) return
        isConnected = connected
        Facet.reportScreenCaptureBypassConnection(screenCaptureBypassConnectionSource, connected)
        if (showToast) {
            ConnectionToast.show(
                context,
                connected = connected,
                mode = ConnectionToast.Mode.REMOTE,
                remoteHost = host,
            )
        }
        onConnectionChange?.invoke(connected)
    }

    private inner class RemoteListener : FacetWebSocketEngine.Listener {
        override fun onOpen() {
            if (handshakeComplete) {
                updateConnected(true)
                EventStore.record("facet.remote.connected", mapOf("host" to host, "port" to port))
            }
        }

        override fun onMessage(text: String) {
            if (!handshakeComplete && pairCode != null) {
                try {
                    val json = JSONObject(text)
                    if (json.optString("type") == "pairResult") {
                        val token = json.getString("relayToken")
                        relayToken = token
                        handshakeComplete = true
                        onRelayTokenReceived?.invoke(token)
                        outbound.sendControl(JSONObject().put("type", "pairAck").toString())
                        updateConnected(true)
                        EventStore.record("facet.remote.paired", mapOf("host" to host, "port" to port))
                        return
                    }
                } catch (e: Exception) {
                    Log.w("FacetSDK", "Error during pair handshake: ${e.message}")
                }
            }

            Log.d("FacetSDK", "Processing remote message: ${text.take(100)}...")
            try {
                handler.handleText(text) { responses ->
                    Log.d("FacetSDK", "Handler returned ${responses.size} response(s)")
                    for (response in responses) {
                        outbound.sendControl(response)
                    }
                }
            } catch (error: Exception) {
                Log.e("FacetSDK", "Error handling remote message: ${error.message}", error)
            }
        }

        override fun onClosing(code: Int, reason: String) {
            Log.d("FacetSDK", "Remote websocket closing: code=$code reason=$reason")
        }

        override fun onClosed(code: Int, reason: String) {
            connection = null
            outbound.clearPending()
            if (RemoteConnectionClosePolicy.shouldClearCredentials(code)) {
                Log.w(
                    "FacetSDK",
                    "Remote credentials invalidated: code=$code reason=$reason; clearing persisted credentials"
                )
                stopped = true
                updateConnected(false, showToast = false)
                EventStore.record(
                    if (code == RemoteConnectionClosePolicy.CLOSE_USER_DISCONNECTED) {
                        "facet.remote.disconnectedByServer"
                    } else {
                        "facet.remote.authenticationRejected"
                    },
                    mapOf("host" to host, "port" to port, "code" to code, "reason" to reason)
                )
                onAuthenticationRejected?.invoke(code, reason)
                return
            }

            updateConnected(false)
            if (!RemoteConnectionClosePolicy.shouldReconnect(code)) {
                Log.i("FacetSDK", "Server closed with 4001 (local-preferred), stopping reconnect")
                EventStore.record("facet.remote.localPreferred", mapOf("code" to CLOSE_LOCAL_PREFERRED))
                stopped = true
                return
            }
            EventStore.record(
                "facet.remote.disconnected",
                mapOf("host" to host, "port" to port, "code" to code, "reason" to reason)
            )
            scheduleReconnect()
        }

        override fun onFailure(error: Throwable) {
            connection = null
            outbound.clearPending()
            updateConnected(false)
            Log.w("FacetSDK", "Remote websocket error: ${error.message}")
            EventStore.record(
                "facet.remote.connectionFailed",
                mapOf("host" to host, "port" to port, "error" to error.message.orEmpty())
            )
            scheduleReconnect()
        }
    }

    private companion object {
        const val CLOSE_LOCAL_PREFERRED = RemoteConnectionClosePolicy.CLOSE_LOCAL_PREFERRED
        const val RECONNECT_DELAY_MS = 3_000L
    }
}

internal object RemoteConnectionClosePolicy {
    const val CLOSE_LOCAL_PREFERRED = 4001
    const val CLOSE_USER_DISCONNECTED = 4002
    const val CLOSE_AUTHENTICATION_REJECTED = 4003

    fun shouldReconnect(code: Int): Boolean =
        code != CLOSE_LOCAL_PREFERRED && code != CLOSE_USER_DISCONNECTED && code != CLOSE_AUTHENTICATION_REJECTED

    fun shouldClearCredentials(code: Int): Boolean =
        code == CLOSE_USER_DISCONNECTED || code == CLOSE_AUTHENTICATION_REJECTED
}
