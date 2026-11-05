package com.facet.sdk

import com.facet.sdk.ws.FacetWebSocketEngine
import java.util.ArrayDeque
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicInteger

/**
 * Keeps Relay RPC responses/state ahead of video and bounds video before it reaches the socket's
 * non-prioritized internal queue. If a GOP is dropped, transmission resumes at the next keyframe.
 *
 * Priority guarantee: a control enqueued before the worker selects a video frame is sent before
 * that frame. Both queues share [queueLock], and the worker picks control-or-video in one critical
 * section after the socket buffer check, so no enqueue can slip between "no control" and "take video".
 */
internal class RemoteOutboundDispatcher(
    private val connection: () -> FacetWebSocketEngine.Connection?,
) {
    private val running = AtomicBoolean(true)
    private val queueLock = Any()
    private val controls = ArrayDeque<String>()
    private val video = ArrayDeque<ByteArray>()
    private var waitingForKeyframe = false
    val droppedVideoFrames = AtomicInteger(0)

    private val worker = Thread(::runLoop, "facet-relay-outbound").apply {
        isDaemon = true
        start()
    }

    fun sendControl(text: String) {
        if (!running.get()) return
        synchronized(queueLock) { controls.addLast(text) }
    }

    fun sendVideo(frame: ByteArray) {
        if (!running.get()) return
        val keyframe = frame.isNotEmpty() && (frame[0].toInt() and 0x01) != 0
        synchronized(queueLock) {
            if (waitingForKeyframe) {
                if (!keyframe) {
                    droppedVideoFrames.incrementAndGet()
                    return
                }
                waitingForKeyframe = false
                video.clear()
            }
            if (video.size >= MAX_VIDEO_QUEUE) {
                droppedVideoFrames.addAndGet(video.size + 1)
                video.clear()
                waitingForKeyframe = !keyframe
                if (!keyframe) return
            }
            video.addLast(frame)
        }
    }

    fun clearVideo() {
        synchronized(queueLock) {
            video.clear()
            waitingForKeyframe = false
        }
    }

    fun clearPending() {
        synchronized(queueLock) {
            controls.clear()
            video.clear()
            waitingForKeyframe = false
        }
    }

    fun close() {
        if (!running.compareAndSet(true, false)) return
        clearPending()
        worker.interrupt()
    }

    private fun runLoop() {
        while (running.get()) {
            try {
                val socket = connection()
                val videoWritable = socket != null && !socket.hasBufferedData()
                val next: Any? = synchronized(queueLock) {
                    controls.pollFirst() ?: if (videoWritable) video.pollFirst() else null
                }
                when (next) {
                    is String -> socket?.send(next)
                    is ByteArray -> socket?.send(next)
                    else -> if (!pauseWhileIdle()) return
                }
            } catch (_: InterruptedException) {
                if (!running.get()) return
            } catch (_: Throwable) {
                if (!pauseWhileIdle()) return
            }
        }
    }

    private fun pauseWhileIdle(): Boolean = try {
        Thread.sleep(IDLE_POLL_MS)
        true
    } catch (_: InterruptedException) {
        running.get()
    }

    private companion object {
        const val MAX_VIDEO_QUEUE = 8
        const val IDLE_POLL_MS = 2L
    }
}
