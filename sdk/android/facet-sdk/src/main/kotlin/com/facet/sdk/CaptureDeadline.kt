package com.facet.sdk

import android.os.SystemClock
import java.util.concurrent.atomic.AtomicBoolean

class CaptureDeadline(
    timeoutMs: Long,
    private val clockMs: () -> Long = { SystemClock.elapsedRealtime() },
) {
    private val expiresAtMs = clockMs() + timeoutMs.coerceAtLeast(1L)
    private val cancelled = AtomicBoolean(false)

    fun remainingMs(): Long = (expiresAtMs - clockMs()).coerceAtLeast(0L)

    fun cancel() {
        cancelled.set(true)
    }

    fun isCancelled(): Boolean = cancelled.get() || remainingMs() <= 0L

    fun throwIfCancelled(stage: String) {
        if (isCancelled()) throw HierarchyCaptureTimeout(stage)
    }
}

class HierarchyCaptureTimeout(val stage: String) : RuntimeException("Hierarchy capture timed out during $stage")
