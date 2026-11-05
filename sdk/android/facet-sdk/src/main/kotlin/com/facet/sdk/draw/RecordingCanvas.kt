package com.facet.sdk.draw

import android.graphics.Bitmap
import android.graphics.BlendMode
import android.graphics.Canvas
import android.graphics.Matrix
import android.graphics.Paint
import android.graphics.Path
import android.graphics.PorterDuff
import android.graphics.PorterDuffXfermode
import android.graphics.Rect
import android.graphics.RectF
import android.os.Build
import java.lang.reflect.Field
import java.util.concurrent.ConcurrentHashMap
import kotlin.math.abs
import kotlin.math.ceil
import kotlin.math.floor
import kotlin.math.hypot

/**
 * 录制型 Canvas：重写 drawText / drawTextRun / drawBitmap / drawRect / drawRoundRect 各重载，把每次绘制的内容、
 * 经当前变换矩阵映射后的区域、以及 paint 属性收集到 [ops]。
 *
 * 用法：`RecordingCanvas(view.width, view.height)` 后 `view.draw(recordingCanvas)`，View 的
 * onDraw 中的命令式绘制会命中这些重写方法。软件 Canvas 保证绘制走 Java 层方法（而非硬件加速的
 * native 路径），从而可被拦截。
 *
 * 每个重写都是"先记录、后 super"，因此即便绘制区域被 clip 裁掉也能采集到。
 *
 * **不挂 bitmap**：像素从来不读，录制只需要一块"View 那么大"的逻辑画布。以前按 View 尺寸建
 * ARGB_8888 bitmap，超长 View（窄 freeform 窗口里整列铺开的 feed）要几百 MB，荣耀 ROM 的
 * libhwui 分配失败直接 LOG_ALWAYS_FATAL 把宿主 App abort 掉，catch 不住。没有 bitmap 的
 * Canvas clip 为空，Layout（按 getClipBounds 只画可见行）与 quickReject 会把内容全跳过，
 * 所以由本类按 [surfaceWidth]×[surfaceHeight] 自报尺寸、clip 与剔除结果。自报的 clip 不跟踪
 * View 自己的 clipRect，因此被 View 裁掉的内容也可能被录到。
 */
class RecordingCanvas(
    private val surfaceWidth: Int,
    private val surfaceHeight: Int,
) : Canvas() {

    val ops = ArrayList<DrawOp>()

    /**
     * 四角被擦成圆弧的半径（左上、右上、右下、左下，px；没擦的是 0）。有的 View 先画内容、再用 DST_OUT 的
     * 角上圆弧路径把四角擦掉（优酷 YKRatioImageView），画出来的一切——海报、角标——在那几个角都是圆的。
     */
    val erasedCornerRadii = FloatArray(4)

    private val ctm = Matrix()
    private val inverseCtm = Matrix()
    private val tmpRect = RectF()
    private val clipRectF = RectF()
    private val tmpTextBounds = Rect()

    /**
     * CharSequence 重载的 super 正在跑：`SpannableStringBuilder` 这类实现了 GraphicsOperations 的文本，框架会让它
     * 回调本画布的 char[] 重载来画，那一下已经在外层录过了，不再录。
     */
    private var inCharSequenceText = false

    // ---- 逻辑画布：尺寸 / clip / 剔除 ----

    override fun getWidth(): Int = surfaceWidth

    override fun getHeight(): Int = surfaceHeight

    /** 画布整面经当前变换矩阵逆映射回当前坐标系，即 View 在这里"可画"的范围。 */
    @Suppress("DEPRECATION")
    override fun getClipBounds(bounds: Rect): Boolean {
        getMatrix(ctm)
        if (!ctm.invert(inverseCtm)) {
            bounds.setEmpty()
            return false
        }
        clipRectF.set(0f, 0f, surfaceWidth.toFloat(), surfaceHeight.toFloat())
        inverseCtm.mapRect(clipRectF)
        bounds.set(
            floor(clipRectF.left).toInt(), floor(clipRectF.top).toInt(),
            ceil(clipRectF.right).toInt(), ceil(clipRectF.bottom).toInt()
        )
        return !clipRectF.isEmpty
    }

    @Deprecated("Deprecated in Java")
    override fun quickReject(rect: RectF, type: EdgeType): Boolean =
        rejects(rect.left, rect.top, rect.right, rect.bottom)

    @Deprecated("Deprecated in Java")
    override fun quickReject(path: Path, type: EdgeType): Boolean = rejects(path)

    @Deprecated("Deprecated in Java")
    override fun quickReject(left: Float, top: Float, right: Float, bottom: Float, type: EdgeType): Boolean =
        rejects(left, top, right, bottom)

    override fun quickReject(rect: RectF): Boolean = rejects(rect.left, rect.top, rect.right, rect.bottom)

    override fun quickReject(path: Path): Boolean = rejects(path)

    override fun quickReject(left: Float, top: Float, right: Float, bottom: Float): Boolean =
        rejects(left, top, right, bottom)

    private fun rejects(path: Path): Boolean {
        @Suppress("DEPRECATION")
        path.computeBounds(clipRectF, true)
        return rejects(clipRectF.left, clipRectF.top, clipRectF.right, clipRectF.bottom)
    }

    /** 映射到画布坐标后与 `[0, surfaceWidth) × [0, surfaceHeight)` 不相交才剔除。 */
    @Suppress("DEPRECATION")
    private fun rejects(left: Float, top: Float, right: Float, bottom: Float): Boolean {
        getMatrix(ctm)
        clipRectF.set(left, top, right, bottom)
        ctm.mapRect(clipRectF)
        return clipRectF.right <= 0f || clipRectF.bottom <= 0f ||
            clipRectF.left >= surfaceWidth || clipRectF.top >= surfaceHeight
    }

    // ---- drawText ----

    override fun drawText(text: String, x: Float, y: Float, paint: Paint) {
        recordText(text, x, y, paint)
        super.drawText(text, x, y, paint)
    }

    override fun drawText(text: String, start: Int, end: Int, x: Float, y: Float, paint: Paint) {
        recordText(safeSub(text, start, end), x, y, paint)
        super.drawText(text, start, end, x, y, paint)
    }

    override fun drawText(text: CharSequence, start: Int, end: Int, x: Float, y: Float, paint: Paint) {
        recordText(safeSub(text.toString(), start, end), x, y, paint)
        charSequenceSuper { super.drawText(text, start, end, x, y, paint) }
    }

    override fun drawText(text: CharArray, index: Int, count: Int, x: Float, y: Float, paint: Paint) {
        val s = try { String(text, index, count) } catch (_: Throwable) { "" }
        recordText(s, x, y, paint)
        super.drawText(text, index, count, x, y, paint)
    }

    // ---- drawPath：只看擦除（圆角遮罩）----

    override fun drawPath(path: Path, paint: Paint) {
        recordErasedCorner(path, paint)
        super.drawPath(path, paint)
    }

    /** 只认擦除、贴着画布一角、往里横竖伸得一样远的路径：那是那个角上的圆弧遮罩，伸进来的距离就是半径。 */
    private fun recordErasedCorner(path: Path, paint: Paint) {
        if (!erases(paint)) return
        path.computeBounds(tmpRect, true)
        getMatrix(ctm)
        ctm.mapRect(tmpRect)
        val w = surfaceWidth.toFloat()
        val h = surfaceHeight.toFloat()
        val left = tmpRect.left <= 1f
        val top = tmpRect.top <= 1f
        val right = tmpRect.right >= w - 1f
        val bottom = tmpRect.bottom >= h - 1f
        val (corner, x, y) = when {
            left && top && !right && !bottom -> Triple(0, tmpRect.right, tmpRect.bottom)
            right && top && !left && !bottom -> Triple(1, w - tmpRect.left, tmpRect.bottom)
            right && bottom && !left && !top -> Triple(2, w - tmpRect.left, h - tmpRect.top)
            left && bottom && !right && !top -> Triple(3, tmpRect.right, h - tmpRect.top)
            else -> return
        }
        if (x <= 0f || abs(x - y) > 1f || x > minOf(w, h) / 2f) return
        erasedCornerRadii[corner] = maxOf(erasedCornerRadii[corner], x)
    }

    private fun erases(paint: Paint): Boolean {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            return paint.blendMode == BlendMode.DST_OUT || paint.blendMode == BlendMode.CLEAR
        }
        val mode = (paint.xfermode as? PorterDuffXfermode)?.let { legacyPorterDuffMode(it) } ?: return false
        return mode == PorterDuff.Mode.DST_OUT || mode == PorterDuff.Mode.CLEAR
    }

    /**
     * API 29 以前 PorterDuffXfermode 没有公开的取模式方法：各版本字段名不同，按名字试，取不到就当不是擦除。
     * 每次 drawPath 都会问，找字段的反射按类只做一次。
     */
    private fun legacyPorterDuffMode(xfermode: PorterDuffXfermode): PorterDuff.Mode? {
        val field = legacyModeFields.getOrPut(xfermode.javaClass) { findLegacyModeField(xfermode.javaClass) ?: NO_MODE_FIELD }
        if (field !is Field) return null
        return when (val value = try { field.get(xfermode) } catch (_: Throwable) { null }) {
            is PorterDuff.Mode -> value
            is Int -> PorterDuff.Mode.values().getOrNull(value)
            else -> null
        }
    }

    // ---- drawTextRun（API 23+）----
    // Layout 画带样式（Spanned）的行、或含 tab / 双向文字的行时走 TextLine，最后落到 drawTextRun 而不是 drawText；
    // 不接这两个重载，Weex WXTextView 这类直接画 StaticLayout 的 View 一个字都录不到。

    override fun drawTextRun(
        text: CharArray, index: Int, count: Int, contextIndex: Int, contextCount: Int,
        x: Float, y: Float, isRtl: Boolean, paint: Paint,
    ) {
        val s = try { String(text, index, count) } catch (_: Throwable) { "" }
        recordText(s, x, y, paint)
        super.drawTextRun(text, index, count, contextIndex, contextCount, x, y, isRtl, paint)
    }

    override fun drawTextRun(
        text: CharSequence, start: Int, end: Int, contextStart: Int, contextEnd: Int,
        x: Float, y: Float, isRtl: Boolean, paint: Paint,
    ) {
        recordText(safeSub(text.toString(), start, end), x, y, paint)
        charSequenceSuper { super.drawTextRun(text, start, end, contextStart, contextEnd, x, y, isRtl, paint) }
    }

    private inline fun charSequenceSuper(draw: () -> Unit) {
        val outer = inCharSequenceText
        inCharSequenceText = true
        try {
            draw()
        } finally {
            inCharSequenceText = outer
        }
    }

    private fun recordText(text: String, x: Float, y: Float, paint: Paint) {
        if (inCharSequenceText || text.isEmpty()) return
        paint.getTextBounds(text, 0, text.length, tmpTextBounds)
        val width = tmpTextBounds.width().toFloat()
        // drawText 的 x 是笔位置，受 textAlign 影响
        val penX = when (paint.textAlign) {
            Paint.Align.CENTER -> x - width / 2f
            Paint.Align.RIGHT -> x - width
            else -> x
        }
        val bounds = mapToBounds(
            penX + tmpTextBounds.left, y + tmpTextBounds.top,
            penX + tmpTextBounds.right, y + tmpTextBounds.bottom
        )
        ops.add(DrawOp.Text(bounds, text, paint.textSize, paint.color))
    }

    // ---- drawBitmap ----

    override fun drawBitmap(bitmap: Bitmap, left: Float, top: Float, paint: Paint?) {
        recordBitmap(bitmap, mapToBounds(left, top, left + bitmap.width, top + bitmap.height))
        super.drawBitmap(bitmap, left, top, paint)
    }

    override fun drawBitmap(bitmap: Bitmap, src: Rect?, dst: Rect, paint: Paint?) {
        recordBitmap(bitmap, mapToBounds(dst.left.toFloat(), dst.top.toFloat(), dst.right.toFloat(), dst.bottom.toFloat()))
        super.drawBitmap(bitmap, src, dst, paint)
    }

    override fun drawBitmap(bitmap: Bitmap, src: Rect?, dst: RectF, paint: Paint?) {
        recordBitmap(bitmap, mapToBounds(dst.left, dst.top, dst.right, dst.bottom))
        super.drawBitmap(bitmap, src, dst, paint)
    }

    override fun drawBitmap(bitmap: Bitmap, matrix: Matrix, paint: Paint?) {
        val mapped = RectF(0f, 0f, bitmap.width.toFloat(), bitmap.height.toFloat())
        matrix.mapRect(mapped)
        recordBitmap(bitmap, mapToBounds(mapped.left, mapped.top, mapped.right, mapped.bottom))
        super.drawBitmap(bitmap, matrix, paint)
    }

    // ---- drawRect ----

    override fun drawRect(left: Float, top: Float, right: Float, bottom: Float, paint: Paint) {
        ops.add(DrawOp.Rect(mapToBounds(left, top, right, bottom), paint.color, styleOf(paint), paint.strokeWidth))
        super.drawRect(left, top, right, bottom, paint)
    }

    override fun drawRect(rect: RectF, paint: Paint) {
        ops.add(DrawOp.Rect(mapToBounds(rect.left, rect.top, rect.right, rect.bottom), paint.color, styleOf(paint), paint.strokeWidth))
        super.drawRect(rect, paint)
    }

    override fun drawRect(r: Rect, paint: Paint) {
        ops.add(DrawOp.Rect(
            mapToBounds(r.left.toFloat(), r.top.toFloat(), r.right.toFloat(), r.bottom.toFloat()),
            paint.color, styleOf(paint), paint.strokeWidth
        ))
        super.drawRect(r, paint)
    }

    // ---- drawRoundRect ----

    override fun drawRoundRect(
        left: Float,
        top: Float,
        right: Float,
        bottom: Float,
        rx: Float,
        ry: Float,
        paint: Paint,
    ) {
        val radii = mapRadii(rx, ry)
        ops.add(DrawOp.RoundRect(
            mapToBounds(left, top, right, bottom),
            radii.first, radii.second, paint.color, styleOf(paint), paint.strokeWidth,
        ))
        super.drawRoundRect(left, top, right, bottom, rx, ry, paint)
    }

    override fun drawRoundRect(rect: RectF, rx: Float, ry: Float, paint: Paint) {
        val radii = mapRadii(rx, ry)
        ops.add(DrawOp.RoundRect(
            mapToBounds(rect.left, rect.top, rect.right, rect.bottom),
            radii.first, radii.second, paint.color, styleOf(paint), paint.strokeWidth,
        ))
        super.drawRoundRect(rect, rx, ry, paint)
    }

    // ---- helpers ----

    /** 把当前坐标系下的矩形，经 Canvas 变换矩阵映射为 View 局部坐标（px），向外取整。 */
    @Suppress("DEPRECATION")
    private fun mapToBounds(l: Float, t: Float, r: Float, b: Float): IntArray {
        getMatrix(ctm)
        tmpRect.set(l, t, r, b)
        ctm.mapRect(tmpRect)
        return intArrayOf(
            floor(tmpRect.left).toInt(), floor(tmpRect.top).toInt(),
            ceil(tmpRect.right).toInt(), ceil(tmpRect.bottom).toInt()
        )
    }

    @Suppress("DEPRECATION")
    private fun mapRadii(rx: Float, ry: Float): Pair<Float, Float> {
        getMatrix(ctm)
        val vectors = floatArrayOf(rx, 0f, 0f, ry)
        ctm.mapVectors(vectors)
        return hypot(vectors[0], vectors[1]) to hypot(vectors[2], vectors[3])
    }

    /** 录一次画 bitmap：映射后的区域、bitmap 原始尺寸与代表色。 */
    private fun recordBitmap(bitmap: Bitmap, bounds: IntArray) {
        ops.add(DrawOp.Bitmap(bounds, bitmap.width, bitmap.height, sampleColor(bitmap)))
    }

    /** 采样 bitmap 中心像素作为代表色；硬件 bitmap / 异常时返回 0（未知）。 */
    private fun sampleColor(bitmap: Bitmap): Int {
        return try {
            if (bitmap.width <= 0 || bitmap.height <= 0) return 0
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O && bitmap.config == Bitmap.Config.HARDWARE) return 0
            bitmap.getPixel(bitmap.width / 2, bitmap.height / 2)
        } catch (_: Throwable) {
            0
        }
    }

    private fun styleOf(paint: Paint): String = when (paint.style) {
        Paint.Style.FILL -> "fill"
        Paint.Style.STROKE -> "stroke"
        else -> "fill_and_stroke"
    }

    private fun safeSub(text: String, start: Int, end: Int): String {
        val s = start.coerceIn(0, text.length)
        val e = end.coerceIn(s, text.length)
        return text.substring(s, e)
    }

    private companion object {
        /** Xfermode 类 → 存模式的字段；没有的记 [NO_MODE_FIELD]。 */
        val legacyModeFields = ConcurrentHashMap<Class<*>, Any>()
        val NO_MODE_FIELD = Any()

        fun findLegacyModeField(start: Class<*>): Field? {
            var clazz: Class<*>? = start
            while (clazz != null && clazz != Any::class.java) {
                for (name in arrayOf("mode", "porterDuffMode")) {
                    val field = try { clazz.getDeclaredField(name) } catch (_: Throwable) { continue }
                    if (field.type != PorterDuff.Mode::class.java && field.type != Int::class.javaPrimitiveType) continue
                    if (runCatching { field.isAccessible = true }.isSuccess) return field
                }
                clazz = clazz.superclass
            }
            return null
        }
    }
}
