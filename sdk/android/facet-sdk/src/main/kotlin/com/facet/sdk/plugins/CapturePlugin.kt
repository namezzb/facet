package com.facet.sdk

import com.facet.sdk.transport.MessageCodec
import com.facet.sdk.transport.WsRequest
import org.json.JSONObject
import org.json.JSONArray

internal fun WebSocketServer.capturePlugin(): NativeRequestPlugin = NativeRequestPlugin(
    FacetBuiltinPlugin.CAPTURE, mapOf<String, (WsRequest) -> String>(
        "getScreenshot" to { request ->
            MessageCodec.encodeResponse(
                    request.tag,
                    MessageCodec.getScreenshotResultJson(makeScreenshot()),
                )
        },
        "getViewDetail" to { request ->
            MessageCodec.encodeResponse(
                    request.tag,
                    MessageCodec.viewDetailResultJson(handleGetViewDetail(request.params)),
                )
        },
    )
)
