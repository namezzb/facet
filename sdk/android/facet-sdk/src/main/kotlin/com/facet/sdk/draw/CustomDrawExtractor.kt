package com.facet.sdk.draw

import android.view.View
import android.view.ViewGroup

/**
 * 自定义绘制内容提取器（录制 Canvas 路线）。
 *
 * 以 View 尺寸建逻辑 [RecordingCanvas]（不分配像素），隐藏子 View 后 `view.draw(RecordingCanvas)`，
 * 采集该 View 自身 onDraw 中的 drawText / drawBitmap / drawRect / drawRoundRect 绘制区域。只对
 * [CustomDrawRegistry] 清单内的 View 类调用（控制渲染开销）。
 *
 * 注意：view.draw() 会先画 background，故背景 Drawable 的绘制也可能被记录为 rect；
 * 子 View 已临时隐藏，不会被计入。
 *
 * 必须在主线程调用（涉及 view.draw 与子 View 可见性临时修改）。
 */
object CustomDrawExtractor {

    fun extract(view: View): CustomDrawRecording {
        val width = view.width
        val height = view.height
        if (width <= 0 || height <= 0) return CustomDrawRecording.EMPTY

        return try {
            val canvas = RecordingCanvas(width, height)
            canvas.translate(-view.scrollX.toFloat(), -view.scrollY.toFloat())

            val childVisibilities = ArrayList<Int>()
            if (view is ViewGroup) {
                for (i in 0 until view.childCount) {
                    val child = view.getChildAt(i)
                    childVisibilities.add(child.visibility)
                    child.visibility = View.INVISIBLE
                }
            }
            try {
                view.draw(canvas)
            } finally {
                if (view is ViewGroup) {
                    for (i in 0 until view.childCount) {
                        view.getChildAt(i).visibility = childVisibilities[i]
                    }
                }
            }

            // 丢弃退化区域（零宽/零高）
            CustomDrawRecording(
                canvas.ops.filter { it.bounds[2] > it.bounds[0] && it.bounds[3] > it.bounds[1] },
                canvas.erasedCornerRadii.copyOf(),
            )
        } catch (_: Throwable) {
            CustomDrawRecording.EMPTY
        }
    }

    /** 为 ImageView 圆角探测提供轻量录制：只截获 drawRoundRect 指令及其 View 局部坐标。 */
    fun probeRoundRects(view: View): List<DrawOp.RoundRect> {
        return try {
            val canvas = RecordingCanvas(view.width, view.height)
            canvas.translate(-view.scrollX.toFloat(), -view.scrollY.toFloat())
            view.draw(canvas)
            canvas.ops.filterIsInstance<DrawOp.RoundRect>()
        } catch (_: Throwable) {
            emptyList()
        }
    }
}

/** 一次录制：画了什么（[ops]），以及四角被擦成圆弧的半径（左上、右上、右下、左下，View 局部 px；没擦的是 0）。 */
class CustomDrawRecording(val ops: List<DrawOp>, val erasedCornerRadiiPx: FloatArray) {
    /** 四角擦成同一半径时的那个半径：View 画的一切都被裁成这个圆角。四角不一致就是 null。 */
    val uniformErasedRadiusPx: Float?
        get() = uniformErasedRadiusPx(erasedCornerRadiiPx)

    companion object {
        val EMPTY = CustomDrawRecording(emptyList(), FloatArray(4))
    }
}

internal fun uniformErasedRadiusPx(radii: FloatArray): Float? =
    radii.takeIf { r -> r.size == 4 && r[0] > 0f && r.all { kotlin.math.abs(it - r[0]) <= 1f } }?.get(0)
