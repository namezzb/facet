package com.facet.sdk.paint

import android.content.Context
import android.graphics.Canvas
import android.view.View
import android.webkit.WebView
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Assert.assertEquals
import org.mockito.Mockito.*
import org.junit.Test

/**
 * planning/310 —— WebView 的内容由 DOM 采集器独立采走，所以「这个类自己画的东西看不看得懂」
 * 这个问题对它已经有答案。但**子类**只要自己覆写了绘制，就又多出一笔没人采的内容。
 */
class AndroidCompositingCollectorTest {
    @Test
    fun hardwareReadbackGapDoesNotSkipOtherChecks() {
        val view = mock(View::class.java)
        `when`(view.isAttachedToWindow).thenReturn(true)
        `when`(view.isHardwareAccelerated).thenReturn(true)
        `when`(view.clipToOutline).thenReturn(true)
        `when`(view.layerType).thenReturn(View.LAYER_TYPE_SOFTWARE)
        val result = AndroidCompositingCollector.collect(view, true, apiLevel = 35)
        assertEquals("unobserved", result.checks.single { it.name == "render-effect" }.state)
        assertEquals("unsupported", result.checks.single { it.name == "layer-paint" }.state)
        assertEquals("unobserved", result.checks.single { it.name == "outline" }.state)
        assertTrue(result.checks.any { it.name == "overlay" })
        assertTrue(result.checks.any { it.name == "window-alpha" })
        assertEquals("unknown", result.observation.state)
        verify(view).getLayerType()
    }

    @Test
    fun failingCheckDoesNotHideSubsequentFacts() {
        val view = mock(View::class.java)
        `when`(view.isAttachedToWindow).thenThrow(IllegalStateException())
        val result = AndroidCompositingCollector.collect(view, true, apiLevel = 30)
        assertEquals("unobserved", result.checks.single { it.name == "attachment" }.state)
        assertEquals("passed", result.checks.single { it.name == "render-effect" }.state)
        assertTrue(result.checks.any { it.name == "window-alpha" })
    }
    @Test
    fun customPainterAndDrawOverrideReportDifferentReasons() {
        // 310 §17.44：只覆写 onDraw 的自绘叠在背景之上（加墨，推断通路可用那份填充），
        // 覆写 draw() 的类可能根本不画背景（能减，仍然一票否决）。
        assertFalse(AndroidCompositingCollector.overridesDraw(PaintingView::class.java))
        assertTrue(AndroidCompositingCollector.overridesDraw(DrawOverridingView::class.java))
        assertFalse(AndroidCompositingCollector.overridesDraw(WebView::class.java))
        assertFalse(AndroidCompositingCollector.overridesDraw(View::class.java))
        // 只重写 dispatchDraw 的容器仍是加墨那一类。
        assertFalse(AndroidCompositingCollector.overridesDraw(DispatchDrawingGroup::class.java))
        assertTrue(AndroidCompositingCollector.drawsBeyondContent(DispatchDrawingGroup::class.java))
        // 不用 mock 断言 reason：Mockito 生成的子类覆写了**每一个**方法，包括 draw()。
    }

    private class PlainWebView(context: Context) : WebView(context)

    private class PaintingWebView(context: Context) : WebView(context) {
        override fun onDraw(canvas: Canvas) { super.onDraw(canvas) }
    }

    private open class PaintingView(context: Context) : View(context) {
        override fun onDraw(canvas: Canvas) { super.onDraw(canvas) }
    }

    private open class DrawOverridingView(context: Context) : View(context) {
        override fun draw(canvas: Canvas) { super.draw(canvas) }
    }

    private open class DispatchDrawingGroup(context: Context) : android.widget.FrameLayout(context) {
        override fun dispatchDraw(canvas: Canvas) { super.dispatchDraw(canvas) }
    }

    @Test
    fun webViewItselfDrawsNothingBeyondItsCollectedContent() {
        assertFalse(AndroidCompositingCollector.drawsBeyondContent(WebView::class.java))
    }

    @Test
    fun subclassWithoutDrawOverridesStaysCovered() {
        assertFalse(AndroidCompositingCollector.drawsBeyondContent(PlainWebView::class.java))
    }

    @Test
    fun subclassThatPaintsOnTopIsNotCovered() {
        assertTrue(AndroidCompositingCollector.drawsBeyondContent(PaintingWebView::class.java))
    }

    @Test
    fun unrelatedCustomViewIsNeverCovered() {
        assertTrue(AndroidCompositingCollector.drawsBeyondContent(PaintingView::class.java))
        assertTrue(AndroidCompositingCollector.drawsBeyondContent(Object::class.java))
    }
}
