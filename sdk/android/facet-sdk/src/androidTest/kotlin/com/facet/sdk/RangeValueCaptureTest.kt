package com.facet.sdk

import android.content.Context
import android.view.View
import android.view.accessibility.AccessibilityNodeInfo
import android.widget.EditText
import android.widget.LinearLayout
import android.widget.ProgressBar
import android.widget.RatingBar
import android.widget.SeekBar
import androidx.test.platform.app.InstrumentationRegistry
import com.facet.sdk.transport.DisplayItem
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

/** Real framework controls and production traversal, including minimal selector captures. */
class RangeValueCaptureTest {
    @Test
    fun capturesRangesWithoutInitializingAccessibilityForOrdinaryNodes() {
        val instrumentation = InstrumentationRegistry.getInstrumentation()
        instrumentation.runOnMainSync {
            val context = instrumentation.targetContext
            val server = WebSocketServer(context, FacetConfiguration())
            val capture = WebSocketServer::class.java.declaredMethods.single { it.name == "displayItem" }
                .apply { isAccessible = true }
            val root = LinearLayout(context)
            val ordinary = (1..200).map { CountingView(context).also(root::addView) }
            val progress = ProgressBar(context, null, android.R.attr.progressBarStyleHorizontal).apply {
                max = 120
                this.progress = 42
            }
            val seek = SeekBar(context).apply { max = 200; this.progress = 75 }
            val rating = RatingBar(context).apply { numStars = 5; stepSize = 0.5f; this.rating = 3.5f }
            val editor = EditText(context).apply { setText("unchanged") }
            val custom = CountingView(context)
            listOf(progress, seek, rating, editor, custom).forEach(root::addView)
            val registration = RangeValueRegistry.register(CountingView::class.java, object : RangeValueReader {
                override fun read(view: View): RangeValue? =
                    if (view === custom) RangeValue(12.5, 0.0, 60.0) else null
            })
            try {
                for (minimal in listOf(false, true)) {
                    val item = capture.invoke(server, root, null, null, null, null, minimal, null) as DisplayItem
                    val children = item.subitems.associateBy { it.oid }
                    fun value(view: View) = children[System.identityHashCode(view)]!!.value
                    assertEquals("42/0..120", value(progress))
                    assertEquals("75/0..200", value(seek))
                    assertEquals("3.5/0..5", value(rating))
                    assertEquals("unchanged", value(editor))
                    assertEquals("12.5/0..60", value(custom))
                    ordinary.forEach { assertNull(value(it)) }
                    (ordinary + custom).forEach { assertEquals(0, it.accessibilityInitializations) }
                }
            } finally {
                registration.close()
            }
        }
    }

    private class CountingView(context: Context) : View(context) {
        var accessibilityInitializations = 0
        override fun onInitializeAccessibilityNodeInfo(info: AccessibilityNodeInfo) {
            accessibilityInitializations++
            super.onInitializeAccessibilityNodeInfo(info)
        }
    }
}
