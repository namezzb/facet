package com.facet.sdk

import com.facet.sdk.transport.MessageCodec
import com.facet.sdk.transport.WsRequest
import org.json.JSONObject
import org.json.JSONArray

internal fun WebSocketServer.eventsPlugin(): NativeRequestPlugin = NativeRequestPlugin(
    FacetBuiltinPlugin.EVENTS, mapOf<String, (WsRequest) -> String>(
        "getEvents" to { request ->
            MessageCodec.encodeResponse(
                    request.tag,
                    MessageCodec.eventsResultJson(EventStore.list(request.params?.optString("sinceEventId")?.takeIf { it.isNotEmpty() })),
                )
        },
    )
)
