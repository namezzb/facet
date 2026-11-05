package com.facet.sdk.paint

import android.graphics.Matrix
import android.os.Build
import android.text.Spanned
import android.view.View
import android.view.ViewGroup
import android.view.WindowManager
import android.widget.FrameLayout
import android.widget.LinearLayout
import android.widget.TextView

/** Narrow adapters for observed normal compositing. Never clear effects to inspect them. */
internal object AndroidCompositingCollector {
    fun clipBounds(view: View): PaintObservation<PaintClip?> = try {
        val explicit = view.clipBounds
        val clipsToView = (view.parent as? ViewGroup)?.clipChildren == true
        if (explicit == null && !clipsToView) PaintObservation.known(null)
        else {
            val left = explicit?.left?.minus(view.scrollX)?.toFloat() ?: 0f
            val top = explicit?.top?.minus(view.scrollY)?.toFloat() ?: 0f
            val right = explicit?.right?.minus(view.scrollX)?.toFloat() ?: view.width.toFloat()
            val bottom = explicit?.bottom?.minus(view.scrollY)?.toFloat() ?: view.height.toFloat()
            val x = if (clipsToView) maxOf(0f, left) else left
            val y = if (clipsToView) maxOf(0f, top) else top
            val r = if (clipsToView) minOf(view.width.toFloat(), right) else right
            val b = if (clipsToView) minOf(view.height.toFloat(), bottom) else bottom
            PaintObservation.known(PaintClip(x, y, (r - x).coerceAtLeast(0f), (b - y).coerceAtLeast(0f)))
        }
    } catch (_: Throwable) { PaintObservation.unknown("clip-read-failed") }

    private val overlayField by lazy {
        runCatching { View::class.java.getDeclaredField("mOverlay").apply { isAccessible = true } }.getOrNull()
    }
    /**
     * 这个 View 除了它的内容采集器已经覆盖的那部分之外，有没有自己再画点什么。
     * WebView 的内容由 DOM 采集器独立采走，但它的**子类**仍可能在上面补一笔。
     */
    internal fun drawsBeyondContent(type: Class<*>): Boolean {
        var cls: Class<*>? = type
        while (cls != null && cls != View::class.java) {
            if (cls.name == "android.webkit.WebView") return false
            for (name in arrayOf("onDraw", "draw", "dispatchDraw", "onDrawForeground")) {
                if (cls.declaredMethods.any { it.name == name }) return true
            }
            cls = cls.superclass
        }
        return true
    }

    /**
     * 这个类是不是自己接管了 `draw()`。两种自绘对遮挡的后果不同，所以报两个 reason：
     * `View.draw()` 负责先画背景、再 `onDraw`、子树、前景 —— 只覆写 `onDraw` /
     * `dispatchDraw` / `onDrawForeground` 的自绘**叠在背景之上**，只加墨；而覆写 `draw()`
     * 本身的类可能根本不调 super，背景就没画出来，这时那份背景填充不能拿来证明覆盖。
     * 消费侧按这两个字符串区分（protocol 的 `onlyAddsInk`，310 §17.44）。
     */
    internal fun overridesDraw(type: Class<*>): Boolean = drawOverrides.getOrPut(type) {
        var cls: Class<*>? = type
        var found = false
        while (cls != null && cls != View::class.java && !found) {
            if (cls.name == "android.webkit.WebView") break
            if (cls.declaredMethods.any { it.name == "draw" }) found = true
            cls = cls.superclass
        }
        found
    }

    /**
     * 类元信息是不变的，但 `declaredMethods` 每次调用都新建一个数组，而真实页面上这条
     * 检查几乎每个节点都要走一遍类链（实测优酷详情页 1147 个带检查的节点里 875 个命中）。
     * 按 Class 缓存：View 子类活在 App 的 classloader 里，一次采集内外都不会变。
     */
    private val drawOverrides = java.util.concurrent.ConcurrentHashMap<Class<*>, Boolean>()

    fun collect(view: View, drawablesKnown: Boolean, contentCollectedElsewhere: Boolean = false,
                apiLevel: Int = Build.VERSION.SDK_INT): CompositingInspection {
        val checks = ArrayList<PaintCompositingCheck>()
        // reason 取 lambda：只有检查**真的失败**时才算它。content 那条的 reason 要走类链
        // 反射，写成实参就等于给每个节点都付一次（310 §17.29 的采集预算）。
        fun check(name: String, reason: () -> String, state: String = "unsupported", issue: () -> Boolean) {
            checks.add(try {
                if (issue()) PaintCompositingCheck(name, state, reason()) else PaintCompositingCheck(name, "passed")
            } catch (_: Throwable) { PaintCompositingCheck(name, "unobserved", "$name-read-failed") })
        }
        fun check(name: String, reason: String, state: String = "unsupported", issue: () -> Boolean) =
            check(name, { reason }, state, issue)
        check("attachment", "view-detached", "unobserved") { !view.isAttachedToWindow }
        // Lack of a getter is one missing fact, not a reason to skip every other check.
        check("render-effect", "render-effect-readback-unavailable", "unobserved") { apiLevel >= 31 && view.isHardwareAccelerated }
        val cls = view.javaClass
        val frameworkDecor = cls.name == "com.android.internal.policy.DecorView" && cls.classLoader === View::class.java.classLoader
        check("content", { if (overridesDraw(cls)) "custom-view-draw-override" else "custom-view-painter" }) {
            val contentKnown = contentCollectedElsewhere && !drawsBeyondContent(cls)
            !contentKnown && cls != View::class.java && cls != FrameLayout::class.java && cls != LinearLayout::class.java && cls != TextView::class.java && !frameworkDecor
        }
        check("drawables", "drawable-compositing-unproven", "unobserved") { !drawablesKnown }
        check("layer-paint", "layer-paint-unobserved") { view.layerType != View.LAYER_TYPE_NONE }
        check("animation", "legacy-animation-active") { view.animation != null }
        check("transition-alpha", "transition-alpha-unrepresented") { apiLevel >= 29 && view.transitionAlpha != 1f }
        check("fading-edges", "fading-edge-compositing-unobserved") { view.isVerticalFadingEdgeEnabled || view.isHorizontalFadingEdgeEnabled }
        check("scrollbars", "scrollbar-painter-unobserved") { view.isVerticalScrollBarEnabled || view.isHorizontalScrollBarEnabled }
        check("focus-highlight", "focus-highlight-unobserved") { apiLevel >= 26 && view.isFocused && view.defaultFocusHighlightEnabled }
        // The enabled flag does not describe the shape or prove this pixel is clipped out.
        check("outline", "outline-clip-unobserved", "unobserved") { view.isHardwareAccelerated && view.clipToOutline }
        check("explicit-clip", "scrolled-explicit-clip-unobserved") { view.clipBounds != null && (view.scrollX != 0 || view.scrollY != 0) }
        val overlayState = runCatching {
            overlayField?.let { if (it.get(view) == null) 1 else 2 } ?: AndroidPaintInspector.overlayState(view)
        }.getOrDefault(0)
        checks.add(when (overlayState) {
            1 -> PaintCompositingCheck("overlay", "passed")
            2 -> PaintCompositingCheck("overlay", "unsupported", "view-overlay-unobserved")
            else -> PaintCompositingCheck("overlay", "unobserved", "view-overlay-readback-unavailable")
        })
        if (frameworkDecor) {
            val extra = runCatching { AndroidPaintInspector.decorDrawables(view) }.getOrNull()
            check("decor-readback", "decor-painters-unobserved", "unobserved") { extra == null }
            if (extra != null) {
                check("decor-menu", "decor-menu-painter-unobserved") { extra[0] != null }
                check("decor-fallback", "decor-fallback-painter-unobserved", "unobserved") { AndroidPaintCollector.drawable(extra[1]).state != "known" }
            }
        }
        if (view is TextView) {
            check("text-paint", "text-painter-unobserved") { view.text is Spanned || view.paint.xfermode != null || view.paint.shader != null }
            check("compound-drawables", "compound-drawable-unobserved") { view.compoundDrawables.any { it != null } }
        }
        check("window-alpha", "window-alpha-unobserved") {
            val window = view.layoutParams as? WindowManager.LayoutParams
            window != null && window.alpha != 1f
        }
        return CompositingInspection(checks)
    }

    fun localToScreen(view: View, capturedOrigin: IntArray): PaintObservation<List<Float>> = try {
        if (Build.VERSION.SDK_INT < 29 || !view.isAttachedToWindow) {
            PaintObservation.unknown("global-transform-api-unavailable")
        } else {
            var ancestor: View? = view
            var animated = false
            while (ancestor != null) {
                if (ancestor.animation != null) animated = true
                ancestor = ancestor.parent as? View
            }
            if (animated) PaintObservation.unknown("legacy-animation-transform-unobserved")
            else {
                val matrix = Matrix()
                view.transformMatrixToGlobal(matrix)
                val values = FloatArray(9)
                matrix.getValues(values)
                // Current native ViewNode.frame is an axis-aligned layout box.
                // Until that path carries transformed bounds, do not certify a
                // clip using a scaled/rotated frame.
                if (values.any { !it.isFinite() } || values[0] != 1f || values[1] != 0f || values[3] != 0f || values[4] != 1f || values[6] != 0f || values[7] != 0f || values[8] != 1f || values[2] != capturedOrigin[0].toFloat() || values[5] != capturedOrigin[1].toFloat()) {
                    PaintObservation.unknown("nontranslation-frame-mapping-unobserved")
                } else PaintObservation.known(listOf(1f, 0f, 0f, 1f, values[2], values[5]))
            }
        }
    } catch (_: Throwable) { PaintObservation.unknown("global-transform-read-failed") }
}
