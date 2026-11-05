package com.facet.sdk.draw

import kotlin.math.max
import kotlin.math.sqrt

/** 只在所有角近似一致时返回单值；协议当前不表达四角分别取值。 */
internal fun uniformCornerRadiusPx(values: Iterable<Float>): Float? {
    val samples = values.toList()
    if (samples.isEmpty() || samples.any { !it.isFinite() || it <= 0f }) return null
    val average = samples.average().toFloat()
    val tolerance = max(0.75f, average * 0.12f)
    return average.takeIf { samples.maxOrNull()!! - samples.minOrNull()!! <= tolerance }
}

/** 从主要的圆角绘制操作推导宿主 View 的有效圆角，忽略角标等小块。 */
internal fun fullSurfaceRoundRectRadiusPx(
    operations: List<DrawOp>,
    viewWidth: Int,
    viewHeight: Int,
): Float? {
    if (viewWidth <= 0 || viewHeight <= 0) return null
    val viewArea = viewWidth.toLong() * viewHeight.toLong()
    return operations.asSequence()
        .filterIsInstance<DrawOp.RoundRect>()
        .mapNotNull { operation ->
            val width = operation.bounds[2] - operation.bounds[0]
            val height = operation.bounds[3] - operation.bounds[1]
            val area = width.toLong() * height.toLong()
            val radius = uniformCornerRadiusPx(listOf(operation.radiusX, operation.radiusY))
            if (width <= 0 || height <= 0 || area < viewArea / 2 || radius == null) null
            else Triple(area, radius, operation)
        }
        .sortedWith(compareByDescending<Triple<Long, Float, DrawOp.RoundRect>> { it.first }
            .thenByDescending { it.second })
        .firstOrNull()
        ?.second
}

/**
 * 从四个透明角与四条边中心的不透明像素估算均匀圆角。
 *
 * 只接受四角近似对称的 alpha 轮廓，避免把素材自身的不规则透明区域误判为圆角。
 */
internal fun estimateRoundedAlphaRadiusPx(
    width: Int,
    height: Int,
    alphaAt: (x: Int, y: Int) -> Int,
): Float? {
    if (width < 4 || height < 4) return null
    val transparent = 24
    val opaque = 64
    val lastX = width - 1
    val lastY = height - 1
    if (listOf(alphaAt(0, 0), alphaAt(lastX, 0), alphaAt(0, lastY), alphaAt(lastX, lastY))
            .any { it > transparent }) return null
    if (listOf(
            alphaAt(width / 2, 0), alphaAt(width / 2, lastY),
            alphaAt(0, height / 2), alphaAt(lastX, height / 2),
            alphaAt(width / 2, height / 2),
        ).any { it < opaque }) return null

    fun firstOpaque(limit: Int, sample: (Int) -> Int): Int? =
        (0 until limit).firstOrNull { sample(it) >= opaque }

    val runs = listOfNotNull(
        firstOpaque(width) { alphaAt(it, 0) },
        firstOpaque(width) { alphaAt(lastX - it, 0) },
        firstOpaque(width) { alphaAt(it, lastY) },
        firstOpaque(width) { alphaAt(lastX - it, lastY) },
        firstOpaque(height) { alphaAt(0, it) },
        firstOpaque(height) { alphaAt(lastX, it) },
        firstOpaque(height) { alphaAt(0, lastY - it) },
        firstOpaque(height) { alphaAt(lastX, lastY - it) },
    ).map(Int::toFloat)
    if (runs.size != 8 || runs.any { it <= 0f }) return null
    val edgeInset = uniformCornerRadiusPx(runs) ?: return null
    // 顶边第一个不透明像素不是半径本身。像素中心位于 y=0.5，圆心约为 (r,r)，
    // 由 k = r - sqrt(r - 0.25) 反解 r = k + 0.5 + sqrt(k)。
    val radius = edgeInset + 0.5f + sqrt(edgeInset)
    return radius.takeIf { it <= minOf(width, height) / 2f }
}
