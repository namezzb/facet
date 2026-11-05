package com.facet.sdk

import android.os.SystemClock
import org.json.JSONArray
import org.json.JSONObject

/** Non-persistent overrides, checked at the point of use even after process suspension. */
internal object DebugLeases {
    private data class Entry(val holder: String, val deadline: Long, val watcher: AppAlertWatcherConfig)
    private var entry: Entry? = null

    @Synchronized
    private fun current(): Entry? {
        if ((entry?.deadline ?: 0L) <= SystemClock.elapsedRealtime()) entry = null
        return entry
    }
    @Synchronized
    fun watcherOverride(): AppAlertWatcherConfig? = current()?.watcher
    @Synchronized
    fun owned(holder: String): Boolean = current()?.holder == holder
    @Synchronized
    fun status(): JSONObject {
        val live = current()
        val row = JSONObject().put("feature", "watcher").put("active", live != null)
        if (live != null) row.put("config", JSONObject(live.watcher.raw.toString()))
            .put("remainingMs", (live.deadline - SystemClock.elapsedRealtime()).coerceAtLeast(0L))
        return JSONObject().put("schema", "facet.debug-leases.v1").put("leases", JSONArray().put(row))
    }
    @Synchronized
    fun set(params: JSONObject): JSONObject {
        val holder = key(params)
        val ttl = params.opt("ttlMs") as? Number
        val config = params.optJSONObject("config")
        if (ttl == null || !ttl.toDouble().isFinite() || ttl.toDouble() != ttl.toLong().toDouble() || ttl.toLong() !in 1L..60000L || config == null || config.toString().toByteArray(Charsets.UTF_8).size > 65536) {
            throw WatcherSelectorException.invalid("Expected config (<= 64 KiB), integer ttlMs 1..60000")
        }
        val rules = config.optJSONArray("rules")
        if (config.opt("enabled") !is Boolean || rules == null || rules.length() > 100 || (config.has("gateOnCommand") && config.opt("gateOnCommand") !is Boolean)) {
            throw WatcherSelectorException.invalid("watcher requires enabled boolean and rules array (<= 100)")
        }
        val parsed = AppAlertWatcherConfig.parse(JSONObject(config.toString()))
        val live = current()
        if (live != null && live.holder != holder) throw WatcherSelectorException.invalid("Debug feature is leased by another holder")
        entry = Entry(holder, SystemClock.elapsedRealtime() + ttl.toLong(), parsed)
        return status()
    }
    @Synchronized
    fun release(params: JSONObject): JSONObject {
        val holder = key(params)
        val live = current()
        if (live != null && live.holder != holder) throw WatcherSelectorException.invalid("Debug feature is leased by another holder")
        entry = null
        return status()
    }
    private fun key(params: JSONObject): String {
        val holder = params.optString("holder")
        if (params.optString("feature") != "watcher" || !holder.matches(Regex("[0-9a-f]{64}"))) {
            throw WatcherSelectorException.invalid("Expected feature watcher and opaque 64-hex holder")
        }
        return holder
    }
}
