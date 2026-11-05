package com.facet.sdk

import org.json.JSONObject

/** Add the host Activity class without overwriting richer business-provided state. */
internal fun addTopActivityHint(appState: JSONObject, topActivity: String?): JSONObject {
    val normalized = topActivity?.trim()?.takeIf { it.isNotEmpty() } ?: return appState
    val existingHints = appState.optJSONObject("businessStateHints")
    val hints = existingHints ?: JSONObject()
    if (hints.optString("topActivity").isBlank()) {
        hints.put("topActivity", normalized)
    }
    if (existingHints == null) {
        appState.put("businessStateHints", hints)
    }
    return appState
}

internal fun applicationStateChangedEvent(
    phase: String,
    activity: String,
    source: String,
): JSONObject = JSONObject()
    .put("applicationState", if (phase == "foreground") 0 else 2)
    .put("phase", phase)
    .put("activity", activity)
    .put("source", source)

internal fun androidApplicationState(startedActivityCount: Int): Int =
    if (startedActivityCount > 0) 0 else 2
