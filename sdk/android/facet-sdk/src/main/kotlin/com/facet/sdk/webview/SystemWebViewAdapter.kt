package com.facet.sdk.webview

import android.view.View
import android.webkit.JavascriptInterface
import android.webkit.WebView

/**
 * Core adapter for the platform [android.webkit.WebView] (and its subclasses — RN / Flutter /
 * Cordova / most apps). Pure platform API, zero third-party dependency. Priority 10 so a typed
 * plugin adapter (100) wins, but it beats the reflection net (0).
 */
class SystemWebViewAdapter : WebViewEngineAdapter {
    override val kernelId: String = "system"
    override val priority: Int = 10

    override fun canHandle(view: View): Boolean = view is WebView

    override fun installChangeSignal(view: View, onChange: () -> Unit): Boolean {
        val webView = view as? WebView ?: return false
        webView.addJavascriptInterface(ChangeBridge(onChange), WebViewChangeSignal.BRIDGE_NAME)
        return true
    }

    /** 只暴露一个无参、无返回值的方法：页面能做的最多是多报几次「变了」，原生侧有节流。 */
    private class ChangeBridge(private val onChange: () -> Unit) {
        @JavascriptInterface
        fun changed() = onChange()
    }

    override fun evaluateJavascript(view: View, js: String, callback: (String?) -> Unit) {
        val webView = view as? WebView ?: return callback(null)
        try {
            webView.evaluateJavascript(js) { result -> callback(result) }
        } catch (t: Throwable) {
            callback(null)
        }
    }
}
