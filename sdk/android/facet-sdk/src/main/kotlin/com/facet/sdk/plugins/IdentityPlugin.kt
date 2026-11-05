package com.facet.sdk

import com.facet.sdk.transport.MessageCodec
import com.facet.sdk.transport.WsRequest
import org.json.JSONObject
import org.json.JSONArray

internal fun WebSocketServer.identityPlugin(): NativeRequestPlugin = NativeRequestPlugin(
    FacetBuiltinPlugin.IDENTITY, mapOf<String, (WsRequest) -> String>(
        "getDeviceInfo" to { request ->
            MessageCodec.encodeResponse(
                    request.tag,
                    MessageCodec.getDeviceInfoResultJson(makeDeviceInfo()),
                )
        },
    )
)
