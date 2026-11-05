package com.facet.sdk

import android.graphics.Bitmap
import android.graphics.Outline
import android.graphics.RectF
import android.graphics.drawable.BitmapDrawable
import android.graphics.drawable.Drawable
import android.graphics.drawable.GradientDrawable
import android.os.Build
import android.view.View
import android.widget.ImageView
import com.facet.sdk.draw.CustomDrawExtractor
import com.facet.sdk.draw.DrawOp
import com.facet.sdk.draw.estimateRoundedAlphaRadiusPx
import com.facet.sdk.draw.fullSurfaceRoundRectRadiusPx
import com.facet.sdk.draw.uniformCornerRadiusPx
import kotlin.math.min

private val radiusGetterNames = setOf(
    "getCornerRadius", "getRoundRadius", "getImageRadius", "getBorderRadius", "getRadius",
    "getCornerRadii", "getRoundRadii", "getRadii",
)
private val radiusFieldNames = setOf(
    "cornerRadius", "mCornerRadius", "roundRadius", "mRoundRadius",
    "imageRadius", "mImageRadius", "borderRadius", "mBorderRadius",
    "radius", "mRadius", "cornerRadii", "mCornerRadii", "roundRadii", "mRoundRadii", "radii", "mRadii",
)

/** Android View 的单值有效圆角采集；无法证明四角一致时返回 null。 */
internal object AndroidCornerRadiusExtractor {

    fun extract(
        view: View,
        density: Float,
        recordedDrawOps: List<DrawOp> = emptyList(),
        allowImageDrawProbe: Boolean = true,
    ): Float? {
        val safeDensity = density.takeIf { it > 0f } ?: 1f
        val radiusPx = clippedOutlineRadiusPx(view)
            ?: drawableRadiusPx(view.background, view)
            ?: if (view is ImageView) imageRadiusPx(view, allowImageDrawProbe) else null
            ?: fullSurfaceRoundRectRadiusPx(recordedDrawOps, view.width, view.height)
        return radiusPx?.div(safeDensity)
    }

    private fun imageRadiusPx(view: ImageView, allowDrawProbe: Boolean): Float? {
        val drawable = view.drawable
        return drawableRadiusPx(drawable, view)
            ?: shapeAppearanceRadiusPx(view)
            ?: reflectedUniformCornerRadiusPx(view, maxRadiusPx(view))
            ?: roundedBitmapAlphaRadiusPx(drawable, view)
            ?: if (allowDrawProbe) {
                fullSurfaceRoundRectRadiusPx(CustomDrawExtractor.probeRoundRects(view), view.width, view.height)
            } else null
    }

    /** clipToOutline 的圆角：View 画的一切（含 onDraw 里录到的子节点）都被它裁。 */
    internal fun clippedOutlineRadiusPx(view: View): Float? {
        if (!view.clipToOutline) return null
        val provider = view.outlineProvider ?: return null
        return try {
            val outline = Outline()
            provider.getOutline(view, outline)
            if (outline.isEmpty || !outline.canClip()) null else outlineRadiusPx(outline)
        } catch (_: Throwable) {
            null
        }
    }

    private fun drawableRadiusPx(drawable: Drawable?, view: View): Float? {
        if (drawable == null) return null
        val direct = if (drawable is GradientDrawable && Build.VERSION.SDK_INT >= Build.VERSION_CODES.N) {
            try { drawable.cornerRadius.takeIf { it > 0f } } catch (_: Throwable) { null }
        } else null
        return direct
            ?: reflectedUniformCornerRadiusPx(drawable, maxRadiusPx(view))
            ?: drawableOutlineRadiusPx(drawable)
    }

    private fun drawableOutlineRadiusPx(drawable: Drawable): Float? {
        return try {
            val outline = Outline()
            drawable.getOutline(outline)
            if (outline.isEmpty) null else outlineRadiusPx(outline)
        } catch (_: Throwable) {
            null
        }
    }

    /** Outline#getRadius 在较老 Android 上不可用，反射避免 minSdk 21 的链接错误。 */
    private fun outlineRadiusPx(outline: Outline): Float? {
        val methodValue = try {
            Outline::class.java.methods.firstOrNull { it.name == "getRadius" && it.parameterTypes.isEmpty() }
                ?.invoke(outline) as? Number
        } catch (_: Throwable) {
            null
        }
        if (methodValue != null) return methodValue.toFloat().takeIf { it.isFinite() && it > 0f }
        return try {
            val field = Outline::class.java.getDeclaredField("mRadius")
            field.isAccessible = true
            (field.get(outline) as? Number)?.toFloat()?.takeIf { it.isFinite() && it > 0f }
        } catch (_: Throwable) {
            null
        }
    }

    /** Material ShapeableImageView 无编译期依赖，通过公开 ShapeAppearance API 读取四角。 */
    private fun shapeAppearanceRadiusPx(view: ImageView): Float? {
        val model = try {
            view.javaClass.methods.firstOrNull {
                it.name == "getShapeAppearanceModel" && it.parameterTypes.isEmpty()
            }?.invoke(view)
        } catch (_: Throwable) {
            null
        } ?: return null
        val bounds = RectF(0f, 0f, view.width.toFloat(), view.height.toFloat())
        val values = listOf("TopLeft", "TopRight", "BottomRight", "BottomLeft").mapNotNull { corner ->
            val cornerSize = try {
                model.javaClass.methods.firstOrNull {
                    it.name == "get${corner}CornerSize" && it.parameterTypes.isEmpty()
                }?.invoke(model)
            } catch (_: Throwable) {
                null
            } ?: return@mapNotNull null
            try {
                val getter = cornerSize.javaClass.methods.firstOrNull {
                    it.name == "getCornerSize" && it.parameterTypes.size == 1
                } ?: return@mapNotNull null
                (getter.invoke(cornerSize, bounds) as? Number)?.toFloat()
            } catch (_: Throwable) {
                null
            }
        }
        return if (values.size == 4) uniformCornerRadiusPx(values)?.takeIf { it <= maxRadiusPx(view) } else null
    }

    private fun roundedBitmapAlphaRadiusPx(drawable: Drawable?, view: ImageView): Float? {
        val bitmap = (drawable as? BitmapDrawable)?.bitmap ?: return null
        if (!bitmap.hasAlpha() || bitmap.width < 4 || bitmap.height < 4) return null
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O && bitmap.config == Bitmap.Config.HARDWARE) return null
        val bitmapRadius = try {
            estimateRoundedAlphaRadiusPx(bitmap.width, bitmap.height) { x, y ->
                android.graphics.Color.alpha(bitmap.getPixel(x, y))
            }
        } catch (_: Throwable) {
            null
        } ?: return null
        val targetWidth = drawable.bounds.width().takeIf { it > 0 }
            ?: (view.width - view.paddingLeft - view.paddingRight).coerceAtLeast(1)
        val targetHeight = drawable.bounds.height().takeIf { it > 0 }
            ?: (view.height - view.paddingTop - view.paddingBottom).coerceAtLeast(1)
        val scale = min(targetWidth.toFloat() / bitmap.width, targetHeight.toFloat() / bitmap.height)
        return (bitmapRadius * scale).takeIf { it > 0f && it <= maxRadiusPx(view) }
    }

    private fun maxRadiusPx(view: View): Float = min(view.width, view.height).coerceAtLeast(0) / 2f
}

/** 常见自定义 ImageView / Drawable 的公开 getter 与字段，四角数组只接受均匀值。 */
internal fun reflectedUniformCornerRadiusPx(
    target: Any,
    maximum: Float = Float.POSITIVE_INFINITY,
): Float? {
    var clazz: Class<*>? = target.javaClass
    while (clazz != null && !clazz.name.startsWith("android.") && !clazz.name.startsWith("java.")) {
        for (method in clazz.declaredMethods) {
            if (method.name !in radiusGetterNames || method.parameterTypes.isNotEmpty()) continue
            val value = try {
                method.isAccessible = true
                method.invoke(target)
            } catch (_: Throwable) {
                null
            }
            cornerRadiusFromValue(value)?.takeIf { it <= maximum }?.let { return it }
        }
        for (field in clazz.declaredFields) {
            if (field.name !in radiusFieldNames) continue
            val value = try {
                field.isAccessible = true
                field.get(target)
            } catch (_: Throwable) {
                null
            }
            cornerRadiusFromValue(value)?.takeIf { it <= maximum }?.let { return it }
        }
        clazz = clazz.superclass
    }
    return null
}

internal fun cornerRadiusFromValue(value: Any?): Float? = when (value) {
    is Number -> value.toFloat().takeIf { it.isFinite() && it > 0f }
    is FloatArray -> uniformCornerRadiusPx(value.asIterable())
    is DoubleArray -> uniformCornerRadiusPx(value.map(Double::toFloat))
    is IntArray -> uniformCornerRadiusPx(value.map(Int::toFloat))
    is Array<*> -> value.filterIsInstance<Number>().takeIf { it.size == value.size }
        ?.let { uniformCornerRadiusPx(it.map(Number::toFloat)) }
    is Iterable<*> -> value.toList().let { items ->
        items.filterIsInstance<Number>().takeIf { it.size == items.size }
            ?.let { uniformCornerRadiusPx(it.map(Number::toFloat)) }
    }
    else -> null
}
