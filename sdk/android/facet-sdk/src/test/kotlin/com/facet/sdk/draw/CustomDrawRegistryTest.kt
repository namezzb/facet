package com.facet.sdk.draw

import org.junit.After
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class CustomDrawRegistryTest {

    open class FakeBaseView
    class FakeSubView : FakeBaseView()
    class FakeOtherView

    @After
    fun cleanup() {
        CustomDrawRegistry.unregister("FakeBaseView")
        CustomDrawRegistry.unregister("FakeSubView")
        CustomDrawRegistry.unregister("FakeOtherView")
    }

    @Test
    fun emptyRegistryShortCircuits() {
        assertFalse(CustomDrawRegistry.matchesClass(FakeSubView::class.java))
    }

    @Test
    fun matchesRegisteredClassBySimpleName() {
        CustomDrawRegistry.register("FakeSubView")
        assertTrue(CustomDrawRegistry.matchesClass(FakeSubView::class.java))
    }

    @Test
    fun matchesSubclassViaInheritanceChain() {
        CustomDrawRegistry.register("FakeBaseView")
        assertTrue(CustomDrawRegistry.matchesClass(FakeSubView::class.java))
    }

    @Test
    fun doesNotMatchUnregisteredClass() {
        CustomDrawRegistry.register("FakeBaseView")
        assertFalse(CustomDrawRegistry.matchesClass(FakeOtherView::class.java))
    }

    @Test
    fun unregisterRemovesMatch() {
        CustomDrawRegistry.register("FakeSubView")
        CustomDrawRegistry.unregister("FakeSubView")
        assertFalse(CustomDrawRegistry.matchesClass(FakeSubView::class.java))
    }
}
