package com.facet.sdk.paint

import android.graphics.drawable.ColorDrawable
import android.graphics.drawable.Drawable
import android.graphics.drawable.GradientDrawable
import android.graphics.drawable.InsetDrawable
import android.graphics.drawable.LayerDrawable
import android.graphics.drawable.StateListDrawable
import android.os.Build
import android.view.View
import android.view.ViewGroup
import java.lang.reflect.Method
import java.lang.reflect.Modifier
import java.util.concurrent.ConcurrentHashMap

/**
 * `drawable-read-failed:<异常类>@<Drawable 类>`：只用类的简名（匿名类退回全名末段），不带消息与堆栈。
 * Drawable 为空时只写异常类。
 */
internal fun drawableReadFailedReason(error: Class<*>, drawable: Class<*>?): String {
    fun name(c: Class<*>): String = c.simpleName.ifEmpty { c.name.substringAfterLast('.') }
    return "drawable-read-failed:${name(error)}" + (drawable?.let { "@${name(it)}" } ?: "")
}

internal fun drawableReadFailedReason(error: Throwable, drawable: Drawable?): String =
    drawableReadFailedReason(error.javaClass, drawable?.javaClass)

/**
 * `GradientDrawable.getCornerRadii()` 在 API 29 及以前没设逐角半径时不返回文档说的 null，而是
 * `mRadiusArray.clone()` 直接 NPE（MI 8 / Android 10 的对话框背景、MagicBox / Android 10 上实测；
 * API 30 起才按文档返回 null）。单一 `cornerRadius` 与完全没设圆角都走这条，所以那几代系统上
 * 每个普通 shape 都会落成 `drawable-read-failed:NullPointerException`。这个 getter 只做那一次解引用，
 * NPE 就等于「没有逐角数组」。
 */
internal fun perCornerRadiiOrNull(read: () -> FloatArray?): FloatArray? =
    try { read() } catch (_: NullPointerException) { null }

/**
 * 按哪个平台 Drawable 读 [type]：它本身在 [platform] 里，或是其中某个的子类、而且子类链上一个平台方法都没重写——
 * 画法与取值就都还是平台类的。GaiaX 的背景 `GXColorGradientDrawable` 等只多了构造函数，此前因为不是平台类本身
 * 一律记成 unsupported-drawable，GaiaX 节点的背景色与圆角全读不到。重写了任何一个（`draw`、`getColor`……）照旧不认。
 */
internal fun platformDrawableClass(type: Class<*>, platform: Collection<Class<*>>): Class<*>? {
    val subclasses = ArrayList<Class<*>>()
    var base: Class<*>? = type
    while (base != null && base !in platform) {
        subclasses += base
        base = base.superclass
    }
    if (base == null) return null
    for (sub in subclasses) for (m in sub.declaredMethods) {
        if (Modifier.isStatic(m.modifiers) || Modifier.isPrivate(m.modifiers)) continue
        if (declaredAbove(base, m)) return null
    }
    return base
}

/** [m] 在 [base] 或它的父类（到 Object 为止，toString 之类不算）里有同签名、可被重写的声明。 */
private fun declaredAbove(base: Class<*>, m: Method): Boolean {
    var c: Class<*>? = base
    while (c != null && c != Any::class.java) {
        val found = try { c.getDeclaredMethod(m.name, *m.parameterTypes) } catch (_: NoSuchMethodException) { null }
        if (found != null && !Modifier.isStatic(found.modifiers) && !Modifier.isPrivate(found.modifiers)) return true
        c = c.superclass
    }
    return false
}

/** UI-thread observations; records only platform Drawable implementations (or subclasses overriding nothing), never View/custom draw. */
internal object AndroidPaintCollector {
    private val platformDrawables = listOf(
        ColorDrawable::class.java, GradientDrawable::class.java, InsetDrawable::class.java,
        StateListDrawable::class.java, LayerDrawable::class.java,
    )
    /** 类 → 按哪个平台类读；[Void] 表示不认。 */
    private val platformClassCache = ConcurrentHashMap<Class<*>, Class<*>>()

    private fun platformClassOf(type: Class<*>): Class<*>? =
        platformClassCache.getOrPut(type) { platformDrawableClass(type, platformDrawables) ?: Void::class.java }
            .takeIf { it != Void::class.java }

    private val drawingOrderEnabled by lazy {
        runCatching { ViewGroup::class.java.getDeclaredMethod("isChildrenDrawingOrderEnabled").apply { isAccessible = true } }.getOrNull()
    }
    private val oldDrawingOrder by lazy {
        runCatching { ViewGroup::class.java.getDeclaredMethod("getChildDrawingOrder", Int::class.javaPrimitiveType, Int::class.javaPrimitiveType).apply { isAccessible = true } }.getOrNull()
    }

    fun collect(view: View, emittedChildIds: List<Int>, capturedOrigin: IntArray, contentCollectedElsewhere: Boolean = false): PaintEvidence {
      val background = drawable(view.background)
      val foreground = if (Build.VERSION.SDK_INT >= 23) drawable(view.foreground) else PaintObservation.unknown("foreground-api-unavailable")
      val composition = AndroidCompositingCollector.collect(view, background.state == "known" && foreground.state == "known", contentCollectedElsewhere)
      return PaintEvidence(
        background = background,
        foreground = foreground,
        childOrder = childOrder(view, emittedChildIds),
        compositing = composition.observation,
        compositingChecks = composition.checks,
        localToScreen = AndroidCompositingCollector.localToScreen(view, capturedOrigin),
        clipBounds = AndroidCompositingCollector.clipBounds(view),
        childClipBounds = PaintObservation.known(if (view is ViewGroup && view.clipToPadding && (view.paddingLeft != 0 || view.paddingTop != 0 || view.paddingRight != 0 || view.paddingBottom != 0)) PaintClip(view.paddingLeft.toFloat(), view.paddingTop.toFloat(), (view.width - view.paddingLeft - view.paddingRight).coerceAtLeast(0).toFloat(), (view.height - view.paddingTop - view.paddingBottom).coerceAtLeast(0).toFloat()) else null),
      )
    }

    // 「读不到」是严格遮挡通路上 compositing-unproven 的头号来源（优酷详情页一屏 94 个节点），但此前不记失败在哪一步。
    // reason 带上异常类与 Drawable 类（不带堆栈、不带消息：消息可能含业务内容），拿到真机分布再决定修哪几种。
    fun drawable(value: Drawable?): PaintObservation<List<PaintFill>> = try {
        collectDrawable(value, 0)
    } catch (e: Throwable) {
        PaintObservation.unknown(drawableReadFailedReason(e, value))
    }

    private fun collectDrawable(value: Drawable?, depth: Int): PaintObservation<List<PaintFill>> {
        if (value == null) return PaintObservation.known(emptyList())
        if (depth > 8) return PaintObservation.unknown("drawable-depth-limit")
        if (value.colorFilter != null) return PaintObservation.unknown("drawable-color-filter")
        val b = value.bounds
        fun fill(kind: String, colors: List<Int>, alpha: Float, radii: List<Float> = List(8) { 0f }): PaintObservation<List<PaintFill>> {
            val facts = listOf(PaintFill(b.left.toFloat(), b.top.toFloat(), b.width().toFloat(), b.height().toFloat(), radii, kind, colors, alpha))
            // Public getters omit effective tint/stroke details on some APIs.
            // Observe the bounded standard Drawable's Canvas commands instead
            // of accessing hidden fields or rasterizing each View.
            val recorder = FillRecordingCanvas()
            value.draw(recorder)
            val reason = recorder.uncertainty
            if (reason != null) return PaintObservation.estimated(facts, reason)
            val observed = recorder.regions.map { r ->
                PaintFill(r.rect.left, r.rect.top, r.rect.width(), r.rect.height(), r.radii, kind, colors, alpha)
            }
            return PaintObservation.known(observed)
        }
        // Platform implementations, or subclasses that override none of their methods (a subclass may override draw()).
        return when (platformClassOf(value.javaClass)) {
            ColorDrawable::class.java -> {
                val color = (value as ColorDrawable).color
                // ColorDrawable.getColor already includes its alpha (do not multiply twice).
                fill("solid", listOf(color), 1f)
            }
            GradientDrawable::class.java -> {
                if (Build.VERSION.SDK_INT < 24) return PaintObservation.unknown("shape-read-api-unavailable")
                val shape = value as GradientDrawable
                if (shape.shape != GradientDrawable.RECTANGLE || shape.useLevel) return PaintObservation.unknown("unsupported-shape-or-level")
                val corners = perCornerRadiiOrNull { shape.cornerRadii }?.toList() ?: List(8) { shape.cornerRadius }
                if (corners.size != 8 || corners.any { !it.isFinite() || it < 0 }) return PaintObservation.unknown("invalid-corner-radii")
                val solid = shape.color
                if (solid != null) {
                    fill("solid", listOf(solid.getColorForState(shape.state, solid.defaultColor)), shape.alpha / 255f, corners)
                } else {
                    val colors = shape.colors?.toList()
                    if (colors == null || colors.isEmpty()) return PaintObservation.known(emptyList())
                    if (colors.size < 2 || colors.size > 64) return PaintObservation.unknown("invalid-gradient-colors")
                    if (shape.isStateful) return PaintObservation.unknown("stateful-gradient-or-tint")
                    val kind = when (shape.gradientType) {
                        GradientDrawable.LINEAR_GRADIENT -> "linear-gradient"
                        GradientDrawable.RADIAL_GRADIENT -> "radial-gradient"
                        GradientDrawable.SWEEP_GRADIENT -> "sweep-gradient"
                        else -> return PaintObservation.unknown("unknown-gradient-type")
                    }
                    fill(kind, colors, shape.alpha / 255f, corners)
                }
            }
            InsetDrawable::class.java -> {
                if (Build.VERSION.SDK_INT < 23) PaintObservation.unknown("inset-read-api-unavailable")
                else collectDrawable((value as InsetDrawable).drawable, depth + 1)
            }
            StateListDrawable::class.java -> {
                val current = value.current
                if (current === value) PaintObservation.unknown("state-drawable-unresolved") else collectDrawable(current, depth + 1)
            }
            LayerDrawable::class.java -> {
                val layers = value as LayerDrawable
                val fills = ArrayList<PaintFill>()
                var estimated = false
                for (i in 0 until layers.numberOfLayers) {
                    val child = collectDrawable(layers.getDrawable(i), depth + 1)
                    if (child.state == "unknown") return PaintObservation.unknown(child.reason ?: "layer-unresolved")
                    estimated = estimated || child.state == "estimated"
                    fills.addAll(child.value ?: emptyList())
                    if (fills.size > 32) return PaintObservation.unknown("fill-region-limit")
                }
                if (estimated) PaintObservation.estimated(fills, "estimated-child-layer") else PaintObservation.known(fills)
            }
            else -> PaintObservation.unknown("unsupported-drawable:${value.javaClass.name}")
        }
    }

    fun childOrder(view: View, emittedChildIds: List<Int>): PaintObservation<List<Int>> {
        return try {
            if (view !is ViewGroup) {
                if (emittedChildIds.isEmpty()) PaintObservation.known(emptyList()) else PaintObservation.unknown("collector-child-order")
            } else {
                val count = view.childCount
                if (emittedChildIds != (0 until count).map { System.identityHashCode(view.getChildAt(it)) }) return PaintObservation.unknown("collector-or-draw-chunks-change-child-list")
                val enabled = drawingOrderEnabled?.invoke(view) as? Boolean ?: return PaintObservation.unknown("child-order-enabled-unavailable")
                val order = (0 until count).map { position ->
                    if (!enabled) position
                    else if (Build.VERSION.SDK_INT >= 29) view.getChildDrawingOrder(position)
                    else oldDrawingOrder?.invoke(view, count, position) as? Int ?: return PaintObservation.unknown("custom-child-order-unavailable")
                }
                val z = (0 until count).map { view.getChildAt(it).z }
                if (view.childCount != count || emittedChildIds != (0 until count).map { System.identityHashCode(view.getChildAt(it)) }) return PaintObservation.unknown("children-changed-during-capture")
                val sorted = sortPaintChildren(z, order)
                if (sorted != null) PaintObservation.known(sorted) else PaintObservation.unknown("invalid-child-order-or-z")
            }
        } catch (_: Throwable) {
            PaintObservation.unknown("child-order-read-failed")
        }
    }
}
