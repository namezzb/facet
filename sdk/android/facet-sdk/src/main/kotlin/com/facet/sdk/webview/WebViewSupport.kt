package com.facet.sdk.webview

import com.facet.sdk.CollectorRegistry
import java.util.concurrent.atomic.AtomicBoolean

/**
 * Wires the core WebView DOM support: the two kernel-independent-capable adapters (system typed +
 * reflection net) and the single [FacetWebViewCollector]. Idempotent, so repeated Facet.init()
 * calls are harmless. Business kernel adapters (X5 / UC) register themselves from their own plugin
 * packages into [WebViewAdapterRegistry] — core never imports them.
 */
object WebViewSupport {
    private val installed = AtomicBoolean(false)

    fun installDefault() {
        if (!installed.compareAndSet(false, true)) return
        WebViewAdapterRegistry.register(SystemWebViewAdapter())
        WebViewAdapterRegistry.register(ReflectionWebViewAdapter())
        CollectorRegistry.register(FacetWebViewCollector())
    }
}
