package com.facet.sdk

import android.content.Context
import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Outline
import android.graphics.Paint
import android.graphics.Path
import android.graphics.PorterDuff
import android.graphics.PorterDuffXfermode
import android.graphics.Rect
import android.graphics.RectF
import android.view.View
import android.view.ViewOutlineProvider
import androidx.test.platform.app.InstrumentationRegistry
import com.facet.sdk.draw.CustomDrawRegistry
import com.facet.sdk.transport.DisplayItem
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

/** 自绘录到的位图带上宿主直接给出的圆角：clipToOutline 的圆角、画完再擦掉四角的圆弧；只看属性与绘制指令，不量像素。 */
class CustomDrawCornerCaptureTest {
    @Test
    fun fullViewBitmapInheritsOutlineClipButBadgeDoesNot() {
        val instrumentation = InstrumentationRegistry.getInstrumentation()
        instrumentation.runOnMainSync {
            val context = instrumentation.targetContext
            val density = context.resources.displayMetrics.density
            CustomDrawRegistry.register(PosterView::class.java.simpleName)
            try {
                val view = PosterView(context).apply {
                    measure(View.MeasureSpec.makeMeasureSpec(220, View.MeasureSpec.EXACTLY), View.MeasureSpec.makeMeasureSpec(310, View.MeasureSpec.EXACTLY))
                    layout(0, 0, 220, 310)
                }
                val server = WebSocketServer(context, FacetConfiguration())
                val capture = WebSocketServer::class.java.declaredMethods.single { it.name == "displayItem" }
                    .apply { isAccessible = true }
                val item = capture.invoke(server, view, null, null, null, null, false, null) as DisplayItem
                val bitmaps = item.subitems.filter { it.cls == "_DrawBitmap" }
                assertEquals(2, bitmaps.size)
                // 海报：位图本身是直角，被 View 的圆角 outline 裁成 11px 圆角
                assertEquals(11f / density, bitmaps[0].cornerRadius!!, 0.02f)
                // 角标：只占右上一角，不继承裁剪；它的圆角只在位图像素里，没有可直接读的属性，不报
                assertNull(bitmaps[1].cornerRadius)
            } finally {
                CustomDrawRegistry.unregister(PosterView::class.java.simpleName)
            }
        }
    }

    @Test
    fun fullViewBitmapInheritsCornersErasedAfterDrawing() {
        val instrumentation = InstrumentationRegistry.getInstrumentation()
        instrumentation.runOnMainSync {
            val context = instrumentation.targetContext
            val density = context.resources.displayMetrics.density
            CustomDrawRegistry.register(MaskedPosterView::class.java.simpleName)
            try {
                val view = MaskedPosterView(context).apply {
                    measure(View.MeasureSpec.makeMeasureSpec(220, View.MeasureSpec.EXACTLY), View.MeasureSpec.makeMeasureSpec(310, View.MeasureSpec.EXACTLY))
                    layout(0, 0, 220, 310)
                }
                val server = WebSocketServer(context, FacetConfiguration())
                val capture = WebSocketServer::class.java.declaredMethods.single { it.name == "displayItem" }
                    .apply { isAccessible = true }
                val item = capture.invoke(server, view, null, null, null, null, false, null) as DisplayItem
                val poster = item.subitems.single { it.cls == "_DrawBitmap" }
                assertEquals(11f / density, poster.cornerRadius!!, 0.02f)
            } finally {
                CustomDrawRegistry.unregister(MaskedPosterView::class.java.simpleName)
            }
        }
    }

    /** 优酷 YKRatioImageView 的做法：saveLayer 里先画内容，再用 DST_OUT 的角上圆弧路径把四角擦掉。 */
    private class MaskedPosterView(context: Context) : View(context) {
        private val poster = Bitmap.createBitmap(44, 62, Bitmap.Config.ARGB_8888).apply { eraseColor(Color.rgb(165, 78, 14)) }
        private val eraser = Paint(Paint.ANTI_ALIAS_FLAG).apply { xfermode = PorterDuffXfermode(PorterDuff.Mode.DST_OUT) }

        override fun draw(canvas: Canvas) {
            val layer = canvas.saveLayer(RectF(0f, 0f, width.toFloat(), height.toFloat()), null)
            super.draw(canvas)
            val r = 11f
            val g = 10f
            val w = width.toFloat()
            val h = height.toFloat()
            // 与 YKRatioImageView.drawLeftUp / drawRightUp / drawRightDown / drawLeftDown 同一画法：角外伸出 g 的方块减去圆弧
            canvas.drawPath(Path().apply {
                moveTo(0f, r); lineTo(-g, r); lineTo(-g, -g); lineTo(r, -g); lineTo(r, 0f)
                arcTo(RectF(0f, 0f, 2 * r, 2 * r), -90f, -90f); close()
            }, eraser)
            canvas.drawPath(Path().apply {
                moveTo(w - r, 0f); lineTo(w - r, -g); lineTo(w + g, -g); lineTo(w + g, r); lineTo(w, r)
                arcTo(RectF(w - 2 * r, 0f, w, 2 * r), 0f, -90f); close()
            }, eraser)
            canvas.drawPath(Path().apply {
                moveTo(w - r, h); lineTo(w - r, h + g); lineTo(w + g, h + g); lineTo(w + g, h - r); lineTo(w, h - r)
                arcTo(RectF(w - 2 * r, h - 2 * r, w, h), 0f, 90f); close()
            }, eraser)
            canvas.drawPath(Path().apply {
                moveTo(0f, h - r); lineTo(-g, h - r); lineTo(-g, h + g); lineTo(r, h + g); lineTo(r, h)
                arcTo(RectF(0f, h - 2 * r, 2 * r, h), 90f, 90f); close()
            }, eraser)
            canvas.restoreToCount(layer)
        }

        override fun onDraw(canvas: Canvas) {
            canvas.drawBitmap(poster, null, Rect(0, 0, width, height), null)
        }
    }

    private class PosterView(context: Context) : View(context) {
        private val poster = Bitmap.createBitmap(44, 62, Bitmap.Config.ARGB_8888).apply { eraseColor(Color.rgb(165, 78, 14)) }
        private val badge = Bitmap.createBitmap(76, 44, Bitmap.Config.ARGB_8888).also {
            Canvas(it).drawRoundRect(RectF(0f, 0f, 76f, 44f), 6f, 6f, Paint(Paint.ANTI_ALIAS_FLAG).apply { color = 0x9918191B.toInt() })
        }

        init {
            clipToOutline = true
            outlineProvider = object : ViewOutlineProvider() {
                override fun getOutline(view: View, outline: Outline) {
                    outline.setRoundRect(0, 0, view.width, view.height, 11f)
                }
            }
        }

        override fun onDraw(canvas: Canvas) {
            canvas.drawBitmap(poster, null, Rect(0, 0, width, height), null)
            canvas.drawBitmap(badge, null, Rect(width - 76, 0, width, 44), null)
        }
    }
}
