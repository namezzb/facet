package com.facet.sdk.paint

import android.content.res.ColorStateList
import android.graphics.Canvas
import android.graphics.drawable.BitmapDrawable
import android.graphics.drawable.ColorDrawable
import android.graphics.drawable.GradientDrawable
import android.graphics.drawable.LayerDrawable
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

class AndroidPaintCollectorTest {
    private val platform = listOf(ColorDrawable::class.java, GradientDrawable::class.java, LayerDrawable::class.java)

    // GaiaX 的 GXColorGradientDrawable / GXRoundCornerBorderGradientDrawable：只有构造函数
    open class OnlyConstructor(orientation: GradientDrawable.Orientation, colors: IntArray) : GradientDrawable(orientation, colors)
    class OwnHelper : GradientDrawable() { fun extra(): Int = 1 }
    class OverridesDraw : GradientDrawable() { override fun draw(canvas: Canvas) = Unit }
    class OverridesGetter : GradientDrawable() { override fun getColor(): ColorStateList? = null }
    class GrandchildOverridesAlpha(colors: IntArray) : OnlyConstructor(GradientDrawable.Orientation.TOP_BOTTOM, colors) { override fun getAlpha(): Int = 255 }
    class OverridesObjectOnly : ColorDrawable() { override fun toString(): String = "x" }

    @Test fun platformClassesReadAsThemselves() {
        assertEquals(GradientDrawable::class.java, platformDrawableClass(GradientDrawable::class.java, platform))
        assertEquals(ColorDrawable::class.java, platformDrawableClass(ColorDrawable::class.java, platform))
    }

    @Test fun subclassesThatOverrideNothingReadAsTheirPlatformClass() {
        assertEquals(GradientDrawable::class.java, platformDrawableClass(OnlyConstructor::class.java, platform))
        assertEquals(GradientDrawable::class.java, platformDrawableClass(OwnHelper::class.java, platform))
        // Object 的方法不算平台方法
        assertEquals(ColorDrawable::class.java, platformDrawableClass(OverridesObjectOnly::class.java, platform))
    }

    @Test fun anyOverrideAnywhereInTheChainIsNotRead() {
        assertNull(platformDrawableClass(OverridesDraw::class.java, platform))
        assertNull(platformDrawableClass(OverridesGetter::class.java, platform))
        // Drawable 上声明的方法（getAlpha）也算，隔一层子类也查得到
        assertNull(platformDrawableClass(GrandchildOverridesAlpha::class.java, platform))
    }

    @Test fun unrelatedDrawablesAreNotRead() {
        assertNull(platformDrawableClass(BitmapDrawable::class.java, platform))
    }
}
