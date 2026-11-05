package com.facet.sdk

import com.facet.sdk.transport.MessageCodec
import com.facet.sdk.transport.WsRequest
import org.json.JSONObject
import org.json.JSONArray

internal fun WebSocketServer.inspectPlugin(): NativeRequestPlugin = NativeRequestPlugin(
    FacetBuiltinPlugin.INSPECT, mapOf<String, (WsRequest) -> String>(
        "selectView" to { request ->
            MessageCodec.encodeResponse(
                    request.tag,
                    handleSelectView(request.params),
                )
        },
        "hitTestAndHighlightAtPoint" to { request ->
            MessageCodec.encodeResponse(
                    request.tag,
                    handleHitTestAndHighlightAtPoint(request.params),
                )
        },
    )
)
