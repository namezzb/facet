package com.facet.sdk.virtualview

import android.view.View

/**
 * Minimal business extension contract owned by Facet.
 *
 * Implementations describe a host-local semantic subtree. Facet keeps ownership of snapshot
 * scheduling, validation, internal identities, coordinate projection and transport.
 */
interface VirtualViewCollector {
    val descriptor: VirtualViewCollectorDescriptor

    fun canCollect(view: View): Boolean

    fun collectSubtree(
        host: View,
        context: VirtualViewCollectorContext,
    ): List<VirtualViewNode>
}

abstract class TypedVirtualViewCollector<H : View>(
    private val hostClass: Class<H>,
    final override val descriptor: VirtualViewCollectorDescriptor,
) : VirtualViewCollector {
    final override fun canCollect(view: View): Boolean = hostClass.isInstance(view)

    final override fun collectSubtree(
        host: View,
        context: VirtualViewCollectorContext,
    ): List<VirtualViewNode> = collect(requireNotNull(hostClass.cast(host)), context)

    abstract fun collect(
        host: H,
        context: VirtualViewCollectorContext,
    ): List<VirtualViewNode>
}
