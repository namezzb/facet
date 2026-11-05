package com.facet.sdk

import com.facet.sdk.transport.MessageCodec
import com.facet.sdk.transport.WsRequest
import org.json.JSONObject
import org.json.JSONArray

internal fun WebSocketServer.mediaPlugin(): NativeRequestPlugin = NativeRequestPlugin(
    FacetBuiltinPlugin.MEDIA, mapOf<String, (WsRequest) -> String>(
        "startLiveView" to { request ->
            MessageCodec.encodeResponse(
                    request.tag,
                    MessageCodec.startLiveViewResultJson(makeStartLiveViewResult(request.params)),
                )
        },
        "stopLiveView" to { request ->
            MessageCodec.encodeResponse(
                    request.tag,
                    MessageCodec.stopLiveViewResultJson(makeStopLiveViewResult(request.params)),
                )
        },
        "updateLiveView" to { request ->
            MessageCodec.encodeResponse(
                    request.tag,
                    handleUpdateLiveView(request.params),
                )
        },
        "requestKeyframe" to { request ->

                    h264LiveViewSession?.requestKeyframe()
                    MessageCodec.encodeResponse(
                        request.tag,
                        JSONObject().put("ok", true),
                    )
        },
    )
)
