package com.facet.sdk

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * planning/301 §9.6 —— tap 的派发策略必须与 hit-test 守卫**解耦**。
 *
 * 此前这个决定是 `expectedRuntimeId` 的**副作用**：带守卫 → `expectedTarget` 非空 →
 * 走 `performClick()`；不带守卫 → 走坐标 `dispatchTouchEvent`。
 * 于是"开启守卫"顺带改变了**怎么点**，而不只是"校验点没点对"。
 *
 * 2026-09-04 真机上因此吃了一次亏：那台 TV 的顶栏按钮 `performClick()` 返回 true
 * 却什么都不做（动作绑在焦点/按键上），而坐标路径有效。结果是
 * **开了守卫的 tap 反而失效** —— 比守卫空转严重，因为它是"开了校验反而更坏"。
 *
 * 策略是显式输入。这组用例覆盖普通按钮、输入框默认触摸聚焦与显式策略覆盖。
 */
class TapStrategyTest {

    @Test
    fun `AUTO 对输入框走触摸聚焦，显式 SEMANTIC 仍遵守调用方选择`() {
        assertFalse(shouldUseSemanticClick(WebSocketServer.TapStrategy.AUTO, true, true, targetIsTextEditor = true))
        assertTrue(shouldUseSemanticClick(WebSocketServer.TapStrategy.AUTO, true, true, targetIsTextEditor = false))
        assertTrue(shouldUseSemanticClick(WebSocketServer.TapStrategy.SEMANTIC, true, true, targetIsTextEditor = true))
    }

    @Test
    fun `AUTO 对普通可点按钮走语义点击`() {
        assertTrue(shouldUseSemanticClick(WebSocketServer.TapStrategy.AUTO, targetEnabled = true, targetClickable = true))
    }

    @Test
    fun `AUTO 下不可点或已禁用的目标仍走坐标——与此前逐字相同`() {
        assertFalse(shouldUseSemanticClick(WebSocketServer.TapStrategy.AUTO, targetEnabled = true, targetClickable = false))
        assertFalse(shouldUseSemanticClick(WebSocketServer.TapStrategy.AUTO, targetEnabled = false, targetClickable = true))
    }

    @Test
    fun `COORDINATE 恒走坐标——哪怕目标可点`() {
        // TV 上那种 performClick() 返回 true 却什么都不做的按钮要用它。
        assertFalse(shouldUseSemanticClick(WebSocketServer.TapStrategy.COORDINATE, targetEnabled = true, targetClickable = true))
    }

    @Test
    fun `SEMANTIC 恒走语义点击——目标不可点时不退回坐标，让它失败`() {
        // 显式点名了却悄悄换一种点法，正是本节要消灭的那类行为。
        assertTrue(shouldUseSemanticClick(WebSocketServer.TapStrategy.SEMANTIC, targetEnabled = false, targetClickable = false))
    }

    @Test
    fun `策略与守卫无关——三种取值下同一组目标属性各自稳定`() {
        // 守卫在 handleInputCommand 里独立比对 expectedRuntimeId 与 hit-test 结果，
        // 与这里的策略选择没有交集。这条用例的意义是把"无交集"钉住：
        // 同样的 (enabled, clickable) 输入，策略变、结果才变。
        val enabled = true
        val clickable = true
        assertTrue(shouldUseSemanticClick(WebSocketServer.TapStrategy.AUTO, enabled, clickable))
        assertFalse(shouldUseSemanticClick(WebSocketServer.TapStrategy.COORDINATE, enabled, clickable))
        assertTrue(shouldUseSemanticClick(WebSocketServer.TapStrategy.SEMANTIC, enabled, clickable))
    }

    @Test
    fun `解析：未知值按 AUTO，不拒收`() {
        // 拒收会把一个可以正常执行的 tap 变成硬失败，而这个字段答的只是"怎么点"。
        assertEquals(WebSocketServer.TapStrategy.AUTO, parseTapStrategy(null))
        assertEquals(WebSocketServer.TapStrategy.AUTO, parseTapStrategy(""))
        assertEquals(WebSocketServer.TapStrategy.AUTO, parseTapStrategy("banana"))
    }

    @Test
    fun `解析：大小写不敏感`() {
        assertEquals(WebSocketServer.TapStrategy.COORDINATE, parseTapStrategy("coordinate"))
        assertEquals(WebSocketServer.TapStrategy.COORDINATE, parseTapStrategy("COORDINATE"))
        assertEquals(WebSocketServer.TapStrategy.SEMANTIC, parseTapStrategy("Semantic"))
    }
}
