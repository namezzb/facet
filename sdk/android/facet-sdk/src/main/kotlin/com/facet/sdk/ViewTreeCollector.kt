package com.facet.sdk

import android.view.View
import com.facet.sdk.transport.DisplayItem

interface ViewTreeCollector {
    /** Stable identity used for registration, duplicate checks and diagnostics. */
    val collectorId: String get() = source

    /** Higher priority wins when more than one collector recognizes the same host. */
    val priority: Int get() = 0

    val source: String

    fun canCollect(view: View): Boolean

    /** Phase 1: Trigger async collection (any thread), call onComplete when done. */
    fun prefetch(onComplete: () -> Unit)

    /** Phase 2: Synchronously return cached subtree (main thread). Only read cache. */
    fun collectSubtree(container: View): List<DisplayItem>
    /** Independent render graph with an explicitly observed host mapping. */
    fun renderEvidence(container: View): org.json.JSONObject? = null
    fun domEvidence(container: View): org.json.JSONObject? = null
    fun ownsNode(oid: Int): Boolean = false

    /** Called when prefetchAll times out. Clear cache + set timeout flag + increment generation. */
    fun markTimedOut()

    fun detail(oid: Int, callback: (Map<String, Any?>?) -> Unit) { callback(null) }
    fun screenshot(oid: Int, callback: (String?) -> Unit) { callback(null) }
    fun hitTest(x: Double, y: Double, callback: (Map<String, Any?>?) -> Unit) { callback(null) }
    fun highlight(oid: Int, durationMs: Int, callback: (Boolean) -> Unit) { callback(false) }

    /** Declares which operations this collector supports.
     *  Standard keys: "tree", "detail", "screenshot", "hitTest", "highlight". */
    fun capabilities(): List<String> = listOf("tree")

    /** Called when the collector is being torn down. Release resources here. */
    fun dispose() {}
}

object CollectorRegistry {
    private val collectors = mutableListOf<ViewTreeCollector>()

    fun register(collector: ViewTreeCollector) {
        registerAll(listOf(collector))
    }

    fun registerAll(incoming: List<ViewTreeCollector>) {
        if (incoming.isEmpty()) return
        val incomingIds = incoming.map { it.collectorId }
        require(incomingIds.all { it.isNotBlank() }) { "collector id must not be blank" }
        require(incomingIds.size == incomingIds.toSet().size) {
            "duplicate collector id in batch: ${incomingIds.groupingBy { it }.eachCount().filterValues { it > 1 }.keys}"
        }
        synchronized(this) {
            val existingIds = collectors.map { it.collectorId }.toSet()
            val duplicates = incomingIds.filter { it in existingIds }
            require(duplicates.isEmpty()) { "collector id already registered: $duplicates" }
            collectors.addAll(incoming)
        }
    }

    @Synchronized
    fun unregister(collector: ViewTreeCollector) {
        collectors.remove(collector)
    }

    fun collectorFor(view: View): ViewTreeCollector? {
        val snapshot = synchronized(this) { collectors.toList() }
        val matches = snapshot.mapNotNull { collector ->
            runCatching { collector.takeIf { it.canCollect(view) } }.getOrNull()
        }
        if (matches.isEmpty()) return null
        val highestPriority = matches.maxOf { it.priority }
        return matches.filter { it.priority == highestPriority }.singleOrNull()
    }

    @Synchronized
    fun collectorForId(collectorId: String): ViewTreeCollector? =
        collectors.firstOrNull { it.collectorId == collectorId }

    fun collectorForSource(source: String, oid: Int? = null): ViewTreeCollector? {
        val matches = synchronized(this) { collectors.filter { it.source == source } }
        if (matches.size == 1) return matches.single()
        return if (oid != null) matches.filter { runCatching { it.ownsNode(oid) }.getOrDefault(false) }.singleOrNull() else null
    }

    /** Dispose all registered collectors and clear the registry. */
    fun dispose() {
        val all = synchronized(this) {
            val snapshot = collectors.toList()
            collectors.clear()
            snapshot
        }
        all.forEach { it.dispose() }
    }

    data class PrefetchResult(
        val elapsedMs: Long,
        val timedOutSources: List<String>,
    )

    fun prefetchAll(timeoutMs: Long = 3000, onComplete: (PrefetchResult) -> Unit) {
        val startedAt = android.os.SystemClock.elapsedRealtime()
        val all = synchronized(this) { collectors.toList() }
        if (all.isEmpty()) {
            onComplete(PrefetchResult(elapsedMs = 0L, timedOutSources = emptyList()))
            return
        }
        val latch = java.util.concurrent.CountDownLatch(all.size)
        val completed = java.util.concurrent.ConcurrentHashMap<ViewTreeCollector, Boolean>()
        all.forEach { c ->
            c.prefetch {
                completed[c] = true
                latch.countDown()
            }
        }
        Thread {
            val finished = latch.await(timeoutMs, java.util.concurrent.TimeUnit.MILLISECONDS)
            if (!finished) {
                all.filter { completed[it] != true }.forEach { it.markTimedOut() }
            }
            val timedOut = if (finished) emptyList() else all.filter { completed[it] != true }.map { it.source }
            onComplete(PrefetchResult(
                elapsedMs = android.os.SystemClock.elapsedRealtime() - startedAt,
                timedOutSources = timedOut,
            ))
        }.start()
    }
}

data class KnownFrameworkHint(val name: String, val packageName: String)

object KnownFrameworkDetector {
    private val hints = listOf(
        listOf("io.flutter.embedding.android.FlutterSurfaceView", "io.flutter.embedding.android.FlutterTextureView") to
            KnownFrameworkHint("Flutter", "facet_flutter"),
        listOf("com.facebook.react.ReactRootView") to
            KnownFrameworkHint("ReactNative", "facet_rn"),
        listOf("android.webkit.WebView") to
            KnownFrameworkHint("WebView", "FacetWebViewCollector"),
        listOf("androidx.compose.ui.platform.ComposeView") to
            KnownFrameworkHint("Compose", "FacetComposeCollector"),
    )

    fun detect(view: View): KnownFrameworkHint? {
        val className = view.javaClass.name
        for ((classNames, hint) in hints) {
            if (classNames.any { className == it || className.endsWith(".$it") }) {
                return hint
            }
        }
        return null
    }
}

/**
 * 框架宿主内容的三种落法。
 *
 * 真实 framework host 始终由 native walker 产出且只出现一次；该策略只决定 host 的
 * `subitems` 来自 collector、盲区占位，还是原生子 View 遍历。
 */
enum class FrameworkChildStrategy {
    /** collector 采到了真实框架树 → 保留宿主，并用真实框架树作为宿主子树（层 ①）。 */
    HOST_WITH_COLLECTED_SUBTREE,
    /** 已知框架宿主但没有内容 → 保留宿主，并挂占位虚节点暴露未覆盖盲区（层 ②）。 */
    HOST_WITH_PLACEHOLDER,
    /** 不是已知框架宿主 → 照常走 native 遍历。 */
    NATIVE,
}

/**
 * **collector 认领 ≠ 采到内容**：JS 被关、注入失败、页面还没加载完时 `collectSubtree`
 * 返回空。已知框架的空结果保留真实宿主并挂 PLACEHOLDER，让 server 能区分「没装 collector」
 * 和「collector 已装但采空」，再按 planning/156 触发无障碍兜底。
 */
fun frameworkChildStrategy(collectedItemCount: Int, hasFrameworkHint: Boolean): FrameworkChildStrategy = when {
    collectedItemCount > 0 -> FrameworkChildStrategy.HOST_WITH_COLLECTED_SUBTREE
    hasFrameworkHint -> FrameworkChildStrategy.HOST_WITH_PLACEHOLDER
    else -> FrameworkChildStrategy.NATIVE
}

/**
 * 占位文案。collector 装了却没采到内容时不能说「去装 collector」——两种盲区成因要如实区分，
 * 否则排查方向完全错。server 侧两句都认（`framework-hosts.ts` 的占位判据）。
 */
fun frameworkHintText(hintName: String, collectorPackage: String, collectorAttached: Boolean): String =
    if (collectorAttached) {
        "$hintName view detected. $collectorPackage returned no nodes to inspect."
    } else {
        "$hintName view detected. Install $collectorPackage to inspect."
    }
