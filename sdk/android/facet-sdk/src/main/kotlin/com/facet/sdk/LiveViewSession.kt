package com.facet.sdk

import android.app.Activity
import android.content.Context
import android.graphics.Bitmap
import android.graphics.Canvas
import android.hardware.display.VirtualDisplay
import android.media.MediaCodec
import android.media.MediaCodecInfo
import android.media.MediaFormat
import android.media.projection.MediaProjection
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.util.Log
import android.view.Surface
import org.json.JSONObject
import java.nio.ByteBuffer
import java.util.concurrent.ExecutorService
import java.util.concurrent.Executors
import java.util.concurrent.Future
import java.util.concurrent.RejectedExecutionException
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicInteger
import kotlin.math.max
import kotlin.math.roundToInt

internal class LiveViewSession(
    fps: Int,
    bitrate: Int,
    keyframeInterval: Int,
    maxSize: Int,
    enableMediaProjection: Boolean = false,
    private val sendBinary: (ByteArray) -> Unit,
    private val sendState: (JSONObject) -> Unit,
) {
    internal data class StopResult(
        val framesSent: Int,
        val cleanup: Future<*>?,
    )

    private enum class State {
        IDLE,
        RUNNING,
        RESTARTING,
        STOPPING,
    }

    private class EncoderGeneration(
        val generation: Int,
        val executor: ExecutorService,
        val codec: MediaCodec,
        val surface: Surface,
        val width: Int,
        val height: Int,
    ) {
        val encoding = AtomicBoolean(false)
        var sps: ByteArray? = null
        var pps: ByteArray? = null
    }

    private data class RestartRequest(
        val sessionGeneration: Int,
        val encoderGeneration: Int,
        val reason: String,
    )

    @Volatile private var fps: Int = fps.coerceIn(1, MAX_FPS)
    @Volatile private var bitrate: Int = max(125_000, bitrate)
    @Volatile private var keyframeInterval: Int = max(1, keyframeInterval)
    @Volatile private var maxSize: Int = max(0, maxSize)
    @Volatile private var systemScreenRequested: Boolean = enableMediaProjection

    private var sessionId: String? = null
    private val seq = AtomicInteger(0)
    private val framesSent = AtomicInteger(0)
    private val sessionGeneration = AtomicInteger(0)
    private val encoderGeneration = AtomicInteger(0)

    private val handler = Handler(Looper.getMainLooper())
    @Volatile private var activeEncoder: EncoderGeneration? = null
    @Volatile private var running = false
    @Volatile private var state = State.IDLE
    private var cleanupFuture: Future<*>? = null

    private var encoderWidth = 0
    private var encoderHeight = 0
    private var streamBackend = "android-view-draw"
    private var virtualDisplay: VirtualDisplay? = null
    @Volatile private var projectionActive = false
    private var projectionServiceRequested = false
    private var capturePermission = "not-requested"
    private var projectionContext: Context? = null

    /** Coordinates a stop requested while an encoder restart cleanup is in flight. */
    private val projectionStopLock = Any()
    private var cleanupFinished = true
    private var stopProjectionAfterCleanup = false

    private val tickRunnable = object : Runnable {
        override fun run() {
            val encoder = activeEncoder ?: return
            if (!isEncoderActive(encoder)) return

            drainEncoderAsync(encoder)
            if (!projectionActive) {
                captureTick(encoder)
            }

            if (isEncoderActive(encoder)) {
                handler.postDelayed(this, intervalMs())
            }
        }
    }

    fun start(sessionId: String): Boolean {
        return runOnMain {
            if (state != State.IDLE) {
                Log.w(TAG, "Refusing to start H.264 LiveView while state=$state")
                return@runOnMain false
            }

            val activity = ActivityTracker.currentActivity() ?: return@runOnMain false
            val root = activity.window?.decorView ?: return@runOnMain false
            if (root.width <= 0 || root.height <= 0) return@runOnMain false

            val (encW, encH) = applyMaxSize(root.width, root.height, maxSize)
            val nextEncoderGeneration = encoderGeneration.incrementAndGet()
            val encoder = createEncoder(nextEncoderGeneration, encW, encH)
                ?: return@runOnMain false

            val nextSessionGeneration = this.sessionGeneration.incrementAndGet()
            this.sessionId = sessionId
            this.seq.set(0)
            this.framesSent.set(0)
            this.activeEncoder = encoder
            this.encoderWidth = encoder.width
            this.encoderHeight = encoder.height
            this.running = true
            this.state = State.RUNNING
            this.streamBackend = "android-view-draw"
            this.projectionActive = false
            this.projectionServiceRequested = false
            this.projectionContext = activity.applicationContext
            handler.post(tickRunnable)
            sendState(makeStateJson(sessionId, "started"))

            if (systemScreenRequested) {
                requestMediaProjection(activity, nextSessionGeneration)
            }
            true
        }
    }

    fun stop(): StopResult {
        return runOnMain {
            val sent = framesSent.get()
            StopResult(sent, stopInternal())
        }
    }

    fun update(fps: Int?, maxSize: Int?, bitrate: Int?, captureMode: String? = null): Boolean {
        return runOnMain {
            val sid = sessionId ?: return@runOnMain false
            val encoder = activeEncoder ?: return@runOnMain false
            if (state != State.RUNNING || !isEncoderActive(encoder)) return@runOnMain false

            var changed = false
            var fpsChanged = false
            var bitrateChanged = false
            var restartRequired = false
            var captureModeStateSent = false

            captureMode?.let {
                val requestSystemScreen = it == "system-screen"
                if (requestSystemScreen != systemScreenRequested) {
                    systemScreenRequested = requestSystemScreen
                    changed = true
                    if (requestSystemScreen) {
                        val activity = ActivityTracker.currentActivity()
                        if (activity != null) {
                            requestMediaProjection(activity, sessionGeneration.get())
                            captureModeStateSent = true
                        } else {
                            capturePermission = "denied"
                            sendState(makeStateJson(sid, "projection-denied", "No foreground Activity"))
                            captureModeStateSent = true
                        }
                    } else {
                        stopMediaProjectionForFallback(sid)
                        captureModeStateSent = true
                    }
                }
            }

            fps?.let {
                val next = it.coerceIn(1, MAX_FPS)
                if (next != this.fps) {
                    this.fps = next
                    fpsChanged = true
                    changed = true
                }
            }
            bitrate?.let {
                val next = max(125_000, it)
                if (next != this.bitrate) {
                    this.bitrate = next
                    bitrateChanged = true
                    changed = true
                }
            }
            maxSize?.let {
                val next = max(0, it)
                if (next != this.maxSize) {
                    this.maxSize = next
                    restartRequired = true
                    changed = true
                }
            }

            if (!changed) return@runOnMain true

            if (restartRequired) {
                restartEncoder(encoder, "manual")
            } else {
                if (fpsChanged) {
                    handler.removeCallbacks(tickRunnable)
                    handler.post(tickRunnable)
                }
                if (bitrateChanged) {
                    enqueueCodecCommand(encoder, "update bitrate") {
                        encoder.codec.setParameters(Bundle().apply {
                            putInt(MediaCodec.PARAMETER_KEY_VIDEO_BITRATE, this@LiveViewSession.bitrate)
                        })
                    }
                }
                if (!captureModeStateSent) {
                    sendState(makeStateJson(sid, "manual"))
                }
            }
            true
        }
    }

    fun requestKeyframe() {
        runOnMain {
            val encoder = activeEncoder ?: return@runOnMain
            if (!isEncoderActive(encoder)) return@runOnMain
            enqueueCodecCommand(encoder, "request keyframe") {
                encoder.codec.setParameters(Bundle().apply {
                    putInt(MediaCodec.PARAMETER_KEY_REQUEST_SYNC_FRAME, 0)
                })
            }
        }
    }

    private fun requestMediaProjection(activity: Activity, taskSessionGeneration: Int) {
        val sid = sessionId ?: return
        projectionServiceRequested = true
        capturePermission = "pending"
        sendState(makeStateJson(sid, "projection-pending"))
        try {
            MediaProjectionActivity.requestProjection(activity) { resultCode, data ->
                handler.post {
                    if (!isSessionActive(taskSessionGeneration) || !systemScreenRequested) return@post
                    val currentSid = sessionId ?: return@post
                    if (resultCode != Activity.RESULT_OK || data == null) {
                        projectionServiceRequested = false
                        capturePermission = "denied"
                        Log.i(TAG, "MediaProjection denied, staying on View.draw")
                        sendState(makeStateJson(currentSid, "projection-denied"))
                        return@post
                    }

                    Log.i(TAG, "MediaProjection granted, switching stream backend")
                    LiveViewForegroundService.onProjectionReady = { projection ->
                        handler.post { onProjectionAvailable(projection, taskSessionGeneration) }
                    }
                    LiveViewForegroundService.onProjectionStopped = {
                        handler.post { onProjectionLost(taskSessionGeneration) }
                    }
                    try {
                        LiveViewForegroundService.start(activity, resultCode, data)
                    } catch (error: Exception) {
                        projectionServiceRequested = false
                        capturePermission = "denied"
                        Log.w(TAG, "ForegroundService not declared, skipping MediaProjection", error)
                        sendState(makeStateJson(currentSid, "projection-denied"))
                    }
                }
            }
        } catch (error: Exception) {
            projectionServiceRequested = false
            capturePermission = "denied"
            Log.w(TAG, "MediaProjectionActivity not declared, skipping MediaProjection", error)
            sendState(makeStateJson(sid, "projection-denied"))
        }
    }

    private fun onProjectionAvailable(projection: MediaProjection, taskSessionGeneration: Int) {
        if (!isSessionActive(taskSessionGeneration) || !systemScreenRequested) return
        if (state != State.RUNNING) return
        val encoder = activeEncoder ?: return
        createVirtualDisplay(projection, encoder, sessionId ?: return, "projection-granted")
    }

    private fun onProjectionLost(taskSessionGeneration: Int) {
        if (!isSessionActive(taskSessionGeneration)) return
        projectionServiceRequested = false
        projectionActive = false
        capturePermission = "not-requested"
        streamBackend = "android-view-draw"
        releaseVirtualDisplay(virtualDisplay)
        virtualDisplay = null
        val sid = sessionId ?: return
        sendState(makeStateJson(sid, "projection-stopped", "System screen capture stopped"))
        Log.i(TAG, "MediaProjection lost, falling back to View.draw")
    }

    private fun stopMediaProjectionForFallback(sid: String) {
        projectionServiceRequested = false
        projectionActive = false
        capturePermission = "not-requested"
        releaseVirtualDisplay(virtualDisplay)
        virtualDisplay = null
        streamBackend = "android-view-draw"
        LiveViewForegroundService.onProjectionReady = null
        LiveViewForegroundService.onProjectionStopped = null
        stopProjectionService(projectionContext)
        sendState(makeStateJson(sid, "projection-stopped"))
    }

    private fun stopInternal(): Future<*>? {
        if (state == State.IDLE) return cleanupFuture
        if (state == State.STOPPING) return cleanupFuture

        val wasRestarting = state == State.RESTARTING
        val shouldStopProjection = projectionServiceRequested || projectionActive
        val context = projectionContext

        sessionGeneration.incrementAndGet()
        encoderGeneration.incrementAndGet()
        running = false
        state = State.STOPPING
        handler.removeCallbacks(tickRunnable)
        sessionId = null
        projectionActive = false
        projectionServiceRequested = false
        systemScreenRequested = false
        capturePermission = "not-requested"
        streamBackend = "android-view-draw"
        LiveViewForegroundService.onProjectionReady = null
        LiveViewForegroundService.onProjectionStopped = null

        if (wasRestarting) {
            if (shouldStopProjection) {
                requestProjectionStopAfterCleanup(context)
            }
            return cleanupFuture
        }

        val oldEncoder = activeEncoder
        val oldVirtualDisplay = virtualDisplay
        activeEncoder = null
        virtualDisplay = null
        prepareCleanup(shouldStopProjection)
        cleanupFuture = enqueueCleanup(oldEncoder, oldVirtualDisplay, context) {
            handler.post { onCleanupComplete(null) }
        }
        return cleanupFuture
    }

    private fun restartEncoder(encoder: EncoderGeneration, reason: String): Boolean {
        if (!isEncoderActive(encoder) || state != State.RUNNING) return false
        val sid = sessionId ?: return false
        val activity = ActivityTracker.currentActivity() ?: return false
        val root = activity.window?.decorView ?: return false
        if (root.width <= 0 || root.height <= 0) return false

        val request = RestartRequest(
            sessionGeneration = sessionGeneration.get(),
            encoderGeneration = encoderGeneration.incrementAndGet(),
            reason = reason,
        )
        running = false
        state = State.RESTARTING
        handler.removeCallbacks(tickRunnable)

        val oldEncoder = activeEncoder
        val oldVirtualDisplay = virtualDisplay
        activeEncoder = null
        virtualDisplay = null
        projectionActive = false
        streamBackend = "android-view-draw"
        prepareCleanup(stopProjection = false)
        cleanupFuture = enqueueCleanup(oldEncoder, oldVirtualDisplay, projectionContext) {
            handler.post { onCleanupComplete(request) }
        }
        Log.i(TAG, "Restarting H.264 encoder for $reason (session=$sid)")
        return true
    }

    private fun onCleanupComplete(restartRequest: RestartRequest?) {
        if (state == State.STOPPING) {
            cleanupFuture = null
            projectionContext = null
            state = State.IDLE
            return
        }

        if (restartRequest == null || state != State.RESTARTING) return
        if (sessionGeneration.get() != restartRequest.sessionGeneration) return
        if (encoderGeneration.get() != restartRequest.encoderGeneration) return

        val sid = sessionId ?: return
        val activity = ActivityTracker.currentActivity()
        val root = activity?.window?.decorView
        if (activity == null || root == null || root.width <= 0 || root.height <= 0) {
            failRestart(sid, "root view unavailable")
            return
        }

        val (encW, encH) = applyMaxSize(root.width, root.height, maxSize)
        val encoder = createEncoder(restartRequest.encoderGeneration, encW, encH)
        if (encoder == null) {
            failRestart(sid, "encoder start failed")
            return
        }

        activeEncoder = encoder
        encoderWidth = encoder.width
        encoderHeight = encoder.height
        cleanupFuture = null
        running = true
        state = State.RUNNING

        val projection = if (projectionServiceRequested) {
            LiveViewForegroundService.activeProjection
        } else {
            null
        }
        if (projection != null) {
            createVirtualDisplay(projection, encoder, sid, restartRequest.reason)
        } else {
            projectionActive = false
            streamBackend = "android-view-draw"
            sendState(makeStateJson(sid, restartRequest.reason))
        }
        handler.post(tickRunnable)
    }

    private fun failRestart(sid: String, detail: String) {
        Log.e(TAG, "Failed to restart H.264 encoder: $detail")
        sendState(makeStateJson(sid, "encoder-failed"))
        sessionGeneration.incrementAndGet()
        running = false
        state = State.IDLE
        sessionId = null
        cleanupFuture = null
        LiveViewForegroundService.onProjectionReady = null
        LiveViewForegroundService.onProjectionStopped = null
        if (projectionServiceRequested || projectionActive) {
            requestProjectionStopAfterCleanup(projectionContext)
        }
        projectionServiceRequested = false
        projectionActive = false
        projectionContext = null
    }

    private fun createEncoder(generation: Int, width: Int, height: Int): EncoderGeneration? {
        val w = even(width)
        val h = even(height)
        if (w <= 0 || h <= 0) return null

        var createdCodec: MediaCodec? = null
        var createdSurface: Surface? = null
        return try {
            val format = MediaFormat.createVideoFormat(MediaFormat.MIMETYPE_VIDEO_AVC, w, h).apply {
                setInteger(MediaFormat.KEY_BIT_RATE, bitrate)
                setInteger(MediaFormat.KEY_FRAME_RATE, fps)
                setInteger(MediaFormat.KEY_I_FRAME_INTERVAL, max(1, keyframeInterval / fps))
                setInteger(MediaFormat.KEY_COLOR_FORMAT, MediaCodecInfo.CodecCapabilities.COLOR_FormatSurface)
            }
            val codec = MediaCodec.createEncoderByType(MediaFormat.MIMETYPE_VIDEO_AVC)
            createdCodec = codec
            codec.configure(format, null, null, MediaCodec.CONFIGURE_FLAG_ENCODE)
            val surface = codec.createInputSurface()
            createdSurface = surface
            codec.start()
            val executor = newEncoderExecutor()
            EncoderGeneration(generation, executor, codec, surface, w, h)
        } catch (error: Exception) {
            Log.e(TAG, "Failed to start H.264 encoder", error)
            val failedCodec = createdCodec
            val failedSurface = createdSurface
            releaseLiveViewResources(
                releaseVirtualDisplay = null,
                releaseSurface = failedSurface?.let { { it.release() } },
                stopCodec = failedCodec?.let { { it.stop() } },
                releaseCodec = failedCodec?.let { { it.release() } },
                onError = ::logCleanupError,
            )
            null
        }
    }

    private fun enqueueCleanup(
        encoder: EncoderGeneration?,
        oldVirtualDisplay: VirtualDisplay?,
        context: Context?,
        onComplete: () -> Unit,
    ): Future<*>? {
        val cleanup = Runnable {
            releaseLiveViewResources(
                releaseVirtualDisplay = oldVirtualDisplay?.let { { it.release() } },
                releaseSurface = encoder?.surface?.let { { it.release() } },
                stopCodec = encoder?.codec?.let { { it.stop() } },
                releaseCodec = encoder?.codec?.let { { it.release() } },
                onError = ::logCleanupError,
            )
            finishCleanup(context)
            onComplete()
        }

        if (encoder == null) {
            cleanup.run()
            return null
        }

        return try {
            val future = encoder.executor.submit(cleanup)
            encoder.executor.shutdown()
            future
        } catch (error: RejectedExecutionException) {
            Log.e(TAG, "Encoder cleanup queue rejected its fence; waiting for termination", error)
            encoder.executor.shutdown()
            val fallback = newCleanupExecutor()
            val future = fallback.submit {
                awaitTerminationUninterruptibly(encoder.executor)
                cleanup.run()
            }
            fallback.shutdown()
            future
        }
    }

    private fun prepareCleanup(stopProjection: Boolean) {
        synchronized(projectionStopLock) {
            cleanupFinished = false
            stopProjectionAfterCleanup = stopProjection
        }
    }

    private fun finishCleanup(context: Context?) {
        val shouldStopProjection = synchronized(projectionStopLock) {
            cleanupFinished = true
            if (stopProjectionAfterCleanup) {
                stopProjectionAfterCleanup = false
                true
            } else {
                false
            }
        }
        if (shouldStopProjection) {
            stopProjectionService(context)
        }
    }

    private fun requestProjectionStopAfterCleanup(context: Context?) {
        val shouldStopNow = synchronized(projectionStopLock) {
            stopProjectionAfterCleanup = true
            if (cleanupFinished) {
                stopProjectionAfterCleanup = false
                true
            } else {
                false
            }
        }
        if (shouldStopNow) {
            stopProjectionService(context)
        }
    }

    private fun stopProjectionService(context: Context?) {
        if (context == null) return
        try {
            LiveViewForegroundService.stop(context)
        } catch (error: Exception) {
            Log.w(TAG, "Failed to stop LiveView foreground service", error)
        }
    }

    private fun createVirtualDisplay(
        projection: MediaProjection,
        encoder: EncoderGeneration,
        sid: String,
        reason: String,
    ) {
        if (!isEncoderActive(encoder)) return
        val dpi = ActivityTracker.currentActivity()?.resources?.displayMetrics?.densityDpi ?: 320
        try {
            releaseVirtualDisplay(virtualDisplay)
            virtualDisplay = LiveViewForegroundService.createVirtualDisplay(
                projection,
                "facet-liveview",
                encoder.width,
                encoder.height,
                dpi,
                encoder.surface,
            )
            projectionActive = true
            capturePermission = "granted"
            streamBackend = "mediacodec"
            sendState(makeStateJson(sid, reason))
            Log.i(TAG, "VirtualDisplay created ${encoder.width}x${encoder.height}")
        } catch (error: Exception) {
            virtualDisplay = null
            projectionActive = false
            capturePermission = "denied"
            streamBackend = "android-view-draw"
            Log.w(TAG, "Failed to create VirtualDisplay", error)
            sendState(makeStateJson(sid, "projection-denied"))
        }
    }

    private fun releaseVirtualDisplay(display: VirtualDisplay?) {
        if (display == null) return
        try {
            display.release()
        } catch (error: Exception) {
            logCleanupError("virtualDisplay", error)
        }
    }

    private fun captureTick(encoder: EncoderGeneration) {
        if (!isEncoderActive(encoder)) return
        val activity = ActivityTracker.currentActivity() ?: return
        val root = activity.window?.decorView ?: return
        if (root.width <= 0 || root.height <= 0) return

        val (expectedW, expectedH) = applyMaxSize(root.width, root.height, maxSize)
        if (expectedW != encoder.width || expectedH != encoder.height) {
            restartEncoder(encoder, "orientation-changed")
            return
        }

        if (!encoder.encoding.compareAndSet(false, true)) return

        var capturedBitmap: Bitmap? = null
        val bitmap = try {
            Bitmap.createBitmap(root.width, root.height, Bitmap.Config.ARGB_8888).also {
                capturedBitmap = it
                val c = Canvas(it)
                root.draw(c)
                // captureTick 是 View.draw 帧路径(MediaProjection 激活时走 VirtualDisplay 直喂 encoder,
                // 不经过这里),本身即应用内渲染 → 键盘可见时补占位块。
                val imeBottomPx = KeyboardOverlay.imeBottomPx(root)
                if (imeBottomPx > 0) {
                    KeyboardOverlay.draw(c, (root.height - imeBottomPx).toFloat(), root.width.toFloat(), root.height.toFloat(), root.resources.displayMetrics.density)
                }
            }
        } catch (error: Exception) {
            capturedBitmap?.recycle()
            encoder.encoding.set(false)
            Log.w(TAG, "Failed to capture H.264 source bitmap", error)
            return
        }

        try {
            encoder.executor.execute { renderBitmap(encoder, bitmap) }
        } catch (error: RejectedExecutionException) {
            if (!bitmap.isRecycled) bitmap.recycle()
            encoder.encoding.set(false)
            Log.w(TAG, "H.264 render task rejected during shutdown", error)
        }
    }

    private fun renderBitmap(encoder: EncoderGeneration, bitmap: Bitmap) {
        var frame = bitmap
        try {
            if (!isEncoderActive(encoder)) return
            if (bitmap.width != encoder.width || bitmap.height != encoder.height) {
                frame = Bitmap.createScaledBitmap(bitmap, encoder.width, encoder.height, true)
                bitmap.recycle()
            }
            if (!isEncoderActive(encoder)) return

            var canvas: Canvas? = null
            try {
                canvas = encoder.surface.lockHardwareCanvas()
                canvas.drawBitmap(frame, 0f, 0f, null)
            } finally {
                if (canvas != null) {
                    encoder.surface.unlockCanvasAndPost(canvas)
                }
            }
        } catch (error: Exception) {
            Log.w(TAG, "H.264 encode tick failed", error)
        } finally {
            if (!frame.isRecycled) frame.recycle()
            if (!bitmap.isRecycled) bitmap.recycle()
            encoder.encoding.set(false)
        }
    }

    private fun drainEncoderAsync(encoder: EncoderGeneration) {
        if (!isEncoderActive(encoder)) return
        val frameSeq = seq.getAndIncrement()
        val captureWallTsUs = System.currentTimeMillis() * 1000L
        try {
            encoder.executor.execute {
                if (isEncoderActive(encoder)) {
                    drainEncoder(encoder, frameSeq, captureWallTsUs)
                }
            }
        } catch (error: RejectedExecutionException) {
            Log.w(TAG, "H.264 drain task rejected during shutdown", error)
        }
    }

    private fun drainEncoder(encoder: EncoderGeneration, frameSeq: Int, captureWallTsUs: Long) {
        val codec = encoder.codec
        val info = MediaCodec.BufferInfo()
        while (isEncoderActive(encoder)) {
            val index = try {
                codec.dequeueOutputBuffer(info, DRAIN_TIMEOUT_US)
            } catch (_: IllegalStateException) {
                break
            }
            if (index == MediaCodec.INFO_TRY_AGAIN_LATER) break
            if (index == MediaCodec.INFO_OUTPUT_FORMAT_CHANGED) {
                val format = codec.outputFormat
                encoder.sps = format.getByteBuffer("csd-0")?.toByteArray()
                encoder.pps = format.getByteBuffer("csd-1")?.toByteArray()
                continue
            }
            if (index < 0) continue

            try {
                if (info.flags and MediaCodec.BUFFER_FLAG_CODEC_CONFIG != 0) {
                    continue
                }
                val buf = codec.getOutputBuffer(index) ?: continue
                val keyframe = info.flags and MediaCodec.BUFFER_FLAG_KEY_FRAME != 0
                val ptsUs = info.presentationTimeUs.toULong().toLong()

                val nalData = ByteArray(info.size)
                buf.position(info.offset)
                buf.get(nalData, 0, info.size)

                if (!isEncoderActive(encoder)) continue
                val payload = buildBinaryFrame(
                    keyframe,
                    ptsUs,
                    frameSeq,
                    captureWallTsUs,
                    nalData,
                    encoder.sps,
                    encoder.pps,
                )
                if (!isEncoderActive(encoder)) continue
                framesSent.incrementAndGet()
                sendBinary(payload)
            } finally {
                codec.releaseOutputBuffer(index, false)
            }
        }
    }

    private fun enqueueCodecCommand(
        encoder: EncoderGeneration,
        description: String,
        command: () -> Unit,
    ) {
        try {
            encoder.executor.execute {
                if (!isEncoderActive(encoder)) return@execute
                try {
                    command()
                } catch (error: Exception) {
                    Log.w(TAG, "$description failed", error)
                }
            }
        } catch (error: RejectedExecutionException) {
            Log.w(TAG, "$description rejected during shutdown", error)
        }
    }

    private fun isEncoderActive(encoder: EncoderGeneration): Boolean =
        running &&
            state == State.RUNNING &&
            activeEncoder === encoder &&
            encoderGeneration.get() == encoder.generation

    private fun isSessionActive(taskSessionGeneration: Int): Boolean =
        sessionGeneration.get() == taskSessionGeneration &&
            sessionId != null &&
            (state == State.RUNNING || state == State.RESTARTING)

    private fun buildBinaryFrame(
        keyframe: Boolean,
        ptsUs: Long,
        seq: Int,
        captureWallTsUs: Long,
        nalData: ByteArray,
        sps: ByteArray?,
        pps: ByteArray?,
    ): ByteArray = BinaryFrameCodec.buildBinaryFrame(
        keyframe = keyframe,
        ptsUs = ptsUs,
        seq = seq,
        captureWallTsUs = captureWallTsUs,
        nalData = nalData,
        sps = if (keyframe) sps else null,
        pps = if (keyframe) pps else null,
    )

    private fun intervalMs(): Long = max(1L, (1000.0 / fps).roundToInt().toLong())

    private fun makeStateJson(sessionId: String, reason: String, error: String? = null): JSONObject =
        JSONObject()
            .put("sessionId", sessionId)
            .put("actualFps", fps)
            .put("width", encoderWidth)
            .put("height", encoderHeight)
            .put("streamBackend", streamBackend)
            .put("activeLiveViewMode", if (streamBackend == "mediacodec") "hybrid" else "app-sdk")
            .put("streamPlane", if (streamBackend == "mediacodec") "device" else "app")
            .put("inputBackend", "sdk")
            .put("hierarchyBackend", "sdk")
            .put("codec", "h264")
            .put("reason", reason)
            .put("capturePermission", capturePermission)
            .apply { if (error != null) put("captureError", error) }

    private fun logCleanupError(step: String, error: Exception) {
        Log.w(TAG, "Failed to release LiveView $step", error)
    }

    private companion object {
        const val TAG = "FacetSDK"
        const val MAX_FPS = 30
        const val DRAIN_TIMEOUT_US = 50_000L

        fun even(v: Int): Int = if (v % 2 == 0) v else v - 1

        fun applyMaxSize(w: Int, h: Int, maxSize: Int): Pair<Int, Int> {
            val longSide = max(w, h)
            if (maxSize > 0 && longSide > maxSize) {
                val ratio = maxSize.toDouble() / longSide
                return Pair(even(max(2, (w * ratio).roundToInt())), even(max(2, (h * ratio).roundToInt())))
            }
            return Pair(even(w), even(h))
        }

        fun ByteBuffer.toByteArray(): ByteArray {
            val arr = ByteArray(remaining())
            get(arr)
            return arr
        }

        fun newEncoderExecutor(): ExecutorService =
            Executors.newSingleThreadExecutor { runnable ->
                Thread(runnable, "facet-h264-encode").also { it.isDaemon = true }
            }

        fun newCleanupExecutor(): ExecutorService =
            Executors.newSingleThreadExecutor { runnable ->
                Thread(runnable, "facet-h264-cleanup").also { it.isDaemon = true }
            }

        fun awaitTerminationUninterruptibly(executor: ExecutorService) {
            var interrupted = false
            try {
                while (true) {
                    try {
                        if (executor.awaitTermination(Long.MAX_VALUE, TimeUnit.NANOSECONDS)) return
                    } catch (_: InterruptedException) {
                        interrupted = true
                    }
                }
            } finally {
                if (interrupted) Thread.currentThread().interrupt()
            }
        }
    }
}
