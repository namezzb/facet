package com.facet.sdk

import android.util.Log
import android.view.View
import androidx.annotation.Keep
import java.util.UUID
import java.util.concurrent.atomic.AtomicBoolean

enum class AssociatedDataScope(val wireValue: String) {
    SELF("self"),
    SUBTREE("subtree"),
}

data class AssociatedDataContribution(
    val categories: List<AssociatedDataCategory>,
    val scope: AssociatedDataScope = AssociatedDataScope.SELF,
)

data class ViewDataCaptureContext(
    val captureId: String = UUID.randomUUID().toString(),
    val deadline: CaptureDeadline,
    val sharedData: CaptureSharedDataStore = CaptureSharedDataStore(),
    /**
     * The caller asked for design-token bindings (`facet.design-tokens`, getHierarchySnapshot param `designTokens`).
     * Design-token providers report only when this is true; it is off unless the client (web DESIGN view,
     * `snapshot capture --design-tokens`) asks.
     */
    val designTokens: Boolean = false,
)

// Named in Class.forName by app-side adapters (it is the parameter type of
// ViewDataProviderRegistry.register), so the host's R8 must not rename it.
@Keep
interface FacetViewDataProvider {
    fun openCapture(context: ViewDataCaptureContext): ViewDataCaptureSession
}

interface ViewDataCaptureSession : AutoCloseable {
    fun associatedData(view: View): AssociatedDataContribution?

    /**
     * Optional numbers about this capture from the provider's side (e.g. where it spent its time), asked once
     * after the traversal. Reported under captureDiagnostics.viewDataProviderDiagnostics, keyed by provider.
     */
    fun captureDiagnostics(): Map<String, Any?>? = null

    override fun close() = Unit
}

class ViewDataRegistryCapture internal constructor(
    private val sessions: List<ViewDataCaptureSession>,
    /** Provider class names, parallel to [sessions]; used only to label [elapsedMsByProvider]. */
    private val names: List<String> = sessions.map { it.javaClass.name },
) : AutoCloseable {
    private val closed = AtomicBoolean(false)
    private val elapsedNanos = LongArray(sessions.size)

    /**
     * Time spent inside the providers during this capture (main thread, summed over every queried view).
     * Reported in captureDiagnostics so the cost of business data — e.g. design-token bindings — shows up
     * per capture instead of hiding inside mainAndTraversalMs.
     */
    val elapsedMs: Long get() = elapsedNanos.sum() / 1_000_000

    /** Each session's own [ViewDataCaptureSession.captureDiagnostics], by provider simple name; a throwing provider is skipped. */
    fun diagnosticsByProvider(): Map<String, Map<String, Any?>> {
        val out = LinkedHashMap<String, Map<String, Any?>>()
        sessions.forEachIndexed { index, session ->
            // Optional extras: a provider whose diagnostics throw is just left out
            val diagnostics = runCatching { session.captureDiagnostics() }.getOrNull()
            if (!diagnostics.isNullOrEmpty()) out[names[index].substringAfterLast('.')] = diagnostics
        }
        return out
    }

    /** [elapsedMs] split by provider (simple class name; providers of the same class are summed). */
    fun elapsedMsByProvider(): Map<String, Long> {
        val out = LinkedHashMap<String, Long>()
        names.forEachIndexed { index, name ->
            val key = name.substringAfterLast('.')
            out[key] = (out[key] ?: 0L) + elapsedNanos[index] / 1_000_000
        }
        return out
    }

    /**
     * Every provider contributes: categories are merged in registration order, and a name already taken
     * by an earlier provider is skipped. The node scope is the first contribution's; a category from a
     * contribution with a different scope carries its own, so e.g. a cell keeps its SUBTREE business data
     * and its SELF design-token bindings side by side.
     */
    fun query(view: View): AssociatedDataContribution? {
        val merged = mutableListOf<AssociatedDataCategory>()
        val names = HashSet<String>()
        var nodeScope: AssociatedDataScope? = null
        for ((index, session) in sessions.withIndex()) {
            val started = System.nanoTime()
            val contribution = try {
                session.associatedData(view)
            } catch (error: HierarchyCaptureTimeout) {
                throw error
            } catch (error: Exception) {
                Log.w("FacetSDK", "View data capture session threw: ${error.message}")
                null
            } finally {
                elapsedNanos[index] += System.nanoTime() - started
            }
            if (contribution == null || contribution.categories.isEmpty()) continue
            val scope = nodeScope ?: contribution.scope
            nodeScope = scope
            for (category in contribution.categories) {
                if (!names.add(category.name)) continue
                merged += if (contribution.scope != scope) category.copy(scope = contribution.scope) else category
            }
        }
        val scope = nodeScope ?: return null
        return if (merged.isEmpty()) null else AssociatedDataContribution(merged, scope)
    }

    override fun close() {
        if (!closed.compareAndSet(false, true)) return
        sessions.asReversed().forEach { session ->
            try {
                session.close()
            } catch (error: Exception) {
                Log.w("FacetSDK", "View data capture session close failed: ${error.message}")
            }
        }
    }
}

// Same reflective entry point as DevicePluginRuntime: getField("INSTANCE") plus
// getMethod("register", FacetViewDataProvider) from adapters outside this SDK.
@Keep
object ViewDataProviderRegistry {
    private val providers = mutableListOf<FacetViewDataProvider>()

    fun register(provider: FacetViewDataProvider) {
        synchronized(providers) { providers.add(provider) }
    }

    fun openCapture(context: ViewDataCaptureContext): ViewDataRegistryCapture {
        val snapshot = synchronized(providers) { providers.toList() }
        val opened = snapshot.mapNotNull { provider ->
            try {
                provider.javaClass.name to provider.openCapture(context)
            } catch (error: Exception) {
                Log.w("FacetSDK", "Provider ${provider.javaClass.name} failed to open: ${error.message}")
                null
            }
        }
        return ViewDataRegistryCapture(opened.map { it.second }, opened.map { it.first })
    }
}
