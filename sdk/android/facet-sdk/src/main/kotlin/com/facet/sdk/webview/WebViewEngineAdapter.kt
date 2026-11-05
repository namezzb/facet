package com.facet.sdk.webview

import android.graphics.Rect
import android.view.View

/**
 * Per-kernel NATIVE bridge for a WebView. The DOM-walk JavaScript is kernel-INDEPENDENT
 * (a web standard: document / getBoundingClientRect / elementFromPoint) and lives in
 * [FacetWebViewCollector]; it is passed to the adapter as `js`. An adapter only knows how
 * to talk to one family of WebView native objects.
 *
 * Boundary rule (CLAUDE.md): adapters shipped in core must have ZERO dependency on any
 * third-party WebView SDK. Kernel-specific adapters (X5 / UC) live in standalone plugin
 * packages that register themselves into [WebViewAdapterRegistry] — never in core.
 */
interface WebViewEngineAdapter {
    /** Stable id for logging / precedence, e.g. "system", "uc", "x5", "reflect". */
    val kernelId: String

    /** Higher wins when multiple adapters claim the same view. typed(100) > system(10) > reflect(0). */
    val priority: Int

    /** True iff THIS adapter can drive [view] as a webview of its kernel. Must be cheap + side-effect free. */
    fun canHandle(view: View): Boolean

    /**
     * Install a script that runs at document-start on every navigation. Returns false if the
     * kernel has no reliable document-start API — the collector then re-evaluates the
     * (self-contained) walk script on every prefetch instead. Phase A default: false.
     */
    fun installDocumentStartScript(view: View, js: String): Boolean = false

    /**
     * planning/335 —— 在页面里装一个名为 [WebViewChangeSignal.BRIDGE_NAME]、带无参 `changed()` 方法的
     * JS 桥，被调用时回调 [onChange]（任意线程）。返回 false = 这个 kernel 不支持，WebView 信号缺席，
     * 由服务端自校准退回定时轮询。
     */
    fun installChangeSignal(view: View, onChange: () -> Unit): Boolean = false

    /** Evaluate [js] in the top frame; deliver the raw JSON string result (null on failure). */
    fun evaluateJavascript(view: View, js: String, callback: (String?) -> Unit)

    /** On-screen frame in window pixels — currently informational; the core stitch supplies the offset. */
    fun frameInWindow(view: View): Rect {
        val loc = IntArray(2)
        view.getLocationInWindow(loc)
        return Rect(loc[0], loc[1], loc[0] + view.width, loc[1] + view.height)
    }
}

/**
 * Second-level registry UNDER the single [FacetWebViewCollector]. Resolves which kernel
 * adapter drives a given view. Precedence is priority-based (not registration-order), so the
 * outcome is deterministic regardless of plugin init order; adapters are deduped by kernelId.
 */
object WebViewAdapterRegistry {
    private val adapters = mutableListOf<WebViewEngineAdapter>()

    @Synchronized
    fun register(adapter: WebViewEngineAdapter) {
        adapters.removeAll { it.kernelId == adapter.kernelId } // latest-wins per kernel
        adapters.add(adapter)
    }

    @Synchronized
    fun unregister(adapter: WebViewEngineAdapter) {
        adapters.remove(adapter)
    }

    /** Highest-priority adapter whose canHandle matches, or null. */
    @Synchronized
    fun adapterFor(view: View): WebViewEngineAdapter? =
        adapters.filter { it.canHandle(view) }.maxByOrNull { it.priority }

    @Synchronized
    fun hasAdapters(): Boolean = adapters.isNotEmpty()

    @Synchronized
    fun snapshot(): List<WebViewEngineAdapter> = adapters.toList()
}
