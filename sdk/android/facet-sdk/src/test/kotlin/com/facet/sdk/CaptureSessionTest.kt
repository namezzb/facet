package com.facet.sdk

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class CaptureSessionTest {
    @Test
    fun sharedDataEvaluatesEachKeyOncePerCapture() {
        val store = CaptureSharedDataStore()
        var calls = 0

        val first = store.getOrPut("comp:42") {
            calls += 1
            mapOf("value" to "first")
        }
        val second = store.getOrPut("comp:42") {
            calls += 1
            mapOf("value" to "second")
        }

        assertEquals(1, calls)
        assertEquals(first, second)
        assertEquals(mapOf("comp:42" to first), store.snapshot())
        assertNull(CaptureSharedDataStore().snapshot())
    }

    @Test
    fun deadlineSupportsRemainingBudgetAndCancellation() {
        var now = 100L
        val deadline = CaptureDeadline(timeoutMs = 900L, clockMs = { now })
        assertEquals(900L, deadline.remainingMs())
        assertFalse(deadline.isCancelled())

        now = 999L
        assertEquals(1L, deadline.remainingMs())
        deadline.cancel()
        assertTrue(deadline.isCancelled())
    }

    @Test
    fun registryCaptureMergesEveryProviderAndKeepsEachCategoryScope() {
        fun session(scope: AssociatedDataScope, vararg categories: AssociatedDataCategory) = object : ViewDataCaptureSession {
            override fun associatedData(view: android.view.View) = AssociatedDataContribution(categories.toList(), scope)
        }
        val view = org.mockito.Mockito.mock(android.view.View::class.java)
        val capture = ViewDataRegistryCapture(listOf(
            session(AssociatedDataScope.SUBTREE, AssociatedDataCategory("业务数据", mapOf("item_id" to "item-1"))),
            session(
                AssociatedDataScope.SELF,
                AssociatedDataCategory("facet.design-tokens", mapOf("style.backgroundColor" to mapOf("token" to "ykn_primaryBackground"))),
                AssociatedDataCategory("业务数据", mapOf("item_id" to "shadowed")),
            ),
            session(AssociatedDataScope.SELF),
        ))

        val result = capture.query(view)!!

        assertEquals(AssociatedDataScope.SUBTREE, result.scope)
        assertEquals(listOf("业务数据", "facet.design-tokens"), result.categories.map { it.name })
        assertNull(result.categories[0].scope)
        assertEquals("item-1", result.categories[0].fields?.get("item_id"))
        assertEquals(AssociatedDataScope.SELF, result.categories[1].scope)
        assertNull(ViewDataRegistryCapture(listOf(session(AssociatedDataScope.SUBTREE))).query(view))
    }

    @Test
    fun registryCaptureTimesEachProviderAcrossQueries() {
        fun session(sleepMs: Long) = object : ViewDataCaptureSession {
            override fun associatedData(view: android.view.View): AssociatedDataContribution? {
                Thread.sleep(sleepMs)
                return null
            }
        }
        val view = org.mockito.Mockito.mock(android.view.View::class.java)
        val capture = ViewDataRegistryCapture(
            listOf(session(0), session(15), session(5)),
            listOf("dev.fixture.ExampleFacetDataProvider", "dev.fixture.DesignTokenFacetDataProvider", "dev.fixture.DesignTokenFacetDataProvider"),
        )

        repeat(2) { capture.query(view) }

        val byProvider = capture.elapsedMsByProvider()
        assertEquals(listOf("ExampleFacetDataProvider", "DesignTokenFacetDataProvider"), byProvider.keys.toList())
        // 两次查询 × (15 + 5) ms，同类的 provider 合在一起
        assertTrue(byProvider.getValue("DesignTokenFacetDataProvider") >= 40)
        assertTrue(capture.elapsedMs >= byProvider.getValue("DesignTokenFacetDataProvider"))
    }

    @Test
    fun registryCaptureCollectsEachProvidersOwnDiagnostics() {
        fun session(diagnostics: () -> Map<String, Any?>?) = object : ViewDataCaptureSession {
            override fun associatedData(view: android.view.View): AssociatedDataContribution? = null
            override fun captureDiagnostics(): Map<String, Any?>? = diagnostics()
        }
        val plain = object : ViewDataCaptureSession {
            override fun associatedData(view: android.view.View): AssociatedDataContribution? = null
        }
        val capture = ViewDataRegistryCapture(
            listOf(plain, session { mapOf<String, Any?>("gaiaxMs" to 12L, "views" to 300) }, session { error("boom") }, session { emptyMap() }),
            listOf("a.OneArch", "b.DesignToken", "c.Broken", "d.Quiet"),
        )

        val byProvider = capture.diagnosticsByProvider()
        assertEquals(listOf("DesignToken"), byProvider.keys.toList())
        assertEquals(12L, byProvider.getValue("DesignToken")["gaiaxMs"])
        assertEquals(300, byProvider.getValue("DesignToken")["views"])
    }

    @Test
    fun registryCaptureClosesSessionsOnlyOnce() {
        var closes = 0
        val capture = ViewDataRegistryCapture(listOf(object : ViewDataCaptureSession {
            override fun associatedData(view: android.view.View): AssociatedDataContribution? = null
            override fun close() {
                closes += 1
            }
        }))

        capture.close()
        capture.close()

        assertEquals(1, closes)
    }
}
