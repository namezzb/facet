package com.facet.sdk

import com.facet.sdk.transport.MessageCodec
import com.facet.sdk.transport.WsRequest
import org.json.JSONObject
import org.json.JSONArray

internal fun WebSocketServer.inputPlugin(): NativeRequestPlugin = NativeRequestPlugin(
    FacetBuiltinPlugin.INPUT, mapOf<String, (WsRequest) -> String>(
        "inputCommand" to { request ->

                    val cmdId = request.params?.optJSONObject("command")
                        ?.optString("inputCommandId")
                        ?.takeIf { it.isNotBlank() }
                    interactionMonitor?.setPendingInputCommandId(cmdId)
                    MessageCodec.encodeResponse(
                        request.tag,
                        MessageCodec.inputCommandResultJson(handleInputCommand(request.params)),
                    )
        },
        "focusNavigate" to { request ->
            MessageCodec.encodeResponse(
                    request.tag,
                    handleFocusNavigate(request.params),
                )
        },
    )
)
