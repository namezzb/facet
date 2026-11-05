package com.facet.sdk

import com.facet.sdk.transport.MessageCodec
import com.facet.sdk.transport.WsRequest
import org.json.JSONArray
import org.json.JSONObject

/** Native cold composition; changing process hooks requires an App restart. */
enum class FacetBuiltinPlugin {
    IDENTITY, CAPTURE, INPUT, INSPECT, EVENTS, DEBUG, EXTENSIONS, MEDIA, WEBVIEW, FRAMEWORKS,
}

internal data class NativeRequestPlugin(
    val id: FacetBuiltinPlugin,
    val handlers: Map<String, (WsRequest) -> String>,
)

internal class NativeRequestPlugins(selected: Set<FacetBuiltinPlugin>, plugins: List<NativeRequestPlugin>) {
    val enabled: Set<FacetBuiltinPlugin> = selected.toSet() + FacetBuiltinPlugin.IDENTITY
    private val owners = LinkedHashMap<String, FacetBuiltinPlugin>()
    private val handlers = LinkedHashMap<String, (WsRequest) -> String>()

    init {
        for (plugin in plugins) for ((method, handler) in plugin.handlers) {
            check(owners.put(method, plugin.id) == null) { "Duplicate native method: $method" }
            if (enabled.contains(plugin.id)) handlers[method] = handler
        }
        // Asynchronous native/collector work remains owned by the transport backend.
        owners["getHierarchySnapshot"] = FacetBuiltinPlugin.CAPTURE
        owners["getViewScreenshots"] = FacetBuiltinPlugin.CAPTURE
        owners["getBuiltinPlugins"] = FacetBuiltinPlugin.IDENTITY
    }

    fun rejection(request: WsRequest): String? {
        val owner = owners[request.method] ?: return null
        return if (enabled.contains(owner)) null else MessageCodec.encodeError(
            request.tag, "E_PLUGIN_DISABLED", "Native plugin ${owner.name.lowercase()} is disabled",
        )
    }

    fun dispatch(request: WsRequest): String {
        rejection(request)?.let { return it }
        if (request.method == "getBuiltinPlugins") {
            val rows = FacetBuiltinPlugin.values().map { id ->
                JSONObject().put("id", id.name.lowercase()).put("enabled", enabled.contains(id))
                    .put("lifecycle", "app-restart")
                    .put("methods", JSONArray(owners.filterValues { it == id }.keys.sorted()))
            }
            return MessageCodec.encodeResponse(request.tag, JSONObject().put("plugins", JSONArray(rows)))
        }
        return handlers[request.method]?.invoke(request)
            ?: MessageCodec.encodeError(request.tag, "E_UNKNOWN_METHOD", "unknown method: ${request.method}")
    }
}
