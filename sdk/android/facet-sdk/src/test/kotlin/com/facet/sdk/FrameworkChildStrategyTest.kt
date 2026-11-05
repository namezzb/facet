package com.facet.sdk

import org.junit.Assert.assertEquals
import org.junit.Test

/**
 * planning/156 —— 框架宿主子节点落法的 golden。
 *
 * 核心回归：collector **认领** 了 view 不等于 **采到** 了内容（JS 被关 / 注入失败 /
 * 页面没加载完 → `collectSubtree` 返回空）。此前空结果让宿主节点整个从树上消失，
 * server 侧看不到盲区、无障碍兜底永远触发不了。空结果必须退回占位。
 */
class FrameworkChildStrategyTest {
    @Test
    fun usesCollectedTreeWhenCollectorReturnedNodes() {
        assertEquals(
            FrameworkChildStrategy.HOST_WITH_COLLECTED_SUBTREE,
            frameworkChildStrategy(collectedItemCount = 3, hasFrameworkHint = true),
        )
    }

    @Test
    fun fallsBackToPlaceholderWhenCollectorReturnedNothing() {
        assertEquals(
            FrameworkChildStrategy.HOST_WITH_PLACEHOLDER,
            frameworkChildStrategy(collectedItemCount = 0, hasFrameworkHint = true),
        )
    }

    @Test
    fun walksNativelyWhenNotAKnownFrameworkHost() {
        assertEquals(
            FrameworkChildStrategy.NATIVE,
            frameworkChildStrategy(collectedItemCount = 0, hasFrameworkHint = false),
        )
    }

    @Test
    fun hintTextDistinguishesMissingCollectorFromEmptyCollector() {
        assertEquals(
            "WebView view detected. Install FacetWebViewCollector to inspect.",
            frameworkHintText("WebView", "FacetWebViewCollector", collectorAttached = false),
        )
        assertEquals(
            "WebView view detected. FacetWebViewCollector returned no nodes to inspect.",
            frameworkHintText("WebView", "FacetWebViewCollector", collectorAttached = true),
        )
    }
}
