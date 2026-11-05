package com.facet.sdk.webview

import android.view.View
import java.lang.reflect.Method
import java.lang.reflect.Proxy
import java.util.concurrent.ConcurrentHashMap

/**
 * Duck-typing net for custom WebView kernels (Tencent X5 `com.tencent.smtt.sdk.WebView`,
 * Alibaba UC/U4 `com.uc.webview.export.WebView`, WindVane `WVUCWebView`, Crosswalk, most CEF).
 * These do NOT extend [android.webkit.WebView] (they extend FrameLayout), so `instanceof` misses
 * them — but they all expose the de-facto `evaluateJavascript(String, <ValueCallback>)` contract.
 *
 * Core reaches them with ZERO compile-time dependency on their SDKs by reflecting the method and
 * building a dynamic [Proxy] of whichever `ValueCallback` interface the kernel declares. This is
 * essential: X5 uses `com.tencent.smtt.sdk.ValueCallback` while system/UC use
 * `android.webkit.ValueCallback` — you cannot pass one kernel's callback to another's method.
 *
 * Priority 0 (lowest): a typed plugin adapter always overrides it. Reflection is the safety net.
 */
class ReflectionWebViewAdapter : WebViewEngineAdapter {
    override val kernelId: String = "reflect"
    override val priority: Int = 0

    private data class Bridge(val eval: Method, val callbackClass: Class<*>)

    // Cache per concrete View class; null = not a JS-injectable webview.
    private val cache = ConcurrentHashMap<Class<*>, Optional>()

    // Kotlin has no nullable value in ConcurrentHashMap; wrap.
    private class Optional(val bridge: Bridge?)

    override fun canHandle(view: View): Boolean {
        // Cheap gate: only attempt reflection on classes that look like a webview, so we don't
        // scan methods of every View in the tree. Covers X5/UC/WindVane/Crosswalk class names.
        val name = view.javaClass.name.lowercase()
        if (!name.contains("webview") && !name.contains("xwalk")) return false
        return resolve(view.javaClass) != null
    }

    private fun resolve(cls: Class<*>): Bridge? {
        cache[cls]?.let { return it.bridge }
        val bridge = scan(cls)
        cache[cls] = Optional(bridge)
        return bridge
    }

    private fun scan(cls: Class<*>): Bridge? {
        val eval = cls.methods.firstOrNull { m ->
            m.name == "evaluateJavascript" &&
                m.parameterTypes.size == 2 &&
                m.parameterTypes[0] == String::class.java &&
                // 2nd param is some ValueCallback-shaped SAM: has onReceiveValue(x)
                m.parameterTypes[1].methods.any { it.name == "onReceiveValue" && it.parameterTypes.size == 1 }
        } ?: return null
        return Bridge(eval, eval.parameterTypes[1])
    }

    override fun evaluateJavascript(view: View, js: String, callback: (String?) -> Unit) {
        val bridge = resolve(view.javaClass)
        if (bridge == null) return callback(null)
        var delivered = false
        val proxy = Proxy.newProxyInstance(
            bridge.callbackClass.classLoader,
            arrayOf(bridge.callbackClass),
        ) { _, method, args ->
            if (method.name == "onReceiveValue" && !delivered) {
                delivered = true
                callback(args?.getOrNull(0) as? String)
            }
            null
        }
        try {
            bridge.eval.invoke(view, js, proxy)
        } catch (t: Throwable) {
            if (!delivered) callback(null)
        }
    }
}
