package com.facet.sdk

import android.content.Context
import org.json.JSONArray
import org.json.JSONObject
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale
import java.util.TimeZone
import java.util.concurrent.atomic.AtomicLong

internal object EventStore {
    private const val MAX_EVENTS = 5000
    private val nextId = AtomicLong(1)
    private val events = ArrayList<JSONObject>()
    private val lock = Any()
    private val formatter = SimpleDateFormat("yyyy-MM-dd'T'HH:mm:ss.SSS'Z'", Locale.US).apply {
        timeZone = TimeZone.getTimeZone("UTC")
    }

    fun record(tag: String, params: Map<String, Any?> = emptyMap()) {
        val event = JSONObject()
            .put("id", nextId.getAndIncrement().toString())
            .put("tag", tag)
            .put("timestamp", formatter.format(Date()))
            .put("params", JSONObject(params))
        synchronized(lock) {
            events.add(event)
            if (events.size > MAX_EVENTS) {
                events.subList(0, events.size - MAX_EVENTS).clear()
            }
        }
    }

    fun list(sinceEventId: String?): JSONArray {
        val since = sinceEventId?.toLongOrNull() ?: 0L
        val output = JSONArray()
        synchronized(lock) {
            events.forEach { event ->
                if (event.optString("id").toLongOrNull() ?: 0L > since) {
                    output.put(JSONObject(event.toString()))
                }
            }
        }
        return output
    }
}

internal object PopupShieldStore {
    private const val PREFS = "facet_popup_shield"
    private const val KEY_ENABLED = "enabled"

    fun get(context: Context): JSONObject {
        val prefs = context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
        return JSONObject()
            .put(KEY_ENABLED, prefs.getBoolean(KEY_ENABLED, false))
    }

    fun set(context: Context, partial: JSONObject): JSONObject {
        val editor = context.getSharedPreferences(PREFS, Context.MODE_PRIVATE).edit()
        if (partial.has(KEY_ENABLED)) editor.putBoolean(KEY_ENABLED, partial.optBoolean(KEY_ENABLED, false))
        editor.apply()
        return get(context)
    }
}
