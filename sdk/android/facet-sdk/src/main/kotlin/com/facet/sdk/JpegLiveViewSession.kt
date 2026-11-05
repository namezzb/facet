package com.facet.sdk

import android.graphics.Bitmap
import android.graphics.Canvas
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.util.Log
import android.view.View
import android.view.ViewTreeObserver
import org.json.JSONObject
import java.io.ByteArrayOutputStream
import java.util.concurrent.ExecutorService
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicReference
import android.util.Base64 as AndroidBase64
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicInteger
import kotlin.math.max
import kotlin.math.roundToInt

internal class JpegLiveViewSession(
    fps: Int,
    quality: Int,
    maxSize: Int,
    private val sendFrame: (JSONObject) -> Unit,
    private val sendState: (JSONObject) -> Unit,
) {
    @Volatile
    private var fps: Int = fps.coerceIn(1, MAX_FPS)

    @Volatile
    private var quality: Int = quality.coerceIn(1, 100)

    @Volatile
    private var maxSize: Int = max(0, maxSize)

    private var sessionId: String? = null
    private var seq = 0

    private val framesSent = AtomicInteger(0)

    private val handler = Handler(Looper.getMainLooper())
    private var compressExecutor: ExecutorService? = null
    private val pendingBitmap = AtomicReference<Bitmap?>(null)
    private val contentDirty = AtomicBoolean(true)
    private var observedRoot: View? = null
    private var lastCaptureUptimeMs = 0L
    private var running = false

    private val onDrawListener = ViewTreeObserver.OnDrawListener {
        contentDirty.set(true)
    }

    private val tickRunnable = object : Runnable {
        override fun run() {
            if (!running) return
            captureTick()
            handler.postDelayed(this, intervalMs())
        }
    }

    fun start(sessionId: String): Boolean {
        runOnMain {
            stopInternal()
            this.sessionId = sessionId
            this.seq = 0
            this.framesSent.set(0)
            this.contentDirty.set(true)
            this.lastCaptureUptimeMs = 0L
            this.running = true
            this.compressExecutor = Executors.newSingleThreadExecutor { r ->
                Thread(r, "facet-jpeg-compress").also { it.isDaemon = true }
            }
            handler.post(tickRunnable)
            sendState(makeStateJson(sessionId, "started"))
        }
        return true
    }

    fun stop(): Int {
        return runOnMain {
            val sent = framesSent.get()
            stopInternal()
            sent
        }
    }

    fun update(fps: Int?, maxSize: Int?, quality: Int?): Boolean {
        return runOnMain {
            val sid = sessionId ?: return@runOnMain false
            var changed = false
            fps?.let {
                this.fps = it.coerceIn(1, MAX_FPS)
                handler.removeCallbacks(tickRunnable)
                handler.post(tickRunnable)
                contentDirty.set(true)
                changed = true
            }
            maxSize?.let {
                this.maxSize = max(0, it)
                contentDirty.set(true)
                changed = true
            }
            quality?.let {
                this.quality = it.coerceIn(1, 100)
                contentDirty.set(true)
                changed = true
            }
            if (changed) {
                sendState(makeStateJson(sid, "manual"))
            }
            true
        }
    }

    private fun stopInternal() {
        running = false
        handler.removeCallbacks(tickRunnable)
        pendingBitmap.getAndSet(null)?.recycle()
        compressExecutor?.shutdownNow()
        compressExecutor = null
        detachDrawObserver()
        sessionId = null
    }

    private fun captureTick() {
        val sid = sessionId ?: return
        val activity = ActivityTracker.currentActivity() ?: return
        val root = activity.window?.decorView ?: return
        val width = root.width
        val height = root.height
        if (width <= 0 || height <= 0) return

        observeDraws(root)
        val nowUptimeMs = SystemClock.uptimeMillis()
        val dirty = contentDirty.getAndSet(false)
        if (!jpegFrameCaptureDue(dirty, nowUptimeMs, lastCaptureUptimeMs, IDLE_HEARTBEAT_MS)) return
        lastCaptureUptimeMs = nowUptimeMs

        val bitmap = Bitmap.createBitmap(width, height, Bitmap.Config.ARGB_8888)
        val canvas = Canvas(bitmap)
        root.draw(canvas)
        // JPEG LiveView 恒为应用内渲染,捕不到跨进程 IME → 键盘可见时补占位块。
        val imeBottomPx = KeyboardOverlay.imeBottomPx(root)
        if (imeBottomPx > 0) {
            KeyboardOverlay.draw(canvas, (height - imeBottomPx).toFloat(), width.toFloat(), height.toFloat(), root.resources.displayMetrics.density)
        }

        val executor = compressExecutor ?: run {
            bitmap.recycle()
            return
        }
        val frameSeq = seq++
        val ts = System.currentTimeMillis()

        val old = pendingBitmap.getAndSet(bitmap)
        old?.recycle()

        executor.execute {
            val bmp = pendingBitmap.getAndSet(null) ?: return@execute
            try {
                val (scaledW, scaledH) = applyMaxSize(bmp.width, bmp.height, maxSize)
                val scaled = if (scaledW != bmp.width || scaledH != bmp.height) {
                    Bitmap.createScaledBitmap(bmp, scaledW, scaledH, true).also { bmp.recycle() }
                } else {
                    bmp
                }
                try {
                    val baos = ByteArrayOutputStream()
                    scaled.compress(Bitmap.CompressFormat.JPEG, quality, baos)
                    val base64 = AndroidBase64.encodeToString(baos.toByteArray(), AndroidBase64.NO_WRAP)

                    val frame = JSONObject()
                        .put("sessionId", sid)
                        .put("ts", ts.toDouble())
                        .put("seq", frameSeq)
                        .put("fmt", "jpeg")
                        .put("w", scaled.width)
                        .put("h", scaled.height)
                        .put("data", base64)

                    framesSent.incrementAndGet()
                    sendFrame(frame)
                } finally {
                    scaled.recycle()
                }
            } catch (e: Exception) {
                Log.w("FacetSDK", "JPEG compress failed", e)
                if (!bmp.isRecycled) bmp.recycle()
            }
        }
    }

    private fun observeDraws(root: View) {
        if (observedRoot === root) return
        detachDrawObserver()
        observedRoot = root
        root.viewTreeObserver.takeIf { it.isAlive }?.addOnDrawListener(onDrawListener)
        contentDirty.set(true)
    }

    private fun detachDrawObserver() {
        val root = observedRoot ?: return
        val observer = root.viewTreeObserver
        if (observer.isAlive) observer.removeOnDrawListener(onDrawListener)
        observedRoot = null
    }

    private fun intervalMs(): Long = max(1L, (1000.0 / fps).roundToInt().toLong())

    private fun makeStateJson(sessionId: String, reason: String): JSONObject =
        JSONObject()
            .put("sessionId", sessionId)
            .put("actualFps", fps)
            .put("streamBackend", "android-view-draw")
            .put("codec", "jpeg")
            .put("reason", reason)

    private companion object {
        const val MAX_FPS = 10
        const val IDLE_HEARTBEAT_MS = 1_000L

        fun applyMaxSize(w: Int, h: Int, maxSize: Int): Pair<Int, Int> {
            val longSide = max(w, h)
            if (maxSize > 0 && longSide > maxSize) {
                val ratio = maxSize.toDouble() / longSide
                return Pair(max(1, (w * ratio).roundToInt()), max(1, (h * ratio).roundToInt()))
            }
            return Pair(w, h)
        }
    }
}

internal fun jpegFrameCaptureDue(
    contentDirty: Boolean,
    nowUptimeMs: Long,
    lastCaptureUptimeMs: Long,
    idleHeartbeatMs: Long,
): Boolean = contentDirty ||
    lastCaptureUptimeMs <= 0L ||
    nowUptimeMs < lastCaptureUptimeMs ||
    nowUptimeMs - lastCaptureUptimeMs >= idleHeartbeatMs
