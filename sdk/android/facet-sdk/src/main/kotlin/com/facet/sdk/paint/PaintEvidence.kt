package com.facet.sdk.paint

import org.json.JSONArray
import org.json.JSONObject

data class PaintObservation<T>(val state: String, val value: T? = null, val reason: String? = null) {
    fun json(encode: (T) -> Any): JSONObject = JSONObject().put("state", state).apply {
        if (state != "known") put("reason", reason)
        if (state != "unknown") put("value", if (value == null) JSONObject.NULL else encode(value))
    }
    companion object {
        fun <T> known(value: T) = PaintObservation("known", value)
        fun <T> estimated(value: T, reason: String) = PaintObservation("estimated", value, reason)
        fun <T> unknown(reason: String) = PaintObservation<T>("unknown", reason = reason)
    }
}

data class PaintFill(
    val x: Float, val y: Float, val width: Float, val height: Float,
    val radii: List<Float>, val kind: String, val colors: List<Int>, val alpha: Float,
) {
    fun json(): JSONObject = JSONObject()
        .put("frame", JSONObject().put("x", x).put("y", y).put("w", width).put("h", height))
        .put("radii", JSONArray(radii))
        .put("kind", kind).put("colors", JSONArray(colors.map(::paintArgbColor))).put("alpha", alpha)
}

internal fun paintArgbColor(color: Int): String = String.format(java.util.Locale.US, "#%08X", color)

/**
 * paintEvidence → `style.backgroundColor` 的投影：只有**能证明是单一实色**时才给颜色。
 * 渐变不写首色（颜色序列归 paintEvidence 保留，planning/310），estimated / unknown 一律
 * 不写 —— 「证明不了」不能伪装成「没有背景」。多个 fill 也不写：那一格填不出一个颜色。
 */
internal fun solidBackgroundColor(background: PaintObservation<List<PaintFill>>): String? {
    if (background.state != "known") return null
    val fill = background.value?.singleOrNull() ?: return null
    if (fill.kind != "solid") return null
    return fill.colors.singleOrNull()?.let(::paintArgbColor)
}

data class PaintCompositingCheck(val name: String, val state: String, val reason: String? = null) {
    fun json(): JSONObject = JSONObject().put("name", name).put("state", state).apply {
        if (reason != null) put("reason", reason)
    }
}

internal data class CompositingInspection(val checks: List<PaintCompositingCheck>) {
    val observation: PaintObservation<String> get() = checks.firstOrNull { it.state != "passed" }?.let {
        PaintObservation.unknown<String>(it.reason ?: "compositing-unproven")
    } ?: PaintObservation.known("source-over")
}

data class PaintEvidence(
    val background: PaintObservation<List<PaintFill>>,
    val foreground: PaintObservation<List<PaintFill>>,
    val childOrder: PaintObservation<List<Int>>,
    val compositing: PaintObservation<String>,
    val compositingChecks: List<PaintCompositingCheck>? = null,
    val localToScreen: PaintObservation<List<Float>> = PaintObservation.unknown("mapping-not-observed"),
    val clipBounds: PaintObservation<PaintClip?> = PaintObservation.unknown("clip-not-observed"),
    val childClipBounds: PaintObservation<PaintClip?> = PaintObservation.unknown("child-clip-not-observed"),
) {
    fun json(): JSONObject = JSONObject().put("collector", "android-view")
        .put("background", background.json { JSONArray(it.map(PaintFill::json)) })
        .put("foreground", foreground.json { JSONArray(it.map(PaintFill::json)) })
        .put("childOrder", childOrder.json { JSONArray(it) })
        .put("compositing", compositing.json { it })
        .apply { compositingChecks?.let { put("compositingChecks", JSONArray(it.map(PaintCompositingCheck::json))) } }
        .put("localToScreen", localToScreen.json { JSONArray(it) })
        .put("clipBounds", clipBounds.json { it?.json() ?: JSONObject.NULL })
        .put("childClipBounds", childClipBounds.json { it?.json() ?: JSONObject.NULL })
}

data class PaintClip(val x: Float, val y: Float, val width: Float, val height: Float) {
    fun json(): JSONObject = JSONObject().put("x", x).put("y", y).put("w", width).put("h", height)
}

/** Android draws siblings by Z, then the enabled custom drawing order. */
internal fun sortPaintChildren(z: List<Float>, drawingOrder: List<Int>): List<Int>? {
    if (z.any { !it.isFinite() } || drawingOrder.size != z.size || drawingOrder.toSet().size != z.size
        || drawingOrder.any { it !in z.indices }) return null
    return drawingOrder.sortedWith(compareBy { z[it] })
}
