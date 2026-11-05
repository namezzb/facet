package com.facet.sdk

import com.facet.sdk.transport.MessageCodec
import com.facet.sdk.transport.WsRequest
import org.json.JSONObject
import org.json.JSONArray

internal fun WebSocketServer.extensionsPlugin(): NativeRequestPlugin = NativeRequestPlugin(
    FacetBuiltinPlugin.EXTENSIONS, mapOf<String, (WsRequest) -> String>(
        "devicePluginListCapabilities" to { request ->
            MessageCodec.encodeResponse(
                    request.tag,
                    DevicePluginRuntime.listCapabilities(),
                )
        },
        "devicePluginInvoke" to { request ->
            handleDevicePluginInvoke(request.tag, request.params)
        },
        "devicePluginCancel" to { request ->
            handleDevicePluginCancel(request.tag, request.params)
        },
        "devicePluginSubscribe" to { request ->
            handleDevicePluginSubscribe(request.tag, request.params)
        },
        "devicePluginUnsubscribe" to { request ->
            handleDevicePluginUnsubscribe(request.tag, request.params)
        },
    )
)
