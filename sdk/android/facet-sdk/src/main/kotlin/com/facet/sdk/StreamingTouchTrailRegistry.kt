package com.facet.sdk

/**
 * Tracks the watchdog associated with each streaming touch trail.
 *
 * Android's View.removeCallbacks only removes the exact Runnable instance. Keeping that
 * instance here also lets an expired callback verify that it still owns the touch id before
 * removing anything, so a stale callback can never evict a replacement trail.
 */
internal class StreamingTouchTrailRegistry<T : Any>(
    private val postDelayed: (T, Runnable, Long) -> Unit,
    private val removeCallback: (T, Runnable) -> Unit,
    private val onExpired: (T) -> Unit,
) {
    private class Entry<T : Any>(val trail: T) {
        var watchdog: Runnable? = null
    }

    private val entries = mutableMapOf<String, Entry<T>>()

    operator fun get(touchId: String): T? = entries[touchId]?.trail

    fun register(touchId: String, trail: T) {
        entries.put(touchId, Entry(trail))?.let(::cancelWatchdog)
    }

    fun arm(touchId: String, trail: T, delayMs: Long) {
        val entry = entries[touchId]?.takeIf { it.trail === trail } ?: return
        cancelWatchdog(entry)

        lateinit var watchdog: Runnable
        watchdog = Runnable {
            if (entries[touchId] === entry && entry.watchdog === watchdog) {
                entries.remove(touchId)
                entry.watchdog = null
                onExpired(entry.trail)
            }
        }
        entry.watchdog = watchdog
        postDelayed(trail, watchdog, delayMs)
    }

    fun take(touchId: String): T? {
        val entry = entries.remove(touchId) ?: return null
        cancelWatchdog(entry)
        return entry.trail
    }

    fun clear(): List<T> {
        val active = entries.values.toList()
        entries.clear()
        active.forEach(::cancelWatchdog)
        return active.map { it.trail }
    }

    private fun cancelWatchdog(entry: Entry<T>) {
        entry.watchdog?.let { removeCallback(entry.trail, it) }
        entry.watchdog = null
    }
}
