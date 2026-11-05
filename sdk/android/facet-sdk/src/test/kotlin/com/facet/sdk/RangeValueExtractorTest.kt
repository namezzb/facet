package com.facet.sdk

import android.view.View
import android.view.accessibility.AccessibilityNodeInfo
import android.widget.ProgressBar
import android.widget.RatingBar
import android.widget.SeekBar
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test
import org.mockito.ArgumentMatchers.any
import org.mockito.Mockito.*

class RangeValueExtractorTest {
    @Test
    fun ordinaryViewsNeverInitializeAccessibilityOrSearchTheTree() {
        val view = mock(View::class.java)
        repeat(1000) { assertNull(extractRangeValue(view, 31)) }
        verifyNoInteractions(view)
    }

    @Test
    fun progressAndSeekBarKeepCurrentMinAndMaxWithoutAccessibility() {
        for (type in listOf(ProgressBar::class.java, SeekBar::class.java)) {
            val view = mock(type)
            `when`(view.progress).thenReturn(42)
            `when`(view.min).thenReturn(10)
            `when`(view.max).thenReturn(120)
            assertEquals("42/10..120", extractRangeValue(view, 26))
            verify(view, never()).onInitializeAccessibilityNodeInfo(any(AccessibilityNodeInfo::class.java))
        }
    }

    @Test
    fun preOreoDoesNotCallTheUnavailableMinGetter() {
        val view = mock(ProgressBar::class.java)
        `when`(view.progress).thenReturn(7)
        `when`(view.max).thenReturn(100)
        assertEquals("7/0..100", extractRangeValue(view, 21))
        verify(view, never()).min
    }

    @Test
    fun indeterminateProgressIsUnknown() {
        val view = mock(ProgressBar::class.java)
        `when`(view.isIndeterminate).thenReturn(true)
        assertNull(extractRangeValue(view, 31))
        verify(view, never()).progress
    }

    @Test
    fun ratingBarUsesStarsInsteadOfProgressSteps() {
        val view = mock(RatingBar::class.java)
        `when`(view.rating).thenReturn(3.5f)
        `when`(view.numStars).thenReturn(5)
        assertEquals("3.5/0..5", extractRangeValue(view, 31))
        verify(view, never()).progress
        verify(view, never()).onInitializeAccessibilityNodeInfo(any(AccessibilityNodeInfo::class.java))
    }

    @Test
    fun customReaderIsClassScopedAndCanBeUnregistered() {
        val reader = mock(RangeValueReader::class.java)
        val control = mock(SeekBar::class.java)
        val ordinary = mock(View::class.java)
        `when`(reader.read(control)).thenReturn(RangeValue(12.345, 0.0, 60.0))
        val registration = RangeValueRegistry.register(SeekBar::class.java, reader)
        try {
            assertNull(extractRangeValue(ordinary, 31))
            verifyNoInteractions(reader)
            assertEquals("12.35/0..60", extractRangeValue(control, 31))
            verifyNoInteractions(control)
        } finally {
            registration.close()
        }
        clearInvocations(reader)
        assertEquals("0/0..0", extractRangeValue(control, 31))
        verifyNoInteractions(reader)
    }

    @Test
    fun failedOrUnknownCustomReadersDoNotFallBackToAccessibility() {
        val view = mock(View::class.java)
        val reader = mock(RangeValueReader::class.java)
        val registration = RangeValueRegistry.register(View::class.java, reader)
        try {
            assertNull(extractRangeValue(view, 31))
            `when`(reader.read(view)).thenThrow(IllegalStateException("unavailable"))
            assertNull(extractRangeValue(view, 31))
            verifyNoInteractions(view)
        } finally {
            registration.close()
        }
    }

    @Test(expected = HierarchyCaptureTimeout::class)
    fun customReaderCannotSwallowCaptureCancellation() {
        val registration = RangeValueRegistry.register(View::class.java, object : RangeValueReader {
            override fun read(view: View): RangeValue? = throw HierarchyCaptureTimeout("traversal")
        })
        try {
            extractRangeValue(mock(View::class.java), 31)
        } finally {
            registration.close()
        }
    }

    @Test
    fun closingNewestReaderRestoresPreviousReader() {
        val view = mock(View::class.java)
        fun reader(current: Double) = object : RangeValueReader {
            override fun read(view: View) = RangeValue(current, 0.0, 10.0)
        }
        val first = RangeValueRegistry.register(View::class.java, reader(1.0))
        val second = RangeValueRegistry.register(View::class.java, reader(2.0))
        try {
            assertEquals("2/0..10", extractRangeValue(view, 31))
            second.close()
            second.close()
            assertEquals("1/0..10", extractRangeValue(view, 31))
        } finally {
            second.close()
            first.close()
        }
        assertNull(extractRangeValue(view, 31))
    }

    @Test
    fun rangeFormattingRejectsInvalidNumbersAndPreservesLargeProgress() {
        assertNull(formatRangeValue(RangeValue(Double.NaN, 0.0, 1.0)))
        assertNull(formatRangeValue(RangeValue(0.0, 0.0, Double.POSITIVE_INFINITY)))
        assertNull(formatRangeValue(RangeValue(0.0, 2.0, 1.0)))
        assertEquals("2147483646/0..2147483647", formatRangeValue(RangeValue(2147483646.0, 0.0, 2147483647.0)))
    }
}
