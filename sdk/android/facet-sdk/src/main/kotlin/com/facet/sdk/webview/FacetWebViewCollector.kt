package com.facet.sdk.webview

import android.os.Handler
import android.os.Looper
import android.view.View
import android.view.ViewGroup
import com.facet.sdk.ActivityTracker
import com.facet.sdk.ViewTreeCollector
import com.facet.sdk.hostDensity
import com.facet.sdk.transport.DisplayItem
import org.json.JSONObject
import java.lang.ref.WeakReference
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.atomic.AtomicInteger

/**
 * Single, kernel-independent WebView view-tree collector (see planning/172). Registered into the
 * core [com.facet.sdk.CollectorRegistry] with `source = "webview"`. It owns the two-phase cache
 * and view discovery; the DOM-walk JS and JSON->DisplayItem parsing live in [WebViewTreeParser],
 * and the per-kernel native bridge is delegated to whichever [WebViewEngineAdapter] claims the
 * view (see [WebViewAdapterRegistry]).
 *
 * Contract fit (mirrors FlutterViewTreeCollector):
 *  - prefetch(): discovers live WebViews from the foreground Activity, runs the async DOM walk on
 *    each via its adapter, and caches the parsed subtree keyed by view identity.
 *  - collectSubtree(container): returns the cached subtree for that container synchronously.
 *
 * Phase A reported "tree" only; Phase B (planning/215) adds detail/hitTest/highlight, driven by
 * the per-walk node registry (`window.__cw.reg`) that the walk JS maintains.
 */
class FacetWebViewCollector : ViewTreeCollector {
    override val source: String = WebViewTreeParser.SOURCE

    /**
     * Per-webview conversion context captured at prefetch time, needed by the on-demand ops
     * (detail/hitTest/highlight) to translate CSS px <-> collector-dp units.
     */
    private class WebViewContext(view: View, val k: Double, val scene: JSONObject?) {
        val viewRef = WeakReference(view)
    }

    private val lock = Any()
    private var generation: Long = 0
    private var timedOut = false
    // Keyed by System.identityHashCode(view). Items are pre-scaled to collector-dp units.
    private val cache = ConcurrentHashMap<Int, List<DisplayItem>>()
    // Keyed by webview slot index (== oid bits 16..), assigned in discovery order.
    private val contexts = ConcurrentHashMap<Int, WebViewContext>()
    private val main = Handler(Looper.getMainLooper())

    override fun canCollect(view: View): Boolean = WebViewAdapterRegistry.adapterFor(view) != null

    override fun capabilities(): List<String> = listOf("tree", "detail", "hitTest", "highlight")

    override fun prefetch(onComplete: () -> Unit) {
        val gen: Long
        synchronized(lock) {
            timedOut = false
            cache.clear()
            contexts.clear()
            generation++
            gen = generation
        }
        main.post {
            val webViews = discoverWebViews()
            if (webViews.isEmpty()) {
                onComplete()
                return@post
            }
            val pending = AtomicInteger(webViews.size)
            fun settle() { if (pending.decrementAndGet() == 0) onComplete() }
            for ((index, wv) in webViews.withIndex()) {
                val adapter = WebViewAdapterRegistry.adapterFor(wv)
                if (adapter == null) { settle(); continue }
                // planning/335: DOM 变化信号（幂等）。wait 的第一帧必然走到这里，之后的变化由它唤醒。
                WebViewChangeSignal.install(adapter, wv)
                val density = wv.resources.displayMetrics.density
                val key = System.identityHashCode(wv)
                // Multi-webview oid namespacing: each webview gets a 64k slot so DOM seq ids
                // from different webviews never collide (planning/215).
                val oidOffset = index shl 16
                try {
                    adapter.evaluateJavascript(wv, WebViewTreeParser.WALK_JS) { json ->
                        val items = WebViewTreeParser.parse(json, density, oidOffset)
                        val dpr = WebViewTreeParser.parseDpr(json) ?: 1.0
                        val k = if (density > 0f) dpr / density else dpr
                        synchronized(lock) {
                            if (gen == generation && items != null) {
                                cache[key] = items
                                contexts[index] = WebViewContext(wv, k, try { JSONObject(json ?: "{}").optJSONObject("paintScene") } catch (_: Throwable) { null })
                            }
                        }
                        settle()
                    }
                } catch (t: Throwable) {
                    settle()
                }
            }
        }
    }

    override fun collectSubtree(container: View): List<DisplayItem> {
        synchronized(lock) {
            if (timedOut) return listOf(WebViewTreeParser.timeoutHintItem())
            return cache[System.identityHashCode(container)] ?: emptyList()
        }
    }

    override fun domEvidence(container: View): JSONObject? = synchronized(lock) {
        val match = contexts.entries.singleOrNull { it.value.viewRef.get() === container } ?: return@synchronized null
        val context = match.value
        val scene = context.scene?.let { JSONObject(it.toString()) } ?: return@synchronized null
        scene.put("semanticOidBase", WebViewTreeParser.OID_BASE + (match.key shl 16))
        val document = scene.optJSONArray("documents")?.optJSONObject(0)
        val viewport = document?.optJSONObject("viewport")
        val visual = document?.optJSONObject("visualViewport")
        val dpr = viewport?.optDouble("dpr") ?: Double.NaN
        // Blink can round its backing viewport outward (1082 px inside a 1080 px
        // host at density 2.625). That changes clipping, not CSS pixel scale. Do
        // not infer a scale from the two widths. Pinched/panned viewports need a
        // separate adapter; native ancestor transforms remain independently gated.
        var valid = container.isAttachedToWindow && container.windowVisibility == View.VISIBLE && dpr.isFinite() && dpr > 0 &&
            kotlin.math.abs(dpr - container.resources.displayMetrics.density) < 0.000001 && visual != null &&
            visual.optDouble("scale") == 1.0 && visual.optDouble("x") == 0.0 && visual.optDouble("y") == 0.0
        var ancestor: View? = container
        while (ancestor != null) {
            valid = valid && ancestor.matrix.isIdentity && ancestor.animation == null && !ancestor.isLayoutRequested
            ancestor = ancestor.parent as? View
        }
        val origin = IntArray(2); container.getLocationOnScreen(origin)
        scene.put("localToScreen", if (valid) JSONObject().put("state", "known").put("value", org.json.JSONArray(listOf(dpr, 0, 0, dpr, origin[0], origin[1])))
            else JSONObject().put("state", "unknown").put("reason", "dom-host-mapping-unvalidated"))
        JSONObject().put("state", "known").put("value", scene)
    }

    override fun markTimedOut() {
        synchronized(lock) {
            timedOut = true
            cache.clear()
            contexts.clear()
            generation++
        }
    }

    // ------------------------------------------------------------------ Phase B on-demand ops

    private fun contextForOid(oid: Int): Pair<WebViewContext, Int>? {
        val rel = oid - WebViewTreeParser.OID_BASE
        if (rel <= 0) return null
        val index = rel shr 16
        val jsId = rel and 0xFFFF
        val ctx = contexts[index] ?: return null
        if (jsId <= 0) return null
        return ctx to jsId
    }

    private fun evaluate(ctx: WebViewContext, js: String, callback: (String?) -> Unit) {
        val view = ctx.viewRef.get()
        if (view == null) { callback(null); return }
        val adapter = WebViewAdapterRegistry.adapterFor(view)
        if (adapter == null) { callback(null); return }
        main.post {
            try {
                adapter.evaluateJavascript(view, js, callback)
            } catch (t: Throwable) {
                callback(null)
            }
        }
    }

    override fun detail(oid: Int, callback: (Map<String, Any?>?) -> Unit) {
        val (ctx, jsId) = contextForOid(oid) ?: run { callback(null); return }
        evaluate(ctx, WebViewTreeParser.detailJs(jsId)) { json ->
            val view = ctx.viewRef.get()
            if (json.isNullOrBlank() || json == "null" || view == null) { callback(null); return@evaluate }
            try {
                val raw = JSONObject(json)
                val density = hostDensity()
                // css * k is collector-dp, i.e. dp at the WebView's own density; the host wants system dp.
                val toHost = (view.resources.displayMetrics.density.takeIf { it > 0f } ?: density) / density
                val loc = IntArray(2)
                view.getLocationOnScreen(loc)
                val tag = raw.optString("tag", "node")
                val webviewDebug = buildMap<String, String> {
                    put("tag", tag)
                    raw.optNonBlank("domId")?.let { put("domId", it) }
                    raw.optNonBlank("cls")?.let { put("cssClass", it) }
                    raw.optNonBlank("role")?.let { put("role", it) }
                    raw.optNonBlank("aria")?.let { put("ariaLabel", it) }
                    raw.optNonBlank("href")?.let { put("href", it) }
                    raw.optNonBlank("outerHTML")?.let { put("outerHTML", it) }
                }
                // CSS px -> dp: css * k puts it in collector-dp units; the host origin (px) is
                // divided by density to reach the same screen-dp space as native detail frames.
                val frame = mapOf(
                    "x" to raw.optDouble("x", 0.0) * ctx.k * toHost + loc[0] / density,
                    "y" to raw.optDouble("y", 0.0) * ctx.k * toHost + loc[1] / density,
                    "width" to raw.optDouble("w", 0.0) * ctx.k * toHost,
                    "height" to raw.optDouble("h", 0.0) * ctx.k * toHost,
                )
                val detail = buildMap<String, Any?> {
                    put("className", tag)
                    put("frame", frame)
                    put("webviewDebug", webviewDebug)
                    raw.optNonBlank("text")?.let { put("text", it) }
                    raw.optNonBlank("color")?.let { put("color", it) }
                    raw.optNonBlank("backgroundColor")?.let { put("backgroundColor", it) }
                    raw.optNonBlank("fontSize")?.let { put("fontSize", it) }
                }
                callback(detail)
            } catch (t: Throwable) {
                callback(null)
            }
        }
    }

    /** x/y arrive in screen-dp (same space the native hit test consumes). */
    override fun hitTest(x: Double, y: Double, callback: (Map<String, Any?>?) -> Unit) {
        main.post {
            var match: Triple<Int, WebViewContext, Pair<Double, Double>>? = null
            for ((index, ctx) in contexts) {
                val view = ctx.viewRef.get() ?: continue
                if (!view.isShown || ctx.k <= 0) continue
                val density = hostDensity()
                val loc = IntArray(2)
                view.getLocationOnScreen(loc)
                val localPxX = x * density - loc[0]
                val localPxY = y * density - loc[1]
                if (localPxX < 0 || localPxY < 0 || localPxX > view.width || localPxY > view.height) continue
                val dpr = ctx.k * (view.resources.displayMetrics.density.takeIf { it > 0f } ?: density)
                match = Triple(index, ctx, (localPxX / dpr) to (localPxY / dpr))
                break
            }
            val hit = match ?: run { callback(null); return@post }
            evaluate(hit.second, WebViewTreeParser.hitTestJs(hit.third.first, hit.third.second)) { json ->
                if (json.isNullOrBlank() || json == "null") { callback(null); return@evaluate }
                try {
                    val rawEntries = JSONObject(json).optJSONArray("entries")
                    if (rawEntries == null || rawEntries.length() == 0) { callback(null); return@evaluate }
                    val entries = mutableListOf<Map<String, Any?>>()
                    for (i in 0 until rawEntries.length()) {
                        val entry = rawEntries.optJSONObject(i) ?: continue
                        val jsId = entry.optInt("id", 0)
                        if (jsId <= 0) continue
                        entries.add(buildMap<String, Any?> {
                            put("oid", WebViewTreeParser.OID_BASE + (hit.first shl 16) + jsId)
                            put("className", entry.optString("className", "node"))
                            entry.optNonBlank("text")?.let { put("text", it) }
                        })
                    }
                    callback(if (entries.isEmpty()) null else mapOf("entries" to entries))
                } catch (t: Throwable) {
                    callback(null)
                }
            }
        }
    }

    override fun highlight(oid: Int, durationMs: Int, callback: (Boolean) -> Unit) {
        val (ctx, jsId) = contextForOid(oid) ?: run { callback(false); return }
        evaluate(ctx, WebViewTreeParser.highlightJs(jsId, durationMs)) { json ->
            callback(json == "true")
        }
    }

    private fun JSONObject.optNonBlank(key: String): String? {
        if (isNull(key)) return null
        return optString(key, "").ifBlank { null }
    }

    /** Walk the foreground Activity's decorView for views any adapter can drive. */
    private fun discoverWebViews(): List<View> {
        val root = ActivityTracker.currentActivity()?.window?.decorView ?: return emptyList()
        val out = mutableListOf<View>()
        collectInto(root, out)
        return out
    }

    private fun collectInto(view: View, out: MutableList<View>) {
        if (!view.isShown || view.width <= 0 || view.height <= 0) return
        if (WebViewAdapterRegistry.adapterFor(view) != null) {
            out.add(view)
            return // a WebView's own native subviews aren't walked for more webviews
        }
        if (view is ViewGroup) {
            for (i in 0 until view.childCount) collectInto(view.getChildAt(i), out)
        }
    }
}
