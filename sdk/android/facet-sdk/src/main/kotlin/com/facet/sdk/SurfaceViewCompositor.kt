package com.facet.sdk

import android.graphics.Bitmap
import android.graphics.Canvas
import android.os.Build
import android.os.Handler
import android.util.Log
import android.view.PixelCopy
import android.view.SurfaceView
import android.view.TextureView
import android.view.View
import android.view.ViewGroup
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit

/**
 * Captures SurfaceView and TextureView content that [View.draw] misses.
 *
 * Android's [View.draw] only renders the view hierarchy's software-drawn
 * content. SurfaceView and TextureView render on separate hardware surfaces
 * composited by the window manager, so they appear as black rectangles in
 * a bitmap produced by [View.draw]. This utility walks the hierarchy,
 * captures each surface, and composites the pixels onto the destination bitmap.
 */
internal object SurfaceViewCompositor {

    private const val PIXEL_COPY_TIMEOUT_MS = 500L

    /**
     * Composite surface views from [root] onto [dest].
     *
     * Use this overload when the bitmap origin matches the root view's
     * screen position (single-root capture such as live view frames).
     */
    fun compositeSurfaceViews(root: View, dest: Bitmap) {
        val rootLocation = IntArray(2)
        root.getLocationOnScreen(rootLocation)
        compositeSurfaceViews(root, dest, rootLocation)
    }

    /**
     * Composite surface views from [root] onto [dest].
     *
     * [baseLocation] is the screen-coordinate origin of the destination bitmap,
     * used when the bitmap covers a region offset from the root (multi-window
     * screenshot with several roots composited into one bitmap).
     */
    fun compositeSurfaceViews(root: View, dest: Bitmap, baseLocation: IntArray) {
        collectSurfaceViews(root).forEach { view ->
            try {
                val loc = IntArray(2)
                view.getLocationOnScreen(loc)
                val dstX = loc[0] - baseLocation[0]
                val dstY = loc[1] - baseLocation[1]

                when (view) {
                    is TextureView -> captureTextureView(view, dest, dstX, dstY)
                    is SurfaceView -> captureSurfaceView(view, dest, dstX, dstY)
                }
            } catch (e: Exception) {
                Log.w("FacetSDK", "Failed to capture surface view: ${view.javaClass.name}", e)
            }
        }
    }

    private fun captureTextureView(view: TextureView, dest: Bitmap, dstX: Int, dstY: Int) {
        val texBitmap = view.bitmap ?: return
        try {
            val canvas = Canvas(dest)
            canvas.drawBitmap(texBitmap, dstX.toFloat(), dstY.toFloat(), null)
        } finally {
            texBitmap.recycle()
        }
    }

    private fun captureSurfaceView(view: SurfaceView, dest: Bitmap, dstX: Int, dstY: Int) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.N) return
        val surfaceBitmap = Bitmap.createBitmap(
            view.width, view.height, Bitmap.Config.ARGB_8888,
        )
        val latch = CountDownLatch(1)
        val succeeded = java.util.concurrent.atomic.AtomicBoolean(false)
        val handlerThread = android.os.HandlerThread("FacetPixelCopy")
        handlerThread.start()
        PixelCopy.request(
            view, surfaceBitmap,
            { result ->
                succeeded.set(result == PixelCopy.SUCCESS)
                latch.countDown()
            },
            Handler(handlerThread.looper),
        )
        val completed = latch.await(PIXEL_COPY_TIMEOUT_MS, TimeUnit.MILLISECONDS)
        handlerThread.quitSafely()
        if (completed && succeeded.get()) {
            val canvas = Canvas(dest)
            canvas.drawBitmap(surfaceBitmap, dstX.toFloat(), dstY.toFloat(), null)
        }
        surfaceBitmap.recycle()
    }

    private fun collectSurfaceViews(view: View): List<View> {
        val result = mutableListOf<View>()
        if ((view is SurfaceView || view is TextureView) &&
            view.visibility == View.VISIBLE &&
            view.width > 0 &&
            view.height > 0
        ) {
            result.add(view)
        }
        if (view is ViewGroup) {
            for (i in 0 until view.childCount) {
                result.addAll(collectSurfaceViews(view.getChildAt(i)))
            }
        }
        return result
    }
}
