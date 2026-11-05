package com.facet.sdk

import com.facet.sdk.transport.WebSocketFrameCodec
import java.io.IOException
import java.io.OutputStream
import java.util.concurrent.Executor
import java.util.concurrent.RejectedExecutionException

/** Collector callbacks may run on the UI thread. All socket replies use the I/O queue. */
internal fun enqueueWebSocketResponses(
    executor: Executor,
    output: OutputStream,
    messages: List<String>,
    onFailure: () -> Unit,
) {
    val batch = messages.toList()
    try {
        executor.execute {
            try {
                synchronized(output) {
                    for (message in batch) output.write(WebSocketFrameCodec.text(message))
                    output.flush()
                }
            } catch (_: IOException) {
                onFailure()
            }
        }
    } catch (_: RejectedExecutionException) {
        onFailure()
    }
}
