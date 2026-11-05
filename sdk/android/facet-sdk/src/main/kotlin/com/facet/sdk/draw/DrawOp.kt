package com.facet.sdk.draw

/**
 * onDraw 中一次自定义绘制操作的记录。
 *
 * bounds 为 View 局部坐标（px，已按绘制时的 Canvas 变换矩阵映射到 View 自身坐标系，
 * 原点为 View 左上角），由调用方换算为绝对屏幕坐标。
 */
sealed class DrawOp {
    /** [left, top, right, bottom]，View 局部坐标（px） */
    abstract val bounds: IntArray

    data class Text(
        override val bounds: IntArray,
        val text: String,
        val textSizePx: Float,
        val color: Int,
    ) : DrawOp()

    data class Bitmap(
        override val bounds: IntArray,
        val srcWidth: Int,
        val srcHeight: Int,
        /** 采样代表色（ARGB），供渲染器画占位色块；0 表示未知/透明 */
        val sampleColor: Int,
    ) : DrawOp()

    data class Rect(
        override val bounds: IntArray,
        val color: Int,
        /** fill / stroke / fill_and_stroke */
        val style: String,
        /** 描边宽度（px），style 含 stroke 时有效 */
        val strokeWidth: Float,
    ) : DrawOp()

    data class RoundRect(
        override val bounds: IntArray,
        val radiusX: Float,
        val radiusY: Float,
        val color: Int,
        /** fill / stroke / fill_and_stroke */
        val style: String,
        /** 描边宽度（px），style 含 stroke 时有效 */
        val strokeWidth: Float,
    ) : DrawOp()
}

/** 录到的一笔是否铺满整个 View（[bounds] 为 View 局部 px，容 1px 取整误差）。 */
internal fun coversView(bounds: IntArray, width: Int, height: Int): Boolean =
    bounds.size == 4 && width > 0 && height > 0 &&
        kotlin.math.abs(bounds[0]) <= 1 && kotlin.math.abs(bounds[1]) <= 1 &&
        kotlin.math.abs(bounds[2] - width) <= 1 && kotlin.math.abs(bounds[3] - height) <= 1
