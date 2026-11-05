package com.facet.sdk.ws

internal interface FacetWebSocketEngine {
    fun connect(
        url: String,
        headers: Map<String, String> = emptyMap(),
        listener: Listener
    ): Connection

    interface Connection {
        fun send(text: String): Boolean
        fun send(bytes: ByteArray): Boolean
        /** True while the underlying socket still has frames waiting to flush. */
        fun hasBufferedData(): Boolean = false
        fun close(code: Int, reason: String)
        fun cancel()
    }

    interface Listener {
        fun onOpen()
        fun onMessage(text: String)
        fun onMessage(bytes: ByteArray) {}
        fun onClosing(code: Int, reason: String)
        fun onClosed(code: Int, reason: String)
        fun onFailure(error: Throwable)
    }
}

internal object FacetWebSocketEngines {
    @Volatile
    private var factory: (() -> FacetWebSocketEngine)? = null

    fun create(): FacetWebSocketEngine {
        return factory?.invoke() ?: try {
            JavaWebSocketEngine()
        } catch (error: Throwable) {
            MissingWebSocketEngine(error)
        }
    }

    fun setFactoryForTest(factory: (() -> FacetWebSocketEngine)?) {
        this.factory = factory
    }
}

private class MissingWebSocketEngine(
    private val cause: Throwable
) : FacetWebSocketEngine {
    override fun connect(
        url: String,
        headers: Map<String, String>,
        listener: FacetWebSocketEngine.Listener
    ): FacetWebSocketEngine.Connection {
        throw IllegalStateException(
            "Java-WebSocket runtime is required for Facet remote connections",
            cause
        )
    }
}
