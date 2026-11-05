package com.facet.sdk.paint

import android.graphics.Canvas
import android.graphics.Paint
import android.graphics.Path
import android.graphics.Rect
import android.graphics.RectF

/** Records standard Drawable fill commands without a bitmap or a View draw. */
internal class FillRecordingCanvas : Canvas() {
    data class Region(val rect: RectF, val radii: List<Float>)
    val regions = ArrayList<Region>()
    var uncertainty: String? = null
        private set

    private fun record(rect: RectF, radii: List<Float>, paint: Paint) {
        if (paint.colorFilter != null) uncertainty = "drawable-paint-color-filter"
        if (paint.xfermode != null) uncertainty = "drawable-paint-blend"
        if (paint.style == Paint.Style.STROKE) return
        if (paint.style != Paint.Style.FILL) uncertainty = "drawable-fill-and-stroke"
        if (regions.size >= 32) { uncertainty = "fill-region-limit"; return }
        regions.add(Region(RectF(rect), radii))
    }
    override fun drawRect(rect: Rect, paint: Paint) = record(RectF(rect), List(8) { 0f }, paint)
    override fun drawRect(rect: RectF, paint: Paint) = record(rect, List(8) { 0f }, paint)
    override fun drawRect(left: Float, top: Float, right: Float, bottom: Float, paint: Paint) = record(RectF(left, top, right, bottom), List(8) { 0f }, paint)
    override fun drawRoundRect(rect: RectF, rx: Float, ry: Float, paint: Paint) = record(rect, List(8) { if (it % 2 == 0) rx else ry }, paint)
    override fun drawRoundRect(left: Float, top: Float, right: Float, bottom: Float, rx: Float, ry: Float, paint: Paint) = record(RectF(left, top, right, bottom), List(8) { if (it % 2 == 0) rx else ry }, paint)
    override fun drawPath(path: Path, paint: Paint) {
        if (paint.style == Paint.Style.STROKE) return
        val rect = RectF()
        if (path.isRect(rect)) record(rect, List(8) { 0f }, paint)
        else uncertainty = "drawable-path-geometry"
    }
    override fun saveLayer(bounds: RectF?, paint: Paint?): Int {
        uncertainty = "drawable-layer-compositing"
        return super.saveLayer(bounds, paint)
    }
    override fun saveLayer(left: Float, top: Float, right: Float, bottom: Float, paint: Paint?): Int {
        uncertainty = "drawable-layer-compositing"
        return super.saveLayer(left, top, right, bottom, paint)
    }
}
