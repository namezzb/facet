package com.facet.sdk

import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import androidx.annotation.Keep
import java.util.concurrent.CopyOnWriteArrayList

/**
 * Design mode (planning 315): a Facet client (the web's DESIGN view) currently wants design-token data from this
 * app. App-side design-token recorders (e.g. YohoHarness' inflate recorder and token read trace) install their hooks
 * only while it is on, and remove them when it turns off.
 *
 * Called on the main thread. Named by app-side adapters via reflection, so R8 must keep it.
 */
@Keep
fun interface FacetDesignModeListener {
    fun onDesignModeChanged(on: Boolean)
}

/**
 * On = at least one core holds an unexpired design-mode lease (`setDesignMode {on:true, holder, ttlMs}`) **and** at
 * least one Facet control connection is alive.
 *
 * Leases are per holder (one per core process) because several cores can share this device through one gateway
 * connection: one core letting go must not switch it off for another core's users. A core that dies without letting
 * go is covered by the lease running out; live cores re-send `on` well before that. The last connection dropping
 * turns it off and forgets every lease, so a reconnect does not revive it until a core asks again.
 */
internal object DesignModeState {
    private val listeners = CopyOnWriteArrayList<FacetDesignModeListener>()
    private val mainHandler by lazy { Handler(Looper.getMainLooper()) }
    private val expiryCheck = Runnable { sweep() }

    /** How listener callbacks reach the main thread; unit tests run them inline. */
    internal var dispatch: (Runnable) -> Unit = { mainHandler.post(it) }
    internal var now: () -> Long = { SystemClock.elapsedRealtime() }
    /** Schedules the next lease-expiry check (replacing any pending one); unit tests call [sweep] themselves. */
    internal var scheduleExpiry: (Long) -> Unit = { delayMs ->
        mainHandler.removeCallbacks(expiryCheck)
        mainHandler.postDelayed(expiryCheck, delayMs)
    }

    @Volatile
    var on = false
        private set

    /** holder → expiry ([now] clock) */
    private val leases = HashMap<String, Long>()

    private val state = ConnectionBoundScreenCaptureBypassState(initialRequested = false) { effective -> publish(effective) }

    /** `setDesignMode` from core; returns whether design mode is now in effect. */
    fun request(on: Boolean, holder: String, ttlMs: Long): Boolean {
        synchronized(leases) {
            if (on) leases[holder] = now() + ttlMs.coerceAtLeast(1) else leases.remove(holder)
        }
        return sweep()
    }

    /** Drops expired leases and re-evaluates; returns whether design mode is in effect. */
    fun sweep(): Boolean {
        val (held, nextExpiry) = synchronized(leases) {
            val t = now()
            leases.values.removeAll { it <= t }
            leases.isNotEmpty() to leases.values.minOrNull()?.let { it - t }
        }
        val effective = state.setRequested(held).effective
        if (nextExpiry != null) scheduleExpiry(nextExpiry)
        return effective
    }

    fun setConnection(source: String, connected: Boolean) {
        val snapshot = state.setConnection(source, connected)
        if (snapshot.connectionCount == 0 && snapshot.requested) {
            synchronized(leases) { leases.clear() }
            state.setRequested(false)
        }
    }

    fun addListener(listener: FacetDesignModeListener) {
        listeners += listener
        if (on) dispatch(Runnable { runCatching { listener.onDesignModeChanged(true) } })
    }

    fun removeListener(listener: FacetDesignModeListener) {
        listeners -= listener
    }

    private fun publish(effective: Boolean) {
        on = effective
        dispatch(Runnable { for (listener in listeners) runCatching { listener.onDesignModeChanged(effective) } })
    }

    /** Tests only. */
    internal fun resetForTest() {
        listeners.clear()
        synchronized(leases) { leases.clear() }
        state.setRequested(false)
    }
}
