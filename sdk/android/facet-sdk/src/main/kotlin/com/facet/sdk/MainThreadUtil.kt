package com.facet.sdk

import android.os.Handler
import android.os.Looper
import java.util.concurrent.CountDownLatch

/**
 * Run [block] on the main thread and return its result, blocking the caller until done.
 * If already on the main thread, runs inline.
 *
 * Any exception thrown by [block] is re-thrown on the calling thread.
 */
internal fun <T> runOnMain(block: () -> T): T {
    if (Looper.myLooper() == Looper.getMainLooper()) {
        return block()
    }
    val latch = CountDownLatch(1)
    var result: T? = null
    var thrown: Throwable? = null
    Handler(Looper.getMainLooper()).post {
        try {
            result = block()
        } catch (t: Throwable) {
            thrown = t
        } finally {
            latch.countDown()
        }
    }
    latch.await()
    thrown?.let { throw it }
    @Suppress("UNCHECKED_CAST")
    return result as T
}
