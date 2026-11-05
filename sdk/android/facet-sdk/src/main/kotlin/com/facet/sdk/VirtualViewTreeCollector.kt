package com.facet.sdk

import android.content.Context
import android.util.Log
import android.view.View
import com.facet.sdk.virtualview.VirtualViewCollector
import com.facet.sdk.virtualview.VirtualViewCollectorContext
import com.facet.sdk.virtualview.VirtualViewCollectorDescriptor
import com.facet.sdk.virtualview.VirtualViewKind
import com.facet.sdk.virtualview.VirtualViewNode
import com.facet.sdk.transport.DisplayItem
import com.facet.sdk.transport.RectPayload
import java.lang.reflect.Method

internal class VirtualViewCollectorFactoryLoader private constructor(
    private val createAllMethod: Method,
) {
    fun createAll(): List<VirtualViewCollector> {
        val raw = createAllMethod.invoke(null) as? Iterable<*> ?: return emptyList()
        val values = raw.toList()
        if (values.any { it !is VirtualViewCollector }) return emptyList()
        @Suppress("UNCHECKED_CAST")
        return values as List<VirtualViewCollector>
    }

    companion object {
        private val FACTORY_CLASS: String
            get() = System.getProperty("facet.virtualViewCollectorFactory") ?: ""

        fun forClassLoader(classLoader: ClassLoader?): VirtualViewCollectorFactoryLoader? = runCatching {
            val type = Class.forName(FACTORY_CLASS, false, classLoader)
            VirtualViewCollectorFactoryLoader(type.getMethod("createAll"))
        }.getOrNull()
    }
}

internal object VirtualViewCollectorInstaller {
    fun installDefault(context: Context) {
        installFrom(context.classLoader)
    }

    internal fun installFrom(classLoader: ClassLoader?) {
        val loader = VirtualViewCollectorFactoryLoader.forClassLoader(classLoader) ?: return
        runCatching {
            val adapters = loader.createAll().map(::VirtualViewTreeCollector)
            val pending = adapters.filter { adapter ->
                val existing = CollectorRegistry.collectorForId(adapter.collectorId)
                existing == null || existing !is VirtualViewTreeCollector
            }
            CollectorRegistry.registerAll(pending)
        }.onFailure { error ->
            Log.w("FacetVirtualView", "Virtual View collector factory installation failed", error)
        }
    }
}

internal class VirtualViewTreeCollector(
    internal val businessCollector: VirtualViewCollector,
) : ViewTreeCollector {
    private val descriptor = businessCollector.descriptor

    override val collectorId: String = descriptor.id
    override val priority: Int = descriptor.priority
    override val source: String = SOURCE

    override fun canCollect(view: View): Boolean =
        runCatching { businessCollector.canCollect(view) }.getOrDefault(false)

    override fun prefetch(onComplete: () -> Unit) = onComplete()

    override fun collectSubtree(container: View): List<DisplayItem> {
        val density = runCatching { container.resources.displayMetrics.density }
            .getOrDefault(1f)
        val nodes = runCatching {
            businessCollector.collectSubtree(container, VirtualViewCollectorContext(density))
        }.getOrElse { return emptyList() }
        return VirtualViewNodeProjector.project(
            descriptor = descriptor,
            nodes = nodes,
            hostIdentity = System.identityHashCode(container),
        )
    }

    override fun markTimedOut() = Unit

    companion object {
        const val SOURCE = "virtual-view"
    }
}

internal object VirtualViewNodeProjector {
    private const val OID_BASE = 0x6800_0000
    private const val OID_SPAN = 0x00FF_FFFF
    private const val MAX_DEPTH = 48
    private const val MAX_NODES = 4_000

    fun project(
        descriptor: VirtualViewCollectorDescriptor,
        nodes: List<VirtualViewNode>,
        hostIdentity: Int,
    ): List<DisplayItem> {
        val seenIds = mutableSetOf<String>()
        val seenOids = mutableSetOf<Int>()
        var nodeCount = 0

        fun parse(node: VirtualViewNode, depth: Int): DisplayItem? {
            if (depth > MAX_DEPTH || ++nodeCount > MAX_NODES) return null
            if (node.id.isBlank() || node.className.isBlank() || !seenIds.add(node.id)) return null
            val frame = node.frame
            if (!frame.x.isFinite() || !frame.y.isFinite() ||
                !frame.width.isFinite() || !frame.height.isFinite() ||
                frame.width < 0.0 || frame.height < 0.0
            ) return null
            val oid = oidFor(hostIdentity, descriptor.id, node.id)
            if (!seenOids.add(oid)) return null
            val children = node.children.map { child -> parse(child, depth + 1) ?: return null }
            val properties = LinkedHashMap<String, Any?>(node.properties).apply {
                put("virtualView.collector.id", descriptor.id)
                put("virtualView.collector.displayName", descriptor.displayName)
                put("virtualView.node.id", node.id)
            }
            return DisplayItem(
                cls = node.className,
                oid = oid,
                frame = RectPayload(frame.x, frame.y, frame.width, frame.height),
                bounds = RectPayload(0.0, 0.0, frame.width, frame.height),
                alpha = 1f,
                isHidden = false,
                accessibilityIdentifier = null,
                accessibilityLabel = node.accessibilityLabel,
                text = node.text,
                click = node.clickable,
                longClick = node.longClickable,
                enabled = node.enabled,
                selected = node.selected,
                focused = node.focused,
                scrollable = node.scrollable,
                scrollDirection = null,
                backgroundColor = node.backgroundColor?.let(::colorHex),
                cornerRadius = node.cornerRadius?.takeIf { it.isFinite() && it >= 0f },
                textColor = node.textColor?.let(::colorHex),
                textSize = node.textSize?.takeIf { it.isFinite() && it > 0f },
                textFont = null,
                textWeight = node.textWeight?.takeIf { it in 1..1000 },
                textMaxLines = null,
                textAlignment = null,
                lineHeight = null,
                lineSpacing = null,
                lineCount = null,
                truncated = null,
                textInnerBoundsX = null,
                textInnerBoundsY = null,
                textInnerBoundsW = null,
                textInnerBoundsH = null,
                clipsToBounds = null,
                scrollOffsetX = null,
                scrollOffsetY = null,
                contentWidth = null,
                contentHeight = null,
                contentInsetTop = null,
                contentInsetLeft = null,
                contentInsetBottom = null,
                contentInsetRight = null,
                safeAreaTop = null,
                safeAreaLeft = null,
                safeAreaBottom = null,
                safeAreaRight = null,
                elevation = null,
                rotation = null,
                scaleX = null,
                scaleY = null,
                borderWidth = null,
                borderColor = null,
                classChain = null,
                hostViewController = null,
                source = VirtualViewTreeCollector.SOURCE,
                virtual = true,
                kind = node.kind?.takeIf { it in VirtualViewKind.ALL },
                imgUrl = node.imageUrl?.takeIf { it.isNotBlank() },
                properties = properties,
                associatedData = node.associatedData.takeIf { it.isNotEmpty() },
                subitems = children,
            )
        }

        return nodes.map { node -> parse(node, 0) ?: return emptyList() }
    }

    private fun colorHex(color: Int): String = String.format("#%08X", color)

    private fun oidFor(hostIdentity: Int, collectorId: String, nodeId: String): Int {
        var hash = 0x811c9dc5.toInt()
        "$hostIdentity\u0000$collectorId\u0000$nodeId".forEach { char ->
            hash = (hash xor char.code) * 0x01000193
        }
        return OID_BASE + ((hash.toLong() and 0x7fff_ffffL) % OID_SPAN).toInt()
    }
}
