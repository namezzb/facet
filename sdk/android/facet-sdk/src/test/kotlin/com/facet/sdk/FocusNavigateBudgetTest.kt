package com.facet.sdk

import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * 306 §8 Q5 —— focusNavigate 的总预算必须让端上**先于** core RPC / gateway 上游的 30s 收口：
 * 预算到点前刚开始的那一步最多再跑 3s（主线程超时）+ 一次 settle，所以预算本身要留出这段余量。
 */
class FocusNavigateBudgetTest {
    @Test
    fun scalesWithStepsForShortNavigations() {
        assertEquals(3_200L, focusNavigateBudgetMs(1))
        assertEquals(12_800L, focusNavigateBudgetMs(4))
    }

    @Test
    fun capsSoTheWorstCaseStillFinishesBeforeTheThirtySecondUpstreamTimeout() {
        assertEquals(25_000L, focusNavigateBudgetMs(16))
        assertEquals(25_000L, focusNavigateBudgetMs(64))
        val worstCaseOvershootMs = 3_000L + 150L
        assertTrue(focusNavigateBudgetMs(64) + worstCaseOvershootMs < 30_000L)
    }

    @Test
    fun neverHandsOutAZeroBudget() {
        assertEquals(3_200L, focusNavigateBudgetMs(0))
    }
}
