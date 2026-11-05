package com.facet.sdk

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

class WebSocketServerTextSemanticsTest {
    @Test
    fun keepsVisibleTextAndAccessibilityLabelIndependent() {
        val semantics = separateViewTextSemantics(
            text = "Submit",
            contentDescription = "Submits the form",
        )

        assertEquals("Submit", semantics.text)
        assertEquals("Submits the form", semantics.accessibilityLabel)
    }

    @Test
    fun keepsIconDescriptionOutOfText() {
        val semantics = separateViewTextSemantics(
            text = null,
            contentDescription = "Search",
        )

        assertNull(semantics.text)
        assertEquals("Search", semantics.accessibilityLabel)
    }

    @Test
    fun omitsEmptyTextAndAccessibilityLabel() {
        val semantics = separateViewTextSemantics(
            text = "",
            contentDescription = "",
        )

        assertNull(semantics.text)
        assertNull(semantics.accessibilityLabel)
    }
}
