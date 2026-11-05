package com.facet.sdk

import android.content.Context
import android.content.SharedPreferences
import android.os.Handler
import android.os.Looper
import android.util.Log

/**
 * Manages remote server connection config: persistence, TTL, and auto-reconnect.
 *
 * When a registered App scheme URI (`facet://connect?host=…&pairCode=…&ttl=…`,
 * or an integrating App's custom route) is received:
 * 1. Parse and validate parameters
 * 2. Persist config to SharedPreferences (with absolute `expiresAt` timestamp)
 * 3. Start/restart the WebSocketClient connection
 *
 * On app launch, checks for persisted config and auto-connects if TTL hasn't expired.
 */
internal class RemoteConnectionManager private constructor(private val context: Context) {

    private val prefs: SharedPreferences =
        context.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
    private val handler = Handler(Looper.getMainLooper())
    private var client: WebSocketClient? = null
    private var expiryRunnable: Runnable? = null
    private var connectTimeoutRunnable: Runnable? = null

    data class Config(
        val host: String,
        val port: Int,
        val pairCode: String?,
        val relayToken: String?,
        val expiresAt: Long,
        val wsScheme: String? = null,
        val basePath: String? = null,
    ) {
        fun isExpired(): Boolean = System.currentTimeMillis() >= expiresAt
    }

    // MARK: - Public API

    /** Handle a Remote Launch URI forwarded by the integrating App's scheme handler. */
    fun handleUri(uri: android.net.Uri) {
        val now = System.currentTimeMillis()
        val config = parseRemoteConnectionUri(
            RemoteConnectionUriValues(
                scheme = uri.scheme,
                routeHost = uri.host,
                host = uri.getQueryParameter("host"),
                port = uri.getQueryParameter("port"),
                pairCode = uri.getQueryParameter("pairCode"),
                ttl = uri.getQueryParameter("ttl"),
                wsScheme = uri.getQueryParameter("wsScheme"),
                basePath = uri.getQueryParameter("basePath"),
            ),
            now,
        )
        if (config == null) {
            Log.w("FacetSDK", "handleUri: invalid Remote Launch URI or missing required parameters")
            return
        }
        saveConfig(config)
        connectWith(config, showFailureToast = true)

        EventStore.record("facet.remote.configured", mapOf(
            "host" to config.host,
            "port" to config.port,
            "ttl" to (config.expiresAt - now) / 1000,
            "expiresAt" to config.expiresAt,
        ))
    }

    /**
     * Called on app launch. Checks for persisted config and attempts to reconnect if valid.
     * Always returns false — caller should start local mode too, since the remote connection
     * is async and may fail. If remote connects successfully, it will stop local mode.
     * If remote fails to connect within the timeout, local mode continues running.
     */
    fun checkAndReconnect(): Boolean {
        val config = loadConfig() ?: return false

        if (config.isExpired()) {
            clearConfig()
            EventStore.record("facet.remote.expired", mapOf(
                "host" to config.host,
                "expiredAt" to config.expiresAt,
            ))
            return false
        }

        connectWith(config, showFailureToast = false)
        EventStore.record("facet.remote.reconnecting", mapOf(
            "host" to config.host,
            "remainingTTL" to (config.expiresAt - System.currentTimeMillis()),
        ))
        return false // Caller should still start local mode
    }

    /**
     * Explicitly connect to a remote server (programmatic API).
     */
    fun connect(host: String, port: Int, pairCode: String, ttlSeconds: Long, wsScheme: String? = null, basePath: String? = null) {
        val expiresAt = System.currentTimeMillis() + (ttlSeconds * 1000)
        val config = Config(host = host, port = port, pairCode = pairCode, relayToken = null, expiresAt = expiresAt, wsScheme = wsScheme, basePath = basePath)
        saveConfig(config)
        connectWith(config, showFailureToast = true)
    }

    /**
     * Disconnect and clear persisted config.
     */
    fun disconnect() {
        stopClient()
        clearConfig()
        EventStore.record("facet.remote.disconnected", emptyMap<String, Any>())
    }

    val isConnected: Boolean get() = client?.isConnected == true

    // MARK: - Internal

    private fun connectWith(config: Config, showFailureToast: Boolean) {
        stopClient()

        val wsClient = WebSocketClient(
            context = context,
            host = config.host,
            port = config.port,
            pairCode = config.pairCode,
            relayToken = config.relayToken,
            sdkVersion = 1,
            wsScheme = config.wsScheme,
            basePath = config.basePath,
        )
        wsClient.onRelayTokenReceived = { relayToken ->
            val updated = config.copy(pairCode = null, relayToken = relayToken)
            saveConfig(updated)
        }
        wsClient.onAuthenticationRejected = { code, reason ->
            handler.post {
                if (client !== wsClient) return@post
                EventStore.record("facet.remote.credentialsCleared", mapOf(
                    "host" to config.host,
                    "port" to config.port,
                    "code" to code,
                    "reason" to reason,
                ))
                stopClient()
                clearConfig()
                if (code != RemoteConnectionClosePolicy.CLOSE_USER_DISCONNECTED) {
                    ConnectionToast.showRemoteFailure(context, config.host)
                }
                Facet.resumeLocal(context)
            }
        }
        wsClient.onConnectionChange = { connected ->
            if (connected) {
                connectTimeoutRunnable?.let { handler.removeCallbacks(it) }
                connectTimeoutRunnable = null
                EventStore.record("facet.remote.connected", mapOf("host" to config.host))
            } else {
                EventStore.record("facet.remote.disconnected", mapOf("host" to config.host))
            }
        }
        this.client = wsClient
        wsClient.start()

        scheduleConnectTimeout(config, showFailureToast)
        scheduleExpiryCheck(config)
    }

    private fun stopClient() {
        expiryRunnable?.let { handler.removeCallbacks(it) }
        expiryRunnable = null
        connectTimeoutRunnable?.let { handler.removeCallbacks(it) }
        connectTimeoutRunnable = null
        client?.stop()
        client = null
    }

    // MARK: - Connect Timeout

    private fun scheduleConnectTimeout(config: Config, showFailureToast: Boolean) {
        connectTimeoutRunnable?.let { handler.removeCallbacks(it) }
        val runnable = Runnable { onConnectTimeout(config, showFailureToast) }
        connectTimeoutRunnable = runnable
        handler.postDelayed(runnable, CONNECT_TIMEOUT_MS)
    }

    private fun onConnectTimeout(config: Config, showFailureToast: Boolean) {
        connectTimeoutRunnable = null
        val wsClient = client ?: return
        if (!wsClient.isConnected) {
            Log.w("FacetSDK", "Remote connection timeout after ${CONNECT_TIMEOUT_MS}ms, falling back to local mode")
            EventStore.record("facet.remote.connectTimeout", mapOf(
                "host" to config.host,
                "port" to config.port,
                "timeoutMs" to CONNECT_TIMEOUT_MS,
            ))
            stopClient()
            if (showFailureToast) {
                ConnectionToast.showRemoteFailure(context, config.host)
            }
            // Start local mode as fallback
            Facet.resumeLocal(context)
        }
    }

    // MARK: - TTL Expiry

    private fun scheduleExpiryCheck(config: Config) {
        expiryRunnable?.let { handler.removeCallbacks(it) }
        val remaining = config.expiresAt - System.currentTimeMillis()
        if (remaining <= 0) {
            onExpired()
            return
        }
        val runnable = Runnable { onExpired() }
        expiryRunnable = runnable
        handler.postDelayed(runnable, remaining)
    }

    private fun onExpired() {
        stopClient()
        clearConfig()
        EventStore.record("facet.remote.expired", emptyMap<String, Any>())
        // Fall back to local mode
        Facet.resumeLocal(context)
    }

    // MARK: - Persistence

    private fun saveConfig(config: Config) {
        val relayToken = config.relayToken ?: ""
        val tokenStored = SecureTokenStore.save(context, relayToken)
        if (!tokenStored && relayToken.isNotEmpty()) {
            prefs.edit().clear().apply()
            EventStore.record(
                "facet.remote.tokenPersistenceSkipped",
                mapOf("reason" to "secureStoreUnavailable")
            )
            return
        }

        prefs.edit()
            .putString(KEY_HOST, config.host)
            .putInt(KEY_PORT, config.port)
            .putLong(KEY_EXPIRES_AT, config.expiresAt)
            .putString(KEY_WS_SCHEME, config.wsScheme)
            .putString(KEY_BASE_PATH, config.basePath)
            .apply()
    }

    private fun loadConfig(): Config? {
        val host = prefs.getString(KEY_HOST, null) ?: return null
        val relayToken = SecureTokenStore.load(context)
        val port = prefs.getInt(KEY_PORT, 0)
        if (port <= 0) return null
        val expiresAt = prefs.getLong(KEY_EXPIRES_AT, 0)
        val wsScheme = prefs.getString(KEY_WS_SCHEME, null)
        val basePath = prefs.getString(KEY_BASE_PATH, null)
        return Config(host = host, port = port, pairCode = null, relayToken = relayToken, expiresAt = expiresAt, wsScheme = wsScheme, basePath = basePath)
    }

    private fun clearConfig() {
        prefs.edit().clear().apply()
        SecureTokenStore.clear(context)
    }

    companion object {
        private const val PREFS_NAME = "facet_remote_connection"
        private const val KEY_HOST = "host"
        private const val KEY_PORT = "port"
        private const val KEY_EXPIRES_AT = "expiresAt"
        private const val KEY_WS_SCHEME = "wsScheme"
        private const val KEY_BASE_PATH = "basePath"
        private const val CONNECT_TIMEOUT_MS = 10_000L

        @Volatile
        private var instance: RemoteConnectionManager? = null

        fun getInstance(context: Context): RemoteConnectionManager {
            return instance ?: synchronized(this) {
                instance ?: RemoteConnectionManager(context.applicationContext).also { instance = it }
            }
        }
    }
}

internal data class RemoteConnectionUriValues(
    val scheme: String?,
    val routeHost: String?,
    val host: String?,
    val port: String?,
    val pairCode: String?,
    val ttl: String?,
    val wsScheme: String?,
    val basePath: String?,
)

internal fun parseRemoteConnectionUri(
    values: RemoteConnectionUriValues,
    now: Long = System.currentTimeMillis(),
): RemoteConnectionManager.Config? {
    if (values.scheme.isNullOrBlank() || values.routeHost.isNullOrBlank()) return null
    val host = values.host?.takeIf { it.isNotBlank() } ?: return null
    val port = values.port?.toIntOrNull()?.takeIf { it in 1..65_535 } ?: return null
    val pairCode = values.pairCode?.takeIf { it.isNotBlank() } ?: return null
    val ttl = values.ttl?.toLongOrNull()?.takeIf { it > 0 && it <= (Long.MAX_VALUE - now) / 1000 } ?: return null
    return RemoteConnectionManager.Config(
        host = host,
        port = port,
        pairCode = pairCode,
        relayToken = null,
        expiresAt = now + ttl * 1000,
        wsScheme = values.wsScheme,
        basePath = values.basePath,
    )
}
